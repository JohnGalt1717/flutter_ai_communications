#!/usr/bin/env bash
# Own-host build of UNMODIFIED Google libwebrtc for Linux (A6a, ADR-0036).
#
#   tool/webrtc_build/build_linux.sh [--cpu x64|arm64] [--stage STAGE] ...
#
# Fetches depot_tools, syncs the pinned commit of branch-heads/7871 (m150),
# writes gn/linux-<cpu>.gn as args.gn, builds libwebrtc.a with Chromium's own
# clang and libc++, and packages a versioned tarball with the public headers,
# the libc++ headers, build info, and a sha256 manifest.
#
# Rules this script keeps (ADR-0036, F21):
#   * gn args only. No patch is ever applied to the checkout.
#   * No cloud or paid runner. It runs on the machine you start it on.
#   * One heavy job at a time (a lock file), niced, with a memory watchdog.
#   * Build output lives outside the git worktree (default /repos/webrtc-build).
#
# See README.md for usage, sizes and the runtime.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=pin.env
source "$HERE/pin.env"

# --- Configuration (all overridable from the environment) -------------------
WORK="${FAC_WEBRTC_WORK:-/repos/webrtc-build}"
CPU="x64"
STAGE="all"                       # all | preflight | fetch | gen | build | package
JOBS="${FAC_WEBRTC_JOBS:-10}"     # ninja parallelism; this host is shared
BUILD_REV="${FAC_WEBRTC_BUILD_REV:-1}"   # bump when gn args change at the same commit
MIN_FREE_GIB_DISK="${FAC_WEBRTC_MIN_DISK_GIB:-25}"
MIN_AVAIL_GIB_START="${FAC_WEBRTC_MIN_MEM_GIB:-16}"
PAUSE_BELOW_GIB="${FAC_WEBRTC_PAUSE_BELOW_GIB:-8}"    # SIGSTOP our build under this
RESUME_ABOVE_GIB="${FAC_WEBRTC_RESUME_ABOVE_GIB:-11}" # SIGCONT above this
RESOLVE_ONLY=0
# The //:webrtc target does not link the builtin video encoder/decoder factories
# (CreateBuiltinVideoEncoderFactory / ...DecoderFactory) on m150, and FAC needs
# them for VP8/VP9 in phase B. They are stock gn targets of the same checkout;
# their objects are appended to libwebrtc.a at package time. No patch, no new
# gn target.
EXTRA_TARGETS=(api/video_codecs:builtin_video_encoder_factory api/video_codecs:builtin_video_decoder_factory)
# Chromium's libc++ and libc++abi (the std::__Cr runtime: operator new, verbose
# abort, exceptions' support). Chromium adds them when it links an executable, so
# //:webrtc leaves them out. The shim's shared library needs them in the archive;
# they are namespaced __Cr and cannot clash with the host's libstdc++.
RUNTIME_TARGETS=(buildtools/third_party/libc++ buildtools/third_party/libc++abi)

usage() {
  sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  cat <<EOF

Options:
  --cpu x64|arm64     Target CPU (default x64). arm64 cross-builds on an x64 host.
  --stage STAGE       all (default), preflight, fetch, gen, build or package.
  --jobs N            ninja parallelism (default $JOBS).
  --work DIR          Work root (default $WORK).
  --resolve-latest    Print the current head of $WEBRTC_BRANCH and exit.
Environment: FAC_WEBRTC_WORK, FAC_WEBRTC_JOBS, FAC_WEBRTC_BUILD_REV,
  FAC_WEBRTC_MIN_DISK_GIB, FAC_WEBRTC_MIN_MEM_GIB, FAC_WEBRTC_PAUSE_BELOW_GIB,
  FAC_WEBRTC_RESUME_ABOVE_GIB.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cpu) CPU="$2"; shift 2 ;;
    --stage) STAGE="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --work) WORK="$2"; shift 2 ;;
    --resolve-latest) RESOLVE_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$CPU" in x64|arm64) ;; *) echo "unsupported --cpu $CPU" >&2; exit 2 ;; esac

TARGET="linux-$CPU"
DEPOT="$WORK/depot_tools"
CHECKOUT="$WORK/checkout"
SRC="$CHECKOUT/src"
OUT="$SRC/out/$TARGET"
LOGS="$WORK/logs"
ARTIFACTS="$WORK/artifacts"
mkdir -p "$WORK" "$LOGS" "$ARTIFACTS"

log() { printf '[webrtc-build %s] %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$LOGS/build-$TARGET.log" >&2; }
die() { log "ERROR: $*"; exit 1; }
mem_avail_kib() { awk '/^MemAvailable:/ {print $2}' /proc/meminfo; }
gib() { awk -v k="$1" 'BEGIN { printf "%.1f", k / 1048576 }'; }

if [[ "$RESOLVE_ONLY" == 1 ]]; then
  git ls-remote https://webrtc.googlesource.com/src "refs/$WEBRTC_BRANCH"
  exit 0
fi

# --- One heavy job at a time -------------------------------------------------
exec 9>"$WORK/.build.lock"
flock -n 9 || die "another build holds $WORK/.build.lock; run one heavy job at a time"

# --- preflight ---------------------------------------------------------------
preflight() {
  log "preflight: free -g / df -h"
  free -g | tee -a "$LOGS/build-$TARGET.log" >&2
  df -h "$WORK" | tee -a "$LOGS/build-$TARGET.log" >&2
  local avail_kib free_kib
  avail_kib="$(mem_avail_kib)"
  free_kib="$(df -Pk "$WORK" | awk 'NR==2 {print $4}')"
  if (( avail_kib < MIN_AVAIL_GIB_START * 1048576 )); then
    die "only $(gib "$avail_kib") GiB memory available, need >= $MIN_AVAIL_GIB_START"
  fi
  if (( free_kib < MIN_FREE_GIB_DISK * 1048576 )); then
    die "only $(gib "$free_kib") GiB free on the volume of $WORK, need >= $MIN_FREE_GIB_DISK"
  fi
  case "$(cd "$WORK" && pwd -P)" in
    "$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || echo /nonexistent)"*)
      die "$WORK is inside the git worktree; build output must stay outside it" ;;
  esac
  for tool in git curl python3 tar xz sha256sum flock; do
    command -v "$tool" >/dev/null || die "missing host tool: $tool"
  done
  log "preflight ok: $(gib "$avail_kib") GiB memory available, $(gib "$free_kib") GiB disk free"
}

# --- fetch: depot_tools + the pinned checkout ---------------------------------
fetch() {
  if [[ ! -d "$DEPOT/.git" ]]; then
    log "cloning depot_tools"
    git clone --quiet "$DEPOT_TOOLS_URL" "$DEPOT"
  fi
  git -C "$DEPOT" fetch --quiet origin
  git -C "$DEPOT" checkout --quiet --force "$DEPOT_TOOLS_COMMIT"
  log "depot_tools at $(git -C "$DEPOT" rev-parse HEAD)"
  # One-time bootstrap of depot_tools' own python and cipd (gn/ninja wrappers
  # need python3_bin_reldir.txt). It may complain about luci-auth (an optional
  # metrics/auth helper); the files the build needs are still created.
  if [[ ! -f "$DEPOT/python3_bin_reldir.txt" ]]; then
    log "depot_tools ensure_bootstrap"
    DEPOT_TOOLS_UPDATE=1 "$DEPOT/ensure_bootstrap" >>"$LOGS/depot-bootstrap.log" 2>&1 || true
    [[ -f "$DEPOT/python3_bin_reldir.txt" ]] || die "depot_tools bootstrap failed; see $LOGS/depot-bootstrap.log"
  fi
  export PATH="$DEPOT:$PATH"
  export DEPOT_TOOLS_UPDATE=0            # keep the pinned depot_tools; no self-update
  export GCLIENT_PY3=1
  export DEPOT_TOOLS_METRICS=0

  mkdir -p "$CHECKOUT"
  cat >"$CHECKOUT/.gclient" <<EOF
solutions = [
  {
    "name": "src",
    "url": "https://webrtc.googlesource.com/src.git",
    "deps_file": "DEPS",
    "managed": False,
    "custom_deps": {},
    "custom_vars": {},
  },
]
target_os = ["linux"]
EOF
  # Sync the exact pinned commit. --with_branch_heads makes the branch ref
  # reachable; --no-history keeps the checkout and the download small.
  log "gclient sync -> $WEBRTC_COMMIT ($WEBRTC_BRANCH)"
  (cd "$CHECKOUT" && nice -n 10 ionice -c3 gclient sync \
      --nohooks --no-history --with_branch_heads --delete_unversioned_trees \
      --revision "src@$WEBRTC_COMMIT") 2>&1 | tee -a "$LOGS/gclient-sync.log"
  local head
  head="$(git -C "$SRC" rev-parse HEAD)"
  [[ "$head" == "$WEBRTC_COMMIT" ]] || die "checkout is at $head, not the pin $WEBRTC_COMMIT"
  if [[ -n "$(git -C "$SRC" status --porcelain --untracked-files=no)" ]]; then
    die "the checkout has local modifications; libwebrtc must be built unmodified"
  fi
  log "gclient runhooks (toolchain, sysroot, gn binaries)"
  (cd "$CHECKOUT" && nice -n 10 ionice -c3 gclient runhooks) 2>&1 | tee -a "$LOGS/gclient-hooks.log"
}

use_depot() {
  export PATH="$DEPOT:$PATH"
  export DEPOT_TOOLS_UPDATE=0
  export DEPOT_TOOLS_METRICS=0
}

# --- gen -----------------------------------------------------------------------
gen() {
  use_depot
  mkdir -p "$OUT"
  sed "s/@TARGET_CPU@/$CPU/g" "$HERE/gn/linux-x64.gn" >"$OUT/args.gn"
  log "gn gen $OUT"
  (cd "$SRC" && gn gen "out/$TARGET") 2>&1 | tee -a "$LOGS/gn-gen-$TARGET.log"
  (cd "$SRC" && gn args "out/$TARGET" --list --short) >"$LOGS/gn-args-resolved-$TARGET.txt" 2>&1 || true
}

# --- build, with a watchdog ----------------------------------------------------
build() {
  use_depot
  local metrics="$LOGS/build-metrics-$TARGET.txt"
  local samples="$LOGS/build-samples-$TARGET.csv"
  : >"$samples"
  local t0 t1
  t0="$(date +%s)"
  local pause_kib=$(( PAUSE_BELOW_GIB * 1048576 ))
  local resume_kib=$(( RESUME_ABOVE_GIB * 1048576 ))

  # ninja runs in its own session so the watchdog can stop and resume exactly
  # our build and nothing else on this shared host.
  log "ninja -C out/$TARGET webrtc ${EXTRA_TARGETS[*]} ${RUNTIME_TARGETS[*]} -j $JOBS (nice 10, ionice idle)"
  (cd "$SRC" && exec setsid nice -n 10 ionice -c3 ninja -C "out/$TARGET" -j "$JOBS" webrtc "${EXTRA_TARGETS[@]}" "${RUNTIME_TARGETS[@]}") \
    >>"$LOGS/ninja-$TARGET.log" 2>&1 &
  local pid=$!
  local paused=0 pause_count=0 min_avail=999999999 peak_rss_kib=0
  while kill -0 "$pid" 2>/dev/null; do
    local avail rss
    avail="$(mem_avail_kib)"
    # Resident memory of everything in the build's session (ninja + compilers).
    rss="$(ps -e -o sid=,rss= 2>/dev/null | awk -v s="$pid" '$1 == s {t += $2} END {print t + 0}')"
    (( avail < min_avail )) && min_avail="$avail"
    (( rss > peak_rss_kib )) && peak_rss_kib="$rss"
    printf '%s,%s,%s,%s\n' "$(date +%s)" "$avail" "$rss" "$paused" >>"$samples"
    if (( paused == 0 && avail < pause_kib )); then
      log "WATCHDOG: only $(gib "$avail") GiB available (< $PAUSE_BELOW_GIB); pausing our build (session $pid)"
      kill -STOP -- "-$pid" 2>/dev/null || true
      paused=1; pause_count=$(( pause_count + 1 ))
    elif (( paused == 1 && avail > resume_kib )); then
      log "WATCHDOG: $(gib "$avail") GiB available again; resuming"
      kill -CONT -- "-$pid" 2>/dev/null || true
      paused=0
    fi
    sleep 5
  done
  local rc=0
  wait "$pid" || rc=$?
  t1="$(date +%s)"
  {
    echo "target=$TARGET jobs=$JOBS"
    echo "wall_seconds=$(( t1 - t0 ))"
    echo "peak_build_session_rss_gib=$(gib "$peak_rss_kib")"
    echo "min_mem_available_gib=$(gib "$min_avail")"
    echo "watchdog_pauses=$pause_count"
    echo "ninja_exit=$rc"
  } | tee "$metrics" >&2
  (( rc == 0 )) || die "ninja failed (exit $rc); see $LOGS/ninja-$TARGET.log"
  [[ -f "$OUT/obj/libwebrtc.a" ]] || die "ninja finished but $OUT/obj/libwebrtc.a is missing"
}

# --- package ---------------------------------------------------------------------
package() {
  use_depot
  [[ -f "$OUT/obj/libwebrtc.a" ]] || die "no libwebrtc.a; run the build stage first"
  # A thin archive stores paths to object files; it is not relocatable.
  [[ "$(head -c 8 "$OUT/obj/libwebrtc.a")" == '!<arch>' ]] || die "libwebrtc.a is a thin archive"

  local pos ver name stage_dir
  pos="$(git -C "$SRC" log -1 --format=%B | sed -n 's/^Cr-Commit-Position: .*@{#\([0-9]*\)}.*/\1/p' | head -n1)"
  [[ -n "$pos" ]] || die "no Cr-Commit-Position in the pinned commit message"
  ver="${WEBRTC_MILESTONE}.${WEBRTC_BRANCH_NUMBER}.${pos}"
  name="fac-libwebrtc-${ver}-r${BUILD_REV}-${TARGET}"
  stage_dir="$WORK/package/$name"
  rm -rf "$stage_dir"
  mkdir -p "$stage_dir/lib" "$stage_dir/include" "$stage_dir/include-libcxx" "$stage_dir/licenses"
  log "packaging $name"

  cp "$OUT/obj/libwebrtc.a" "$stage_dir/lib/libwebrtc.a"
  # Append the stock objects of EXTRA_TARGETS that //:webrtc does not contain.
  # Object files only, byte-identical to the build's output.
  local extras="$WORK/package/$name.extra-objects.txt"
  mkdir -p "$WORK/package"
  (cd "$SRC" && export LC_ALL=C
   comm -23 <(ninja -C "out/$TARGET" -t inputs "${EXTRA_TARGETS[@]}" | grep '\.o$' | sort -u) \
            <(ninja -C "out/$TARGET" -t inputs webrtc | grep '\.o$' | sort -u)
   # The libc++ runtime is a dependency of //:webrtc but not part of its archive.
   ninja -C "out/$TARGET" -t inputs "${RUNTIME_TARGETS[@]}" | grep '\.o$' | sort -u) >"$extras"
  [[ -s "$extras" ]] || die "no extra objects found"
  log "appending $(wc -l <"$extras") objects of ${EXTRA_TARGETS[*]} ${RUNTIME_TARGETS[*]} to libwebrtc.a"
  (cd "$OUT" && xargs -a "$extras" "$SRC/third_party/llvm-build/Release+Asserts/bin/llvm-ar" qs "$stage_dir/lib/libwebrtc.a")
  [[ "$(head -c 8 "$stage_dir/lib/libwebrtc.a")" == '!<arch>' ]] || die "merged libwebrtc.a is not a fat archive"

  # Public headers: every .h/.inc under the directories the native API pulls in.
  (cd "$SRC" && find api audio call common_audio common_video logging media modules \
      p2p pc rtc_base system_wrappers video \
      third_party/abseil-cpp/absl third_party/libyuv/include \
      third_party/boringssl/src/include \
      \( -name '*.h' -o -name '*.inc' \) -print0 \
    | tar --null -T - -cf -) | tar -x -C "$stage_dir/include"
  # The few generated headers that the public headers include.
  if [[ -d "$OUT/gen" ]]; then
    (cd "$OUT/gen" && find . \( -name '*.h' -o -name '*.inc' \) -print0 \
      | tar --null -T - -cf -) | tar -x -C "$stage_dir/include"
  fi

  # libc++ headers: the archive is std::__Cr; the shim must compile against these.
  cp -r "$SRC/third_party/libc++/src/include/." "$stage_dir/include-libcxx/"
  cp -r "$SRC/third_party/libc++abi/src/include/." "$stage_dir/include-libcxx/" 2>/dev/null || true
  cp "$SRC"/buildtools/third_party/libc++/__config_site "$stage_dir/include-libcxx/"
  for f in "$SRC"/buildtools/third_party/libc++/__assertion_handler; do
    [[ -f "$f" ]] && cp "$f" "$stage_dir/include-libcxx/"
  done

  # Compile flags the shim must reuse (defines, libc++ include path, standard).
  {
    echo "# gn desc of //pc:peer_connection ($TARGET), all inherited values. Reuse the defines and the"
    echo "# libc++ include order (ABI-relevant: _LIBCPP_* and WEBRTC_* defines) when compiling the fac_rtc shim against this archive."
    for what in defines cflags_cc include_dirs; do
      echo "$what"
      (cd "$SRC" && gn desc "out/$TARGET" //pc:peer_connection "$what" --all) 2>&1 | sed 's/^/  /'
    done
  } >"$stage_dir/shim-compile-flags.txt"

  cp "$OUT/args.gn" "$stage_dir/args.gn"
  [[ -f "$SRC/LICENSE" ]] && cp "$SRC/LICENSE" "$stage_dir/licenses/WEBRTC-LICENSE"
  [[ -f "$SRC/PATENTS" ]] && cp "$SRC/PATENTS" "$stage_dir/licenses/WEBRTC-PATENTS"
  [[ -f "$SRC/third_party/libc++/src/LICENSE.TXT" ]] && cp "$SRC/third_party/libc++/src/LICENSE.TXT" "$stage_dir/licenses/LIBCXX-LICENSE.TXT"
  [[ -f "$SRC/third_party/boringssl/src/LICENSE" ]] && cp "$SRC/third_party/boringssl/src/LICENSE" "$stage_dir/licenses/BORINGSSL-LICENSE"
  [[ -f "$SRC/third_party/opus/src/COPYING" ]] && cp "$SRC/third_party/opus/src/COPYING" "$stage_dir/licenses/OPUS-COPYING"
  [[ -f "$SRC/third_party/libvpx/source/libvpx/LICENSE" ]] && cp "$SRC/third_party/libvpx/source/libvpx/LICENSE" "$stage_dir/licenses/LIBVPX-LICENSE"
  [[ -f "$SRC/third_party/libyuv/LICENSE" ]] && cp "$SRC/third_party/libyuv/LICENSE" "$stage_dir/licenses/LIBYUV-LICENSE"
  [[ -f "$SRC/third_party/abseil-cpp/LICENSE" ]] && cp "$SRC/third_party/abseil-cpp/LICENSE" "$stage_dir/licenses/ABSEIL-LICENSE"

  local clang_ver
  clang_ver="$("$SRC/third_party/llvm-build/Release+Asserts/bin/clang" --version 2>/dev/null | head -n1 || echo unknown)"
  cat >"$stage_dir/BUILD_INFO.txt" <<EOF
name=$name
libwebrtc_branch=$WEBRTC_BRANCH
libwebrtc_commit=$WEBRTC_COMMIT
libwebrtc_commit_position=refs/branch-heads/${WEBRTC_BRANCH_NUMBER}@{#$pos}
milestone=$WEBRTC_MILESTONE
fac_build_revision=$BUILD_REV
target=$TARGET
patches_applied=none
depot_tools_commit=$DEPOT_TOOLS_COMMIT
toolchain=$clang_ver
libcxx=chromium (std::__Cr ABI), headers in include-libcxx/
EOF

  local tarball="$ARTIFACTS/$name.tar.xz" mtime
  mtime="$(git -C "$SRC" log -1 --format=%ct)"
  log "tar + xz -> $tarball"
  tar --sort=name --mtime="@$mtime" --owner=0 --group=0 --numeric-owner \
      -C "$WORK/package" -cf - "$name" | nice -n 10 xz -T1 -6 >"$tarball"
  local sha size
  sha="$(sha256sum "$tarball" | awk '{print $1}')"
  size="$(stat -c %s "$tarball")"
  (cd "$ARTIFACTS" && sha256sum "$name.tar.xz" >"$name.tar.xz.sha256")
  cat >"$ARTIFACTS/$name.manifest.json" <<EOF
{
  "name": "$name",
  "file": "$name.tar.xz",
  "sha256": "$sha",
  "size_bytes": $size,
  "libwebrtc_branch": "$WEBRTC_BRANCH",
  "libwebrtc_commit": "$WEBRTC_COMMIT",
  "milestone": "$WEBRTC_MILESTONE",
  "target": "$TARGET",
  "patches_applied": "none",
  "depot_tools_commit": "$DEPOT_TOOLS_COMMIT",
  "fac_build_revision": $BUILD_REV,
  "built_utc": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF
  log "artifact: $tarball"
  log "sha256:   $sha"
  log "size:     $size bytes"
}

# --- run ---------------------------------------------------------------------------
case "$STAGE" in
  all) preflight; fetch; gen; build; package ;;
  preflight) preflight ;;
  fetch) preflight; fetch ;;
  gen) gen ;;
  build) preflight; build ;;
  package) package ;;
  *) die "unknown stage $STAGE" ;;
esac
log "done ($STAGE)"
