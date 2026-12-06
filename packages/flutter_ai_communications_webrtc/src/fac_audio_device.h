// The Library audio device module (ADR-0036), phase 2.
//
// A webrtc::AudioDeviceModule that opens NO device. It is the only audio device
// of the factory fac_rtc creates:
//   - its record thread drains the send ring (fed by Dart) into libwebrtc every
//     10 ms, and sends a counted, WHOLE silence frame when the ring holds less
//     than a frame (leaving those samples in the ring), so the drain never
//     stalls (the Mute rule);
//   - its playout thread pulls libwebrtc's mix of every remote every 10 ms and
//     stores it in the receive ring, which Dart reads.
// Audio is mono PCM16 at one sample rate (the Meeting Format).
//
// Internal to the shim: not part of the C ABI, and nothing here is exported.
#ifndef FAC_AUDIO_DEVICE_H_
#define FAC_AUDIO_DEVICE_H_

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <thread>
#include <vector>

#include "api/audio/audio_device.h"
#include "api/audio/audio_device_defines.h"
#include "modules/audio_device/include/audio_device_default.h"
#include "rtc_base/platform_thread.h"

namespace fac_rtc {

// Single-producer, single-consumer ring of PCM16 samples. Write is called by
// one thread and Read by one other (or the same) thread; neither blocks.
class SampleRing {
 public:
  // Capacity is rounded up to a power of two, at least `min_capacity`.
  explicit SampleRing(size_t min_capacity) {
    size_t capacity = 2;
    while (capacity < min_capacity) capacity <<= 1;
    buffer_.assign(capacity, 0);
    mask_ = capacity - 1;
  }

  size_t capacity() const { return buffer_.size(); }

  // Stores up to `count` samples and returns how many fit.
  size_t Write(const int16_t* samples, size_t count) {
    const uint64_t head = head_.load(std::memory_order_relaxed);
    const uint64_t tail = tail_.load(std::memory_order_acquire);
    const size_t free_space = buffer_.size() - static_cast<size_t>(head - tail);
    const size_t n = count < free_space ? count : free_space;
    for (size_t i = 0; i < n; ++i) buffer_[(head + i) & mask_] = samples[i];
    head_.store(head + n, std::memory_order_release);
    return n;
  }

  // Samples stored and not yet read. Exact from the consumer thread; a lower
  // bound seen from any other.
  size_t Available() const {
    return static_cast<size_t>(head_.load(std::memory_order_acquire) -
                               tail_.load(std::memory_order_acquire));
  }

  // Moves up to `max` samples out and returns how many were there.
  size_t Read(int16_t* out, size_t max) {
    const uint64_t tail = tail_.load(std::memory_order_relaxed);
    const uint64_t head = head_.load(std::memory_order_acquire);
    const size_t available = static_cast<size_t>(head - tail);
    const size_t n = max < available ? max : available;
    for (size_t i = 0; i < n; ++i) out[i] = buffer_[(tail + i) & mask_];
    tail_.store(tail + n, std::memory_order_release);
    return n;
  }

 private:
  std::vector<int16_t> buffer_;
  size_t mask_ = 0;
  std::atomic<uint64_t> head_{0};  // total samples written
  std::atomic<uint64_t> tail_{0};  // total samples read
};

struct AudioCounters {
  std::atomic<uint64_t> record_frames{0};
  std::atomic<uint64_t> record_underrun_frames{0};
  std::atomic<uint64_t> send_dropped_samples{0};
  std::atomic<uint64_t> playout_frames{0};
  std::atomic<uint64_t> recv_dropped_samples{0};
};

class LibraryAudioDevice
    : public webrtc::webrtc_impl::AudioDeviceModuleDefault<
          webrtc::AudioDeviceModule> {
 public:
  // The rings and counters are owned by the caller and must outlive this
  // object. 10 ms of audio is sample_rate_hz / 100 samples.
  LibraryAudioDevice(SampleRing* send_ring,
                     SampleRing* recv_ring,
                     AudioCounters* counters,
                     uint32_t sample_rate_hz)
      : send_ring_(send_ring),
        recv_ring_(recv_ring),
        counters_(counters),
        sample_rate_hz_(sample_rate_hz),
        frame_samples_(sample_rate_hz / 100) {}

  ~LibraryAudioDevice() override {
    StopRecording();
    StopPlayout();
  }

  // The callback lock is held while a callback runs, so after
  // RegisterAudioCallback(nullptr) returns, libwebrtc is no longer called.
  int32_t RegisterAudioCallback(webrtc::AudioTransport* callback) override {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    transport_ = callback;
    return 0;
  }

  int32_t ActiveAudioLayer(AudioLayer* audio_layer) const override {
    *audio_layer = kDummyAudio;
    return 0;
  }

  int32_t Init() override {
    initialized_ = true;
    return 0;
  }
  int32_t Terminate() override {
    StopRecording();
    StopPlayout();
    initialized_ = false;
    return 0;
  }
  bool Initialized() const override { return initialized_; }

  // One virtual device each way, so libwebrtc's device selection succeeds.
  // Neither is a real device: nothing is ever opened.
  int16_t PlayoutDevices() override { return 1; }
  int16_t RecordingDevices() override { return 1; }
  int32_t PlayoutIsAvailable(bool* available) override {
    *available = true;
    return 0;
  }
  int32_t RecordingIsAvailable(bool* available) override {
    *available = true;
    return 0;
  }

  int32_t InitPlayout() override {
    if (!initialized_) return -1;
    playout_initialized_ = true;
    return 0;
  }
  bool PlayoutIsInitialized() const override { return playout_initialized_; }
  int32_t InitRecording() override {
    if (!initialized_) return -1;
    recording_initialized_ = true;
    return 0;
  }
  bool RecordingIsInitialized() const override { return recording_initialized_; }

  int32_t StartRecording() override {
    std::lock_guard<std::mutex> lock(thread_mutex_);
    if (!initialized_ || !recording_initialized_) return -1;
    if (recording_) return 0;
    stop_record_ = false;
    recording_ = true;
    record_thread_ = webrtc::PlatformThread::SpawnJoinable(
        [this] { RecordLoop(); }, "fac_adm_record");
    return 0;
  }
  int32_t StopRecording() override {
    std::lock_guard<std::mutex> lock(thread_mutex_);
    stop_record_ = true;
    record_thread_.Finalize();
    recording_ = false;
    recording_initialized_ = false;
    return 0;
  }
  bool Recording() const override { return recording_; }

  int32_t StartPlayout() override {
    std::lock_guard<std::mutex> lock(thread_mutex_);
    if (!initialized_ || !playout_initialized_) return -1;
    if (playing_) return 0;
    stop_playout_ = false;
    playing_ = true;
    playout_thread_ = webrtc::PlatformThread::SpawnJoinable(
        [this] { PlayoutLoop(); }, "fac_adm_playout");
    return 0;
  }
  int32_t StopPlayout() override {
    std::lock_guard<std::mutex> lock(thread_mutex_);
    stop_playout_ = true;
    playout_thread_.Finalize();
    playing_ = false;
    playout_initialized_ = false;
    return 0;
  }
  bool Playing() const override { return playing_; }

  bool initialized() const { return initialized_; }

 private:
  using Clock = std::chrono::steady_clock;
  static constexpr auto kFrame = std::chrono::milliseconds(10);

  // Sleeps until `next`; if the thread fell more than 100 ms behind (a stopped
  // process, a heavy host) it drops the backlog instead of bursting.
  static void WaitForNextTick(Clock::time_point* next) {
    *next += kFrame;
    const auto now = Clock::now();
    if (now - *next > std::chrono::milliseconds(100)) {
      *next = now;
    } else if (*next > now) {
      std::this_thread::sleep_until(*next);
    }
  }

  void RecordLoop() {
    std::vector<int16_t> frame(frame_samples_);
    auto next = Clock::now();
    while (!stop_record_) {
      if (send_ring_->Available() >= frame_samples_) {
        send_ring_->Read(frame.data(), frame_samples_);
      } else {
        // Counted silence: the drain never stalls. A short ring is left alone,
        // not drained: its samples go out whole with the next frame, so a late
        // producer gets no gap inside its speech.
        std::fill(frame.begin(), frame.end(), 0);
        counters_->record_underrun_frames.fetch_add(1, std::memory_order_relaxed);
      }
      counters_->record_frames.fetch_add(1, std::memory_order_relaxed);
      {
        std::lock_guard<std::mutex> lock(callback_mutex_);
        if (transport_ != nullptr) {
          uint32_t new_mic_level = 0;
          transport_->RecordedDataIsAvailable(
              frame.data(), frame_samples_, sizeof(int16_t), 1, sample_rate_hz_,
              /*totalDelayMS=*/0, /*clockDrift=*/0, /*currentMicLevel=*/0,
              /*keyPressed=*/false, new_mic_level);
        }
      }
      WaitForNextTick(&next);
    }
  }

  void PlayoutLoop() {
    std::vector<int16_t> frame(frame_samples_);
    auto next = Clock::now();
    while (!stop_playout_) {
      size_t samples_out = 0;
      {
        std::lock_guard<std::mutex> lock(callback_mutex_);
        if (transport_ != nullptr) {
          int64_t elapsed_time_ms = -1;
          int64_t ntp_time_ms = -1;
          if (transport_->NeedMorePlayData(frame_samples_, sizeof(int16_t), 1,
                                           sample_rate_hz_, frame.data(),
                                           samples_out, &elapsed_time_ms,
                                           &ntp_time_ms) != 0) {
            samples_out = 0;
          }
        }
      }
      counters_->playout_frames.fetch_add(1, std::memory_order_relaxed);
      if (samples_out > frame_samples_) samples_out = frame_samples_;
      if (samples_out > 0) {
        const size_t stored = recv_ring_->Write(frame.data(), samples_out);
        if (stored < samples_out) {
          counters_->recv_dropped_samples.fetch_add(samples_out - stored,
                                                    std::memory_order_relaxed);
        }
      }
      WaitForNextTick(&next);
    }
  }

  SampleRing* const send_ring_;
  SampleRing* const recv_ring_;
  AudioCounters* const counters_;
  const uint32_t sample_rate_hz_;
  const size_t frame_samples_;

  std::mutex callback_mutex_;  // guards transport_ and each callback call
  webrtc::AudioTransport* transport_ = nullptr;

  std::mutex thread_mutex_;  // serialises Start/Stop of the two threads
  webrtc::PlatformThread record_thread_;
  webrtc::PlatformThread playout_thread_;
  std::atomic<bool> stop_record_{false};
  std::atomic<bool> stop_playout_{false};

  std::atomic<bool> initialized_{false};
  std::atomic<bool> recording_initialized_{false};
  std::atomic<bool> playout_initialized_{false};
  std::atomic<bool> recording_{false};
  std::atomic<bool> playing_{false};
};

}  // namespace fac_rtc

#endif  // FAC_AUDIO_DEVICE_H_
