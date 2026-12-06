# Agent guide

Functional Teams/Zoom-class communications for Flutter. The host owns signaling, preference persistence, tile layout, and product UI. This repo is the Communications manager.

## Read first

1. `CONTEXT.md` — glossary. Use those terms; do not revive the `_Avoid_` list.
2. `docs/adr/` — every ADR in the area you are touching.
3. `docs/agents/domain.md` — when to load domain docs.
4. `docs/agents/issue-tracker.md` — GitHub Issues via `gh`.
5. `docs/agents/triage-labels.md` — triage vocabulary.
6. `.agents/workflows/` — how to run a named job (device matrix, receipts).
7. `DEVELOPER.md` — graph index, Appium MCP, device stack. Index with codebase-memory-mcp if `.codebase-memory/graph.db.zst` is missing.

If a term is missing from `CONTEXT.md`, stop and add it with `/domain-modeling` before inventing a synonym.

## Agent skills

### Issue tracker

Issues and specs live in GitHub Issues; use the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the canonical labels `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

This is a single-context repository using root `CONTEXT.md` and `docs/adr/`. See `docs/agents/domain.md`.

## Layout

Pub workspace (Dart 3 `workspace:` / `resolution: workspace`), federated Flutter plugin:

```text
packages/flutter_ai_communications/                    # Communications manager
packages/flutter_ai_communications_platform_interface/
packages/flutter_ai_communications_shared/             # pairing, floor, barge-in, transcode
packages/flutter_ai_communications_ios/
packages/flutter_ai_communications_android/
packages/flutter_ai_communications_web/
packages/flutter_ai_communications_macos/
packages/flutter_ai_communications_windows/
packages/flutter_ai_communications_linux/
packages/flutter_ai_communications_webrtc/             # Transport plugin: today Send tracks for a host PeerConnection (ADR-0018); target owns the Media plane, host carries Signals (ADR-0036)
packages/flutter_ai_communications_test_support/       # unpublished: endpointCatalog contract suite, used from dev_dependencies
example/                                               # AI-voice agent harness (flutter-skill + agent_lens)
```

Do not add Melos.

Follow current Flutter federated-plugin and pub-workspace conventions (`pubspec.yaml`, shared analysis options, path/`workspace` resolution). Native C DSP, if any, uses Native Assets hooks (`dart-setup-ffi-assets`, `dart-use-ffigen`) inside the non-web packages that need it — not a root FFI stub.

## Skills to load

Load the skill before the work it covers:

| Work | Skill |
| --- | --- |
| Domain terms, `CONTEXT.md`, ADRs | `domain-modeling` |
| Interface / seam shape | `codebase-design` |
| Tests | `tdd`, then `dart-add-unit-test` / `flutter-add-widget-test` / `flutter-add-integration-test` |
| Native C / hooks / bindings | `dart-setup-ffi-assets`, `dart-use-ffigen` |
| Dart 3 constructors / switches | `dart-use-primary-constructors`, `dart-use-pattern-matching` |
| Analyze | `dart-run-static-analysis`. After each Dart save, fix that file. Before test or run, analyze the whole workspace. |
| This file or a skill | `writing-for-agents` |
| Grill / plan | `grill-with-docs` (`grilling` + `domain-modeling`) |
| Attach/debug via flutter_agent_lens; Flutter UI via flutter-skill | `device-agent-lens` |
| Mic / OS permission sheets, `pm grant`, `simctl privacy`, first-start Allow | `device-permission-prompts` |
| Live system dialogs (MediaProjection, ReplayKit, TCC, Allow) | `fac-os-sheets` (Appium). Never Appium for Flutter keys. After iOS WDA create, activate the example — do not leave **Automation is running** covering the harness. |
| Physical iOS/Android native receipts | `.agents/workflows/real-device-orchestration.md` |
| Screen send receipts (six platforms) | `.agents/workflows/screen-send-orchestration.md` |
| Interactive iOS/macOS human receipts | `.agents/workflows/interactive-ios-macos.md` |
| Ship PR → CI → Copilot review → squash-merge | `/ship-pr-review-loop` |

## Non-negotiables

- One live Session per Communications manager, plus at most one Camera preview. `start()` returns a `StartResult`; expected failures are values, not thrown exceptions. Missing camera or failed screen send does not fail the Session.
- Permission blocks until the OS answers. Microphone (and camera when camera send is on) is requested inside `start()`. Screen recording is requested inside `beginScreenPick` or `startScreenShare`, never Session `start()`.
- One capture stream: Transport, visualizer, VOD, and the AI tap see the same frames, each at its edge Format with at most one Conversion path (ADR-0003 as amended by ADR-0036). The Windows Device-audio Peer link is the stated, time-limited exception. Mute emits silence frames. System audio on screen send is not that stream.
- Native reset must not replace the Session or its broadcast streams (ADR-0004).
- Isolation is an event. No user-facing strings in the library (ADR-0005).
- No `record`, `flutter_recorder`, or `flutter_soloud`. No ISpect dependency; log with `package:logging`.
- Device-order preference persistence is host-owned. Camera is in scope (catalog, Session video, Camera preview, Transport plugin). Screen send is in scope: catalog, Screen pick, Share frame, native Production video path. Spec: `docs/spec-screen-v1.md`.
- The Debug harness (ADR-0035) is debug-only: `kDebugMode`, one debug-only folder per package that needs one (the core package's is `packages/flutter_ai_communications/lib/src/debug/`; ADR-0036 F22), each exported only from that package's own debug entry (the core's is `lib/debug.dart`), imported only by the example, all under the one release guard (`tool/debug_harness_guard.dart`) and the one marker list, one guarded `install` call in the host, no define or flag can enable it. Add a marker to `tool/debug_harness_markers.txt` in the same change that adds a harness symbol or string. `FakeCommunicationsPlatform` is test code (`flutter_ai_communications_test_support`, `dev_dependencies` only).
- Never uninstall the iOS example on hardware. Deleting the app forces a developer-account / Untrusted Developer re-approve. `flutter run` over the existing install is the retry. Android `adb uninstall` is only for an explicit OS-sheet reset.

## Testing

Test at public seams (`CommunicationsManager` / today's `CommunicationsManager`, `Session`, `CoverageSource`, platform interface). Prefer a fake platform adapter over mocks of internals. Fixture PCM/WAV in, assert bytes and events out. The example is the AI-voice agent harness for iOS, Android, web, macOS, Windows, and Linux — not a SignalR demo. Its lobby subsection is the Orchestration e2e path (permission, device picks, Join).

Physical iOS, Android, and Chrome: follow `.agents/workflows/real-device-orchestration.md` (audio receipts) and `device-agent-lens` (flutter_agent_lens + flutter-skill). OS sheets: `fac-os-sheets`. Screen send receipts: `.agents/workflows/screen-send-orchestration.md`. `flutter test` from a package dir. Loopback identity is not native proof.
