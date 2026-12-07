#include "main.h"
#include <dlfcn.h>
#include <napi.h>

using namespace syphon;

// Syphon and Metal hand objects to the autorelease pool of the thread that
// uses them, and those objects hold blocks whose code lives in this addon. A
// worker that exits as the last user of the addon would let Node unload it
// (`dlclose`) before its thread drains that pool: the pool would then call
// code that is not mapped anymore. Keeping the library loaded for the life of
// the process rules that out.
static void KeepAddonLoaded() {
  Dl_info info;
  if (dladdr(reinterpret_cast<const void *>(&KeepAddonLoaded), &info) != 0 &&
      info.dli_fname != nullptr) {
    dlopen(info.dli_fname, RTLD_NOW | RTLD_NODELETE);
  }
}

Napi::Object InitAll(Napi::Env env, Napi::Object exports) {
  KeepAddonLoaded();

  OpenGLServerWrapper::Init(env, exports);
  OpenGLClientWrapper::Init(env, exports);
  MetalServerWrapper::Init(env, exports);
  MetalClientWrapper::Init(env, exports);
  ServerDirectoryWrapper::Init(env, exports);

  return exports;
}

NODE_API_MODULE(NODE_GYP_MODULE_NAME, InitAll)