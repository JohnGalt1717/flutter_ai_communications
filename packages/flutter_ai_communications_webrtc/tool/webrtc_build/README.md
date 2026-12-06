# Own-host libwebrtc build (A6a, ADR-0036)

Builds **unmodified** Google libwebrtc from `branch-heads/7871` (Chrome m150, the milestone of the webrtc-sdk binaries on iOS, macOS and Android) for the Windows and Linux Media plane. The `fac_rtc` shim (A6b) links the resulting archive; the Native Assets hook (phase 2) downloads it by sha256.

Rules (F21): `gn` arguments only, **no patch**, nothing third-party in what ships (the crow-misia archive is development-only), no cloud or paid runner. Build on your own host.

## Files

| File | What |
| --- | --- |
| `pin.env` | The pinned inputs: libwebrtc commit on `branch-heads/7871`, depot_tools commit. Change only on a milestone bump. |
| `gn/linux-x64.gn` | The gn args for Linux, each with the reason it is set. `@TARGET_CPU@` is `x64` or `arm64`. |
| `build_linux.sh` | Fetch, sync, gen, build, package. |
| `check_archive.sh` | Verifies an archive: sha256, layout, headers, `nm` symbols, and a link-and-run probe (`check/factory_probe.cc`). |
| `gn/windows-x64.gn`, `build_windows.ps1` | **Stubs** for JamieAIWindows. Never run. See the header of the script. |

## Usage (Linux)

```sh
packages/flutter_ai_communications_webrtc/tool/webrtc_build/build_linux.sh            # everything, x64
packages/flutter_ai_communications_webrtc/tool/webrtc_build/build_linux.sh --stage build --jobs 8
packages/flutter_ai_communications_webrtc/tool/webrtc_build/check_archive.sh \
    /repos/webrtc-build/artifacts/fac-libwebrtc-m150.7871.6-r1-linux-x64.tar.xz
```

Stages: `preflight`, `fetch` (depot_tools, the pinned checkout, gclient hooks), `gen`, `build`, `package`; `all` runs them in order. Options: `--cpu x64|arm64`, `--jobs N`, `--work DIR`, `--resolve-latest` (prints the current head of the branch so a bump is a deliberate edit of `pin.env`).

Everything lives under `FAC_WEBRTC_WORK` (default `/repos/webrtc-build`), **never inside the git worktree**. Build output is never committed.

Guards the script enforces on a shared host:
- **Preflight:** at least 16 GiB of memory available and 25 GiB of disk free on the volume (`free -g` and `df -h` are printed first). Tune with `FAC_WEBRTC_MIN_MEM_GIB` and `FAC_WEBRTC_MIN_DISK_GIB`. It refuses a work dir inside the git worktree.
- **One heavy job at a time:** a `flock` on `$WORK/.build.lock`.
- **Limited load:** ninja runs `-j 10` by default under `nice -n 10 ionice -c3`.
- **Memory watchdog:** while ninja runs, if `MemAvailable` falls below 8 GiB the script sends `SIGSTOP` to the build's own session (never anyone else's process), and `SIGCONT` once 11 GiB is available again. It writes `logs/build-samples-<target>.csv` and `logs/build-metrics-<target>.txt` (wall time, peak build RSS, minimum available memory, number of pauses).

Host tools needed: `git`, `curl`, `python3`, `tar`, `xz`, `sha256sum`, `flock`. For `check_archive.sh`: `clang++` and `nm`. No `sudo`, no `install-build-deps.sh`: the compiler, linker tools and the Debian sysroot come from the checkout.

## What the archive holds

`fac-libwebrtc-m150.<branch>.<position>-r<rev>-linux-x64.tar.xz` (the position is the commit's `Cr-Commit-Position`, so `m150.7871.6` is `refs/branch-heads/7871@{#6}`; `r<rev>` is the library's build revision, bumped when the gn args change at the same commit). Deterministic tar (sorted, fixed owner and mtime), `xz -6`, single thread.

```text
fac-libwebrtc-.../
  lib/libwebrtc.a            fat static archive: the //:webrtc target plus the objects of the
                             builtin video encoder/decoder factory targets (see below)
  include/                   public headers (api, call, media, modules, p2p, pc, rtc_base,
                             system_wrappers, video, ... plus absl, libyuv, boringssl headers)
  include-libcxx/            Chromium's libc++ headers and __config_site (the std::__Cr ABI)
  shim-compile-flags.txt     the defines, C++ flags and include dirs the shim must reuse
  args.gn                    the exact gn args (the only change from Google's build)
  BUILD_INFO.txt             branch, commit, depot_tools commit, toolchain, patches_applied=none
  licenses/                  WebRTC, libc++, BoringSSL, Opus, libvpx, libyuv, abseil
```

Beside the tarball: `<name>.tar.xz.sha256` (`sha256sum -c` format) and `<name>.manifest.json`.

**The shim must compile against `include-libcxx/`** (`-nostdinc++ -isystem include-libcxx`) and with the defines in `shim-compile-flags.txt`: the archive is `std::__Cr`, and `_LIBCPP_HARDENING_MODE`, `WEBRTC_*` and `RTC_*` defines change layouts. `check_archive.sh` compiles and links a probe exactly that way (`check/factory_probe.cc` creates a `PeerConnectionFactory` with a caller-supplied `AudioDeviceModule`, the Library audio device module pattern).

Notes that matter for phase 2:
- **Builtin video factories.** On m150 `//:webrtc` does not contain `CreateBuiltinVideoEncoderFactory` and `CreateBuiltinVideoDecoderFactory` (`api/video_codecs:builtin_video_{en,de}coder_factory`). They are stock targets of the same checkout; the package step appends their 13 object files that the archive lacks. Nothing is patched or newly defined.
- **Link with lld (LLVM 19 or newer).** With `use_lld=true`, Chromium compiles every object with ELF CREL relocations, which GNU ld and gold cannot read (`unknown architecture of input file`). The phase 2 hook links `fac_rtc` with `-fuse-ld=lld` and must check that `ld.lld` exists (on Ubuntu: `sudo apt install lld`). `use_lld=false` was tried and does not build: Chromium's own host tools (`protoc`) then link with GNU ld and fail. No gn arg turns CREL off by itself, and a patch is not allowed.
- **Hidden symbols.** The archive exports libwebrtc's C++ symbols. The hook links the single `fac_rtc` shared library with `-fvisibility=hidden` and `--exclude-libs,ALL`, so only `fac_rtc_*` leaves the plugin.
- **No H.264** (decision F16): `rtc_use_h264=false`. VP8, VP9 and AV1 are software, as in a stock build.
- **No device code is opened by libwebrtc.** The archive still contains libwebrtc's platform audio device module (Pulse); the shim never creates it (`CreateAudioDeviceModule` is only called on Windows, A7).

## Numbers: Linux x64 on the Ubuntu dev host

Measured on 2026-12-05/06 on the shared Ubuntu dev host (32 cores, 60 GiB RAM, other agents and a live stack running), `-j 10` under `nice -n 10 ionice -c3`:

| What | Value |
| --- | --- |
| libwebrtc | `branch-heads/7871`, `05e02da9d17f5844e84800fa524dd1eb57d7014c` (`refs/branch-heads/7871@{#6}`, 2026-11-12) |
| depot_tools | `ffab89f3900277245e0ab25be4471d2d7b3401c6` |
| Checkout (`--no-history`, hooks run) | 15 GB (`src/.git` 37 MB); depot_tools 1.4 GB |
| Fetch (clone, sync, hooks) | about 6 min 45 s on this network |
| Clean build (3970 steps) | 208 s wall; peak resident memory of the whole build session 1.9 GiB; host minimum `MemAvailable` 14.4 GiB; no watchdog pause |
| Build output (`out/linux-x64`) | 180 MB |
| `lib/libwebrtc.a` | 50.7 MB (fat), `symbol_level=0` |
| Headers / libc++ headers | 28 MB / 16 MB |
| Archive | `fac-libwebrtc-m150.7871.6-r1-linux-x64.tar.xz`, 12,623,140 bytes |
| sha256 | `efc655dddb87315f315e142b8b00ca822fbaf3c679c02ef34db6baaba358411b` |
| Reproducible packaging | repackaging gives the identical sha256 (sorted tar, fixed mtime/owner, `xz -T1`) |

An earlier, interrupted attempt hit the watchdog once (host memory fell to 8 GiB for other reasons; our session peaked at 2.3 GiB), so the host's memory, not the build, is the limit. Expect to wait for the 16 GiB preflight on a busy host.

The probe links to `libc`, `libm` and `libgcc_s` only, and under `strace` opens no Pulse, ALSA or PipeWire file or socket.

## Bumping the milestone

1. `build_linux.sh --resolve-latest` (or the branch you move to); edit `pin.env` (`WEBRTC_BRANCH`, `WEBRTC_MILESTONE`, `WEBRTC_BRANCH_NUMBER`, `WEBRTC_COMMIT`).
2. Build and check on every target host. Review each gn arg with `gn args out/<t> --list --short`: arguments are renamed between milestones, and `gn gen` warns about an arg that no longer exists.
3. Publish the archive as a FAC release asset and update the sha256 pin in the hook.

## Publishing

This script stages the archive under `$WORK/artifacts` and never uploads. Creating the FAC release and uploading is a deliberate step by the maintainer.
