#include "audio_device_watch.h"

#include <atomic>
#include <mutex>
#include <utility>
#include <vector>

namespace {

constexpr UINT kEventsPosted = WM_APP + 0x4A;
constexpr wchar_t kWindowClass[] = L"FlutterAiCommunicationsAudioDeviceWatch";
// A burst bigger than this drops the oldest events: every event only says "the
// catalog may have changed", so the newest are the ones that matter.
constexpr size_t kMaxQueued = 512;

std::string ToUtf8(const wchar_t* text) {
  if (text == nullptr || *text == L'\0') {
    return {};
  }
  const int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0,
                                       nullptr, nullptr);
  if (size <= 1) {
    return {};
  }
  std::string out(static_cast<size_t>(size - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text, -1, out.data(), size, nullptr, nullptr);
  return out;
}

HINSTANCE ModuleInstance() {
  HMODULE module = nullptr;
  GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                         GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                     reinterpret_cast<LPCWSTR>(&ModuleInstance), &module);
  return module;
}

}  // namespace

// State shared by the watch (platform thread) and the COM client (MMDevice
// worker threads). The client holds a reference, so the state lives as long as
// the client does, whichever of the two ends last.
struct AudioDeviceWatch::Shared {
  std::mutex mutex;
  std::vector<Event> events;
  std::atomic<bool> pending{false};
  std::atomic<bool> stopped{false};
  std::atomic<HWND> window{nullptr};
  std::atomic<bool> post_failure_logged{false};

  // Called on an MMDevice worker thread: queue, and wake the platform thread
  // once per burst.
  void Post(Event event) {
    if (stopped.load()) {
      return;
    }
    {
      std::lock_guard<std::mutex> lock(mutex);
      if (events.size() >= kMaxQueued) {
        events.erase(events.begin());
      }
      events.push_back(std::move(event));
    }
    if (!pending.exchange(true)) {
      const HWND target = window.load();
      if (target == nullptr || !PostMessageW(target, kEventsPosted, 0, 0)) {
        // The events stay queued, with no wake-up until the next notification
        // (the message queue is full, or the window is gone).
        pending.store(false);
        if (!post_failure_logged.exchange(true)) {
          OutputDebugStringW(
              L"flutter_ai_communications_windows: the audio device wake-up "
              L"could not be posted; queued events wait for the next "
              L"notification.\n");
        }
      }
    }
  }

  std::vector<Event> Take() {
    // Clear before taking: an event queued after the swap sets it again and
    // posts again, so no wake-up is lost.
    pending.store(false);
    std::lock_guard<std::mutex> lock(mutex);
    return std::exchange(events, {});
  }
};

// IMMNotificationClient. Reference counted and thread safe: MMDevice may call
// any method on any of its worker threads. What keeps a callback safe is the
// order in Stop: UnregisterEndpointNotificationCallback waits for a callback
// that is running, and the client is released only after it returned. Nothing
// relies on MMDevice holding a reference of its own.
class AudioDeviceWatch::Client final : public IMMNotificationClient {
 public:
  explicit Client(std::shared_ptr<Shared> shared) : shared_(std::move(shared)) {}

  ULONG STDMETHODCALLTYPE AddRef() override { return ++references_; }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG remaining = --references_;
    if (remaining == 0) {
      delete this;
    }
    return remaining;
  }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    if (iid == __uuidof(IUnknown) || iid == __uuidof(IMMNotificationClient)) {
      *object = static_cast<IMMNotificationClient*>(this);
      AddRef();
      return S_OK;
    }
    *object = nullptr;
    return E_NOINTERFACE;
  }

  HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR id,
                                                 DWORD state) override {
    Event event;
    event.kind = "state";
    event.device_id = ToUtf8(id);
    event.state = state;
    shared_->Post(std::move(event));
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR id) override {
    Event event;
    event.kind = "added";
    event.device_id = ToUtf8(id);
    shared_->Post(std::move(event));
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR id) override {
    Event event;
    event.kind = "removed";
    event.device_id = ToUtf8(id);
    shared_->Post(std::move(event));
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow, ERole role,
                                                   LPCWSTR id) override {
    Event event;
    event.kind = "default";
    event.device_id = ToUtf8(id);
    event.flow = static_cast<int>(flow);
    event.role = static_cast<int>(role);
    shared_->Post(std::move(event));
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(
      LPCWSTR id, const PROPERTYKEY /*key*/) override {
    Event event;
    event.kind = "property";
    event.device_id = ToUtf8(id);
    shared_->Post(std::move(event));
    return S_OK;
  }

 private:
  ~Client() = default;

  std::atomic<ULONG> references_{1};
  std::shared_ptr<Shared> shared_;
};

AudioDeviceWatch::AudioDeviceWatch(Handler handler)
    : handler_(std::move(handler)) {}

AudioDeviceWatch::~AudioDeviceWatch() { Stop(); }

bool AudioDeviceWatch::Start() {
  if (running_) {
    return true;
  }
  // Flutter's runner already made this thread an STA; S_FALSE and
  // RPC_E_CHANGED_MODE leave a usable apartment.
  const HRESULT init = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  com_initialized_ = SUCCEEDED(init);

  const HINSTANCE instance = ModuleInstance();
  WNDCLASSW existing{};
  if (!GetClassInfoW(instance, kWindowClass, &existing)) {
    WNDCLASSW window_class{};
    window_class.lpfnWndProc = &AudioDeviceWatch::WindowProc;
    window_class.hInstance = instance;
    window_class.lpszClassName = kWindowClass;
    if (RegisterClassW(&window_class) == 0 &&
        GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
      Teardown();
      return false;
    }
  }

  shared_ = std::make_shared<Shared>();
  window_ = CreateWindowExW(0, kWindowClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                            nullptr, instance, nullptr);
  if (window_ == nullptr) {
    Teardown();
    return false;
  }
  SetWindowLongPtrW(window_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
  shared_->window.store(window_);

  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                              IID_PPV_ARGS(&enumerator_)))) {
    Teardown();
    return false;
  }
  client_.Attach(new Client(shared_));
  if (FAILED(enumerator_->RegisterEndpointNotificationCallback(client_.Get()))) {
    Teardown();
    return false;
  }
  running_ = true;
  return true;
}

void AudioDeviceWatch::Stop() {
  if (shared_ != nullptr) {
    // First: from here a callback that is still running queues nothing.
    shared_->stopped.store(true);
  }
  if (running_ && enumerator_ != nullptr && client_ != nullptr) {
    enumerator_->UnregisterEndpointNotificationCallback(client_.Get());
  }
  running_ = false;
  Teardown();
}

void AudioDeviceWatch::Teardown() {
  if (shared_ != nullptr) {
    shared_->stopped.store(true);
    shared_->window.store(nullptr);
  }
  if (window_ != nullptr) {
    SetWindowLongPtrW(window_, GWLP_USERDATA, 0);
    DestroyWindow(window_);
    window_ = nullptr;
  }
  // The client is released only here, after Stop's Unregister returned (keep
  // that order): Unregister waits for a callback that is running. A start that
  // failed never registered, so there is nothing to wait for. The client only
  // touches its own `shared_` reference, never this object.
  client_.Reset();
  enumerator_.Reset();
  shared_.reset();
  if (com_initialized_) {
    CoUninitialize();
    com_initialized_ = false;
  }
}

LRESULT CALLBACK AudioDeviceWatch::WindowProc(HWND window, UINT message,
                                              WPARAM wparam, LPARAM lparam) {
  if (message == kEventsPosted) {
    auto* self = reinterpret_cast<AudioDeviceWatch*>(
        GetWindowLongPtrW(window, GWLP_USERDATA));
    if (self != nullptr) {
      self->Drain();
    }
    return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

void AudioDeviceWatch::Drain() {
  if (shared_ == nullptr) {
    return;
  }
  // `shared_` can be reset by Stop from inside the handler; hold it.
  const std::shared_ptr<Shared> shared = shared_;
  const std::vector<Event> events = shared->Take();
  if (!events.empty() && !shared->stopped.load()) {
    handler_(events);
  }
}
