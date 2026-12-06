# Changelog

## Unreleased

* `tool/webrtc_build/` (A6a phase 1, ADR-0036): an own-host build of **unmodified** Google libwebrtc from `branch-heads/7871` (m150, commit `05e02da9`, `refs/branch-heads/7871@{#6}`) for the Windows and Linux Media plane. `build_linux.sh` fetches a pinned depot_tools, syncs the pinned commit, writes `gn/linux-x64.gn` (gn args only, each documented, no patch), builds `libwebrtc.a` with Chromium's clang and libc++ (`std::__Cr`), and stages `fac-libwebrtc-<version>-linux-x64.tar.xz` (library, public headers, libc++ headers, compile flags, licences) with a `.sha256` and a manifest under `/repos/webrtc-build/artifacts`, outside the worktree. It checks memory and disk first, runs one heavy job at a time under `nice` and `ionice`, and pauses its own build if the host's available memory falls under 8 GiB. `check_archive.sh` verifies the sha256, layout, headers, `nm` symbols (including VP8 and VP9 and no H.264) and links and runs a `PeerConnectionFactory` with a custom `AudioDeviceModule`. `build_windows.ps1` and `gn/windows-x64.gn` are stubs for JamieAIWindows. Nothing is uploaded or released. First run, Linux x64 on the Ubuntu dev host: `fac-libwebrtc-m150.7871.6-r1-linux-x64.tar.xz`, 12.6 MB, sha256 `efc655dd…358411b` (a clean build takes about 3.5 minutes with `-j 10`). The shim must link with lld (the objects carry CREL relocations); see the README.
* `processWebrtcVideoTrack`: runs the Video processor on a host flutter_webrtc camera track in place; fails closed to black frames (#113, ADR-0032).
* `webrtcTrackProcessingUnavailable` (Android): track ids whose processor gave up mid-call (5 failed segmentations in a row) or turned out not to be on the camera path, so the host can say video is paused.
* Android refuses a track whose processor flutter_webrtc never runs (shared or re-wrapped camera track) with `unavailable`, after watching its first frames.
* `ReplaceVideoProcessor(asset:)` is loaded to bytes before it reaches native code.
* Requires flutter_webrtc `>=1.6.2 <1.7.0`.

## 0.0.1

* Video sink that yields Send tracks. Host owns PeerConnection and signaling.
