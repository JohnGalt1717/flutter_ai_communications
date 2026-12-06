// Link probe for check_archive.sh (A6a). Not the fac_rtc shim (that is phase 2).
//
// Proves, against the archive alone, that a PeerConnectionFactory can be created
// with the caller's own AudioDeviceModule (the Library audio device module
// pattern of ADR-0036), and then destroyed. The module is a do-nothing stub: it
// records and plays nothing. check_archive.sh runs this under strace and asserts
// that no Pulse, ALSA or PipeWire file or socket is opened.
#include <cstdio>
#include <memory>

#include "api/audio_codecs/builtin_audio_decoder_factory.h"
#include "api/audio_codecs/builtin_audio_encoder_factory.h"
#include "api/create_peerconnection_factory.h"
#include "api/environment/environment_factory.h"
#include "api/peer_connection_interface.h"
#include "api/scoped_refptr.h"
#include "api/video_codecs/builtin_video_decoder_factory.h"
#include "api/video_codecs/builtin_video_encoder_factory.h"
#include "modules/audio_device/include/audio_device.h"
#include "modules/audio_device/include/audio_device_default.h"
#include "rtc_base/ref_counted_object.h"
#include "rtc_base/thread.h"

namespace {

class NullAdm
    : public webrtc::webrtc_impl::AudioDeviceModuleDefault<webrtc::AudioDeviceModule> {
 public:
  int32_t ActiveAudioLayer(AudioLayer* audio_layer) const override {
    *audio_layer = kDummyAudio;
    return 0;
  }
  int32_t RegisterAudioCallback(webrtc::AudioTransport*) override { return 0; }
  int32_t Init() override { initialized_ = true; return 0; }
  int32_t Terminate() override { initialized_ = false; return 0; }
  bool Initialized() const override { return initialized_; }

 private:
  bool initialized_ = false;
};

}  // namespace

int main() {
  auto network = webrtc::Thread::CreateWithSocketServer();
  network->SetName("probe_network", nullptr);
  network->Start();
  auto worker = webrtc::Thread::Create();
  worker->SetName("probe_worker", nullptr);
  worker->Start();
  auto signaling = webrtc::Thread::Create();
  signaling->SetName("probe_signaling", nullptr);
  signaling->Start();

  auto adm = webrtc::make_ref_counted<NullAdm>();
  auto factory = webrtc::CreatePeerConnectionFactory(
      network.get(), worker.get(), signaling.get(), adm,
      webrtc::CreateBuiltinAudioEncoderFactory(),
      webrtc::CreateBuiltinAudioDecoderFactory(),
      webrtc::CreateBuiltinVideoEncoderFactory(),
      webrtc::CreateBuiltinVideoDecoderFactory(),
      /*audio_mixer=*/nullptr, /*audio_processing=*/nullptr);
  if (!factory) {
    std::puts("factory creation failed");
    return 1;
  }
  std::puts("factory created with a caller-supplied AudioDeviceModule");
  factory = nullptr;
  signaling->Stop();
  worker->Stop();
  network->Stop();
  std::puts("factory created and destroyed with a custom AudioDeviceModule");
  return 0;
}
