#!/usr/bin/env bash
# Verifies a libwebrtc archive built by build_linux.sh (A6a).
#
#   tool/webrtc_build/check_archive.sh ARCHIVE.tar.xz [--sha256 HEX] [--no-link]
#
# Checks, in order:
#   1. sha256 of the tarball against ARCHIVE.tar.xz.sha256 and/or --sha256 HEX
#      (the pin the hook will carry). A mismatch, or no sha256 to compare with,
#      stops here: an unverified archive is never extracted, linked or run.
#   2. Layout: lib/libwebrtc.a is a fat (not thin) archive; BUILD_INFO.txt says
#      patches_applied=none and names the pinned commit; libc++ headers,
#      __config_site, the extra-objects list and the dependency revisions are
#      present; licences/ names every library whose objects are in the archive.
#   3. The public headers a shim needs for CreatePeerConnectionFactory with its
#      own AudioDeviceModule exist, and a probe translation unit including them
#      compiles (syntax-only) with the packaged libc++ headers.
#   4. `nm` shows the symbols FAC needs defined in the archive, VP8 and VP9 but
#      no H.264, and no test fakes.
#   5. Unless --no-link: a tiny program that creates a PeerConnectionFactory
#      with a custom AudioDeviceModule links (with lld, version 19 or newer: the
#      objects carry ELF CREL relocations), runs, and opens no audio device
#      (strace).
#
# Needs clang++, nm, tar, xz. Linking needs ld.lld on PATH or FAC_LLD=/path/to/ld.lld
# (the build checkout has one under third_party/llvm-build/Release+Asserts/bin/).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=pin.env
source "$HERE/pin.env"
ARCHIVE=""
EXPECT_SHA=""
DO_LINK=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sha256) EXPECT_SHA="${2:?--sha256 needs a value}"; EXPECT_SHA="${EXPECT_SHA,,}"; shift 2 ;;
    --no-link) DO_LINK=0; shift ;;
    -h|--help) sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) [[ -z "$ARCHIVE" ]] || { echo "more than one archive given: $ARCHIVE and $1" >&2; exit 2; }; ARCHIVE="$1"; shift ;;
  esac
done
if [[ -n "$EXPECT_SHA" && ! "$EXPECT_SHA" =~ ^[0-9a-f]{64}$ ]]; then echo "--sha256 must be 64 hex digits" >&2; exit 2; fi
[[ -f "$ARCHIVE" ]] || { echo "usage: check_archive.sh ARCHIVE.tar.xz [--sha256 HEX] [--no-link]" >&2; exit 2; }
CXX="${CXX:-clang++}"
LLD="${FAC_LLD:-$(command -v ld.lld || true)}"

fail=0
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fail=1; }
# check DESCRIPTION CMD...: ok when the command succeeds, FAIL otherwise.
check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what"; fi; }

echo "== 1. sha256"
actual="$(sha256sum "$ARCHIVE" | awk '{print $1}')"
compared=0
if [[ -n "$EXPECT_SHA" ]]; then
  compared=1
  if [[ "$actual" == "$EXPECT_SHA" ]]; then ok "matches --sha256 pin ($actual)"; else
    echo "  FAIL  sha256 $actual != pin $EXPECT_SHA"; echo "RESULT: archive REJECTED (nothing extracted)"; exit 1; fi
fi
if [[ -f "$ARCHIVE.sha256" ]]; then
  compared=1
  want="$(awk '{print $1}' "$ARCHIVE.sha256")"
  if [[ "$actual" == "$want" ]]; then ok "matches $(basename "$ARCHIVE").sha256"; else
    echo "  FAIL  sha256 $actual != manifest $want"; echo "RESULT: archive REJECTED (nothing extracted)"; exit 1; fi
fi
if [[ "$compared" == 0 ]]; then
  echo "  FAIL  no $(basename "$ARCHIVE").sha256 next to the archive and no --sha256 given"
  echo "RESULT: archive REJECTED (nothing extracted)"; exit 1
fi

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/fac-webrtc-check.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT
mkdir "$WORKDIR/extract" "$WORKDIR/probe"
tar -xJf "$ARCHIVE" -C "$WORKDIR/extract"
ROOT="$(find "$WORKDIR/extract" -mindepth 1 -maxdepth 1 -type d | head -n1)"

echo "== 2. layout"
check "lib/libwebrtc.a ($(du -h "$ROOT/lib/libwebrtc.a" 2>/dev/null | cut -f1))" test -f "$ROOT/lib/libwebrtc.a"
check "fat archive, not thin" test "$(head -c 8 "$ROOT/lib/libwebrtc.a")" = '!<arch>'
check "BUILD_INFO: patches_applied=none" grep -q '^patches_applied=none$' "$ROOT/BUILD_INFO.txt"
check "BUILD_INFO: built commit is the pin ($WEBRTC_COMMIT)" grep -q "^libwebrtc_commit=$WEBRTC_COMMIT\$" "$ROOT/BUILD_INFO.txt"
check "BUILD_INFO records tar and xz versions" grep -q '^packaged_with_xz=' "$ROOT/BUILD_INFO.txt"
check "gclient-revinfo.txt (every dependency revision)" test -s "$ROOT/gclient-revinfo.txt"
check "extra-objects.txt (what was appended to libwebrtc.a)" test -s "$ROOT/extra-objects.txt"
check "include-libcxx/__config_site" test -f "$ROOT/include-libcxx/__config_site"
check "libc++ ABI namespace __Cr" grep -q '_LIBCPP_ABI_NAMESPACE __Cr' "$ROOT/include-libcxx/__config_site"
check "include-libcxx/vector" test -f "$ROOT/include-libcxx/vector"
check "args.gn (the only build change)" test -f "$ROOT/args.gn"
if grep -E '/fake_|^obj/test/' "$ROOT/extra-objects.txt" >/dev/null 2>&1; then bad "extra-objects.txt lists test or fake objects"; else ok "extra-objects.txt lists no test or fake objects"; fi

echo "== 2b. licences"
if [[ -s "$ROOT/licenses/LICENSE.md" && -s "$ROOT/licenses/LIBRARIES.txt" ]]; then
  ok "licenses/LICENSE.md ($(wc -c <"$ROOT/licenses/LICENSE.md") bytes), licenses/LIBRARIES.txt ($(wc -l <"$ROOT/licenses/LIBRARIES.txt") libraries)"
  # The shipped list drives the check: every library it names has a non-empty
  # section. A floor of libraries whose objects are always in libwebrtc.a keeps a
  # shrunken list from passing.
  floor=(webrtc abseil-cpp boringssl dav1d libaom libjpeg_turbo libsrtp libvpx libyuv opus perfetto pffft rnnoise libc++ libc++abi)
  for lib in "${floor[@]}"; do
    grep -qxF "$lib" "$ROOT/licenses/LIBRARIES.txt" || bad "licenses/LIBRARIES.txt does not list $lib (its objects are in libwebrtc.a)"
  done
  n_empty=0
  while IFS= read -r lib; do
    [[ -n "$lib" ]] || continue
    body="$(awk -v h="# $lib" '$0 == h {on=1; next} /^# / {on=0} on' "$ROOT/licenses/LICENSE.md" | tr -d '[:space:]')"
    if [[ -z "$body" ]]; then bad "licence section for $lib is empty or missing"; n_empty=$((n_empty+1)); fi
  done <"$ROOT/licenses/LIBRARIES.txt"
  if [[ "$n_empty" == 0 ]]; then ok "every library in LIBRARIES.txt has a non-empty licence section"; fi
  check "licenses/WEBRTC-PATENTS" test -s "$ROOT/licenses/WEBRTC-PATENTS"
else
  bad "licenses/LICENSE.md or licenses/LIBRARIES.txt missing or empty"
fi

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
  modules/audio_device/include/audio_device.h
  modules/audio_device/include/audio_device_defines.h
  modules/audio_device/include/audio_device_default.h
  media/base/adapted_video_track_source.h
  third_party/abseil-cpp/absl/strings/string_view.h
  third_party/libyuv/include/libyuv.h
)
for h in "${need_headers[@]}"; do check "$h" test -f "$ROOT/include/$h"; done

# Defines from the gn description, so the probe compiles as the archive did.
DEFINES=()
while IFS= read -r line; do
  line="${line//[[:space:]]/}"
  [[ "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*(=.*)?$ ]] && DEFINES+=("-D$line")
done < <(awk '/^defines$/ {on=1; next} /^[a-z_]+$/ {on=0} on' "$ROOT/shim-compile-flags.txt")
if [[ ${#DEFINES[@]} -gt 0 ]]; then ok "${#DEFINES[@]} defines read from shim-compile-flags.txt"; else bad "no defines in shim-compile-flags.txt"; fi

INCLUDES=(-nostdinc++ -isystem "$ROOT/include-libcxx" -I "$ROOT/include" \
          -I "$ROOT/include/third_party/abseil-cpp" -I "$ROOT/include/third_party/libyuv/include" \
          -I "$ROOT/include/third_party/boringssl/src/include")
CXXFLAGS=(-std=c++20 -fno-rtti -fvisibility=hidden -Wno-everything "${DEFINES[@]}")

cat >"$WORKDIR/probe/headers.cc" <<'EOF'
#include "api/create_peerconnection_factory.h"
#include "api/peer_connection_interface.h"
#include "api/environment/environment_factory.h"
#include "api/audio_codecs/builtin_audio_decoder_factory.h"
#include "api/audio_codecs/builtin_audio_encoder_factory.h"
#include "api/video_codecs/builtin_video_decoder_factory.h"
#include "api/video_codecs/builtin_video_encoder_factory.h"
#include "api/audio/create_audio_device_module.h"
#include "api/audio/builtin_audio_processing_builder.h"
#include "api/task_queue/default_task_queue_factory.h"
#include "media/base/adapted_video_track_source.h"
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
  bad "probe TU did not compile; first errors:"; grep -E 'error' "$WORKDIR/probe/headers.err" | head -n 12 | sed 's/^/        /'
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
  'operator new(unsigned long)'
  '__libcpp_verbose_abort'
)
for s in "${need_symbols[@]}"; do
  if grep -qF -- "$s" "$WORKDIR/symbols.txt"; then ok "$s"; else bad "symbol not defined: $s"; fi
done
if grep -q 'std::__Cr::' "$WORKDIR/symbols.txt"; then ok "libc++ symbols are std::__Cr (headers in include-libcxx/ match)"; else bad "no std::__Cr symbols"; fi
for forbidden in 'OpenH264' 'WelsCreateSVCEncoder' 'H264EncoderImpl' 'H264DecoderImpl'; do
  if grep -q "$forbidden" "$WORKDIR/symbols.txt"; then bad "H.264 code present ($forbidden): decision F16 is VP8/VP9 only"; else ok "no $forbidden symbols (F16)"; fi
done
# grep -m stops after three matches and its exit status is not part of a pipe, so
# a SIGPIPE cannot turn a hit into "ok".
grep -m 3 -E 'webrtc::test::(Fake|ConfigurableFrameSize)|FakeVideo(En|De)coderFactory|ConfigurableFrameSizeEncoder' \
  "$WORKDIR/symbols.txt" >"$WORKDIR/fakes.txt" || true
if [[ -s "$WORKDIR/fakes.txt" ]]; then
  bad "test fakes are in the archive:"; sed 's/^/        /' "$WORKDIR/fakes.txt"
else
  ok "no Fake* or ConfigurableFrameSize test symbols"
fi

if [[ "$DO_LINK" == 1 ]]; then
  echo "== 5. link and run a factory with a custom AudioDeviceModule"
  cp "$HERE/check/factory_probe.cc" "$WORKDIR/probe/factory_probe.cc"
  if [[ -z "$LLD" || ! -x "$LLD" ]]; then
    bad "no ld.lld on PATH (set FAC_LLD=/path/to/ld.lld, or --no-link): the archive needs lld"
  else
    lld_ver="$("$LLD" --version 2>&1 | head -n1)"
    lld_major="$(sed -nE 's/.*LLD ([0-9]+)\..*/\1/p' <<<"$lld_ver")"
    echo "  info  lld: $LLD ($lld_ver)"
    if [[ -z "$lld_major" || "$lld_major" -lt 19 ]]; then
      bad "lld $lld_major is older than 19 (CREL relocations need LLVM 19 or newer)"
    elif "$CXX" "${CXXFLAGS[@]}" "${INCLUDES[@]}" -fuse-ld="$LLD" -nostdlib++ \
          "$WORKDIR/probe/factory_probe.cc" "$ROOT/lib/libwebrtc.a" \
          -lpthread -ldl -lm -o "$WORKDIR/probe/factory_probe" 2>"$WORKDIR/probe/link.err"; then
      ok "linked"
      if "$WORKDIR/probe/factory_probe" >"$WORKDIR/probe/run.out" 2>&1; then
        ok "ran: $(tail -n1 "$WORKDIR/probe/run.out")"
        if command -v strace >/dev/null; then
          strace -f -e trace=openat,open,connect -o "$WORKDIR/probe/strace.out" "$WORKDIR/probe/factory_probe" >/dev/null 2>&1 || true
          n="$(grep -cE 'pulse|asound|/dev/snd|pipewire|alsa' "$WORKDIR/probe/strace.out" || true)"
          if [[ "$n" == 0 ]]; then ok "strace: no Pulse, ALSA or PipeWire file or socket opened (matches: 0)"; else bad "strace: $n audio device opens"; fi
        else
          echo "  skip  strace not installed; no-device-open assertion not run"
        fi
        echo "  info  ldd: $(ldd "$WORKDIR/probe/factory_probe" | awk '{print $1}' | tr '\n' ' ')"
      else
        bad "probe failed at run time:"; tail -n 8 "$WORKDIR/probe/run.out" | sed 's/^/        /'
      fi
    else
      bad "link failed; first errors:"; grep -E 'error|undefined' "$WORKDIR/probe/link.err" | head -n 12 | sed 's/^/        /'
    fi
  fi

  echo "== 6. Library audio device module (src/fac_audio_device.h) against this archive"
  if [[ -z "$LLD" || ! -x "$LLD" ]]; then
    bad "no ld.lld (see step 5)"
  elif "$CXX" "${CXXFLAGS[@]}" "${INCLUDES[@]}" -I "$HERE/../../src" -fuse-ld="$LLD" -nostdlib++ \
        "$HERE/check/adm_probe.cc" "$ROOT/lib/libwebrtc.a" \
        -lpthread -ldl -lm -o "$WORKDIR/probe/adm_probe" 2>"$WORKDIR/probe/adm_link.err"; then
    if "$WORKDIR/probe/adm_probe" >"$WORKDIR/probe/adm_run.out" 2>&1; then
      ok "adm_probe: $(tail -n1 "$WORKDIR/probe/adm_run.out")"
    else
      bad "adm_probe failed:"; sed 's/^/        /' "$WORKDIR/probe/adm_run.out" | head -n 40
    fi
  else
    bad "adm_probe did not compile or link; first errors:"; grep -E 'error|undefined' "$WORKDIR/probe/adm_link.err" | head -n 12 | sed 's/^/        /'
  fi
fi

echo
if [[ "$fail" == 0 ]]; then echo "RESULT: archive OK ($actual)"; else echo "RESULT: archive FAILED"; exit 1; fi
