# Own-host libwebrtc build (A6a, ADR-0036)

Builds **unmodified** Google libwebrtc from `branch-heads/7871` (Chrome m150, the milestone of the webrtc-sdk binaries on iOS, macOS and Android) for the Windows and Linux Media plane. The Native Assets hook (`hook/build.dart`, A6a phase 2) downloads the published archive by sha256 and compiles and links the `fac_rtc` shim against it; A6b builds on that shim.

Rules (F21): `gn` arguments only, **no patch**, nothing third-party in what ships (the crow-misia archive is development-only), no cloud or paid runner. Build on your own host.

## Files

| File | What |
| --- | --- |
| `pin.env` | The pinned inputs: libwebrtc commit on `branch-heads/7871`, depot_tools commit. Change only on a milestone bump. |
| `gn/linux-x64.gn` | The gn args for Linux, each with the reason it is set. `@TARGET_CPU@` is `x64`. |
| `build_linux.sh` | Fetch, sync, gen, build, package. x64 only: `--cpu arm64` is refused (it was never built or tested). |
| `check_archive.sh` | Verifies an archive: sha256, layout, licences, headers, `nm` symbols, a link-and-run probe (`check/factory_probe.cc`), and the behaviour of the Library audio device module of the shim against it (`check/adm_probe.cc`). |
| `gn/windows-x64.gn`, `build_windows.ps1` | **Stubs** for JamieAIWindows. Never run. See the header of the script. |

## Usage (Linux)

```sh
packages/flutter_ai_communications_webrtc/tool/webrtc_build/build_linux.sh            # everything, x64
packages/flutter_ai_communications_webrtc/tool/webrtc_build/build_linux.sh --stage build --jobs 8
FAC_LLD=/path/to/ld.lld packages/flutter_ai_communications_webrtc/tool/webrtc_build/check_archive.sh \
    /repos/webrtc-build/artifacts/fac-libwebrtc-m150.7871.6-r2-linux-x64.tar.xz
```

Stages: `preflight`, `fetch` (depot_tools, the pinned checkout, gclient hooks), `gen`, `build`, `package`; `all` runs them in order. Options: `--jobs N`, `--work DIR`, `--resolve-latest` (prints the current head of the branch so a bump is a deliberate edit of `pin.env`). All numeric environment values must be plain integers (no leading zeros, at most six digits); anything else is refused before the first file is written.

Everything lives under `FAC_WEBRTC_WORK` (default `/repos/webrtc-build`), **never inside the git worktree** (refused for every stage before anything is created). Build output is never committed.

Guards the script enforces on a shared host:
- **Preflight:** at least 16 GiB of memory available and 25 GiB of disk free on the volume (`free -g` and `df -h` are printed first). Tune with `FAC_WEBRTC_MIN_MEM_GIB` and `FAC_WEBRTC_MIN_DISK_GIB`.
- **One heavy job at a time, host-wide:** a `flock` on `/tmp/fac-webrtc-build.lock` (`FAC_WEBRTC_LOCK`), whatever the work dir. The first run creates the file (mode 0666, create-only, never through a symlink; a symlink or a non-regular file is refused) and every run opens it **read-only**, because a second user cannot open another user's file in `/tmp` for writing on a host with `fs.protected_regular=2`, but can read it and lock it. The lock fd is inherited by gclient and ninja, so the lock is held while any heavy process of the build lives, even if the script itself is killed with SIGKILL.
- **Limited load:** ninja runs `-j 10` by default under `nice -n 10 ionice -c3`.
- **Memory watchdog:** while ninja runs, if `MemAvailable` falls below 8 GiB the script stops the build's **session** (`pkill -STOP -s <sid>`), and continues it once 11 GiB is available again. ninja puts every compiler in its own process group, so a process-group signal would stop ninja alone while the compilers kept running; the session id is the only handle that reaches all of them, and it matches nothing outside this build (never a name pattern). The build's own shell records the session id in `$WORK/.ninja.sid` while a build runs (this works whether or not `setsid` had to fork).
- **Cleanup:** on `EXIT`, `INT` or `TERM` (Ctrl-C, `kill`, a failed step) the script continues, then terminates, then (after 30 s) kills only that session, and removes the sid file; a paused build cannot be left stopped, and the lock is released. A SIGKILLed script cannot clean up: `pkill -CONT -s "$(cat $WORK/.ninja.sid)"` then `pkill -TERM -s ...`.
- **The pin is re-checked** before the build and before packaging: `src` is at exactly `WEBRTC_COMMIT`, every dependency is clean (`gclient recurse git status`) and at its DEPS revision, and `out/linux-x64/args.gn` is `gn/linux-x64.gn`. **Packaging also needs a current build:** `ninja -n` over the build targets must print `ninja: no work to do.`, so a fetch after a pin bump cannot package an old `libwebrtc.a` under the new commit. Limits: untracked files inside a dependency are not detected (`--untracked-files=no`), and GCS and CIPD dependencies (clang, the sysroot, gn) are verified by their download tools when fetched, not re-checked afterwards.
- It writes `logs/build-samples-<target>.csv` and `logs/build-metrics-<target>.txt` (wall time, peak build RSS, minimum available memory, number of pauses).

Host tools needed: `git`, `curl`, `python3`, `tar`, `xz`, `sha256sum`, `flock`, `pkill`, `pgrep`, `realpath`. For `check_archive.sh`: `clang++`, `nm`, and **`ld.lld` 19 or newer** (on `PATH`, or `FAC_LLD=/path/to/ld.lld`; the build checkout has one under `src/third_party/llvm-build/Release+Asserts/bin/`). No `sudo`, no `install-build-deps.sh`: the compiler, linker tools and the Debian sysroot come from the checkout.

The scripts pass `shellcheck` 0.11.0 with no findings (installed with `pip install shellcheck-py` in a scratch venv, no sudo).

## What the build downloads

Fetching is `gclient sync` (git dependencies at the revisions DEPS names, and the non-git dependencies below) plus `gclient runhooks`. Everything comes from Google's own hosts (`chromium.googlesource.com`, `webrtc.googlesource.com`, `commondatastorage.googleapis.com`, `chrome-infra-packages.appspot.com`). The checkout is the standard Chromium-style one, so more is downloaded than this build uses (15 GB in all). **None of these binaries is in the archive**; the archive holds only objects compiled here by the pinned clang from the pinned sources.

| Download | Used by this build | Verification |
| --- | --- | --- |
| depot_tools (git, pinned commit) | `gclient`, `gn` and `ninja` wrappers | git object hash, the commit in `pin.env` |
| depot_tools bootstrap (`ensure_bootstrap`: cpython 3 and git, CIPD) | runs the wrappers | CIPD instance id (content hash) from depot_tools' own manifests (`cipd_manifest.txt`, `bootstrap/manifest.txt`) |
| 59 git dependencies (`src/build`, `buildtools`, `third_party/*`, ...) | the sources | the commit hash in DEPS; `verify_checkout` re-checks it |
| clang and lld (`third_party/llvm-build`, GCS `chromium-browser-clang`) | compiler, `llvm-ar`, `ld.lld` for Chromium's host tools | DEPS `sha256sum` and `size_bytes`, checked by gclient |
| rust-toolchain, llvmobjdump (GCS) | present in the checkout; not used to produce the archive | DEPS `sha256sum` and `size_bytes` |
| Debian bullseye sysroots, amd64 (and i386) (`install-sysroot.py`) | headers and libc of the build | `Sha256Sum` in `build/linux/sysroot_scripts/sysroots.json`, checked by the script |
| `gn` (CIPD `gn/gn/linux-amd64`) | `gn gen` | CIPD instance id, recorded in `gclient-revinfo.txt` |
| jdk, mold, siso, reclient, pipewire, luci-go, resultdb (CIPD) | not used (`use_siso=false`, `use_reclient=false`) | CIPD instance ids, recorded in `gclient-revinfo.txt` |
| `src/resources` test data (GCS `chromium-webrtc-resources`), `test_fonts`, `instrumented_libs`, `clang-format` (GCS) | not used (`rtc_include_tests=false`) | the `.sha1` files in the tree and DEPS `sha256sum`/object names, checked by the download tools |
| vpython environment (`.vpython3`) | helper scripts such as the licence generator | CIPD instance ids |

`gclient revinfo -a` is saved into the archive as `gclient-revinfo.txt`. It is a record, not a re-verification: for git dependencies it is the revision checked out; for CIPD dependencies the resolved instance id; for GCS dependencies (clang, rust-toolchain, ...) only the DEPS entry again (name, sha256 and size are in DEPS, checked at download time).

## What the archive holds

`fac-libwebrtc-m150.<branch>.<position>-r<rev>-linux-x64.tar.xz` (the position is the commit's `Cr-Commit-Position`, so `m150.7871.6` is `refs/branch-heads/7871@{#6}`; `r<rev>` is the library's build revision, bumped when the gn args or the packaging change at the same commit; `r2` is the first revision with the packaging fixes below).

```text
fac-libwebrtc-.../
  lib/libwebrtc.a            fat static archive: the //:webrtc target plus 73 appended objects
                             (7 builtin video factory objects, 66 libc++ and libc++abi runtime objects)
  extra-objects.txt          the exact list of appended objects
  include/                   public headers (api, call, media, modules, p2p, pc, rtc_base,
                             system_wrappers, video, ... plus absl, libyuv, boringssl headers)
  include-libcxx/            Chromium's libc++ and libc++abi headers and __config_site (std::__Cr)
  shim-compile-flags.txt     the defines, C++ flags and include dirs the shim must reuse
  args.gn                    the exact gn args (the only build change)
  gclient-revinfo.txt        git dependencies: checked-out revision; CIPD: resolved instance id; GCS: the DEPS entry
  BUILD_INFO.txt             branch, actual commit and the pin, depot_tools commit, toolchain,
                             tar and xz versions, patches_applied=none
  licenses/LICENSE.md        upstream's tools_webrtc/libs/generate_licenses.py over the archive's
                             gn targets: one section per library (webrtc, abseil-cpp, boringssl,
                             dav1d, libaom, libjpeg_turbo, libsrtp, libvpx, libyuv, opus, perfetto,
                             pffft, rnnoise, libc++, libc++abi, ...)
  licenses/LIBRARIES.txt     the section names; licenses/WEBRTC-PATENTS
```

The package step fails if any third-party directory with an object in the archive has no licence section, and `check_archive.sh` fails if the licences are missing.

Beside the tarball: `<name>.tar.xz.sha256` (`sha256sum -c` format) and `<name>.manifest.json`. The tarball is deterministic: sorted entries, fixed owner, mtime and format (`--format=gnu`), modes forced to `a+rX,u+w,go-w`, `xz -T1 -6`. The sha256 is identical under umask 0022, 0002 and 0077 (verified); tar and xz versions are in `BUILD_INFO.txt` because a different xz release can change the bytes.

**The shim must compile against `include-libcxx/`** (`-nostdinc++ -isystem include-libcxx`) and with the defines in `shim-compile-flags.txt`: the archive is `std::__Cr`, and `_LIBCPP_HARDENING_MODE`, `WEBRTC_*` and `RTC_*` defines change layouts. `check_archive.sh` compiles and links a probe exactly that way (`check/factory_probe.cc` creates a `PeerConnectionFactory` with a caller-supplied `AudioDeviceModule`, the Library audio device module pattern).

Notes that matter for phase 2:
- **Builtin video factories.** On m150 `//:webrtc` does not contain `CreateBuiltinVideoEncoderFactory` and `CreateBuiltinVideoDecoderFactory` (`api/video_codecs:builtin_video_{en,de}coder_factory`). They are stock targets of the same checkout; the package step appends the objects of those targets that the archive lacks, and only those of `builtin_video_*_factory`, `rtc_internal_video_codecs`, `rtc_software_fallback_wrappers` and `rtc_simulcast_encoder_adapter`. Test objects (`obj/test/`, `fake_*`) are excluded and `check_archive.sh` asserts no `Fake*` or `ConfigurableFrameSize` symbols. Nothing is patched or newly defined.
- **The libc++ runtime is in the archive, and only part of it is namespaced.** libc++'s C++ symbols are `std::__Cr`. The libc++abi runtime is **not**: `__cxa_*`, `__gxx_personality_v0`, `_Znwm`/`_ZdlPv` (`operator new`/`delete`) and the `std::exception` typeinfo keep their global names and would interpose libstdc++'s. Phase 2 must link `fac_rtc` with `-nostdlib++` and `-Wl,--exclude-libs,ALL`, with `-fvisibility=hidden` and only `fac_rtc_*` exported, and must never link libstdc++ into `fac_rtc.so`.
- **Link with lld (LLVM 19 or newer).** With `use_lld=true`, Chromium compiles every object with ELF CREL relocations, which GNU ld and gold cannot read (`unknown architecture of input file`). The phase 2 hook links `fac_rtc` with `--ld-path=<lld>` and fails with instructions if no `ld.lld` 19 or newer is found (on Ubuntu: `sudo apt install lld-19`; see the package README for how it looks). `use_lld=false` was tried and does not build: Chromium's own host tools (`protoc`) then link with GNU ld and fail. No gn arg turns CREL off by itself, and a patch is not allowed.
- **No H.264** (decision F16): `rtc_use_h264=false`. VP8, VP9 and AV1 are software, as in a stock build.
- **libwebrtc opens no device in the probe.** The archive still contains libwebrtc's platform audio device module (Pulse); the shim never creates it (`CreateAudioDeviceModule` is only called on Windows, A7).

## Numbers: Linux x64 on the Ubuntu dev host

Measured on 2026-12-05/06 on the shared Ubuntu dev host (32 cores, 60 GiB RAM, other agents and a live stack running), `-j 10` under `nice -n 10 ionice -c3`:

| What | Value |
| --- | --- |
| libwebrtc | `branch-heads/7871`, `05e02da9d17f5844e84800fa524dd1eb57d7014c` (`refs/branch-heads/7871@{#6}`, 2026-11-12) |
| depot_tools | `ffab89f3900277245e0ab25be4471d2d7b3401c6` |
| Checkout (`--no-history`, hooks run) | 15 GB (`src/.git` 37 MB); depot_tools 1.4 GB |
| Fetch (clone, sync, hooks) | about 6 min 45 s on this network |
| Clean build (3970 steps) | 208 s wall; peak resident memory of the whole build session 1.9 GiB; host minimum `MemAvailable` 14.4 GiB; no watchdog pause |
| Rebuild after deleting boringssl and libvpx objects | 41 s; the archive that follows is byte-identical |
| Build output (`out/linux-x64`) | 180 MB |
| `lib/libwebrtc.a` | 51 MB (fat), `symbol_level=0` |
| Headers / libc++ headers / licences | 28 MB / 16 MB / 140 KB |
| Archive (`r2`) | `fac-libwebrtc-m150.7871.6-r2-linux-x64.tar.xz`, 12,619,444 bytes |
| sha256 | `eb7f30ad98e3beb961721e67257d934161d6a574795c108bc005527e9b5956be` |
| Reproducible | repackaging gives the identical sha256 under umask 0022, 0002 and 0077, and after a partial rebuild of the tree |

The clean-build row is from the last full build before the packaging changes of `r2` (same commit, same gn args).

An earlier, interrupted attempt hit the memory watchdog once (host memory fell to 8 GiB for other reasons; the build's session peaked at 2.3 GiB), so the host's memory, not the build, is the limit. Expect to wait for the 16 GiB preflight on a busy host.

## Bumping the milestone

1. `build_linux.sh --resolve-latest` (or the branch you move to); edit `pin.env` (`WEBRTC_BRANCH`, `WEBRTC_MILESTONE`, `WEBRTC_BRANCH_NUMBER`, `WEBRTC_COMMIT`).
2. Build and check on every target host. Review each gn arg with `gn args out/<t> --list --short`: arguments are renamed between milestones, and `gn gen` warns about an arg that no longer exists.
3. Publish the archive as a FAC release asset and update the sha256 pin in the hook.

## Publishing

This script stages the archive under `$WORK/artifacts` and never uploads. Creating the FAC release and uploading is a deliberate step by the maintainer.
