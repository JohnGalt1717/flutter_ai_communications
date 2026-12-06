// The fac_rtc C ABI (A6a phase 2, ADR-0036).
//
// This is the whole boundary between Dart and the library's own libwebrtc build
// on Windows and Linux. It is a C ABI, so no C++ type, exception or libc++
// symbol crosses it. Only the symbols declared here are exported from the
// shared library (hidden visibility, `--exclude-libs,ALL` and a version script
// in hook/build.dart); the build fails if anything else is exported.
//
// Phase 2 holds the minimum: a PeerConnection factory whose only audio device
// is the Library audio device module, and the two rings that module reads and
// writes. It opens no microphone or speaker. PeerConnections, transceivers,
// Signals and stats are A6b.
//
// Threading: every function may be called from any thread, except that each
// ring has ONE producer and ONE consumer (see below), and that
// fac_rtc_factory_destroy must not run concurrently with ANY other call on the
// same factory (the caller stops its pump and its stats reader first). A factory
// must not be used after fac_rtc_factory_destroy returns.
#ifndef FAC_RTC_H_
#define FAC_RTC_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define FAC_RTC_API __attribute__((visibility("default")))

// Bumped on any incompatible change to this header.
#define FAC_RTC_ABI_VERSION 1

// Status codes. 0 is success; every other value is a failure and leaves output
// parameters untouched or null.
#define FAC_RTC_OK 0
#define FAC_RTC_ERR_INVALID_ARGUMENT 1
#define FAC_RTC_ERR_FACTORY_FAILED 2

typedef struct fac_rtc_factory fac_rtc_factory;

// Options for fac_rtc_factory_create. Zero in any field means its default.
typedef struct fac_rtc_factory_options {
  // sizeof(fac_rtc_factory_options) as the caller compiled it. Lets a later
  // ABI-compatible version add fields at the end.
  uint32_t struct_size;
  // Meeting Format sample rate of both rings, in Hz. A multiple of 100 from
  // 8000 to 96000 (so 10 ms is a whole number of samples). Default 48000.
  // The format is mono PCM16: stereo (Music mode) is a later ABI version.
  uint32_t sample_rate_hz;
  // Capacity of the send ring, in milliseconds of audio. Default 1000. At
  // least 20 (two frames) and at most 60000, otherwise
  // FAC_RTC_ERR_INVALID_ARGUMENT. The ring rounds up to a power of two samples.
  uint32_t send_ring_ms;
  // Capacity of the receive ring, in milliseconds of audio. Default 1000. Same
  // limits.
  uint32_t recv_ring_ms;
} fac_rtc_factory_options;

// Counters of the Library audio device module. All are monotonic since the
// factory was created. Frames are 10 ms.
typedef struct fac_rtc_audio_stats {
  // Set by the caller to sizeof(fac_rtc_audio_stats) before the call; a
  // smaller value is refused. A later ABI version appends fields.
  uint32_t struct_size;
  // 1 when libwebrtc has initialised, is recording, is playing out.
  uint32_t initialized;
  uint32_t recording;
  uint32_t playing;
  // Frames handed to libwebrtc by the record thread.
  uint64_t record_frames;
  // Of those, frames that were silence because the send ring held less than a
  // WHOLE frame (a counted underrun: the drain never stalls, so remote VAD sees
  // no gap). A short ring is not drained: its samples stay for the next frame,
  // so a late producer gets no silence inside its speech.
  uint64_t record_underrun_frames;
  // Samples fac_rtc_send_ring_write could not store because the ring was full.
  uint64_t send_dropped_samples;
  // Frames pulled from libwebrtc by the playout thread.
  uint64_t playout_frames;
  // Samples the playout thread could not store because the receive ring was
  // full (the consumer is behind).
  uint64_t recv_dropped_samples;
} fac_rtc_audio_stats;

// The ABI version this library was built with (FAC_RTC_ABI_VERSION).
FAC_RTC_API int32_t fac_rtc_abi_version(void);

// The libwebrtc archive this library was linked against, for example
// "m150.7871.6-r2". A static, NUL-terminated string; never freed.
FAC_RTC_API const char* fac_rtc_libwebrtc_version(void);

// Creates a PeerConnection factory with the Library audio device module as its
// only audio device and NO audio processing module: the factory is built from
// PeerConnectionFactoryDependencies with no audio processing builder, so
// libwebrtc runs no echo cancellation, AGC or noise suppression on the Capture
// stream (the Session already processed it). `options` may be NULL for the
// defaults. On FAC_RTC_OK, *out_factory owns three libwebrtc threads;
// release it with fac_rtc_factory_destroy.
FAC_RTC_API int32_t fac_rtc_factory_create(const fac_rtc_factory_options* options,
                                           fac_rtc_factory** out_factory);

// Releases the factory, joins its threads and frees both rings. NULL is a
// no-op. Blocks until libwebrtc has stopped using the audio device.
FAC_RTC_API void fac_rtc_factory_destroy(fac_rtc_factory* factory);

// Appends mono PCM16 samples at options.sample_rate_hz to the send ring, which
// the module's record thread drains every 10 ms. Returns the number of samples
// stored; the rest are dropped and counted in send_dropped_samples. ONE
// producer thread at a time.
FAC_RTC_API size_t fac_rtc_send_ring_write(fac_rtc_factory* factory,
                                           const int16_t* samples,
                                           size_t sample_count);

// Moves up to `max_samples` mono PCM16 samples out of the receive ring, which
// the module's playout thread fills from libwebrtc's mix of every remote.
// Returns the number of samples read. ONE consumer thread at a time.
FAC_RTC_API size_t fac_rtc_recv_ring_read(fac_rtc_factory* factory,
                                          int16_t* out_samples,
                                          size_t max_samples);

// Fills `out` (its struct_size must be set). Returns FAC_RTC_OK.
FAC_RTC_API int32_t fac_rtc_factory_audio_stats(const fac_rtc_factory* factory,
                                                fac_rtc_audio_stats* out);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // FAC_RTC_H_
