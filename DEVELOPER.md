# Developing this package

For **agents** and humans who will run the example, index the graph, and
collect device receipts. Host-app install stays in [README.md](README.md).

## First-time machine

1. Flutter stable (Dart 3), Xcode, Android SDK, Node.js 22+.
2. Export `ANDROID_HOME` (and `JAVA_HOME`) in the **system/user environment**
   so Appium MCP inherits it. Do **not** put a machine path in `.mcp.json`.
3. Install [codebase-memory-mcp](https://github.com/DeusData/codebase-memory-mcp):

   ```text
   curl -fsSL https://raw.githubusercontent.com/DeusData/codebase-memory-mcp/main/install.sh | bash
   ```

4. Install Appium MCP and its optional docs pack (never pulled unless you
   install it yourself):

   ```text
   npm install -g appium-mcp @appium/mcp-documentation
   ```

5. Restart the coding agent so `.mcp.json` loads.
6. Generate the graph index if `.codebase-memory/graph.db.zst` is missing
   (agents must do this themselves — see below).

`.mcp.json` already wires `codebase-memory-mcp`, `appium-mcp`,
`flutter_agent_lens`, and `flutter-skill`. It does **not** set
`ANDROID_HOME`. Export that in the shell/profile (macOS:
`~/Library/Android/sdk` is typical). Restart the agent so Appium MCP
inherits it. If `select_device` reports SDK root `/path/to/android/sdk`,
the variable is unset in the MCP process.

## Codebase memory

Graph tools (`search_graph`, `trace_path`, `get_architecture`) beat grep
for callers, packages, and impact. The project name is derived from the
repo path. Confirm with `list_projects`; do not hard-code a machine path.

### Generate / refresh the index

If `.codebase-memory/graph.db.zst` does not exist, or after a session that
changed a lot of code, run a full index with persistence:

- MCP: `index_repository` with `repo_path` = this repo, `mode` = `full`,
  `persistence` = `true`
- CLI: `codebase-memory-mcp cli index_repository '{"repo_path":"."}'`

That writes `.codebase-memory/graph.db.zst`. The file is gitignored (it
rewrites as a full blob). Teammates generate it locally. `index_status`
must report `status: ready` before you trust graph answers.

Agents: if `list_projects` is empty or `index_status` is not ready, index
before exploring. Re-index at the end of a session that landed native or
Dart structural changes.

## Device stack

| Surface | Tool |
| --- | --- |
| Launch / attach / VM URI / logs | `flutter_agent_lens` |
| Flutter UI (keys `lobby-enter`, `screen-share`, …) | `flutter-skill` |
| OS sheets (mic Allow, MediaProjection, ReplayKit, TCC, nearby devices) | Appium MCP (`fac-os-sheets`) |
| Pre-grant Android mic/camera after APK exists | `.agents/workflows/grant-device-permissions.sh` |
| Force Android OS sheets to appear | `adb uninstall com.example.flutter_ai_communications` then `flutter run`; Appium `autoGrantPermissions: false` |
| iOS hardware retry | `flutter run` over the existing install. **Never uninstall** — that re-prompts developer trust. |

Do **not** use Appium to tap Flutter widgets. Do **not** use flutter-skill
to tap a system sheet. Load `device-agent-lens` then `fac-os-sheets` for a
receipt run.

Appium sessions that attach to an already-running `flutter run` must set
`appium:autoLaunch` false, `appium:noReset` true, and
`appium:dontStopAppOnReset` true so the Dart VM stays up. Presets live in
[`.appium.capabilities.json`](.appium.capabilities.json). Pass `appium:udid`
at session create from `flutter devices` (this lab’s known ids live in
`device-agent-lens`). iOS WDA signing values in the capability preset and
[`.appium.wda.xcconfig`](.appium.wda.xcconfig) are this repository’s
Development team. Other contributors override `appium:xcodeOrgId` at
session create.

## Example harness

```text
cd example
flutter run -d R5GL63B3GWV --vm-service-port=50005
```

Pin the printed `ws://127.0.0.1:<port>/<token>=/ws`. Screen receipts:
`.agents/workflows/screen-send-orchestration.md`. Audio receipts:
`.agents/workflows/real-device-orchestration.md`. Interactive iOS/macOS
human rows: `.agents/workflows/interactive-ios-macos.md`.

## Debug harness (ADR-0035)

Debug builds only. The example installs it with `if (kDebugMode) FacDebugHarness.install(manager, options: ...)`. It adds the injected microphone and silent output to the Endpoint catalog (`fac-debug-injected-in` and `-out`), the injected camera to the Camera catalog (`fac-debug-injected-camera`) and the injected screen to the Screen source catalog (`fac-debug-injected-screen`), where the adapter supports them (Linux and the fake today), and opens six VM service extensions, reachable through `flutter_agent_lens` (`connection`):

| Extension | Does |
| --- | --- |
| `ext.fac.info` | State: Session, virtual or real, queue, playback record size, override. |
| `ext.fac.inject` | `data=<base64 PCM>` (optionally `kind=wav`) or `file=<name.wav\|name.pcm>` in the configured directory. |
| `ext.fac.injectCamera` | `data=<base64 PNG>` (or `kind=rgba width=<n> height=<n>`) or `file=<name.png\|name.rgba>` in the configured directory: the injected camera's frame. `clear=true` goes back to the counter test pattern. |
| `ext.fac.injectScreen` | The same for the injected screen. |
| `ext.fac.playback` | `offset=<n> max=<n>` reads what the Session played; `clear=true`. |
| `ext.fac.override` | `virtualOnly=true`, `capture=<id or name> render=<id or name>`, `injectedCamera=true`, `injectedScreen=true`, or `clear=true`. `injectedScreen=true` makes a screen share on a real host capture nothing real. |

A screen pick that includes real sources still captures real thumbnails (and asks the OS for permission) unless the Session is virtual-only or `injectedScreen` is set: choosing the injected screen at the Share step is too late for a pick that already ran. The injected path runs the Video processor on the platform thread, per pushed frame (at most 1920 by 1080, at most 30 fps, debug builds only); keep injected frames small.

The Linux live tests (`linux_pulse_streams_live_test.dart`, `linux_device_watch_live_test.dart`; the AEC and BlueZ ones have their own `FAC_AEC_LIVE`, `FAC_LIVE_BLUEZ`) open real Pulse streams or load Pulse modules on the host. A plain `flutter test` skips them; set `FAC_LIVE_AUDIO=1` to run them (CI sets it, but its Linux adapter job is on macOS, which has no Pulse server, so every live test skips there). Do not set it on a shared desk host.

`dart tool/debug_harness_guard.dart source` checks the sources in seconds; `release` and `profile` build the example for Linux in that mode and search the AOT output for `tool/debug_harness_markers.txt`; `canary` needs the debug build. Linux runner check: [`.agents/workflows/debug-harness-linux-check.md`](.agents/workflows/debug-harness-linux-check.md).

## The `fac_rtc` native library (Linux x64, A6a)

The WebRTC Transport plugin's Native Assets hook builds a small C++ shim,
`fac_rtc`, against the library's own unmodified libwebrtc archive (ADR-0036).
It is off by default. To build and check it on a Linux x64 machine:

1. Install `clang` (19+), `ld.lld` 19+, `tar`, `xz`, `nm` (binutils), `strace` (Ubuntu:
   `sudo apt install clang-19 libclang-rt-19-dev lld-19 strace xz-utils`). No
   lld on the PATH? Set the `lld` define below to the one in the libwebrtc build
   checkout (`/repos/webrtc-build/checkout/src/third_party/llvm-build/Release+Asserts/bin/ld.lld`
   on the Ubuntu dev host). Compiling is one translation unit and one link (about 260 MiB
   peak and a few seconds, measured); check `free -g` anyway on the shared host.
2. Add this to the **workspace root** `pubspec.yaml` (do not commit it; hooks
   read user-defines only from the root, and not from the environment):

   ```yaml
   hooks:
     user_defines:
       flutter_ai_communications_webrtc:
         fac_rtc: true
         # libwebrtc_archive: /repos/webrtc-build/artifacts/fac-libwebrtc-m150.7871.6-r2-linux-x64.tar.xz
         # lld: /path/to/ld.lld
   ```

   Without `libwebrtc_archive` the hook downloads the release asset (12 MB) and
   checks its sha256 against `hook/src/libwebrtc_pin.dart`; with it, the local
   file must match the same pin.
3. Build and test: `cd packages/flutter_ai_communications_webrtc` then
   `FAC_RTC_REQUIRE=1 flutter test test/native` (the first run builds
   `libfac_rtc.so`; without `FAC_RTC_REQUIRE=1` the native tests skip when the
   library is not built).
4. `tool/fac_rtc_check.sh` runs `nm -D` (only `fac_rtc_*` exported), checks that
   libstdc++ is not a dependency, that no audio processing module (AEC3) is linked in, runs a C smoke test under LeakSanitizer
   (create and destroy 100 factories) and under `strace` (no Pulse, ALSA or
   PipeWire file or socket). `tool/webrtc_build/check_archive.sh ARCHIVE
   --sha256 HEX` checks the archive itself and runs the Library audio device
   module against it. `flutter test test/hook` covers the hook's helpers (a
   sha256 mismatch fails before anything is extracted).

CI does the same in the `fac_rtc shim (Linux x64, pinned libwebrtc)` job. The
hook does not build libwebrtc: to change the archive, see
`packages/flutter_ai_communications_webrtc/tool/webrtc_build/README.md`.

## Tests

`flutter test` from a **package** dir, never the workspace root. Native
suites: `example/integration_test/native_screen_test.dart` and
`native_orchestration_test.dart`.
