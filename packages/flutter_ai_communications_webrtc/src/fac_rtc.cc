// The fac_rtc shim (A6a phase 2, ADR-0036): a C ABI over unmodified libwebrtc.
// See fac_rtc.h for the contract. Compiled and linked by hook/build.dart
// against the pinned fac-libwebrtc archive, with that archive's libc++ headers
// and defines, into one shared library that exports only fac_rtc_* symbols.
#include "fac_rtc.h"

#include <cstring>
#include <memory>
#include <utility>

#include "api/audio_codecs/builtin_audio_decoder_factory.h"
#include "api/audio_codecs/builtin_audio_encoder_factory.h"
#include "api/create_modular_peer_connection_factory.h"
#include "api/enable_media.h"
#include "api/environment/environment_factory.h"
#include "api/make_ref_counted.h"
#include "api/peer_connection_interface.h"
#include "api/rtc_event_log/rtc_event_log_factory.h"
#include "api/scoped_refptr.h"
#include "api/video_codecs/builtin_video_decoder_factory.h"
#include "api/video_codecs/builtin_video_encoder_factory.h"
#include "fac_audio_device.h"
#include "rtc_base/thread.h"

#ifndef FAC_RTC_LIBWEBRTC_VERSION
#define FAC_RTC_LIBWEBRTC_VERSION "unknown"
#endif

namespace {

constexpr uint32_t kDefaultSampleRateHz = 48000;
constexpr uint32_t kDefaultRingMs = 1000;
constexpr uint32_t kMinSampleRateHz = 8000;
constexpr uint32_t kMaxSampleRateHz = 96000;
constexpr uint32_t kMaxRingMs = 60000;
// A ring holds at least two 10 ms frames: with one, a producer that is a
// moment late would always find the ring short.
constexpr uint32_t kMinRingMs = 20;

}  // namespace

struct fac_rtc_factory {
  fac_rtc_factory(uint32_t sample_rate_hz, uint32_t send_ring_ms,
                  uint32_t recv_ring_ms)
      : send_ring(static_cast<size_t>(sample_rate_hz) / 100 * send_ring_ms / 10),
        recv_ring(static_cast<size_t>(sample_rate_hz) / 100 * recv_ring_ms / 10),
        sample_rate_hz(sample_rate_hz) {}

  fac_rtc::SampleRing send_ring;
  fac_rtc::SampleRing recv_ring;
  fac_rtc::AudioCounters counters;
  const uint32_t sample_rate_hz;

  std::unique_ptr<webrtc::Thread> network_thread;
  std::unique_ptr<webrtc::Thread> worker_thread;
  std::unique_ptr<webrtc::Thread> signaling_thread;
  webrtc::scoped_refptr<fac_rtc::LibraryAudioDevice> audio_device;
  webrtc::scoped_refptr<webrtc::PeerConnectionFactoryInterface> pc_factory;
};

extern "C" {

FAC_RTC_API int32_t fac_rtc_abi_version(void) { return FAC_RTC_ABI_VERSION; }

FAC_RTC_API const char* fac_rtc_libwebrtc_version(void) {
  return FAC_RTC_LIBWEBRTC_VERSION;
}

FAC_RTC_API int32_t fac_rtc_factory_create(const fac_rtc_factory_options* options,
                                           fac_rtc_factory** out_factory) {
  if (out_factory == nullptr) return FAC_RTC_ERR_INVALID_ARGUMENT;
  *out_factory = nullptr;

  uint32_t sample_rate_hz = kDefaultSampleRateHz;
  uint32_t send_ring_ms = kDefaultRingMs;
  uint32_t recv_ring_ms = kDefaultRingMs;
  if (options != nullptr) {
    // struct_size is how a later ABI adds fields: read only what the caller
    // knows about.
    if (options->struct_size < sizeof(fac_rtc_factory_options)) {
      return FAC_RTC_ERR_INVALID_ARGUMENT;
    }
    if (options->sample_rate_hz != 0) sample_rate_hz = options->sample_rate_hz;
    if (options->send_ring_ms != 0) send_ring_ms = options->send_ring_ms;
    if (options->recv_ring_ms != 0) recv_ring_ms = options->recv_ring_ms;
  }
  if (sample_rate_hz < kMinSampleRateHz || sample_rate_hz > kMaxSampleRateHz ||
      sample_rate_hz % 100 != 0 || send_ring_ms < kMinRingMs ||
      send_ring_ms > kMaxRingMs || recv_ring_ms < kMinRingMs ||
      recv_ring_ms > kMaxRingMs) {
    return FAC_RTC_ERR_INVALID_ARGUMENT;
  }

  auto factory = std::make_unique<fac_rtc_factory>(sample_rate_hz, send_ring_ms,
                                                   recv_ring_ms);

  factory->network_thread = webrtc::Thread::CreateWithSocketServer();
  factory->network_thread->SetName("fac_rtc_network", nullptr);
  factory->worker_thread = webrtc::Thread::Create();
  factory->worker_thread->SetName("fac_rtc_worker", nullptr);
  factory->signaling_thread = webrtc::Thread::Create();
  factory->signaling_thread->SetName("fac_rtc_signaling", nullptr);
  if (!factory->network_thread->Start() || !factory->worker_thread->Start() ||
      !factory->signaling_thread->Start()) {
    return FAC_RTC_ERR_FACTORY_FAILED;
  }

  factory->audio_device = webrtc::make_ref_counted<fac_rtc::LibraryAudioDevice>(
      &factory->send_ring, &factory->recv_ring, &factory->counters,
      sample_rate_hz);

  // The factory is built from PeerConnectionFactoryDependencies, not with
  // CreatePeerConnectionFactory(): that helper installs the built-in audio
  // processing module (echo cancellation, AGC, noise suppression) when it is
  // given none, and the Capture stream the Session already processed would be
  // processed a second time (ADR-0036). Here `audio_processing_builder` is
  // left unset, so the voice engine has no audio processing module and the
  // linker keeps the built-in one (AEC3 and the rest) out of libfac_rtc.so;
  // tool/fac_rtc_check.sh fails if its strings ever appear. Turning off every
  // AudioOptions processing flag is A6b.
  webrtc::PeerConnectionFactoryDependencies deps;
  deps.network_thread = factory->network_thread.get();
  deps.worker_thread = factory->worker_thread.get();
  deps.signaling_thread = factory->signaling_thread.get();
  deps.socket_factory = factory->network_thread->socketserver();
  deps.env = webrtc::CreateEnvironment();
  deps.event_log_factory = std::make_unique<webrtc::RtcEventLogFactory>();
  // The Library audio device module is the only audio device. The archive also
  // contains libwebrtc's platform module (PulseAudio), which libwebrtc creates
  // when `adm` is null: never let that happen.
  deps.adm = factory->audio_device;
  if (deps.adm == nullptr) {
    fac_rtc_factory_destroy(factory.release());
    return FAC_RTC_ERR_FACTORY_FAILED;
  }
  deps.audio_encoder_factory = webrtc::CreateBuiltinAudioEncoderFactory();
  deps.audio_decoder_factory = webrtc::CreateBuiltinAudioDecoderFactory();
  deps.video_encoder_factory = webrtc::CreateBuiltinVideoEncoderFactory();
  deps.video_decoder_factory = webrtc::CreateBuiltinVideoDecoderFactory();
  webrtc::EnableMedia(deps);
  factory->pc_factory =
      webrtc::CreateModularPeerConnectionFactory(std::move(deps));
  if (!factory->pc_factory) {
    // ~fac_rtc_factory is not enough: threads must be stopped after the
    // references that may use them are gone.
    fac_rtc_factory_destroy(factory.release());
    return FAC_RTC_ERR_FACTORY_FAILED;
  }

  *out_factory = factory.release();
  return FAC_RTC_OK;
}

FAC_RTC_API void fac_rtc_factory_destroy(fac_rtc_factory* factory) {
  if (factory == nullptr) return;
  // Order matters. Releasing the PeerConnection factory tears down the voice
  // engine, which stops and terminates the audio device; only then are the
  // threads it ran on stopped.
  factory->pc_factory = nullptr;
  factory->audio_device = nullptr;
  if (factory->signaling_thread) factory->signaling_thread->Stop();
  if (factory->worker_thread) factory->worker_thread->Stop();
  if (factory->network_thread) factory->network_thread->Stop();
  delete factory;
}

FAC_RTC_API size_t fac_rtc_send_ring_write(fac_rtc_factory* factory,
                                           const int16_t* samples,
                                           size_t sample_count) {
  if (factory == nullptr || samples == nullptr) return 0;
  const size_t stored = factory->send_ring.Write(samples, sample_count);
  if (stored < sample_count) {
    factory->counters.send_dropped_samples.fetch_add(
        sample_count - stored, std::memory_order_relaxed);
  }
  return stored;
}

FAC_RTC_API size_t fac_rtc_recv_ring_read(fac_rtc_factory* factory,
                                          int16_t* out_samples,
                                          size_t max_samples) {
  if (factory == nullptr || out_samples == nullptr) return 0;
  return factory->recv_ring.Read(out_samples, max_samples);
}

FAC_RTC_API int32_t fac_rtc_factory_audio_stats(const fac_rtc_factory* factory,
                                                fac_rtc_audio_stats* out) {
  if (factory == nullptr || out == nullptr ||
      out->struct_size < sizeof(fac_rtc_audio_stats)) {
    return FAC_RTC_ERR_INVALID_ARGUMENT;
  }
  fac_rtc_audio_stats stats;
  std::memset(&stats, 0, sizeof(stats));
  stats.struct_size = sizeof(stats);
  stats.initialized = factory->audio_device->initialized() ? 1 : 0;
  stats.recording = factory->audio_device->Recording() ? 1 : 0;
  stats.playing = factory->audio_device->Playing() ? 1 : 0;
  const auto& c = factory->counters;
  stats.record_frames = c.record_frames.load(std::memory_order_relaxed);
  stats.record_underrun_frames =
      c.record_underrun_frames.load(std::memory_order_relaxed);
  stats.send_dropped_samples =
      c.send_dropped_samples.load(std::memory_order_relaxed);
  stats.playout_frames = c.playout_frames.load(std::memory_order_relaxed);
  stats.recv_dropped_samples =
      c.recv_dropped_samples.load(std::memory_order_relaxed);
  std::memcpy(out, &stats, sizeof(stats));
  return FAC_RTC_OK;
}

}  // extern "C"
