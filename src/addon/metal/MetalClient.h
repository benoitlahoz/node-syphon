#ifndef ___METAL_CLIENT_H___
#define ___METAL_CLIENT_H___

#include <Foundation/Foundation.h>
#include <chrono>
#include <map>
#include <memory>
#include <mutex>
#include <napi.h>
#include <utility>
#include "../event-listeners/FrameEventListener.h"
#include "../event-listeners/TextureEventListener.h"
#include "../helpers/macros.h"
#include <Accelerate/Accelerate.h>
#include <Metal/Metal.h>
#include <Syphon/Syphon.h>

namespace syphon {

/**
 * Everything Syphon's frame handler touches. It lives in a `shared_ptr` the
 * handler holds too, so the thread Syphon calls it from never reaches freed
 * memory, whatever JS (or the garbage collector, or a worker that exits) does.
 */
class MetalClientState
    : public std::enable_shared_from_this<MetalClientState> {
public:
  MetalClientState();
  ~MetalClientState();

  /** Starts the client: false when it is not valid. */
  bool Start(NSDictionary *server_description);

  /** Idempotent, from any thread: after it returns no handler runs anymore. */
  void Shutdown();

  void SetFrameListener(Napi::Env env, Napi::Function callback);
  void SetTextureListener(Napi::Env env, Napi::Function callback);
  void RemoveFrameListener();
  void RemoveTextureListener();

  /** Idempotent: an unknown (or already released) frame is ignored. */
  void ReleaseTexture(unsigned long frame_count);

private:
  struct PendingFrame {
    IOSurfaceRef surface;
    size_t width;
    size_t height;
    unsigned long frame_count;
    long long time_elapsed;
  };

  void HandleFrame(SyphonMetalClient *client);
  void PublishTexture(const std::shared_ptr<TextureEventListener> &listener,
                      id<MTLTexture> texture, IOSurfaceRef surface,
                      size_t width, size_t height);
  void Deliver(Napi::Env env, Napi::Function callback);

  // Held while Syphon's handler runs: `Shutdown` waits on it.
  std::mutex m_handler_mutex;

  // Guards what follows.
  std::mutex m_mutex;
  bool m_shutdown;
  SyphonMetalClient *m_client;
  std::shared_ptr<FrameEventListener> m_frame_listener;
  std::shared_ptr<TextureEventListener> m_texture_listener;

  // The textures JS has not released yet, by frame number: each one keeps its
  // IOSurface alive.
  std::map<unsigned long, id<MTLTexture>> m_textures;

  // Only the latest frame JS has not received yet is kept: when JS is slower
  // than the server, older frames are dropped (and their texture released)
  // instead of piling up in GPU memory.
  bool m_has_pending;
  bool m_delivery_queued;
  PendingFrame m_pending;

  unsigned long m_next_frame;
  std::chrono::steady_clock::time_point m_start;

  // Used by the handler only (under `m_handler_mutex`) and released by
  // `Shutdown` once it is over.
  id<MTLDevice> m_device;
  id<MTLCommandQueue> m_queue;
};

class MetalClientWrapper : public Napi::ObjectWrap<MetalClientWrapper> {

public:
  static Napi::Object Init(Napi::Env env, Napi::Object exports);

  MetalClientWrapper(const Napi::CallbackInfo &info);
  ~MetalClientWrapper();

  void Dispose(const Napi::CallbackInfo &info);
  void On(const Napi::CallbackInfo &info);
  void Off(const Napi::CallbackInfo &info);
  void ReleaseTexture(const Napi::CallbackInfo &info);

private:
  std::shared_ptr<MetalClientState> m_state;
};
} // namespace syphon

#endif
