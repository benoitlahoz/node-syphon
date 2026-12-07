#ifndef __FRAME_EVENT_LISTENER_H__
#define __FRAME_EVENT_LISTENER_H__

#include <memory>
#include <mutex>
#include <napi.h>

#include "ThreadSafeListener.h"

namespace syphon {

class FrameEventListener {
public:
  FrameEventListener();
  ~FrameEventListener();

  void Dispose();

  void Set(Napi::Env env, Napi::Function listener);

  /**
   * Takes ownership of `buffer` (allocated with `new[]`): it is freed once
   * JS has it, or here when it is dropped.
   *
   * Only the latest frame JS has not received yet is kept: when JS is slower
   * than the server, older frames are freed instead of piling up.
   */
  void Call(uint8_t *buffer, size_t width, size_t height);

private:
  struct Latest {
    std::mutex mutex;
    uint8_t *buffer = nullptr;
    size_t width = 0;
    size_t height = 0;
    bool delivery_queued = false;

    ~Latest() { delete[] buffer; }
  };

  ThreadSafeListener m_listener;
  std::shared_ptr<Latest> m_latest;
};
} // namespace syphon

#endif
