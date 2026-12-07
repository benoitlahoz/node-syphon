#include <iostream>
#include <stdio.h>
#include <unistd.h>

#include "OpenGLClient.h"
#include "OpenGLHelper.h"

#import "../helpers/ServerDescriptionHelper.h"

using namespace syphon;

#pragma mark OpenGLClientState

OpenGLClientState::~OpenGLClientState() { Shutdown(); }

bool OpenGLClientState::Start(NSDictionary *server_description,
                              CGLContextObj context) {
  // The handler keeps the state alive for as long as Syphon may call it.
  std::shared_ptr<OpenGLClientState> self = shared_from_this();

  SyphonOpenGLClient *client = [[SyphonOpenGLClient alloc]
      initWithServerDescription:server_description
                        context:context
                        options:nil
                newFrameHandler:^(SyphonOpenGLClient *syphon_client) {
                  self->HandleFrame(syphon_client);
                }];

  {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_client = client;
    m_context = context;
  }

  return [client isValid];
}

void OpenGLClientState::Shutdown() {
  // Not available when called from the destructor: nothing else owns us then.
  std::shared_ptr<OpenGLClientState> keep_alive = weak_from_this().lock();

  SyphonOpenGLClient *client;
  CGLContextObj context;
  std::shared_ptr<FrameEventListener> frame_listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_shutdown) {
      return;
    }
    m_shutdown = true;
    client = m_client;
    context = m_context;
    m_client = nil;
    m_context = nullptr;
    frame_listener = std::move(m_frame_listener);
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

  if (client != nil) {
    [client release];
  }

  // The one `CGLCreateContext` made: the client released its own.
  if (context != nullptr) {
    CGLReleaseContext(context);
  }
}

void OpenGLClientState::SetFrameListener(Napi::Env env,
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

void OpenGLClientState::RemoveFrameListener() {
  std::shared_ptr<FrameEventListener> listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    listener = std::move(m_frame_listener);
  }
  if (listener) {
    listener->Dispose();
  }
}

void OpenGLClientState::HandleFrame(SyphonOpenGLClient *client) {
  if (client == nil) {
    return;
  }

  std::lock_guard<std::mutex> handler(m_handler_mutex);

  std::shared_ptr<FrameEventListener> frame_listener;
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_shutdown) {
      return;
    }
    frame_listener = m_frame_listener;
  }

  if (!frame_listener) {
    return;
  }

  CGLContextObj ctx = client.context;
  CGLSetCurrentContext(ctx);
  CGLLockContext(CGLGetCurrentContext());

  SyphonOpenGLImage *frame = client.newFrameImage;

  if (frame != nil) {
    GLuint texture = frame.textureName;
    size_t width = frame.textureSize.width;
    size_t height = frame.textureSize.height;

    uint8_t *pixel_buffer = OpenGLHelper::TextureToUint8(texture, width, height);

    frame_listener->Call(pixel_buffer, width, height);

    [frame release];
  }

  CGLUnlockContext(CGLGetCurrentContext());
  CGLSetCurrentContext(NULL);
}

#pragma mark OpenGLClientWrapper

OpenGLClientWrapper::OpenGLClientWrapper(const Napi::CallbackInfo &info)
    : Napi::ObjectWrap<OpenGLClientWrapper>(info) {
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

  // Bootstrap a context for Syphon client.
  CGLContextObj cgl_ctx = OpenGLHelper::CreateContext(env);

  m_state = std::make_shared<OpenGLClientState>();

  // When the environment goes away (a worker that exits) the garbage
  // collector may not get to this object: stop the client anyway, so that
  // Syphon's thread does not call into it after.
  std::shared_ptr<OpenGLClientState> state = m_state;
  env.AddCleanupHook([state]() { state->Shutdown(); });

  bool valid = m_state->Start(serverDescription, cgl_ctx);

  [serverDescription release];

  if (!valid) {
    m_state->Shutdown();
    Napi::Error::New(env, "SyphonOpenGLClient is not valid.")
        .ThrowAsJavaScriptException();
  }
}

OpenGLClientWrapper::~OpenGLClientWrapper() { m_state->Shutdown(); }

void OpenGLClientWrapper::Dispose(const Napi::CallbackInfo &info) {
  // User explicitly called 'dispose'.
  m_state->Shutdown();
}

void OpenGLClientWrapper::On(const Napi::CallbackInfo &info) {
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
  } else {
    std::string err =
        "String '" + channel + "' is not a valid channel listener.";
    Napi::TypeError::New(env, err).ThrowAsJavaScriptException();
  }
}

void OpenGLClientWrapper::Off(const Napi::CallbackInfo &info) {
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
  } else {
    std::string err =
        "String '" + channel + "' is not a valid channel listener.";
    Napi::TypeError::New(env, err).ThrowAsJavaScriptException();
  }
}

#pragma mark NAPI methods.

Napi::Object OpenGLClientWrapper::Init(Napi::Env env, Napi::Object exports) {
  Napi::HandleScope scope(env);

  Napi::Function func =
      DefineClass(env, "OpenGLClient",
                  {
                      InstanceMethod("dispose", &OpenGLClientWrapper::Dispose),
                      InstanceMethod("on", &OpenGLClientWrapper::On),
                      InstanceMethod("off", &OpenGLClientWrapper::Off),
                  });

  exports.Set("OpenGLClient", func);

  return exports;
}
