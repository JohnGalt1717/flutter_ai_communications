#!/usr/bin/env bash
# Own-host build of UNMODIFIED Google libwebrtc for Linux (A6a, ADR-0036).
#
#   tool/webrtc_build/build_linux.sh [--stage STAGE] [--jobs N] ...
#
# Fetches depot_tools, syncs the pinned commit of branch-heads/7871 (m150),
# writes gn/linux-x64.gn as args.gn, builds libwebrtc.a with Chromium's own
# clang and libc++, and packages a versioned tarball with the public headers,
# the libc++ headers, licences, build info, and a sha256 manifest.
#
# Rules this script keeps (ADR-0036, F21):
#   * gn args only. No patch is ever applied to the checkout.
#   * No cloud or paid runner. It runs on the machine you start it on.
#   * One heavy job at a time (a host-wide lock), niced, with a memory watchdog.
#   * Build output lives outside the git worktree (default /repos/webrtc-build).
#
# See README.md for usage, sizes and the runtime.
set -euo pipefail
export LC_ALL=C        # one sort order everywhere (object lists, tar)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=pin.env
source "$HERE/pin.env"

fatal() { printf '[webrtc-build] ERROR: %s\n' "$*" >&2; exit 1; }

# --- Configuration (all overridable from the environment) -------------------
WORK="${FAC_WEBRTC_WORK:-/repos/webrtc-build}"
CPU="x64"
STAGE="all"                       # all | preflight | fetch | gen | build | package
JOBS="${FAC_WEBRTC_JOBS:-10}"     # ninja parallelism; this host is shared
BUILD_REV="${FAC_WEBRTC_BUILD_REV:-2}"   # bump when gn args or packaging change at the same commit
MIN_FREE_GIB_DISK="${FAC_WEBRTC_MIN_DISK_GIB:-25}"
MIN_AVAIL_GIB_START="${FAC_WEBRTC_MIN_MEM_GIB:-16}"
PAUSE_BELOW_GIB="${FAC_WEBRTC_PAUSE_BELOW_GIB:-8}"    # stop our build's session under this
RESUME_ABOVE_GIB="${FAC_WEBRTC_RESUME_ABOVE_GIB:-11}" # continue it above this
# One heavy job at a time on the whole host, whatever the work dir.
LOCK_FILE="${FAC_WEBRTC_LOCK:-/tmp/fac-webrtc-build.lock}"
RESOLVE_ONLY=0

# The //:webrtc target does not link the builtin video encoder/decoder factories
# (CreateBuiltinVideoEncoderFactory / ...DecoderFactory) on m150, and FAC needs
# them for VP8/VP9 in phase B. They are stock gn targets of the same checkout;
# their objects are appended to libwebrtc.a at package time. No patch, no new
# gn target. Only objects of these gn targets are appended (never test/ or
# fake_* objects).
EXTRA_TARGETS=(api/video_codecs:builtin_video_encoder_factory api/video_codecs:builtin_video_decoder_factory)
EXTRA_OBJECT_ALLOW='^obj/(api/video_codecs/(builtin_video_(en|de)coder_factory|rtc_software_fallback_wrappers)|media/(rtc_internal_video_codecs|rtc_simulcast_encoder_adapter))/'
EXTRA_OBJECT_DENY='(^obj/test/|/fake_)'
# Chromium's libc++ and libc++abi. Chromium adds them when it links an
# executable, so //:webrtc leaves them out; the shim's shared library needs them
# in the archive. Only libc++'s C++ symbols are namespaced (std::__Cr). The
# libc++abi runtime is NOT: __cxa_*, __gxx_personality_v0, _Znwm/_ZdlPv
# (operator new/delete) and the std::exception typeinfo keep their global names
# and would interpose libstdc++'s. Phase 2 must link fac_rtc with -nostdlib++
# and --exclude-libs,ALL and never link libstdc++ into it.
RUNTIME_TARGETS=(buildtools/third_party/libc++ buildtools/third_party/libc++abi)

usage() {
  sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  cat <<EOF

Options:
  --cpu x64           Target CPU. Only x64 is supported (arm64 was never built or tested).
  --stage STAGE       all (default), preflight, fetch, gen, build or package.
  --jobs N            ninja parallelism (default $JOBS).
  --work DIR          Work root (default $WORK). Must be outside the git worktree.
  --resolve-latest    Print the current head of $WEBRTC_BRANCH and exit.
Environment: FAC_WEBRTC_WORK, FAC_WEBRTC_JOBS, FAC_WEBRTC_BUILD_REV, FAC_WEBRTC_LOCK,
  FAC_WEBRTC_MIN_DISK_GIB, FAC_WEBRTC_MIN_MEM_GIB, FAC_WEBRTC_PAUSE_BELOW_GIB,
  FAC_WEBRTC_RESUME_ABOVE_GIB (all numbers are plain integers, no leading zeros, at most 6 digits).
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cpu) CPU="${2:?--cpu needs a value}"; shift 2 ;;
    --stage) STAGE="${2:?--stage needs a value}"; shift 2 ;;
    --jobs) JOBS="${2:?--jobs needs a value}"; shift 2 ;;
    --work) WORK="${2:?--work needs a value}"; shift 2 ;;
    --resolve-latest) RESOLVE_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# --- Validate input before anything touches the disk -------------------------
for v in JOBS BUILD_REV MIN_FREE_GIB_DISK MIN_AVAIL_GIB_START PAUSE_BELOW_GIB RESUME_ABOVE_GIB; do
  # No leading zeros (bash would read 010 as octal and 08 as an error) and at most
  # six digits (no arithmetic overflow, valid JSON).
  [[ "${!v}" =~ ^(0|[1-9][0-9]{0,5})$ ]] || fatal "$v must be a plain non-negative integer of at most six digits, no leading zeros, got '${!v}'"
done
(( JOBS >= 1 )) || fatal "JOBS must be at least 1"
(( RESUME_ABOVE_GIB > PAUSE_BELOW_GIB )) || fatal "RESUME_ABOVE_GIB must be greater than PAUSE_BELOW_GIB"
[[ "$CPU" == x64 ]] || fatal "--cpu $CPU is not supported: .gclient sets no target_cpu and arm64 was never built or tested. Only x64 works."
case "$STAGE" in all|preflight|fetch|gen|build|package) ;; *) fatal "unknown stage $STAGE" ;; esac

if [[ "$RESOLVE_ONLY" == 1 ]]; then
  git ls-remote https://webrtc.googlesource.com/src "refs/$WEBRTC_BRANCH"
  exit 0
fi

# Build output must never land in the git worktree. Checked for every stage,
# before the first mkdir and before the lock.
WORK="$(realpath -m -- "$WORK")"
REPO_TOP="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -n "$REPO_TOP" ]]; then
  case "$WORK/" in
    "$REPO_TOP"/*) fatal "$WORK is inside the git worktree $REPO_TOP; build output must stay outside it" ;;
  esac
fi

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

# --- One heavy job at a time, host-wide ----------------------------------------
# The lock file is created once (mode 0666, never overwritten, never through a
# symlink) and then only ever opened READ-ONLY: flock works on a read-only fd, and
# on a host with fs.protected_regular=2 a second user may not open another user's
# file in a sticky directory for writing or creating, but may read it. fd 9 stays
# open in the children we start (gclient, ninja): the lock is held for as long as
# a heavy process of this build lives, even if this script is killed with SIGKILL.
[[ ! -L "$LOCK_FILE" ]] || die "$LOCK_FILE is a symlink; refusing to use it as the build lock (set FAC_WEBRTC_LOCK)"
if [[ ! -e "$LOCK_FILE" ]]; then
  # set -C (noclobber) makes this an O_EXCL create: it cannot follow a symlink
  # planted in the meantime. A lost race with another creator is fine.
  ( umask 000; set -C; : >"$LOCK_FILE" ) 2>/dev/null || true
fi
[[ -f "$LOCK_FILE" && ! -L "$LOCK_FILE" ]] || die "$LOCK_FILE is not a regular file; set FAC_WEBRTC_LOCK to a path you can create"
if ! { exec 9<"$LOCK_FILE"; } 2>/dev/null; then
  die "cannot open the build lock $LOCK_FILE for reading (owner $(stat -c %U "$LOCK_FILE" 2>/dev/null), mode $(stat -c %a "$LOCK_FILE" 2>/dev/null)); set FAC_WEBRTC_LOCK to a path you can read"
fi
flock -n 9 || die "another build holds $LOCK_FILE; run one heavy job at a time"

# --- Our own build session (ninja + compilers), and cleanup -----------------------
NINJA_SID=""
session_signal() { # SIGNAL: signal exactly our build's session, never by name
  [[ -n "$NINJA_SID" && "$NINJA_SID" -gt 1 ]] || return 0
  pkill "-$1" -s "$NINJA_SID" 2>/dev/null || true
}
cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  if [[ -n "$NINJA_SID" ]]; then
    log "cleanup: stopping the build session $NINJA_SID (exit $rc)"
    session_signal CONT       # a stopped process cannot handle TERM
    session_signal TERM
    for _ in $(seq 1 30); do pgrep -s "$NINJA_SID" >/dev/null 2>&1 || break; sleep 1; done
    session_signal KILL
    NINJA_SID=""
    rm -f "$WORK/.ninja.sid"
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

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
  local tool
  for tool in git curl python3 tar xz sha256sum flock pkill pgrep realpath; do
    command -v "$tool" >/dev/null || die "missing host tool: $tool"
  done
  log "preflight ok: $(gib "$avail_kib") GiB memory available, $(gib "$free_kib") GiB disk free"
}

use_depot() {
  export PATH="$DEPOT:$PATH"
  export DEPOT_TOOLS_UPDATE=0            # keep the pinned depot_tools; no self-update
  export DEPOT_TOOLS_METRICS=0
  export GCLIENT_PY3=1
}

# The checkout is the pin: HEAD of src, and every git dependency clean and at its
# DEPS revision. Limits, stated plainly:
#   * untracked files inside a dependency are not detected (--untracked-files=no:
#     gclient leaves build products and generated files there);
#   * GCS and CIPD dependencies (clang, the sysroot, gn, ...) are verified by the
#     download tools when fetched, not re-checked here: `gclient revinfo -a` only
#     repeats the DEPS entry for a GCS dependency and resolves the instance id of a
#     CIPD one. It is recorded in the archive, not compared.
ACTUAL_HEAD=""
verify_checkout() {
  use_depot
  [[ -d "$SRC/.git" || -f "$SRC/.git" ]] || die "no checkout at $SRC; run the fetch stage first"
  ACTUAL_HEAD="$(git -C "$SRC" rev-parse HEAD)"
  [[ "$ACTUAL_HEAD" == "$WEBRTC_COMMIT" ]] || die "checkout is at $ACTUAL_HEAD, not the pin $WEBRTC_COMMIT"
  local dirty
  dirty="$(cd "$CHECKOUT" && gclient recurse --no-progress -j4 git status --porcelain --untracked-files=no 2>&1 \
             | grep -vE '^(________|Skipped missing)' | grep -v '^[[:space:]]*$' || true)"
  [[ -z "$dirty" ]] || die "a checkout (src or a dependency) is modified or unreadable; libwebrtc must be built unmodified:
$dirty"
  # Every git dependency sits at the revision DEPS names (src itself differs by form).
  local want got
  # (cipd and gcs dependencies print differently in revinfo -a: the resolved
  # instance ids; they are shipped in gclient-revinfo.txt, not compared here.)
  want="$(cd "$CHECKOUT" && gclient revinfo 2>/dev/null | grep 'googlesource.com/' | grep -v '^src: ' | sort)"
  got="$(cd "$CHECKOUT" && gclient revinfo -a 2>/dev/null | grep 'googlesource.com/' | grep -v '^src: ' | sort)"
  [[ -n "$want" ]] || die "gclient revinfo listed no git dependencies"
  [[ "$want" == "$got" ]] || die "a dependency is not at the revision DEPS names; run the fetch stage"
  log "checkout verified: src at $ACTUAL_HEAD, all dependencies clean and at their DEPS revisions"
}

# --- fetch: depot_tools + the pinned checkout ---------------------------------
fetch() {
  if [[ ! -d "$DEPOT/.git" ]]; then
    log "cloning depot_tools"
    git clone --quiet "$DEPOT_TOOLS_URL" "$DEPOT"
  fi
  git -C "$DEPOT" fetch --quiet origin
  git -C "$DEPOT" checkout --quiet --force "$DEPOT_TOOLS_COMMIT"
  [[ "$(git -C "$DEPOT" rev-parse HEAD)" == "$DEPOT_TOOLS_COMMIT" ]] || die "depot_tools is not at the pin $DEPOT_TOOLS_COMMIT"
  log "depot_tools at $DEPOT_TOOLS_COMMIT"
  use_depot
  # One-time bootstrap of depot_tools' own python and cipd; gn and ninja wrappers
  # need python3_bin_reldir.txt. It exits 0 and may print a harmless luci-auth
  # traceback (an optional auth helper); a real failure stops the script.
  if [[ ! -f "$DEPOT/python3_bin_reldir.txt" ]]; then
    log "depot_tools ensure_bootstrap"
    "$DEPOT/ensure_bootstrap" >>"$LOGS/depot-bootstrap.log" 2>&1 \
      || die "depot_tools bootstrap failed; see $LOGS/depot-bootstrap.log"
    [[ -f "$DEPOT/python3_bin_reldir.txt" ]] || die "depot_tools bootstrap left no python3_bin_reldir.txt; see $LOGS/depot-bootstrap.log"
  fi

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
  verify_checkout
  log "gclient runhooks (toolchain, sysroot, gn binaries; see README for what they download)"
  (cd "$CHECKOUT" && nice -n 10 ionice -c3 gclient runhooks) 2>&1 | tee -a "$LOGS/gclient-hooks.log"
}

# --- gen -----------------------------------------------------------------------
gen() {
  use_depot
  [[ -d "$SRC" ]] || die "no checkout at $SRC; run the fetch stage first"
  mkdir -p "$OUT"
  sed "s/@TARGET_CPU@/$CPU/g" "$HERE/gn/linux-x64.gn" >"$OUT/args.gn"
  log "gn gen $OUT"
  (cd "$SRC" && gn gen "out/$TARGET") 2>&1 | tee -a "$LOGS/gn-gen-$TARGET.log"
  (cd "$SRC" && gn args "out/$TARGET" --list --short) >"$LOGS/gn-args-resolved-$TARGET.txt" 2>&1 \
    || log "warning: could not list the resolved gn args"
}

# --- build, with a watchdog ----------------------------------------------------
build() {
  use_depot
  verify_checkout
  [[ -f "$OUT/args.gn" ]] || die "no $OUT/args.gn; run the gen stage first"
  diff -q <(sed "s/@TARGET_CPU@/$CPU/g" "$HERE/gn/linux-x64.gn") "$OUT/args.gn" >/dev/null \
    || die "$OUT/args.gn differs from gn/linux-x64.gn; run the gen stage first"
  local metrics="$LOGS/build-metrics-$TARGET.txt"
  local samples="$LOGS/build-samples-$TARGET.csv"
  : >"$samples"
  local t0 t1
  t0="$(date +%s)"
  local pause_kib=$(( PAUSE_BELOW_GIB * 1048576 ))
  local resume_kib=$(( RESUME_ABOVE_GIB * 1048576 ))

  # ninja runs in its own session. ninja puts every compiler in its own process
  # GROUP, so a group signal would reach ninja alone; the watchdog and the
  # cleanup trap therefore signal the whole SESSION (pkill -s), which is exactly
  # our build and nothing else on this shared host.
  log "ninja -C out/$TARGET webrtc ${EXTRA_TARGETS[*]} ${RUNTIME_TARGETS[*]} -j $JOBS (nice 10, ionice idle)"
  # The wrapper shell records its own pid, which setsid makes the session id
  # whether setsid exec'd in place or forked (job control), then execs ninja.
  # setsid -w keeps $pid alive for as long as ninja runs in both cases.
  rm -f "$WORK/.ninja.sid"
  # shellcheck disable=SC2016  # the single-quoted script is expanded by the inner bash
  (cd "$SRC" && exec setsid -w bash -c 'echo "$$" >"$1"; shift; exec "$@"' _ "$WORK/.ninja.sid" \
      nice -n 10 ionice -c3 ninja -C "out/$TARGET" -j "$JOBS" webrtc "${EXTRA_TARGETS[@]}" "${RUNTIME_TARGETS[@]}") \
    >>"$LOGS/ninja-$TARGET.log" 2>&1 &
  local pid=$! sid=""
  for _ in $(seq 1 50); do
    [[ -s "$WORK/.ninja.sid" ]] && { sid="$(<"$WORK/.ninja.sid")"; break; }
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  if ! [[ "$sid" =~ ^[1-9][0-9]*$ ]] || [[ "$(ps -o sid= -p "$sid" 2>/dev/null | tr -d ' ')" != "$sid" ]]; then
    # Stop whatever setsid started (by the pid we know; the session if we learned it).
    [[ "$sid" =~ ^[1-9][0-9]*$ ]] && pkill -TERM -s "$sid" 2>/dev/null
    kill -TERM "$pid" 2>/dev/null || true
    rm -f "$WORK/.ninja.sid"
    die "the build did not start as its own session leader; refusing to run without session control"
  fi
  NINJA_SID="$sid"
  local paused=0 pause_count=0 min_avail=999999999 peak_rss_kib=0
  while kill -0 "$pid" 2>/dev/null; do
    local avail rss
    avail="$(mem_avail_kib)"
    # Resident memory of everything in the build's session (ninja + compilers).
    rss="$(ps -e -o sid=,rss= 2>/dev/null | awk -v s="$NINJA_SID" '$1 == s {t += $2} END {print t + 0}')"
    (( avail < min_avail )) && min_avail="$avail"
    (( rss > peak_rss_kib )) && peak_rss_kib="$rss"
    printf '%s,%s,%s,%s\n' "$(date +%s)" "$avail" "$rss" "$paused" >>"$samples"
    if (( paused == 0 && avail < pause_kib )); then
      log "WATCHDOG: only $(gib "$avail") GiB available (< $PAUSE_BELOW_GIB); stopping our build session $NINJA_SID"
      session_signal STOP
      paused=1; pause_count=$(( pause_count + 1 ))
    elif (( paused == 1 && avail > resume_kib )); then
      log "WATCHDOG: $(gib "$avail") GiB available again; continuing our build session"
      session_signal CONT
      paused=0
    fi
    sleep 5
  done
  local rc=0
  wait "$pid" || rc=$?
  NINJA_SID=""
  rm -f "$WORK/.ninja.sid"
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
  verify_checkout
  [[ -f "$OUT/obj/libwebrtc.a" ]] || die "no libwebrtc.a; run the build stage first"
  diff -q <(sed "s/@TARGET_CPU@/$CPU/g" "$HERE/gn/linux-x64.gn") "$OUT/args.gn" >/dev/null \
    || die "$OUT/args.gn differs from gn/linux-x64.gn: the build is not what the archive would claim"
  # The build output must be current for this checkout and these args: after a pin
  # bump, a fetch without a build would otherwise package an old libwebrtc.a under
  # the new commit's name. A dry run must have nothing to do.
  local dry
  dry="$(cd "$SRC" && ninja -C "out/$TARGET" -n webrtc "${EXTRA_TARGETS[@]}" "${RUNTIME_TARGETS[@]}" 2>&1 | tail -n 1)"
  [[ "$dry" == "ninja: no work to do." ]] \
    || die "the build is not up to date for this checkout (ninja -n says: $dry); run the build stage first"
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

  # --- libwebrtc.a: //:webrtc plus stock objects of the extra targets ---
  cp "$OUT/obj/libwebrtc.a" "$stage_dir/lib/libwebrtc.a"
  local extras="$stage_dir/extra-objects.txt" excluded="$WORK/package/$name.excluded-objects.txt"
  # Objects of the extra targets that //:webrtc does not already contain.
  local missing_objs
  missing_objs="$(cd "$SRC" &&
    comm -23 <(ninja -C "out/$TARGET" -t inputs "${EXTRA_TARGETS[@]}" | grep '\.o$' | sort -u) \
             <(ninja -C "out/$TARGET" -t inputs webrtc | grep '\.o$' | sort -u))"
  {
    echo "# Objects appended to lib/libwebrtc.a (paths relative to out/$TARGET). Stock build outputs, unmodified."
    echo "# Video factories: objects of ${EXTRA_TARGETS[*]} that //:webrtc does not contain."
    grep -E "$EXTRA_OBJECT_ALLOW" <<<"$missing_objs" | grep -vE "$EXTRA_OBJECT_DENY" || true
    echo "# libc++ and libc++abi runtime: all objects of ${RUNTIME_TARGETS[*]}."
    (cd "$SRC" && ninja -C "out/$TARGET" -t inputs "${RUNTIME_TARGETS[@]}" | grep '\.o$' | sort -u)
  } >"$extras"
  { grep -vE "$EXTRA_OBJECT_ALLOW" <<<"$missing_objs" || true
    grep -E "$EXTRA_OBJECT_DENY" <<<"$missing_objs" || true; } | sort -u >"$excluded"
  local n_video n_runtime
  n_video="$(awk '/^# libc\+\+ and libc\+\+abi/ {exit} !/^#/ {n++} END {print n + 0}' "$extras")"
  n_runtime="$(awk '/^# libc\+\+ and libc\+\+abi/ {on=1; next} on && !/^#/ {n++} END {print n + 0}' "$extras")"
  (( n_video > 0 && n_runtime > 0 )) || die "no extra objects found (video $n_video, runtime $n_runtime)"
  log "appending $n_video video-factory objects and $n_runtime libc++/libc++abi runtime objects; excluded (not shipped): $(tr '\n' ' ' <"$excluded")"
  (cd "$OUT" && grep -v '^#' "$extras" | xargs "$SRC/third_party/llvm-build/Release+Asserts/bin/llvm-ar" qs "$stage_dir/lib/libwebrtc.a")
  [[ "$(head -c 8 "$stage_dir/lib/libwebrtc.a")" == '!<arch>' ]] || die "merged libwebrtc.a is not a fat archive"

  # --- Public headers: every .h/.inc under the directories the native API pulls in. ---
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

  # --- libc++ headers: the archive is std::__Cr; the shim must compile against these. ---
  cp -r "$SRC/third_party/libc++/src/include/." "$stage_dir/include-libcxx/"
  cp -r "$SRC/third_party/libc++abi/src/include/." "$stage_dir/include-libcxx/"
  cp "$SRC/buildtools/third_party/libc++/__config_site" "$stage_dir/include-libcxx/"
  [[ -f "$SRC/buildtools/third_party/libc++/__assertion_handler" ]] \
    && cp "$SRC/buildtools/third_party/libc++/__assertion_handler" "$stage_dir/include-libcxx/"

  # --- Compile flags the shim must reuse (defines, libc++ include path, standard). ---
  {
    echo "# gn desc of //pc:peer_connection ($TARGET), all inherited values. Reuse the defines and the"
    echo "# libc++ include order (ABI-relevant: _LIBCPP_* and WEBRTC_* defines) when compiling the fac_rtc shim against this archive."
    local what
    for what in defines cflags_cc include_dirs; do
      echo "$what"
      (cd "$SRC" && gn desc "out/$TARGET" //pc:peer_connection "$what" --all) 2>&1 | sed 's/^/  /'
    done
  } >"$stage_dir/shim-compile-flags.txt"

  cp "$OUT/args.gn" "$stage_dir/args.gn"
  (cd "$CHECKOUT" && gclient revinfo -a) >"$stage_dir/gclient-revinfo.txt" 2>/dev/null
  [[ -s "$stage_dir/gclient-revinfo.txt" ]] || die "gclient revinfo produced nothing"

  # --- Licences: upstream's generator over the targets that make up the archive. ---
  local lic_targets=(//:webrtc)
  local t
  for t in "${EXTRA_TARGETS[@]}" "${RUNTIME_TARGETS[@]}"; do lic_targets+=("//$t"); done
  local lic_args=()
  for t in "${lic_targets[@]}"; do lic_args+=(--target "$t"); done
  (cd "$SRC" && python3 tools_webrtc/libs/generate_licenses.py "${lic_args[@]}" "$stage_dir/licenses" "out/$TARGET") \
    >"$LOGS/licenses-$TARGET.log" 2>&1 || die "licence generation failed; see $LOGS/licenses-$TARGET.log"
  [[ -s "$stage_dir/licenses/LICENSE.md" ]] || die "no licences/LICENSE.md was generated"
  cp "$SRC/PATENTS" "$stage_dir/licenses/WEBRTC-PATENTS"
  # Every third-party directory that contributes an object to the archive has a section.
  local libs lib missing="" n_libs=0
  libs="$(cd "$SRC" && ninja -C "out/$TARGET" -t inputs webrtc "${EXTRA_TARGETS[@]}" "${RUNTIME_TARGETS[@]}" \
            | grep '\.o$' | sed -nE 's#^obj/(.*/)?third_party/([^/]+)/.*#\2#p' | sort -u)" \
    || die "could not list the objects of the archive (ninja -t inputs failed)"
  while IFS= read -r lib; do
    [[ -n "$lib" ]] || continue
    n_libs=$(( n_libs + 1 ))
    grep -qxF "# $lib" "$stage_dir/licenses/LICENSE.md" || missing="$missing $lib"
  done <<<"$libs"
  (( n_libs >= 10 )) || die "found only $n_libs third-party libraries among the archive's objects (expected 20 or so); refusing to trust the licence check"
  [[ -z "$missing" ]] || die "no licence section for third-party libraries with objects in the archive:$missing"
  log "licences: $n_libs third-party libraries with objects in the archive, all have a section"
  grep -E '^# ' "$stage_dir/licenses/LICENSE.md" | sed 's/^# //' | sort -u >"$stage_dir/licenses/LIBRARIES.txt"

  local clang_ver tar_ver xz_ver extras_sha
  clang_ver="$("$SRC/third_party/llvm-build/Release+Asserts/bin/clang" --version 2>/dev/null | head -n1 || echo unknown)"
  tar_ver="$(tar --version | head -n1)"
  xz_ver="$(xz --version | head -n1)"
  extras_sha="$(sha256sum "$extras" | awk '{print $1}')"
  cat >"$stage_dir/BUILD_INFO.txt" <<EOF
name=$name
libwebrtc_branch=$WEBRTC_BRANCH
libwebrtc_commit=$ACTUAL_HEAD
libwebrtc_commit_pin=$WEBRTC_COMMIT
libwebrtc_commit_position=refs/branch-heads/${WEBRTC_BRANCH_NUMBER}@{#$pos}
milestone=$WEBRTC_MILESTONE
fac_build_revision=$BUILD_REV
target=$TARGET
patches_applied=none
depot_tools_commit=$DEPOT_TOOLS_COMMIT
dependency_revisions=gclient-revinfo.txt
toolchain=$clang_ver
libcxx=chromium (std::__Cr ABI), headers in include-libcxx/
extra_objects=extra-objects.txt ($n_video video-factory objects, $n_runtime libc++/libc++abi runtime objects), sha256 $extras_sha
packaged_with_tar=$tar_ver
packaged_with_xz=$xz_ver
EOF

  # --- Deterministic tarball: modes, order, owner, mtime and compression are fixed, ---
  # --- so the sha256 does not depend on the umask or the user.                      ---
  local tarball="$ARTIFACTS/$name.tar.xz" mtime
  mtime="$(git -C "$SRC" log -1 --format=%ct)"
  log "tar + xz -> $tarball"
  tar --format=gnu --sort=name --mtime="@$mtime" --owner=0 --group=0 --numeric-owner \
      --mode='a+rX,u+w,go-w' -C "$WORK/package" -cf - "$name" | nice -n 10 xz -T1 -6 >"$tarball"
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
  "libwebrtc_commit": "$ACTUAL_HEAD",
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
esac
log "done ($STAGE)"
