#include <iostream>
#include <stdio.h>

#include "ServerDirectory.h"

#define NodeSyphonMessageTypeKey @"NodeSyphonMessageType"
#define NodeSyphonMessageKey @"NodeSyphonMessage"

#define NodeSyphonMessageTypeInfo @"NodeSyphonMessageInfo"
#define NodeSyphonMessageTypeError @"NodeSyphonMessageError"
#define NodeSyphonMessageTypeNotification @"NodeSyphonMessageNotification"

#define NodeSyphonNotificationTypeKey @"NodeSyphonNotificationType"
#define NodeSyphonServerDictionaryKey @"NodeSyphonServerDictionary"

id _announce_observer;
id _retire_observer;
id _update_observer;

void sigHandler(int sig) {

  // This is the same as our instance's _Dispose method.

  printf("{\"NodeSyphonMessageType\": \"NodeSyphonMessageInfo\", "
         "\"NodeSyphonMessage\": \"Signal handler called: stopping "
         "NSRunLoop...\"}\n");

  CFRunLoopStop([[NSRunLoop currentRunLoop] getCFRunLoop]);

  [[NSNotificationCenter defaultCenter] removeObserver:_announce_observer];
  [[NSNotificationCenter defaultCenter] removeObserver:_retire_observer];
  [[NSNotificationCenter defaultCenter] removeObserver:_update_observer];

  _announce_observer = nil;
  _retire_observer = nil;
  _update_observer = nil;

  exit(0);
}

NSString *toJSON(NSString *type, NSDictionary *dic) {
  NSString *json = [NSString
      stringWithFormat:
          @"{"
          @"\"%@\": \"%@\","
          @"\"%@\": {"

          // App name
          @"\"%@\": "
          @"\"%@\","

          // Name
          @"\"%@\": "
          @"\"%@\","

          // UUID
          @"\"%@\": "
          @"\"%@\","

          // Version
          @"\"%@\": "
          @"%i,"

          // Surface
          @"\"%@\": "
          @"["
          @"{"
          @"\"%@\": "
          @"\"%@\""
          @"}"
          @"]"

          // End
          @"}"
          @"}",
          NodeSyphonNotificationTypeKey, type, NodeSyphonServerDictionaryKey,
          SyphonServerDescriptionAppNameKey,
          [dic objectForKey:SyphonServerDescriptionAppNameKey],
          SyphonServerDescriptionNameKey,
          [dic objectForKey:SyphonServerDescriptionNameKey],
          SyphonServerDescriptionUUIDKey,
          [dic objectForKey:SyphonServerDescriptionUUIDKey],
          @"SyphonServerDescriptionDictionaryVersionKey",
          [[dic objectForKey:@"SyphonServerDescriptionDictionaryVersionKey"]
              intValue],
          @"SyphonServerDescriptionSurfacesKey", @"SyphonSurfaceType",
          @"SyphonSurfaceTypeIOSurface"];

  return json;
}

using namespace syphon;

// This process runs the run loop forever, and the parent that forked it may
// vanish without killing it (a crash): it would stay there for good. Watch the
// parent and leave with it. The parent tells its pid (the parent of this
// process can already be gone by now, and then it reads 1).
static dispatch_source_t _parent_watcher;

static void WatchParentProcess() {
  pid_t parent = getppid();
  const char *given = getenv("NODE_SYPHON_PARENT_PID");
  if (given != NULL && atoi(given) > 1) {
    parent = (pid_t)atoi(given);
  }

  if (parent <= 1 || _parent_watcher != nil) {
    return;
  }

  _parent_watcher = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_PROC, parent, DISPATCH_PROC_EXIT,
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0));
  dispatch_source_set_event_handler(_parent_watcher, ^{
    _exit(0);
  });
  dispatch_resume(_parent_watcher);

  // The parent may have gone before the watcher was in place.
  if (kill(parent, 0) != 0 && errno == ESRCH) {
    _exit(0);
  }
}

ServerDirectoryWrapper::ServerDirectoryWrapper(const Napi::CallbackInfo &info)
    : Napi::ObjectWrap<ServerDirectoryWrapper>(info) {
  Napi::Env env = info.Env();
  Napi::HandleScope scope(env);

  signal(SIGINT, sigHandler);
  signal(SIGSEGV, sigHandler);
  signal(SIGBUS, sigHandler);
  signal(SIGKILL, sigHandler);
  signal(SIGTERM, sigHandler);
}

ServerDirectoryWrapper::~ServerDirectoryWrapper() { _Dispose(); }

void ServerDirectoryWrapper::Dispose(const Napi::CallbackInfo &info) {
  _Dispose();
}

void ServerDirectoryWrapper::Listen(const Napi::CallbackInfo &info) {
  Napi::Env env = info.Env();
  Napi::HandleScope scope(env);

  // \n at the end of line to flush.
  // See
  // https://stackoverflow.com/questions/39180642/why-does-printf-not-produce-any-output

  // Very hacky way to communicate with main process from spawn server
  // directory.
  printf("{\"NodeSyphonMessageType\": \"NodeSyphonMessageInfo\", "
         "\"NodeSyphonMessage\": \"Listening to Syphon directory server "
         "notifications...\"}\n");

  WatchParentProcess();

  _announce_observer = [[NSNotificationCenter defaultCenter]
      addObserverForName:SyphonServerAnnounceNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *notification) {
                printf("{\"NodeSyphonMessageType\": "
                       "\"NodeSyphonMessageNotification\", "
                       "\"NodeSyphonMessage\": \%s}\n",
                       [toJSON(SyphonServerAnnounceNotification,
                               [notification userInfo]) UTF8String]);
              }];

  _retire_observer = [[NSNotificationCenter defaultCenter]
      addObserverForName:SyphonServerRetireNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *notification) {
                printf("{\"NodeSyphonMessageType\": "
                       "\"NodeSyphonMessageNotification\", "
                       "\"NodeSyphonMessage\": \%s}\n",
                       [toJSON(SyphonServerRetireNotification,
                               [notification userInfo]) UTF8String]);
              }];

  _update_observer = [[NSNotificationCenter defaultCenter]
      addObserverForName:SyphonServerUpdateNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *notification) {
                printf("{\"NodeSyphonMessageType\": "
                       "\"NodeSyphonMessageNotification\", "
                       "\"NodeSyphonMessage\": \%s}\n",
                       [toJSON(SyphonServerUpdateNotification,
                               [notification userInfo]) UTF8String]);
              }];

  [[NSRunLoop currentRunLoop] run];
}

void ServerDirectoryWrapper::_Dispose() {

  printf("{\"NodeSyphonMessageType\": \"NodeSyphonMessageInfo\", "
         "\"NodeSyphonMessage\": \"Dispose server directory...\"}\n");

  if (_announce_observer) {
    CFRunLoopStop([[NSRunLoop currentRunLoop] getCFRunLoop]);

    [[NSNotificationCenter defaultCenter] removeObserver:_announce_observer];
    [[NSNotificationCenter defaultCenter] removeObserver:_retire_observer];
    [[NSNotificationCenter defaultCenter] removeObserver:_update_observer];

    _announce_observer = nil;
    _retire_observer = nil;
    _update_observer = nil;
  }
}

// Class definition.

Napi::Object ServerDirectoryWrapper::Init(Napi::Env env, Napi::Object exports) {
  Napi::HandleScope scope(env);

  Napi::Function func = DefineClass(
      env, "ServerDirectory",
      {

          // Methods.

          InstanceMethod("listen", &ServerDirectoryWrapper::Listen),
          InstanceMethod("dispose", &ServerDirectoryWrapper::Dispose),

      });

  exports.Set("ServerDirectory", func);

  return exports;
}
