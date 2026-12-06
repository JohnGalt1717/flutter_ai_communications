// Behaviour probe of the Library audio device module (A6a phase 2), run by
// check_archive.sh against the archive. No PeerConnection: a fake AudioTransport
// stands in for libwebrtc's audio transport, which is what the module talks to.
//
// Checks, with a 16 kHz mono Meeting Format (160-sample frames):
//   - the record thread drains the send ring in order, 10 ms at a time;
//   - when the ring runs dry it sends silence frames and counts each one;
//   - the playout thread pulls frames and stores them in the receive ring;
//   - Stop and Start work again, and no callback runs after
//     RegisterAudioCallback(nullptr).
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>

#include "api/make_ref_counted.h"
#include "fac_audio_device.h"

namespace {

constexpr uint32_t kRate = 16000;
constexpr size_t kFrame = kRate / 100;

class FakeTransport : public webrtc::AudioTransport {
 public:
  int32_t RecordedDataIsAvailable(const void* samples, size_t n,
                                  size_t bytes_per_sample, size_t channels,
                                  uint32_t rate, uint32_t, int32_t, uint32_t,
                                  bool, uint32_t&) override {
    std::lock_guard<std::mutex> lock(mutex);
    if (n != kFrame || bytes_per_sample != 2 || channels != 1 || rate != kRate)
      bad_format = true;
    const int16_t* p = static_cast<const int16_t*>(samples);
    recorded.insert(recorded.end(), p, p + n);
    ++record_calls;
    return 0;
  }
  int32_t NeedMorePlayData(size_t n, size_t bytes_per_sample, size_t channels,
                           uint32_t rate, void* samples, size_t& n_out,
                           int64_t* elapsed_ms, int64_t* ntp_ms) override {
    if (n != kFrame || bytes_per_sample != 2 || channels != 1 || rate != kRate)
      bad_format = true;
    int16_t* p = static_cast<int16_t*>(samples);
    for (size_t i = 0; i < n; ++i) p[i] = 7;
    n_out = n;
    *elapsed_ms = 0;
    *ntp_ms = 0;
    ++play_calls;
    return 0;
  }
  void PullRenderData(int, int, size_t, size_t, void*, int64_t* elapsed_ms,
                      int64_t* ntp_ms) override {
    *elapsed_ms = 0;
    *ntp_ms = 0;
  }

  std::mutex mutex;
  std::vector<int16_t> recorded;
  std::atomic<int> record_calls{0};
  std::atomic<int> play_calls{0};
  std::atomic<bool> bad_format{false};
};

int failures = 0;
void Check(bool ok, const char* what) {
  std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what);
  if (!ok) ++failures;
}

void SleepMs(int ms) {
  std::this_thread::sleep_for(std::chrono::milliseconds(ms));
}

}  // namespace

int main() {
  fac_rtc::SampleRing send(kRate);  // 1 s
  fac_rtc::SampleRing recv(kRate);
  fac_rtc::AudioCounters counters;
  auto adm = webrtc::make_ref_counted<fac_rtc::LibraryAudioDevice>(
      &send, &recv, &counters, kRate);
  FakeTransport transport;

  Check(adm->Init() == 0 && adm->Initialized(), "Init");
  Check(adm->StartRecording() != 0, "StartRecording before InitRecording is refused");
  Check(adm->RegisterAudioCallback(&transport) == 0, "RegisterAudioCallback");
  Check(adm->InitRecording() == 0 && adm->InitPlayout() == 0, "InitRecording, InitPlayout");

  // Three frames of a ramp are in the send ring before the thread starts.
  std::vector<int16_t> ramp(3 * kFrame);
  for (size_t i = 0; i < ramp.size(); ++i) ramp[i] = static_cast<int16_t>(i + 1);
  Check(send.Write(ramp.data(), ramp.size()) == ramp.size(), "ring accepts the ramp");

  Check(adm->StartRecording() == 0 && adm->Recording(), "StartRecording");
  Check(adm->StartPlayout() == 0 && adm->Playing(), "StartPlayout");
  SleepMs(300);
  Check(adm->StopRecording() == 0 && !adm->Recording(), "StopRecording");
  Check(adm->StopPlayout() == 0 && !adm->Playing(), "StopPlayout");

  {
    std::lock_guard<std::mutex> lock(transport.mutex);
    const uint64_t frames = counters.record_frames.load();
    Check(frames >= 15 && frames <= 40, "about 30 record frames in 300 ms");
    Check(transport.recorded.size() == frames * kFrame, "every record frame reached libwebrtc");
    bool ramp_ok = transport.recorded.size() >= ramp.size();
    for (size_t i = 0; ramp_ok && i < ramp.size(); ++i)
      ramp_ok = transport.recorded[i] == ramp[i];
    Check(ramp_ok, "the ring was drained in order, 10 ms at a time");
    bool silence_ok = true;
    for (size_t i = ramp.size(); i < transport.recorded.size(); ++i)
      silence_ok = silence_ok && transport.recorded[i] == 0;
    Check(silence_ok, "after the ring ran dry every sample is silence");
    Check(counters.record_underrun_frames.load() == frames - 3,
          "every silence frame is counted as an underrun");
  }

  {
    const uint64_t frames = counters.playout_frames.load();
    Check(frames >= 15 && frames <= 40, "about 30 playout frames in 300 ms");
    std::vector<int16_t> out(frames * kFrame + 8);
    const size_t got = recv.Read(out.data(), out.size());
    bool values_ok = got == frames * kFrame;
    for (size_t i = 0; values_ok && i < got; ++i) values_ok = out[i] == 7;
    Check(values_ok, "playout frames are in the receive ring");
    Check(counters.recv_dropped_samples.load() == 0, "nothing dropped from the receive ring");
  }
  Check(!transport.bad_format.load(), "every callback was mono PCM16 at the Meeting Format");

  // A restart works, and the receive ring fills again.
  const int calls_before = transport.play_calls.load();
  Check(adm->InitPlayout() == 0 && adm->StartPlayout() == 0, "Start again");
  SleepMs(60);
  Check(adm->StopPlayout() == 0, "Stop again");
  Check(transport.play_calls.load() > calls_before, "playout resumed");

  // A ring short of a whole frame is not drained: a late producer's samples go
  // out whole and in order, with no silence inside them.
  {
    {
      std::lock_guard<std::mutex> lock(transport.mutex);
      transport.recorded.clear();
    }
    const uint64_t underruns_before = counters.record_underrun_frames.load();
    Check(adm->InitRecording() == 0 && adm->StartRecording() == 0,
          "StartRecording for the short-ring case");
    std::vector<int16_t> late(kFrame);  // one frame, written in two parts
    for (size_t i = 0; i < late.size(); ++i)
      late[i] = static_cast<int16_t>(1001 + i);
    Check(send.Write(late.data(), 100) == 100, "ring accepts 100 of 160 samples");
    SleepMs(60);
    Check(send.Available() == 100, "a short ring is not drained");
    Check(counters.record_underrun_frames.load() > underruns_before,
          "the short ring sent counted silence frames");
    Check(send.Write(late.data() + 100, kFrame - 100) == kFrame - 100,
          "ring accepts the rest");
    SleepMs(60);
    Check(adm->StopRecording() == 0, "StopRecording after the short-ring case");
    std::lock_guard<std::mutex> lock(transport.mutex);
    size_t first = 0;
    while (first < transport.recorded.size() && transport.recorded[first] == 0)
      ++first;
    bool whole = first % kFrame == 0 &&
                 first + kFrame <= transport.recorded.size();
    for (size_t i = 0; whole && i < kFrame; ++i)
      whole = transport.recorded[first + i] == late[i];
    Check(whole, "the late samples went out whole, in order, in one frame");
  }

  // Nothing is delivered once the callback is unregistered.
  adm->RegisterAudioCallback(nullptr);
  const int record_calls = transport.record_calls.load();
  Check(adm->InitRecording() == 0 && adm->StartRecording() == 0, "StartRecording with no callback");
  SleepMs(60);
  Check(adm->StopRecording() == 0, "StopRecording");
  Check(transport.record_calls.load() == record_calls, "no callback after RegisterAudioCallback(nullptr)");
  Check(adm->Terminate() == 0 && !adm->Initialized(), "Terminate");

  std::printf("%s\n", failures == 0 ? "adm probe passed" : "adm probe FAILED");
  return failures == 0 ? 0 : 1;
}
