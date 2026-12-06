#!/usr/bin/env bash
# Verifies a libwebrtc archive built by build_linux.sh (A6a).
#
#   tool/webrtc_build/check_archive.sh ARCHIVE.tar.xz [--sha256 HEX] [--no-link]
#
# Checks, in order:
#   1. sha256 of the tarball against ARCHIVE.tar.xz.sha256 (or --sha256 HEX, the
#      pin the hook will carry).
#   2. Layout: lib/libwebrtc.a is a fat (not thin) archive; BUILD_INFO.txt says
#      patches_applied=none and names the pinned commit; libc++ headers and
#      __config_site are present.
#   3. The public headers a shim needs for CreatePeerConnectionFactory with its
#      own AudioDeviceModule exist, and a probe translation unit including them
#      compiles (syntax-only) with the packaged libc++ headers.
#   4. `nm` shows the symbols FAC needs defined in the archive.
#   5. Unless --no-link: a tiny program that creates a PeerConnectionFactory
#      with a custom AudioDeviceModule links and runs against the archive.
#
# The archive is extracted into a fresh temporary directory; nothing from it is
# executed except the probe program built in step 5.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCHIVE=""
EXPECT_SHA=""
DO_LINK=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sha256) EXPECT_SHA="$2"; shift 2 ;;
    --no-link) DO_LINK=0; shift ;;
    -h|--help) sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) ARCHIVE="$1"; shift ;;
  esac
done
[[ -f "$ARCHIVE" ]] || { echo "usage: check_archive.sh ARCHIVE.tar.xz [--sha256 HEX] [--no-link]" >&2; exit 2; }
CXX="${CXX:-clang++}"
# The objects carry ELF CREL relocations: link with lld (see README.md).
LLD="${FAC_LLD:-$(command -v ld.lld || true)}"

fail=0
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fail=1; }

echo "== 1. sha256"
actual="$(sha256sum "$ARCHIVE" | awk '{print $1}')"
if [[ -n "$EXPECT_SHA" ]]; then
  [[ "$actual" == "$EXPECT_SHA" ]] && ok "matches --sha256 pin ($actual)" || bad "sha256 $actual != pin $EXPECT_SHA"
fi
if [[ -f "$ARCHIVE.sha256" ]]; then
  want="$(awk '{print $1}' "$ARCHIVE.sha256")"
  [[ "$actual" == "$want" ]] && ok "matches $(basename "$ARCHIVE").sha256" || bad "sha256 $actual != manifest $want"
elif [[ -z "$EXPECT_SHA" ]]; then
  bad "no $(basename "$ARCHIVE").sha256 next to the archive and no --sha256 given"
fi

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/fac-webrtc-check.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT
mkdir "$WORKDIR/extract" "$WORKDIR/probe"
tar -xJf "$ARCHIVE" -C "$WORKDIR/extract"
ROOT="$(find "$WORKDIR/extract" -mindepth 1 -maxdepth 1 -type d | head -n1)"

echo "== 2. layout"
[[ -f "$ROOT/lib/libwebrtc.a" ]] && ok "lib/libwebrtc.a ($(du -h "$ROOT/lib/libwebrtc.a" | cut -f1))" || bad "lib/libwebrtc.a missing"
[[ "$(head -c 8 "$ROOT/lib/libwebrtc.a")" == '!<arch>' ]] && ok "fat archive, not thin" || bad "libwebrtc.a is a thin archive"
grep -q '^patches_applied=none$' "$ROOT/BUILD_INFO.txt" && ok "BUILD_INFO: patches_applied=none" || bad "BUILD_INFO does not say patches_applied=none"
# shellcheck source=pin.env
source "$HERE/pin.env"
grep -q "^libwebrtc_commit=$WEBRTC_COMMIT\$" "$ROOT/BUILD_INFO.txt" && ok "BUILD_INFO commit is the pin ($WEBRTC_COMMIT)" || bad "BUILD_INFO commit differs from pin.env"
[[ -f "$ROOT/include-libcxx/__config_site" ]] && ok "include-libcxx/__config_site" || bad "include-libcxx/__config_site missing"
grep -q '_LIBCPP_ABI_NAMESPACE __Cr' "$ROOT/include-libcxx/__config_site" && ok "libc++ ABI namespace __Cr" || bad "__config_site does not set the __Cr namespace"
[[ -f "$ROOT/include-libcxx/vector" ]] && ok "include-libcxx/vector" || bad "libc++ headers missing"
[[ -f "$ROOT/args.gn" ]] && ok "args.gn (the only build change)" || bad "args.gn missing"

echo "== 3. headers for CreatePeerConnectionFactory with an AudioDeviceModule"
need_headers=(
  api/create_peerconnection_factory.h
  api/peer_connection_interface.h
  api/environment/environment_factory.h
  api/audio/create_audio_device_module.h
  api/audio/builtin_audio_processing_builder.h
  api/audio_codecs/builtin_audio_decoder_factory.h
  api/audio_codecs/builtin_audio_encoder_factory.h
  api/video_codecs/builtin_video_decoder_factory.h
  api/video_codecs/builtin_video_encoder_factory.h
  api/audio/audio_processing.h
  api/task_queue/default_task_queue_factory.h
  rtc_base/thread.h
  modules/audio_device/include/audio_device_defines.h
  modules/audio_device/include/audio_device_default.h
  media/base/adapted_video_track_source.h
  third_party/abseil-cpp/absl/strings/string_view.h
  third_party/libyuv/include/libyuv.h
)
for h in "${need_headers[@]}"; do
  if [[ -f "$ROOT/include/$h" ]]; then ok "$h"; else bad "$h missing"; fi
done
[[ -f "$ROOT/include/modules/audio_device/include/audio_device.h" ]] && ok "modules/audio_device/include/audio_device.h (AudioDeviceModule)" || bad "modules/audio_device/include/audio_device.h missing"

# Defines from the gn description, so the probe compiles as the archive did.
DEFINES=()
while IFS= read -r line; do
  line="${line//[[:space:]]/}"
  [[ "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*(=.*)?$ ]] && DEFINES+=("-D$line")
done < <(awk '/^defines$/ {on=1; next} /^[a-z_]+$/ {on=0} on' "$ROOT/shim-compile-flags.txt")
[[ ${#DEFINES[@]} -gt 0 ]] && ok "${#DEFINES[@]} defines read from shim-compile-flags.txt" || bad "no defines in shim-compile-flags.txt"

INCLUDES=(-nostdinc++ -isystem "$ROOT/include-libcxx" -I "$ROOT/include" \
          -I "$ROOT/include/third_party/abseil-cpp" -I "$ROOT/include/third_party/libyuv/include" \
          -I "$ROOT/include/third_party/boringssl/src/include")
CXXFLAGS=(-std=c++20 -fno-rtti -fvisibility=hidden -Wno-unknown-warning-option "${DEFINES[@]}")

cat >"$WORKDIR/probe/headers.cc" <<'EOF'
#include "api/create_peerconnection_factory.h"
#include "api/peer_connection_interface.h"
#include "api/environment/environment_factory.h"
#include "api/audio_codecs/builtin_audio_decoder_factory.h"
#include "api/audio_codecs/builtin_audio_encoder_factory.h"
#include "api/video_codecs/builtin_video_decoder_factory.h"
#include "api/video_codecs/builtin_video_encoder_factory.h"
#include "api/task_queue/default_task_queue_factory.h"
#include "media/base/adapted_video_track_source.h"
#include "api/audio/create_audio_device_module.h"
#include "api/audio/builtin_audio_processing_builder.h"
#include "modules/audio_device/include/audio_device.h"
#include "modules/audio_device/include/audio_device_default.h"
#include "rtc_base/thread.h"
// A custom ADM must be derivable from the public default base.
class ProbeAdm : public webrtc::webrtc_impl::AudioDeviceModuleDefault<webrtc::AudioDeviceModule> {
 public:
  int32_t ActiveAudioLayer(AudioLayer* l) const override { *l = kDummyAudio; return 0; }
  int32_t RegisterAudioCallback(webrtc::AudioTransport*) override { return 0; }
  int32_t Init() override { return 0; }
  int32_t Terminate() override { return 0; }
  bool Initialized() const override { return true; }
};
int main() {
  ProbeAdm* p = nullptr;
  (void)p;
  return 0;
}
EOF
if "$CXX" "${CXXFLAGS[@]}" "${INCLUDES[@]}" -fsyntax-only "$WORKDIR/probe/headers.cc" 2>"$WORKDIR/probe/headers.err"; then
  ok "probe TU (factory, ADM base, video source) compiles with the packaged libc++ headers"
else
  bad "probe TU did not compile; first errors:"; head -n 12 "$WORKDIR/probe/headers.err" | sed 's/^/        /'
fi

echo "== 4. symbols (nm)"
nm -C --defined-only "$ROOT/lib/libwebrtc.a" 2>/dev/null >"$WORKDIR/symbols.txt" || true
need_symbols=(
  'webrtc::CreatePeerConnectionFactory('
  'webrtc::CreateModularPeerConnectionFactory('
  'webrtc::EnableMedia('
  'webrtc::EnvironmentFactory::'
  'webrtc::CreateBuiltinAudioEncoderFactory()'
  'webrtc::CreateBuiltinAudioDecoderFactory()'
  'webrtc::CreateBuiltinVideoEncoderFactory()'
  'webrtc::CreateBuiltinVideoDecoderFactory()'
  'webrtc::CreateAudioDeviceModule('
  'webrtc::BuiltinAudioProcessingBuilder::Build('
  'webrtc::AdaptedVideoTrackSource::'
  'webrtc::PeerConnectionInterface::RTCConfiguration::RTCConfiguration'
  'webrtc::Thread::Create'
  'webrtc::LibvpxVp8Encoder::'
  'webrtc::LibvpxVp9Encoder::'
  'I420Scale'
  'opus_encode'
  'SSL_new'
)
sym_ok=0
for s in "${need_symbols[@]}"; do
  if grep -qF -- "$s" "$WORKDIR/symbols.txt"; then ok "$s"; sym_ok=$((sym_ok+1)); else bad "symbol not defined: $s"; fi
done
# Names changed across milestones (rtc:: -> webrtc::); show what the archive has.
grep -qE '(rtc|webrtc)::Thread::' "$WORKDIR/symbols.txt" && ok "Thread symbols present" || bad "no Thread symbols"
grep -q 'std::__Cr::' "$WORKDIR/symbols.txt" && ok "libc++ symbols are std::__Cr (headers in include-libcxx/ match)" || bad "no std::__Cr symbols"
for forbidden in 'OpenH264' 'WelsCreateSVCEncoder' 'H264EncoderImpl' 'H264DecoderImpl'; do
  if grep -q "$forbidden" "$WORKDIR/symbols.txt"; then bad "H.264 code present ($forbidden): decision F16 is VP8/VP9 only"; else ok "no $forbidden symbols (F16)"; fi
done

if [[ "$DO_LINK" == 1 ]]; then
  echo "== 5. link and run a factory with a custom AudioDeviceModule"
  cp "$HERE/check/factory_probe.cc" "$WORKDIR/probe/factory_probe.cc"
  if [[ -z "$LLD" ]]; then
    bad "no ld.lld on PATH (set FAC_LLD=/path/to/ld.lld, or --no-link): the archive needs lld"
  elif "$CXX" "${CXXFLAGS[@]}" "${INCLUDES[@]}" -fuse-ld="$LLD" -nostdlib++ \
        "$WORKDIR/probe/factory_probe.cc" "$ROOT/lib/libwebrtc.a" \
        -lpthread -ldl -lm -o "$WORKDIR/probe/factory_probe" 2>"$WORKDIR/probe/link.err"; then
    ok "linked"
    if "$WORKDIR/probe/factory_probe" >"$WORKDIR/probe/run.out" 2>&1; then
      ok "ran: $(tail -n1 "$WORKDIR/probe/run.out")"
      if command -v strace >/dev/null; then
        strace -f -e trace=openat,open,connect -o "$WORKDIR/probe/strace.out" "$WORKDIR/probe/factory_probe" >/dev/null 2>&1 || true
        n="$(grep -cE 'pulse|asound|/dev/snd|pipewire|alsa' "$WORKDIR/probe/strace.out" || true)"
        [[ "$n" == 0 ]] && ok "strace: no Pulse, ALSA or PipeWire file or socket opened (matches: 0)" || bad "strace: $n audio device opens"
      else
        echo "  skip  strace not installed; no-device-open assertion not run"
      fi
      ldd "$WORKDIR/probe/factory_probe" | awk '{print $1}' | tr '\n' ' ' | sed 's/^/  info  ldd: /'; echo
    else
      bad "probe failed at run time:"; tail -n 8 "$WORKDIR/probe/run.out" | sed 's/^/        /'
    fi
  else
    bad "link failed; first errors:"; grep -E 'error|undefined' "$WORKDIR/probe/link.err" | head -n 12 | sed 's/^/        /'
  fi
fi

echo
if [[ "$fail" == 0 ]]; then echo "RESULT: archive OK ($actual)"; else echo "RESULT: archive FAILED"; exit 1; fi
