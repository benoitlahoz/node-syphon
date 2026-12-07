#include "FrameEventListener.h"
#include "../helpers/macros.h"

using namespace syphon;

FrameEventListener::FrameEventListener() : m_latest(std::make_shared<Latest>()) {}

FrameEventListener::~FrameEventListener() { Dispose(); }

void FrameEventListener::Set(Napi::Env env, Napi::Function listener) {
  m_listener.Set(env, listener, "Frame Event Listener");
}

void FrameEventListener::Dispose() {
  m_listener.Dispose();

  // Whatever JS did not get is not going to be taken.
  std::lock_guard<std::mutex> lock(m_latest->mutex);
  delete[] m_latest->buffer;
  m_latest->buffer = nullptr;
  m_latest->delivery_queued = false;
}

void FrameEventListener::Call(uint8_t *buffer, size_t width, size_t height) {
  bool queue_delivery;
  {
    std::lock_guard<std::mutex> lock(m_latest->mutex);

    delete[] m_latest->buffer;
    m_latest->buffer = buffer;
    m_latest->width = width;
    m_latest->height = height;

    queue_delivery = !m_latest->delivery_queued;
    m_latest->delivery_queued = true;
  }

  if (!queue_delivery) {
    return; // The delivery already queued takes the latest frame.
  }

  std::shared_ptr<Latest> latest = m_latest;
  bool posted = m_listener.Post([latest](Napi::Env env,
                                         Napi::Function js_callback) {
    uint8_t *frame;
    size_t frame_width;
    size_t frame_height;
    {
      std::lock_guard<std::mutex> lock(latest->mutex);
      latest->delivery_queued = false;
      frame = latest->buffer;
      frame_width = latest->width;
      frame_height = latest->height;
      latest->buffer = nullptr;
    }

    if (frame == nullptr) {
      return;
    }

    auto napi_buffer = Napi::Buffer<uint8_t>::NewOrCopy(
        env, frame, frame_width * frame_height * 4,
        [](Napi::BasicEnv, void *finalizeData) {
          delete[] static_cast<uint8_t *>(finalizeData);
        });

    Napi::Object obj = Napi::Object::New(env);
    obj.Set("buffer", napi_buffer);
    obj.Set("width", Napi::Number::New(env, frame_width));
    obj.Set("height", Napi::Number::New(env, frame_height));

    CallListener(env, js_callback, obj);
  });

  if (!posted) {
    std::lock_guard<std::mutex> lock(m_latest->mutex);
    m_latest->delivery_queued = false;
    delete[] m_latest->buffer;
    m_latest->buffer = nullptr;
  }
}
