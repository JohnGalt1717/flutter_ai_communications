#!/usr/bin/env bash
# Checks a built libfac_rtc.so (A6a phase 2, Linux x64).
#
#   tool/fac_rtc_check.sh [PATH/TO/libfac_rtc.so]
#
# With no argument it uses the newest libfac_rtc.so under the workspace's
# .dart_tool/hooks_runner (built by the hook, see the package README).
#
#   1. nm -D: the library exports fac_rtc_* and nothing else (libc++abi's
#      __cxa_*, operator new and the std::exception typeinfo must not leak).
#   2. readelf: libstdc++ is not a dependency.
#      Also: no audio processing module is linked in. libwebrtc's built-in one
#      (AEC3, AGC, noise suppression) would process the Capture stream a second
#      time (ADR-0036), so its strings must not be in the library.
#   3. test/native/fac_rtc_smoke.c, built with LeakSanitizer, creates and
#      destroys a factory 100 times: no leak report, no RSS growth.
#   4. The same run under strace: no Pulse, ALSA or PipeWire file or socket is
#      opened (the Library audio device module opens no device).
#
# Needs clang, nm, readelf, grep; strace for step 4 (skipped with a notice if absent).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG="$(dirname "$HERE")"
LIB="${1:-}"
if [[ -z "$LIB" ]]; then
  LIB="$(find "$PKG/../.." -path '*/hooks_runner/*' -name libfac_rtc.so -printf '%T@ %p\n' 2>/dev/null \
    | sort -rn | head -n1 | cut -d' ' -f2-)"
fi
[[ -n "$LIB" && -f "$LIB" ]] || { echo "no libfac_rtc.so (build it first, see README.md)" >&2; exit 2; }
LIB="$(realpath "$LIB")"
echo "library: $LIB"

fail=0
ok()  { printf '  ok    %s\n' "$*"; }
bad() { printf '  FAIL  %s\n' "$*"; fail=1; }
# indent: print stdin indented under a FAIL line.
indent() { local l; while IFS= read -r l; do printf '        %s\n' "$l"; done; }

echo "== 1. exported symbols"
exported="$(nm -D --defined-only "$LIB" | awk '{print $3}' | sed 's/@.*//')"
n_total="$(grep -c . <<<"$exported" || true)"
leaked="$(grep -v '^fac_rtc_' <<<"$exported" || true)"
if [[ "$n_total" -gt 0 && -z "$leaked" ]]; then
  ok "$n_total exported symbols, all fac_rtc_*"
else
  bad "exports other than fac_rtc_*:"; indent <<<"${leaked:-<nothing exported>}"
fi
for s in fac_rtc_abi_version fac_rtc_factory_create fac_rtc_factory_destroy; do
  if grep -qx "$s" <<<"$exported"; then ok "exports $s"; else bad "missing export $s"; fi
done

echo "== 2. dependencies"
if readelf -d "$LIB" | grep -E 'NEEDED.*(libstdc\+\+|libc\+\+)' >/dev/null; then
  bad "a C++ standard library is a NEEDED dependency"
else
  ok "no libstdc++ or libc++ dependency ($(readelf -d "$LIB" | grep -c NEEDED) NEEDED: $(readelf -d "$LIB" | sed -nE 's/.*Shared library: \[(.*)\]/\1/p' | tr '\n' ' '))"
fi

echo "== 2b. no audio processing module (the Capture stream is processed once)"
for pattern in 'WebRTC-Aec3' 'AudioProcessingImpl' 'echo_canceller'; do
  n="$(grep -a -c -- "$pattern" "$LIB" || true)"
  if [[ "$n" == 0 ]]; then ok "no '$pattern' in the library"; else bad "'$pattern' found ($n lines): the built-in audio processing module is linked in"; fi
done

echo "== 3. smoke test under LeakSanitizer (100 factories)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/fac-rtc-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
cp "$LIB" "$WORK/libfac_rtc.so"
clang -fsanitize=leak -g -O1 -Wall -Wextra \
  "$PKG/test/native/fac_rtc_smoke.c" -o "$WORK/fac_rtc_smoke" \
  -L"$WORK" -lfac_rtc "-Wl,-rpath,$WORK" -lpthread
if out="$("$WORK/fac_rtc_smoke" 2>&1)"; then
  ok "$(tail -n1 <<<"$out")"
else
  bad "smoke test failed:"; head -n 40 <<<"$out" | indent
fi

echo "== 4. no audio device opened (strace)"
if command -v strace >/dev/null; then
  strace -f -e trace=openat,open,connect,socket -o "$WORK/strace.out" "$WORK/fac_rtc_smoke" >/dev/null 2>&1 || true
  if [[ ! -s "$WORK/strace.out" ]]; then
    bad "strace produced no trace (ptrace denied?)"
  else
    n="$(grep -ciE 'pulse|asound|/dev/snd|pipewire|alsa' "$WORK/strace.out" || true)"
    if [[ "$n" == 0 ]]; then
      ok "strace: $(wc -l <"$WORK/strace.out") syscalls traced, no Pulse, ALSA or PipeWire file or socket (matches: 0)"
    else
      bad "strace: $n audio device opens"; grep -iE 'pulse|asound|/dev/snd|pipewire|alsa' "$WORK/strace.out" | head
    fi
  fi
else
  echo "  skip  strace not installed"
fi

echo
if [[ "$fail" == 0 ]]; then echo "RESULT: libfac_rtc OK"; else echo "RESULT: libfac_rtc FAILED"; exit 1; fi
