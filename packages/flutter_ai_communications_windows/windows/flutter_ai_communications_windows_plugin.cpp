#include "include/flutter_ai_communications_windows/flutter_ai_communications_windows_plugin.h"

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include <windows.h>

#include "audio_device_watch.h"
#include "camera_graph.h"
#include "screen_graph.h"

namespace {

int ReadInt(const flutter::EncodableMap& args, const char* key, int fallback) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) {
    return fallback;
  }
  if (const auto* i32 = std::get_if<int32_t>(&it->second)) {
    return *i32;
  }
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*i64);
  }
  return fallback;
}

bool ReadBool(const flutter::EncodableMap& args, const char* key, bool fallback) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) {
    return fallback;
  }
  if (const auto* value = std::get_if<bool>(&it->second)) {
    return *value;
  }
  return fallback;
}

std::string ReadString(const flutter::EncodableMap& args, const char* key) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) {
    return {};
  }
  if (const auto* value = std::get_if<std::string>(&it->second)) {
    return *value;
  }
  return {};
}

class FlutterAiCommunicationsWindowsPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar) {
    auto plugin = std::make_unique<FlutterAiCommunicationsWindowsPlugin>(
        registrar);
    registrar->AddPlugin(std::move(plugin));
  }

  explicit FlutterAiCommunicationsWindowsPlugin(
      flutter::PluginRegistrarWindows* registrar)
      : registrar_(registrar),
        camera_(registrar->texture_registrar()),
        screen_(registrar->texture_registrar(),
                registrar->GetView() == nullptr
                    ? nullptr
                    : registrar->GetView()->GetNativeWindow()) {
    channel_ =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            registrar->messenger(), "flutter_ai_communications/methods",
            &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler(
        [this](const auto& call, auto result) {
          HandleMethodCall(call, std::move(result));
        });
    events_ =
        std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(
            registrar->messenger(), "flutter_ai_communications/events",
            &flutter::StandardMethodCodec::GetInstance());
    events_->SetStreamHandler(
        std::make_unique<flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
            [this](const flutter::EncodableValue*,
                   std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>
                       sink) {
              event_sink_ = std::move(sink);
              return nullptr;
            },
            [this](const flutter::EncodableValue*) {
              event_sink_.reset();
              return nullptr;
            }));
    // Core Audio endpoint changes, pushed: the watch queues what MMDevice's own
    // thread reports and delivers it here, on the platform thread. Dart listens
    // for as long as it wants the catalog and cancels to stop the watch.
    audio_events_ =
        std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(
            registrar->messenger(), "flutter_ai_communications/audio_devices",
            &flutter::StandardMethodCodec::GetInstance());
    audio_events_->SetStreamHandler(
        std::make_unique<flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
            [this](const flutter::EncodableValue*,
                   std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>
                       sink)
                -> std::unique_ptr<
                    flutter::StreamHandlerError<flutter::EncodableValue>> {
              audio_sink_ = std::move(sink);
              audio_watch_ = std::make_unique<AudioDeviceWatch>(
                  [this](const std::vector<AudioDeviceWatch::Event>& events) {
                    EmitAudioDevices(events);
                  });
              if (!audio_watch_->Start()) {
                // Reported on the stream itself: an error returned from
                // onListen never reaches the Dart listener, which would then
                // think the watch runs and wait for events that never come.
                audio_watch_.reset();
                audio_sink_->Error("audio_device_watch_failed",
                                   "The audio device watch could not start.");
                audio_sink_->EndOfStream();
                audio_sink_.reset();
              }
              return nullptr;
            },
            [this](const flutter::EncodableValue*)
                -> std::unique_ptr<
                    flutter::StreamHandlerError<flutter::EncodableValue>> {
              audio_watch_.reset();
              audio_sink_.reset();
              return nullptr;
            }));
    window_proc_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
        [this](HWND, UINT message, WPARAM, LPARAM)
            -> std::optional<LRESULT> {
          if (message == WM_DEVICECHANGE) {
            EmitCameraCatalog();
          }
          return std::nullopt;
        });
  }

  ~FlutterAiCommunicationsWindowsPlugin() override {
    audio_watch_.reset();
    if (window_proc_id_.has_value()) {
      registrar_->UnregisterTopLevelWindowProcDelegate(*window_proc_id_);
    }
  }

  FlutterAiCommunicationsWindowsPlugin(
      const FlutterAiCommunicationsWindowsPlugin&) = delete;
  FlutterAiCommunicationsWindowsPlugin& operator=(
      const FlutterAiCommunicationsWindowsPlugin&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    const std::string& method = call.method_name();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    flutter::EncodableMap empty;
    const flutter::EncodableMap& map = args != nullptr ? *args : empty;
    if (method == "enumerateCameras") {
      result->Success(flutter::EncodableValue(camera_.Enumerate()));
      return;
    }
    if (method == "requestCameraPermission") {
      result->Success(flutter::EncodableValue(camera_.RequestPermission()));
      return;
    }
    if (method == "startCameraNative") {
      result->Success(flutter::EncodableValue(camera_.Start(
          ReadString(map, "cameraId"), ReadInt(map, "width", 1280),
          ReadInt(map, "height", 720), ReadInt(map, "frameRate", 30),
          ReadBool(map, "enabled", true), ReadBool(map, "muted", false))));
      return;
    }
    if (method == "stopCameraNative") {
      camera_.Stop();
      result->Success();
      return;
    }
    if (method == "selectCameraNative") {
      result->Success(
          flutter::EncodableValue(camera_.Select(ReadString(map, "cameraId"))));
      return;
    }
    if (method == "setCameraEnabledNative") {
      camera_.SetEnabled(ReadBool(map, "enabled", true));
      result->Success();
      return;
    }
    if (method == "setMuteVideoNative") {
      camera_.SetMuted(ReadBool(map, "muted", false));
      result->Success();
      return;
    }
    if (method == "setVideoProcessorNative") {
      result->Success(flutter::EncodableValue(camera_.SetProcessor(map)));
      return;
    }
    if (method == "cameraGraphStats") {
      result->Success(flutter::EncodableValue(camera_.Stats()));
      return;
    }
    if (method == "attachProductionVideoPathNative") {
      camera_.AttachProductionSink(ReadString(map, "token"));
      result->Success();
      return;
    }
    if (method == "detachProductionVideoPathNative") {
      camera_.DetachProductionSink(ReadString(map, "token"));
      result->Success();
      return;
    }
    if (method == "enumerateScreenSources") {
      result->Success(flutter::EncodableValue(screen_.Enumerate()));
      return;
    }
    if (method == "requestScreenPermission") {
      result->Success(flutter::EncodableValue(screen_.RequestPermission()));
      return;
    }
    if (method == "beginScreenPickNative") {
      result->Success(flutter::EncodableValue(screen_.BeginPick()));
      return;
    }
    if (method == "endScreenPickNative") {
      screen_.EndPick();
      result->Success();
      return;
    }
    if (method == "indicateScreenSourceNative") {
      screen_.Indicate(ReadString(map, "sourceId"));
      result->Success();
      return;
    }
    if (method == "startScreenShareNative") {
      result->Success(flutter::EncodableValue(screen_.Start(
          ReadString(map, "sourceId"),
          ReadBool(map, "includeSystemAudio", false),
          ReadBool(map, "cursor", true), ReadBool(map, "motion", false))));
      return;
    }
    if (method == "stopScreenShareNative") {
      screen_.Stop();
      result->Success();
      return;
    }
    if (method == "setIncludeSystemAudioNative") {
      result->Success(flutter::EncodableValue(
          screen_.SetIncludeSystemAudio(ReadBool(map, "enabled", false))));
      return;
    }
    if (method == "setScreenMotionNative") {
      screen_.SetMotion(ReadBool(map, "motion", false));
      result->Success();
      return;
    }
    if (method == "setScreenCursorNative") {
      screen_.SetCursor(ReadBool(map, "cursor", true));
      result->Success();
      return;
    }
    result->NotImplemented();
  }

  // One message per burst: a default change is several notifications (one per
  // role and flow) and Dart should see one change.
  void EmitAudioDevices(const std::vector<AudioDeviceWatch::Event>& events) {
    if (audio_sink_ == nullptr) {
      return;
    }
    flutter::EncodableList list;
    for (const auto& event : events) {
      flutter::EncodableMap map;
      map[flutter::EncodableValue("kind")] = flutter::EncodableValue(event.kind);
      map[flutter::EncodableValue("deviceId")] =
          flutter::EncodableValue(event.device_id);
      map[flutter::EncodableValue("flow")] = flutter::EncodableValue(event.flow);
      map[flutter::EncodableValue("role")] = flutter::EncodableValue(event.role);
      map[flutter::EncodableValue("state")] =
          flutter::EncodableValue(static_cast<int64_t>(event.state));
      list.push_back(flutter::EncodableValue(map));
    }
    audio_sink_->Success(flutter::EncodableValue(list));
  }
  void EmitCameraCatalog() {
    if (event_sink_ == nullptr) {
      return;
    }
    flutter::EncodableMap event;
    event[flutter::EncodableValue("type")] =
        flutter::EncodableValue("cameraCatalog");
    event[flutter::EncodableValue("payload")] =
        flutter::EncodableValue(camera_.Enumerate());
    event_sink_->Success(flutter::EncodableValue(event));
  }

  flutter::PluginRegistrarWindows* registrar_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>> events_;
  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> event_sink_;
  std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>> audio_events_;
  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> audio_sink_;
  std::unique_ptr<AudioDeviceWatch> audio_watch_;
  std::optional<int> window_proc_id_;
  CameraGraph camera_;
  ScreenGraph screen_;
};

}  // namespace

void FlutterAiCommunicationsWindowsPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  FlutterAiCommunicationsWindowsPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
