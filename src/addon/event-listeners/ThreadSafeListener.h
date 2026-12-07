#ifndef __THREAD_SAFE_LISTENER_H__
#define __THREAD_SAFE_LISTENER_H__

#include <memory>
#include <mutex>
#include <napi.h>

namespace syphon {

/**
 * Calls the JS function of a listener with one argument.
 *
 * A JS exception is left pending for Node to deal with, as is. node-addon-api's
 * `Function::Call` would build a C++ exception out of it, and that is fatal
 * when the "exception" is the termination of a worker whose callback ended it
 * with `process.exit()`.
 */
inline void CallListener(Napi::Env env, Napi::Function listener,
                         Napi::Value argument) {
  napi_value argv[] = {argument};
  napi_value result;
  napi_call_function(env, env.Global(), listener, 1, argv, &result);
}

/**
 * A JS function that native threads can call, with a lifetime that is safe
 * against everything that ends it:
 *  - `Dispose` can come from any thread while another one is posting;
 *  - the environment can go away first (a worker that exits): a cleanup hook
 *    closes the function before Node frees its thread-safe function, so it is
 *    never released afterwards.
 */
class ThreadSafeListener {
public:
  ~ThreadSafeListener() { Dispose(); }

  /** Replaces the function, if any was set. */
  void Set(Napi::Env env, Napi::Function listener, const char *name) {
    auto next = std::make_shared<Slot>();
    next->function = Napi::ThreadSafeFunction::New(env, listener, name, 0, 1);

    // Registered after the function was created: Node runs cleanup hooks in
    // reverse order, so this one runs before the function is freed.
    env.AddCleanupHook([next]() { next->Close(); });

    std::shared_ptr<Slot> previous;
    {
      std::lock_guard<std::mutex> lock(m_mutex);
      previous = std::move(m_slot);
      m_slot = next;
    }
    if (previous) {
      previous->Close();
    }
  }

  /** Releases the function. Safe from any thread, any number of times. */
  void Dispose() {
    std::shared_ptr<Slot> slot;
    {
      std::lock_guard<std::mutex> lock(m_mutex);
      slot = std::move(m_slot);
    }
    if (slot) {
      slot->Close();
    }
  }

  /**
   * Queues `task` (called with the env and the JS function, on the JS thread).
   * Never blocks. False when no function is set or it is closed: `task` is
   * then never run.
   */
  template <typename Task> bool Post(Task task) {
    std::shared_ptr<Slot> slot;
    {
      std::lock_guard<std::mutex> lock(m_mutex);
      slot = m_slot;
    }
    return slot && slot->Post(task);
  }

private:
  struct Slot {
    std::mutex mutex;
    bool open = true;
    Napi::ThreadSafeFunction function;

    void Close() {
      std::lock_guard<std::mutex> lock(mutex);
      if (open) {
        open = false;
        function.Release();
      }
    }

    // `NonBlockingCall` does not wait for the JS thread, so holding the lock
    // keeps `Close` from releasing the function while it is called.
    template <typename Task> bool Post(Task task) {
      std::lock_guard<std::mutex> lock(mutex);
      return open && function.NonBlockingCall(task) == napi_ok;
    }
  };

  std::mutex m_mutex;
  std::shared_ptr<Slot> m_slot;
};
} // namespace syphon

#endif
