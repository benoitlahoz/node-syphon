#ifndef ___OPENGL_CLIENT_H___
#define ___OPENGL_CLIENT_H___

#include <Foundation/Foundation.h>
#include <memory>
#include <mutex>
#include <napi.h>
#include "../event-listeners/FrameEventListener.h"
#include "../helpers/macros.h"
#include <OpenGL/gl.h>
#include <Syphon/Syphon.h>

namespace syphon {

/**
 * Everything Syphon's frame handler touches. It lives in a `shared_ptr` the
 * handler holds too, so the thread Syphon calls it from never reaches freed
 * memory, whatever JS (or the garbage collector, or a worker that exits) does.
 */
class OpenGLClientState
    : public std::enable_shared_from_this<OpenGLClientState> {
public:
  ~OpenGLClientState();

  /** Starts the client: false when it is not valid. */
  bool Start(NSDictionary *server_description, CGLContextObj context);

  /** Idempotent, from any thread: after it returns no handler runs anymore. */
  void Shutdown();

  void SetFrameListener(Napi::Env env, Napi::Function callback);
  void RemoveFrameListener();

private:
  void HandleFrame(SyphonOpenGLClient *client);

  // Held while Syphon's handler runs: `Shutdown` waits on it.
  std::mutex m_handler_mutex;

  // Guards what follows.
  std::mutex m_mutex;
  bool m_shutdown = false;
  SyphonOpenGLClient *m_client = nil;
  CGLContextObj m_context = nullptr;
  std::shared_ptr<FrameEventListener> m_frame_listener;
};

class OpenGLClientWrapper : public Napi::ObjectWrap<OpenGLClientWrapper> {

public:
  static Napi::Object Init(Napi::Env env, Napi::Object exports);

  OpenGLClientWrapper(const Napi::CallbackInfo &info);
  ~OpenGLClientWrapper();

  void Dispose(const Napi::CallbackInfo &info);
  void On(const Napi::CallbackInfo &info);
  void Off(const Napi::CallbackInfo &info);

private:
  std::shared_ptr<OpenGLClientState> m_state;
};
} // namespace syphon

#endif
