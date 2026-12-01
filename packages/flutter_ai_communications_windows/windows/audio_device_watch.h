#ifndef FLUTTER_AI_COMMUNICATIONS_WINDOWS_AUDIO_DEVICE_WATCH_H_
#define FLUTTER_AI_COMMUNICATIONS_WINDOWS_AUDIO_DEVICE_WATCH_H_

#include <windows.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <functional>
#include <memory>
#include <string>
#include <vector>

// Core Audio endpoint notifications for Dart, with no polling.
//
// MMDevice calls IMMNotificationClient on its own worker thread, never on the
// thread that registered. That thread must not enter the Dart VM (a Dart FFI
// callback from a foreign thread aborts the process), so this object only
// queues the event and wakes the platform thread through a message-only window;
// the handler then runs on the platform thread, where it may use Flutter
// channels. Create, Start and Stop on the platform thread.
class AudioDeviceWatch {
 public:
  struct Event {
    // added, removed, state, default or property.
    std::string kind;
    // The endpoint id as UTF-8; empty when the OS names none.
    std::string device_id;
    // default only: EDataFlow and ERole, else -1.
    int flow = -1;
    int role = -1;
    // state only: DEVICE_STATE_*, else 0.
    unsigned long state = 0;
  };

  // Runs on the platform thread with everything that arrived since its last
  // run, oldest first: one call per burst, never one per notification.
  using Handler = std::function<void(const std::vector<Event>&)>;

  explicit AudioDeviceWatch(Handler handler);
  ~AudioDeviceWatch();

  AudioDeviceWatch(const AudioDeviceWatch&) = delete;
  AudioDeviceWatch& operator=(const AudioDeviceWatch&) = delete;

  // Registers with MMDevice. False when the enumerator, the window or the
  // registration failed (nothing is left registered).
  bool Start();

  // Unregisters; no event reaches the handler afterwards.
  void Stop();

  bool IsRunning() const { return running_; }

 private:
  class Client;
  struct Shared;

  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam);
  void Drain();
  void Teardown();

  Handler handler_;
  Microsoft::WRL::ComPtr<IMMDeviceEnumerator> enumerator_;
  Microsoft::WRL::ComPtr<IMMNotificationClient> client_;
  std::shared_ptr<Shared> shared_;
  HWND window_ = nullptr;
  bool com_initialized_ = false;
  bool running_ = false;
};

#endif  // FLUTTER_AI_COMMUNICATIONS_WINDOWS_AUDIO_DEVICE_WATCH_H_
