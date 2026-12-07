#ifndef __TEXTURE_EVENT_LISTENER_H__
#define __TEXTURE_EVENT_LISTENER_H__

#include <functional>
#include <napi.h>

#include "ThreadSafeListener.h"

namespace syphon {

class TextureEventListener {
public:
  using Task = std::function<void(Napi::Env, Napi::Function)>;

  void Dispose() { m_listener.Dispose(); }

  void Set(Napi::Env env, Napi::Function listener) {
    m_listener.Set(env, listener, "Texture Event Listener");
  }

  /**
   * Queues `task` to run on the JS thread with the listener function.
   * Never blocks. False (and `task` is never run) when the listener is gone.
   */
  bool Post(Task task) { return m_listener.Post(task); }

private:
  ThreadSafeListener m_listener;
};
} // namespace syphon

#endif
