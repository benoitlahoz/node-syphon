#include <chrono>
#include <iostream>
#include <stdio.h>
#include <unistd.h>

#include "MetalClient.h"

#import "../helpers/ServerDescriptionHelper.h"

using namespace syphon;

#pragma mark MetalClientState

MetalClientState::MetalClientState()
    : m_shutdown(false), m_client(nil), m_has_pending(false),
      m_delivery_queued(false), m_pending{}, m_next_frame(0),
      m_start(std::chrono::steady_clock::now()), m_device(nil), m_queue(nil) {}

MetalClientState::~MetalClientState() { Shutdown(); }

bool MetalClientState::Start(NSDictionary *server_description) {
  // The handler keeps the state alive for as long as Syphon may call it.
  std::shared_ptr<MetalClientState> self = shared_from_this();

  m_device = MTLCreateSystemDefaultDevice();
  if (m_device == nil) {
    return false;
  }
  m_queue = [m_device newCommandQueue];

  SyphonMetalClient *client = [[SyphonMetalClient alloc]
      initWithServerDescription:server_description
                         device:m_device
                        options:nil
                newFrameHandler:^(SyphonMetalClient *syphon_client) {
                  self->HandleFrame(syphon_client);
                }];

  {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_client = client;
  }

  return [client isValid];
}

void MetalClientState::Shutdown() {
  // Not available when called from the destructor: nothing else owns us then.
  std::shared_ptr<MetalClientState> keep_alive = weak_from_this().lock();

  SyphonMetalClient *client;
  std::shared_ptr<FrameEventListener> frame_listener;
  std::shared_ptr<TextureEventListener> texture_listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_shutdown) {
      return;
    }
    m_shutdown = true;
    client = m_client;
    m_client = nil;
    frame_listener = std::move(m_frame_listener);
    texture_listener = std::move(m_texture_listener);
  }

  if (client != nil) {
    [client stop];
  }

  // A handler already running finishes first; the ones after it see
  // `m_shutdown` and return at once.
  { std::lock_guard<std::mutex> wait(m_handler_mutex); }

  if (frame_listener) {
    frame_listener->Dispose();
  }
  if (texture_listener) {
    texture_listener->Dispose();
  }

  {
    std::lock_guard<std::mutex> lock(m_mutex);
    for (auto const &entry : m_textures) {
      [entry.second release];
    }
    m_textures.clear();
    m_has_pending = false;
  }

  if (client != nil) {
    [client release];
  }
  if (m_queue != nil) {
    [m_queue release];
    m_queue = nil;
  }
  if (m_device != nil) {
    [m_device release];
    m_device = nil;
  }
}

void MetalClientState::SetFrameListener(Napi::Env env,
                                        Napi::Function callback) {
  std::shared_ptr<FrameEventListener> listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_shutdown) {
      return;
    }
    if (!m_frame_listener) {
      m_frame_listener = std::make_shared<FrameEventListener>();
    }
    listener = m_frame_listener;
  }
  // Will replace listener if any was already set.
  listener->Set(env, callback);
}

void MetalClientState::SetTextureListener(Napi::Env env,
                                          Napi::Function callback) {
  std::shared_ptr<TextureEventListener> listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_shutdown) {
      return;
    }
    if (!m_texture_listener) {
      m_texture_listener = std::make_shared<TextureEventListener>();
    }
    listener = m_texture_listener;
  }
  // Will replace listener if any was already set.
  listener->Set(env, callback);
}

void MetalClientState::RemoveFrameListener() {
  std::shared_ptr<FrameEventListener> listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    listener = std::move(m_frame_listener);
  }
  if (listener) {
    listener->Dispose();
  }
}

void MetalClientState::RemoveTextureListener() {
  std::shared_ptr<TextureEventListener> listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    listener = std::move(m_texture_listener);

    // Nobody will take the frame that waited for JS.
    if (m_has_pending) {
      m_has_pending = false;
      auto it = m_textures.find(m_pending.frame_count);
      if (it != m_textures.end()) {
        [it->second release];
        m_textures.erase(it);
      }
    }
  }
  if (listener) {
    listener->Dispose();
  }
}

void MetalClientState::ReleaseTexture(unsigned long frame_count) {
  std::lock_guard<std::mutex> lock(m_mutex);

  auto it = m_textures.find(frame_count);
  if (it != m_textures.end()) {
    [it->second release]; // Releases the IOSurface with it.
    m_textures.erase(it);
  }
}

void MetalClientState::HandleFrame(SyphonMetalClient *client) {
  if (client == nil) {
    return;
  }

  std::lock_guard<std::mutex> handler(m_handler_mutex);

  std::shared_ptr<FrameEventListener> frame_listener;
  std::shared_ptr<TextureEventListener> texture_listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_shutdown) {
      return;
    }
    frame_listener = m_frame_listener;
    texture_listener = m_texture_listener;
  }

  if (!frame_listener && !texture_listener) {
    return;
  }

  id<MTLTexture> frame = client.newFrameImage;
  if (frame == nil) {
    return;
  }

  NSUInteger width = frame.width;
  NSUInteger height = frame.height;

  if (frame_listener) {
    MTLRegion region = MTLRegionMake2D(0, 0, width, height);

    uint8_t *pixel_buffer = new uint8_t[width * height * 4];
    std::memset(pixel_buffer, 0, width * height * 4);

    [frame getBytes:pixel_buffer
        bytesPerRow:4 * width
         fromRegion:region
        mipmapLevel:0];

    // Convert from BGRA to RGBA: could have an option to do it or not.
    vImage_Buffer buffer = {.data = pixel_buffer,
                            .height = height,
                            .width = width,
                            .rowBytes = width * 4};
    const uint8_t map[] = {2, 1, 0, 3};
    vImagePermuteChannels_ARGB8888(&buffer, &buffer, map, kvImageNoFlags);

    frame_listener->Call((uint8_t *)buffer.data, width, height);
  }

  if (texture_listener) {
    size_t bytes_per_row = width * 4;
    size_t alignment = 16; // Metal's guaranteed minimum
    bytes_per_row = (bytes_per_row + alignment - 1) & ~(alignment - 1);

    // Not global: the handle is only meant to be used by this process
    // (Electron's `sharedTexture` imports it as such), and a global surface is
    // visible to every process on the machine.
    static const OSType kBGRA = 'BGRA';
    NSDictionary *surface_props = @{
      (__bridge NSString *)kIOSurfaceWidth : @(width),
      (__bridge NSString *)kIOSurfaceHeight : @(height),
      (__bridge NSString *)kIOSurfacePixelFormat : @(kBGRA),
      (__bridge NSString *)kIOSurfaceBytesPerElement : @4,
      (__bridge NSString *)kIOSurfaceBytesPerRow : @(bytes_per_row)
    };
    IOSurfaceRef surface =
        IOSurfaceCreate((__bridge CFDictionaryRef)surface_props);

    if (!surface) {
      NSLog(@"[MetalClient] IOSurfaceCreate failed (%zu×%zu)", (size_t)width,
            (size_t)height);
    } else {
      // Wrap the surface in a Metal texture.
      MTLTextureDescriptor *desc = [MTLTextureDescriptor
          texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                       width:width
                                      height:height
                                   mipmapped:NO];

      desc.storageMode = MTLStorageModeShared;
      desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite |
                   MTLTextureUsageRenderTarget;

      id<MTLTexture> dst_tex = [m_device newTextureWithDescriptor:desc
                                                        iosurface:surface
                                                            plane:0];

      if (dst_tex != nil) {
        // Blit copy: the server may draw into `frame` again, the copy is ours.
        id<MTLCommandBuffer> cmd = [m_queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
        MTLOrigin origin = {0, 0, 0};
        MTLSize size = {width, height, 1};
        [blit copyFromTexture:frame
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:origin
                   sourceSize:size
                    toTexture:dst_tex
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:origin];
        [blit endEncoding];
        [cmd commit];
        [cmd waitUntilCompleted];

        PublishTexture(texture_listener, dst_tex, surface, width, height);
      }

      // The Metal texture holds its own reference to the IOSurface.
      CFRelease(surface);
    }
  }

  [frame release];
}

void MetalClientState::PublishTexture(
    const std::shared_ptr<TextureEventListener> &listener, id<MTLTexture> texture,
    IOSurfaceRef surface, size_t width, size_t height) {
  bool queue_delivery = false;
  unsigned long frame_count;
  {
    std::lock_guard<std::mutex> lock(m_mutex);

    if (m_shutdown) {
      [texture release];
      return;
    }

    frame_count = ++m_next_frame;
    auto elapsed = std::chrono::steady_clock::now() - m_start;

    // Kept until JS releases it with `ReleaseTexture`. Registered before JS
    // can hear about it, so a `release` can never come first.
    m_textures[frame_count] = texture;

    if (m_has_pending) {
      auto older = m_textures.find(m_pending.frame_count);
      if (older != m_textures.end()) {
        [older->second release];
        m_textures.erase(older);
      }
    }

    m_pending = {surface, width, height, frame_count,
                 std::chrono::duration_cast<std::chrono::microseconds>(elapsed)
                     .count()};
    m_has_pending = true;

    queue_delivery = !m_delivery_queued;
    m_delivery_queued = true;
  }

  if (!queue_delivery) {
    return; // The delivery already queued takes the latest frame.
  }

  std::shared_ptr<MetalClientState> self = shared_from_this();
  bool posted = listener->Post(
      [self](Napi::Env env, Napi::Function callback) {
        self->Deliver(env, callback);
      });

  if (!posted) {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_delivery_queued = false;
    if (m_has_pending) {
      m_has_pending = false;
      auto it = m_textures.find(m_pending.frame_count);
      if (it != m_textures.end()) {
        [it->second release];
        m_textures.erase(it);
      }
    }
  }
}

void MetalClientState::Deliver(Napi::Env env, Napi::Function callback) {
  PendingFrame frame;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_delivery_queued = false;
    if (m_shutdown || !m_has_pending) {
      return;
    }
    frame = m_pending;
    m_has_pending = false;
  }

  auto napi_buffer = Napi::Buffer<uint8_t>::Copy(
      env, reinterpret_cast<const uint8_t *>(&frame.surface),
      sizeof(IOSurfaceRef));

  Napi::Object obj = Napi::Object::New(env);
  obj.Set("surface", napi_buffer);
  obj.Set("width", Napi::Number::New(env, frame.width));
  obj.Set("height", Napi::Number::New(env, frame.height));
  obj.Set("pixelFormat", Napi::String::New(env, "bgra"));
  obj.Set("frameCount", Napi::Number::New(env, frame.frame_count));
  obj.Set("timestamp", Napi::Number::New(env, frame.time_elapsed));

  CallListener(env, callback, obj);
}

#pragma mark MetalClientWrapper

MetalClientWrapper::MetalClientWrapper(const Napi::CallbackInfo &info)
    : Napi::ObjectWrap<MetalClientWrapper>(info) {
  Napi::Env env = info.Env();
  Napi::HandleScope scope(env);

  if (info.Length() != 1 || !info[0].IsObject()) {
    const char *err = "Please provide a valid server description.";
    Napi::TypeError::New(env, err).ThrowAsJavaScriptException();
  }

  Napi::Object description = info[0].As<Napi::Object>();

  if (!IS_SERVER_DESCRIPTION(description)) {
    const char *err = "Invalid server description.";
    Napi::TypeError::New(env, err).ThrowAsJavaScriptException();
  }
  NSDictionary *serverDescription =
      ServerDescriptionHelper::FromNapiObject(description);

  m_state = std::make_shared<MetalClientState>();

  // When the environment goes away (a worker that exits) the garbage
  // collector may not get to this object: stop the client anyway, so that
  // Syphon's thread does not call into it after.
  std::shared_ptr<MetalClientState> state = m_state;
  env.AddCleanupHook([state]() { state->Shutdown(); });

  bool valid = m_state->Start(serverDescription);

  [serverDescription release];

  if (!valid) {
    m_state->Shutdown();
    Napi::Error::New(env, "SyphonMetalClient is not valid.")
        .ThrowAsJavaScriptException();
  }
}

MetalClientWrapper::~MetalClientWrapper() { m_state->Shutdown(); }

void MetalClientWrapper::Dispose(const Napi::CallbackInfo &info) {
  // User explicitly called 'dispose'.
  m_state->Shutdown();
}

void MetalClientWrapper::On(const Napi::CallbackInfo &info) {
  Napi::Env env = info.Env();
  Napi::HandleScope scope(env);

  if (info.Length() != 2) {
    Napi::TypeError::New(env, "Listener registration takes 2 arguments.")
        .ThrowAsJavaScriptException();
  }

  if (!(info[0].IsString())) {
    Napi::TypeError::New(env, "1st parameter of 'on' must be a string.")
        .ThrowAsJavaScriptException();
  }

  if (!(info[1].IsFunction())) {
    Napi::TypeError::New(env, "2nd parameter of 'on' must be a function.")
        .ThrowAsJavaScriptException();
  }

  std::string channel = info[0].As<Napi::String>().Utf8Value();
  Napi::Function callback = info[1].As<Napi::Function>();

  if (channel == "frame") {
    m_state->SetFrameListener(env, callback);
  } else if (channel == "texture") {
    m_state->SetTextureListener(env, callback);
  } else {
    std::string err =
        "String '" + channel + "' is not a valid channel listener.";
    Napi::TypeError::New(env, err).ThrowAsJavaScriptException();
  }
}

void MetalClientWrapper::Off(const Napi::CallbackInfo &info) {
  Napi::Env env = info.Env();
  Napi::HandleScope scope(env);

  if (info.Length() != 1) {
    Napi::TypeError::New(env, "Listener removal takes 1 arguments (channel).")
        .ThrowAsJavaScriptException();
  }

  if (!(info[0].IsString())) {
    Napi::TypeError::New(env, "1st parameter of 'off' must be a string.")
        .ThrowAsJavaScriptException();
  }

  std::string channel = info[0].As<Napi::String>().Utf8Value();

  if (channel == "frame") {
    m_state->RemoveFrameListener();
  } else if (channel == "texture") {
    m_state->RemoveTextureListener();
  } else {
    std::string err =
        "String '" + channel + "' is not a valid channel listener.";
    Napi::TypeError::New(env, err).ThrowAsJavaScriptException();
  }
}

void MetalClientWrapper::ReleaseTexture(const Napi::CallbackInfo &info) {
  Napi::Env env = info.Env();
  Napi::HandleScope scope(env);

  if (info.Length() != 1) {
    Napi::TypeError::New(env, "Texture release takes 1 arguments (id).")
        .ThrowAsJavaScriptException();
  }

  if (!(info[0].IsNumber())) {
    Napi::TypeError::New(env,
                         "1st parameter of 'release' (id) must be a number.")
        .ThrowAsJavaScriptException();
  }

  m_state->ReleaseTexture(info[0].As<Napi::Number>().Uint32Value());
}

#pragma mark NAPI methods.

Napi::Object MetalClientWrapper::Init(Napi::Env env, Napi::Object exports) {
  Napi::HandleScope scope(env);

  Napi::Function func = DefineClass(
      env, "MetalClient",
      {
          InstanceMethod("dispose", &MetalClientWrapper::Dispose),
          InstanceMethod("on", &MetalClientWrapper::On),
          InstanceMethod("off", &MetalClientWrapper::Off),
          InstanceMethod("releaseTexture", &MetalClientWrapper::ReleaseTexture),
      });

  exports.Set("MetalClient", func);

  return exports;
}
