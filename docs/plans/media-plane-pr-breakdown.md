# Media plane: PR breakdown

Plan for ADR-0036 (the library owns the WebRTC media plane; the host owns signaling). Terms are from `CONTEXT.md`, section *Media plane* and the Debug harness terms. Evidence and per-platform API citations are in the spike `docs/spikes/webrtc-audio-media-plane.md`. The Windows and Linux engine, and the throwaway proof behind it, are in `docs/spikes/desktop-webrtc-engine.md`. This plan does not repeat them.

Decided by James (2026-12-05):
- The library owns all WebRTC media. The host keeps UI, signaling, consent and the backend protocol.
- 24 kHz is the AI default, and the meeting runs at the device rate.
- Windows is staged.
- Full duplex with Duck.
- Audio and video ship as one initiative, with audio landing first.
- Automation runs end to end from virtual sources.
- Packages are workspace-only.
- **No libwebrtc change.** The library does not patch libwebrtc or get a change into it upstream. Only a real libwebrtc bug may be fixed upstream, and only with James's explicit approval. As a result, A8 is withdrawn, and Windows and Linux run the library's own stack on unmodified libwebrtc (A6a, A6b).
- **Own hosts build libwebrtc.** No cloud or paid large runner. Unmodified libwebrtc is built on James's own hosts (the Ubuntu dev host for Linux, JamieAIWindows for Windows) by a script, and the prebuilt artifacts are attached to a FAC release. If that proves infeasible, stop and ask James: the LiveKit Rust `libwebrtc` crate ships a patched libwebrtc, so it is an option only if he explicitly approves it as a new decision (A6a, F21).
- **One converter on the AI tap.** C2's native-rate resampler moves into phase A (A2), so the AI tap never has two converters. The two-conversion exception (F5) is gone.
- **AGENTS.md wording accepted.** The reworded one-capture-stream non-negotiable stands (F19).
- **Desktop video is VP8 and VP9 only.** No H.264 on Windows and Linux. Revisit only if interop demands it (F16).
- **flutter_webrtc stays** for the Apple and Android binaries for now (F17).
- **Windows head is JamieAIWindows.** C1 (Windows echo cancellation) comes after the audio phase and uses AEC3 from the shipped binary.
- **macOS half-duplex in meetings (ADR-0033) is acceptable for now.** C4 stays a follow-on (F7).
- **Every remote counts as human for Duck.** TruCom marks AI participants (F14).
- **`_media_core` is `publish_to: none`, and the webrtc package stays off pub.dev** (F13).

## 1. Summary

| Phase | PRs | Effort (engineer-weeks) | Done when |
| --- | --- | --- | --- |
| A: Audio | A0–A11 | 17.75 | A loopback Peer link on iOS, Android, macOS, Linux and web sends the Capture stream and plays Far-end audio, proven by the Injected capture source and the Playback tap. Windows runs a Device-audio Peer link |
| B: Video | B1–B7 | 10.5 | Camera and screen go through the library on every Peer link on all six platforms, with an Injected camera source and an Injected screen source. TruCom is cut over and the ADR-0032 bridge is gone |
| **Initiative** | | **28.25 (about 28)** | Phase B done |
| C: Follow-ons | C1–C4 | about 4.5, plus C4 (TBD) | Not part of the initiative. C1 ends the Windows staging |

The desktop engine redesign (no libwebrtc change) moved the initiative from 25.5 to 27.75 engineer-weeks (+2.25):
- A6 (1.75) and A8 (0.5) became A6a (1.5) and A6b (2.5).
- B5 went from 1.5 to 2.
- C1 went from about 2 to about 1.5, outside the initiative.

The table is in `docs/spikes/desktop-webrtc-engine.md` section 8.

Pulling C2's native-rate resampler into phase A (2026-12-05) moved the initiative from 27.75 to 28.25 engineer-weeks (+0.5):
- A2 went from 1.25 to 1.75, because the `_media_core` package now also holds the streaming resampler and the downmix.
- C2 went from about 2 to about 1.5, outside the initiative.
- A6a is unchanged at 1.5: a build script on James's hosts replaces the CI workflow, with the same scope.

TruCom cuts over **once**, in B7, after video is through the library. It runs no interim period with a FAC audio Peer link beside its own flutter_webrtc video PeerConnection, so the risk of two factories in one process (spike K9) never ships.

Effort assumes one engineer who knows FAC. A Claude implementer is not faster on device receipts.

## 2. Ownership split

| Concern | TruCom (host) | FAC |
| --- | --- | --- |
| UI, roster, chat, tile layout, every user-facing string (ADR-0005) | ✔ | |
| Consent: whether to open a Peer link, and which of audio, camera and screen it sends | ✔ (decides) | enforces |
| Signaling transport (`media.signal`), ICE servers and TURN credentials, the polite or impolite role | ✔ | |
| AI backend protocol: reading the AI tap (`session.capture`) and feeding AI voice into `session.play` | ✔ | |
| Endpoint preference and Camera preference persistence (ADR-0002) | ✔ | |
| Session: capture, playback, the Endpoint catalog, device selection, Route convergence, permission prompts | | ✔ |
| Mute, the Sound floor, the Render gate, Barge-in, Duck, the Capture connector, the AI tap | | ✔ |
| The PeerConnection factory and its audio device, Peer links, transceivers, codecs, SDP, ICE agent, ICE restart, DTLS, stats | | ✔ |
| Send tracks from the Production video path, inbound decode to Video surfaces, Far-end audio into Session playback | | ✔ |

TruCom stops calling `getUserMedia`, `enumerateDevices`, `Helper.selectAudioInput` and `Helper.selectAudioOutput`, and the flutter_webrtc permission APIs. It stops constructing `RTCPeerConnection` and importing `RTCVideoView`.

## 3. TruCom-facing API sketch

The names follow `CONTEXT.md`. The signatures are a sketch, and A1 and B1 fix them under `codebase-design`. Expected failures are values, not exceptions (as with `StartResult`). The library has no user-facing strings.

```dart
// 1. Stop the lobby Session, then start the meeting Session with the Media
//    plane. Lobby is a Session without it (ADR-0009), at most one Session is
//    live, and a Peer link cannot open on a lobby Session.
final settings = lobby.settings;            // Session settings, Duck included (on by default)
await lobby.stop();
final started = await manager.start(
  purpose: 'meeting',
  settings: settings.copyWith(duck: true),  // Duck is a Session setting (A1 adds it and copyWith): about 12 dB; false turns it off
  transport: WebrtcMediaPlane(),            // the Transport plugin; picks the Meeting Format at start
  // Music mode: designed for, not in this initiative (C3)
);
if (started is! StartReady) return trucomUi.showStartFailure(started);
final session = started.session;

// 2. AI backend: unchanged. The AI tap is the Capture stream at 24 kHz.
session.capture.listen(ai.sendPcm);
ai.voice.listen(session.play);              // AI voice: Barge-in flushes it, Duck lowers it

// 3. Open a Peer link. The host carries the Signals; FAC never opens a socket.
final opened = await WebrtcMediaPlane.of(session).open(PeerLinkConfig(
  iceServers: await trucomBackend.iceServers(),
  polite: trucomRoster.isPolite,            // perfect-negotiation role, decided by the host's protocol
  send: const PeerLinkSend(audio: true, camera: true, screen: true), // consent
));
if (opened case PeerLinkUnavailable(:final reason)) {
  return trucomUi.showMediaUnavailable(reason); // noSession, lobbySession, factoryUnavailable
}
final link = (opened as PeerLinkOpened).link;

link.signals.listen(mediaSignal.send);       // Signal: SignalDescription | SignalCandidate | SignalEndOfCandidates
mediaSignal.messages.listen(link.deliver);   // Future<SignalResult>: a malformed or stale Signal is a value

link.remotes.listen(stage.update);           // RemoteMedia: id, audioActive, level, videoSurface (null if none)
link.state.listen(trucomUi.connection);      // new, connecting, connected, disconnected, failed, closed (+ ICE detail)
await link.setRemoteHuman(remoteId, false);  // this remote is not a human: its speech never Ducks AI voice
await link.setSend(const PeerLinkSend(audio: true, camera: false, screen: true)); // consent change, renegotiates if needed
await link.restartIce();
final stats = await link.stats();            // RTT, loss, jitter, sent and underrun-silence frame counts
await link.close();                          // never ends the Session or replaces its streams (ADR-0004)
```

The Session's existing API does the rest, as it does today:
- `mute`, `setCameraEnabled`, `muteVideo` and `selectCamera`;
- `startScreenShare` with `includeSystemAudio`;
- `selectEndpoints`;
- `videoSurface` for self-view.

The Peer link follows those changes, using replaceTrack or transceiver direction, and never asks the host. The Session still has no PeerConnection or MediaStream types. `PeerLink` and its types live in `flutter_ai_communications_webrtc`.

### Audio frame contract (the native boundary, for every platform)

| Field | Value |
| --- | --- |
| Frame duration | Fixed 10 ms |
| Header | sequence number (u64), sample rate (u32), channels (u8), sample format (int16 now, float32 reserved for Music mode), flags (silence, underrun, mute) |
| Payload | Interleaved samples |
| Send ring | Single producer, single consumer. Targets 40 ms, ceiling 120 ms (drop oldest, counted). The consumer never waits more than 20 ms: on underrun it emits a counted 10 ms silence frame |
| Receive ring (desktop Far-end audio) | Same header. Drift trim by dropping or duplicating a 1 ms slice at the bounds |
| Meeting Format | The device rate at Session start, mono unless Music mode is on, fixed for the Session. A later native rate change is converted at the adapter (ADR-0004) |
| AI tap | One converter, from the native capture rate to the capture Format (default PCM16 mono 24 kHz). It does downmix and resample in one stage, so Music mode stereo needs no second stage. The Meeting Format branch has its own converter from the same native frames, so after a mid-Session native rate change the AI tap still has exactly one conversion (the A2 resampler; F5 resolved) |

## 4. Platform staging

| Platform | Meeting audio | AI tap | Video (phase B) | Meeting-audio automation | Human-only |
| --- | --- | --- | --- | --- | --- |
| macOS | Capture stream, Peer link (A4) | Session | Library (B3) | Injected capture source, Playback tap | Real device switching and listening. On a mismatched Pair the Render gate makes the meeting half-duplex (flag F7) |
| iOS | Capture stream, Peer link (A4) | Session | Library (B3) | Injected capture source, Playback tap (Simulator and device) | Real routes (BT, wired), listening. Never uninstall the example on hardware |
| Android | Capture stream, recordingless (A5) | Session | Library (B4) | Injected capture source, Playback tap (emulator and device) | Real routes, listening |
| Linux | Capture stream, Library audio device module on the library's own libwebrtc (A6a, A6b). libwebrtc opens no device | Session | Library (B5) | Injected capture source, or the remap-source OS bridge (spike B9), plus the Playback tap. Headless in CI | Listening on a real head |
| Web | Capture stream after the AudioWorklet rewrite (A9, A10) | Session | Library (B6) | Chrome `--use-file-for-fake-audio-capture` (a browser flag, not shipped code), plus the Playback tap | Browser AEC listening on Chrome, Edge, Firefox and Safari |
| Windows | **Device-audio Peer link** (A7): libwebrtc's platform audio device module with AEC3, inside the library's own factory, pointed at the resolved Pair by endpoint id. Moves to the Capture stream and the Library audio device module at C1 | Session (Injected capture source works) | Library (B5) | VB-Audio Cable as the Communications-role default (spike R4). The Injected capture source drives the AI only | Listening, including AI voice leaking on speakers until C1 |

One rule per platform for which devices WebRTC opens:
- **iOS, macOS, Android and Linux:** none. The audio device is the library's.
- **Web:** the browser opens nothing beyond the Session's own capture, because the Peer link sends the worklet's track.
- **Windows during staging:** exactly the Session's resolved Pair.

**The example during phase A.**
- The example's `FlutterWebRtcLoopback` (`docs/host-webrtc-narrative.md`) keeps carrying video only.
- Audio loopbacks are two library Peer links on the example's Session.
- So the example, a debug harness and not a host, is the one process that runs flutter_webrtc's factory beside the Media plane, until B7 removes `FlutterWebRtcLoopback`. On Apple the plugin sets `setAudioSessionManagementEnabled:NO`, so flutter_webrtc never touches the audio session.

## 5. Ordered PRs

Every PR follows the same conventions:
- Tests run at public seams: `CommunicationsManager`, `Session`, the platform interface and `PeerLink`, using a fake platform adapter, not mocks of internals.
- Fixture PCM goes in and bytes and events come out.
- Shared fixtures will live in `packages/flutter_ai_communications_test_support/fixtures/` (A1 creates the folder):
  - `speech_48k_mono.wav` and `speech_16k_mono.wav`;
  - `speech_48k_stereo.wav`, shaped like Music mode;
  - `tone_1k_24k_mono.wav`, standing in for AI voice;
  - `seq_48k_mono.pcm`, whose sample values encode the sample index, so gaps, overlaps and resets are detectable;
  - `marker_<n>_48k_mono.wav`, one tone per Synthetic endpoint;
  - video fixtures `counter_720p30.y4m` and `counter_1080p5.y4m`, frames carrying a burned-in counter and timecode.
- Every Dart save is analyzed per file, and the whole workspace before tests (`dart-run-static-analysis`).
- Debug code follows ADR-0035, and each debug PR adds its markers to `tool/debug_harness_markers.txt` so the release-AOT guard stays green.

### Phase A: Audio (lands first, independently testable)

#### A0. ADR-0036, `CONTEXT.md` terms and this plan (this PR)
- **Scope:** docs only.
- **Depends on:** nothing.
- **Effort:** included in A1.
- **Risk:** none.
- **Device or James:** James reviews.

#### A1. Media plane seams, the Capture connector and Duck (Dart)
- **Scope:**
  - `start(transport:)`, and Meeting Format negotiation when the Media plane is present.
  - The Capture connector: Session processing runs at the Meeting Format, one Conversion path goes to the capture Format for `session.capture`, and frames go to registered Peer link send edges.
  - Far-end activity and level events.
  - The Duck policy: a pure gain envelope (−12 dB, attack, hold, release) in `shared`, applied through a platform-interface `setAiVoiceGain`. Duck is a Session setting (on by default) carried in Session settings.
  - Barge-in flushes AI voice only.
  - The `PeerLink` Dart API, `Signal` types and `PeerLinkResult`.
  - A fake Media plane adapter, plus a Peer link contract suite in `test_support` (like the `endpointCatalog` contract).
- **Packages:** `flutter_ai_communications`, `_platform_interface`, `_shared`, `_webrtc` (Dart only), `_test_support`.
- **Platform:** none; pure Dart.
- **Tests:** `speech_48k_mono.wav` goes in through the fake adapter at a 48 kHz Meeting Format.
  1. The fake send edge gets frames byte-identical to the processed frames.
  2. `session.capture` is 24 kHz, and byte-equal to one streaming `AudioTranscoder` 48→24 instance run over those frames in order, with its state carried from frame to frame.
  3. Mute gives silence frames with the same sequence numbers on both edges. The Render gate gates both edges identically.
  4. A fake Far-end speech event produces a −12 dB ±0.5 gain call, with recovery after release. With Duck off, no call is made. A remote marked not human never Ducks.
  5. Local Barge-in flushes AI voice and leaves the fake Far-end audio alone.
  6. On a lobby Session, `open` returns `PeerLinkUnavailable(lobbySession)`.
  7. Two fakes exchange Signals under perfect negotiation, including glare.
  8. `link.close()` leaves `session.capture` open. A fake native reset gives the send edge silence frames and replaces no stream.
  9. A fake mid-Session native rate change (48 to 16 kHz, `speech_16k_mono.wav`) leaves the Meeting Format and the AI tap rate unchanged. The connector's seam takes native-rate frames and gives each consumer one converter; the real converter is A2's (the fake uses `AudioTranscoder`).
- **Depends on:** A0.
- **Effort:** 2.
- **Risk:** low.
- **Device or James:** none.

#### A2. Native media core: rings and pacing (C, Native Assets)
- **Scope:**
  - A new workspace-only package, `flutter_ai_communications_media_core`, with `publish_to: none`. It is non-web: on web the hook builds no code asset. It is a separate package because AGENTS.md (Layout) puts native C inside the non-web packages that need it, not in a root FFI stub, and four platform plugins plus `_webrtc` need these rings.
  - C send and receive rings with the frame header above, monotonic pacing, counted silence, drop-oldest and drift trim.
  - **The native-rate resampler** (pulled forward from C2, 2026-12-05): a stateful streaming resampler with downmix, generic over rate and channel count. It makes the AI tap in one stage from the native capture rate, and a separate Meeting Format conversion for Peer links from the same frames. After a mid-Session native rate change the AI tap therefore never has two converters in series.
  - `ffigen` bindings.
  - An exported function-pointer table, so Swift, JNI and the `fac_rtc` C++ shim can drain a ring whose handle Dart passes them.
  - Load the `dart-setup-ffi-assets` and `dart-use-ffigen` skills.
- **Packages:** the new `_media_core`.
- **Platform:** builds for iOS, Android, macOS, Windows and Linux.
- **Tests:** Dart FFI tests on Linux and macOS CI.
  - `speech_48k_mono.wav`, `speech_48k_stereo.wav` and `speech_16k_mono.wav` round-trip byte-exact with headers.
  - `seq_48k_mono.pcm` read back has no gap.
  - Starving the consumer gives silence frames, and the counter equals the starved frames.
  - Overfilling past 120 ms gives drop-oldest, counted.
  - A ±1 ms drift trim keeps the ring inside its bounds over a simulated 10-minute skew of 500 ppm.
  - The resampler: `speech_48k_mono.wav` to 24 kHz matches the Dart `AudioTranscoder` reference within 1 LSB, and `speech_48k_stereo.wav` downmixes and resamples in one stage. A 48 to 16 kHz native rate change mid-stream leaves the AI tap with one conversion and a continuous sample index (`seq_48k_mono.pcm`).
- **Depends on:** A0.
- **Effort:** 1.75 (1.25 plus the resampler, 0.5).
- **Risk:** medium. Platform code reaching a Native Assets code asset is unproven. VERIFY on Android JNI and Apple. The fallback is to compile the same C sources into each plugin's native build.
- **Device or James:** none.

#### A3. Playback tap and Silent render (debug, #171)
- **Scope:**
  - A post-mix copy of Session playback written to the Debug harness directory, through `ext.fac.playbackTap` (start, stop, file name).
  - Silent render (no speaker).
  - On Apple, a tap on the main mixer. On Android, a copy of each AudioTrack write. On desktop, the Dart pump. On web, the worklet or a stream source.
- **Packages:** `flutter_ai_communications/lib/src/debug/`, `_platform_interface`, the six platform packages. Each platform package that needs debug code gets its own debug-only folder and debug entry (F22); the first one also generalises the guard's folder check.
- **Platform:** all six.
- **Tests:**
  - `tone_1k_24k_mono.wav` through `session.play` matches the tap file. It is byte-equal on the desktop pump and has correlation ≥ 0.98 on Apple and Android.
  - Silent render produces no output-device writes. The fake counts them; on Linux CI, a null sink reads silent.
  - The release-AOT guard stays green with the new markers.
- **Depends on:** PR1 (#168, merged as #178; ADR-0035).
- **Effort:** 1.
- **Risk:** low.
- **Device or James:** none for CI, which uses the Simulator, the emulator and a Linux head.

#### A4. Apple audio Peer link (iOS and macOS)
- **Scope:**
  - The library's own `RTCPeerConnectionFactory` with a custom `RTCAudioDevice` on the Session's `AVAudioEngine`. `deliverRecordedData` drains the A2 ring. An `AVAudioSourceNode` pulls `getPlayoutData` into the main mixer (Far-end audio in the VoiceProcessingIO reference).
  - `rawOptions` on the local track, `setAudioSessionManagementEnabled:NO`, the AI voice gain node for Duck, and Far-end level events.
  - Meeting Format at the engine input rate. macOS drops its fixed 24 kHz edge for Media plane Sessions.
- **Packages:** `_webrtc` (darwin), `_ios`, `_macos`.
- **Platform:** iOS and macOS.
- **Tests:** an example integration test on the iOS Simulator and on macOS.
  - A loopback (two Peer links on one Session, offer and answer to each other), with `speech_48k_mono.wav` through the Injected capture source.
  - The Playback tap shows correlation ≥ 0.9, delay ≤ 250 ms, and fewer than 1% underrun frames.
  - Mute gives a silent tap region.
  - AI voice (`tone_1k_24k_mono.wav`) plus Far-end speech gives a tone level 12 ±1 dB lower during speech, recovering after.
  - Stats show WebRTC's APM off (VERIFY that `rawOptions` disables every stage).
- **Receipts:** a physical iPhone and a Mac through `real-device-orchestration`: real mic to loopback, Bluetooth and wired routes. Do not uninstall on hardware.
- **Depends on:** A1, A2, A3.
- **Effort:** 2.5.
- **Risk:** medium. `RTCAudioDevice` threading rules, and the source node beside VoiceProcessingIO.
- **Device or James:** real devices, and **James listens**: AI voice and the far end at once, no double-AEC artifacts, Duck depth.

#### A5. Android audio Peer link
- **Scope:**
  - The library's own `PeerConnectionFactory` with a recordingless `JavaAudioDeviceModule`. `onBuffer` drains the A2 ring through JNI. `setAudioPlayout(false)`.
  - Remote `AudioTrack.addSink` into a Far-end mix with a jitter ring on the Session's `USAGE_VOICE_COMMUNICATION` AudioTrack.
  - `setAudioProcessingOptions` all false, the Duck gain, and level events.
- **Packages:** `_webrtc` (android), `_android`.
- **Platform:** Android.
- **Tests:**
  - The A4 loopback assertions on an emulator.
  - A recordingless start on an emulator matrix of API 24, 29, 33 and 36.
  - Two factories in one process (VERIFY).
  - Drift: a 10-minute loopback holds its delay within ±20 ms.
- **Receipts:** a physical Android through `real-device-orchestration`.
- **Depends on:** A1, A2, A3.
- **Effort:** 2.
- **Risk:** medium. Drift between the NullAudioPoller and the device, and OEM audio effects.
- **Device or James:** a real device, and **James listens**.

#### A6a. Desktop WebRTC build and hook (Windows, Linux)
- **Gate:** A6a must not start until the orchestrator says go.
- **Scope:**
  - **Build script on James's own hosts.** No cloud or paid large runner. A script (`tool/webrtc_build/`) builds unmodified Google libwebrtc from `branch-heads/7871` (m150, the mobile binaries' milestone). James runs it on the Ubuntu dev host (Linux) and on JamieAIWindows (Windows).
    - Before each build, `df -h` confirms the free disk (10–20 GB per target). Heavy builds run one at a time.
    - It sets `gn` arguments only, and applies no patch.
    - Targets: Windows x64 and arm64, Linux x64 and arm64. Windows uses `use_custom_libcxx=false`, so MSVC compiles the shim.
    - It produces `libwebrtc.a` or `webrtc.lib` plus headers, including the checkout's libc++ headers on Linux. The artifacts are attached to a FAC release of this repo, pinned by sha256.
    - It reruns only on a milestone bump.
  - **Hook.** A Native Assets build hook in `flutter_ai_communications_webrtc` (`hooks`, `native_toolchain_c`) runs on Windows and Linux only.
    - It downloads the pinned archive and compiles the `fac_rtc` shim against it.
    - It links one `fac_rtc` shared library. Visibility is hidden and `--exclude-libs,ALL` is set, so only `fac_rtc_*` is exported.
  - **Starting before the build exists.** Until the library's own archive exists, A6b may build against the crow-misia `150.7871.6.0` archive on Linux. That is development only, and it is never shipped (it patches libwebrtc).
  - Load the `dart-setup-ffi-assets` skill.
- **Packages:** `_webrtc` (hook, `tool/`).
- **Platform:** Windows and Linux.
- **Tests:**
  - CI compiles the shim on Linux x64 and Windows x64 against the pinned release asset, from a clean cache. CI does not build libwebrtc itself.
  - `nm` or `dumpbin` shows only `fac_rtc_*` exported.
  - A smoke test creates and destroys a factory 100 times without a leak.
  - The archive's sha256 matches the pin.
- **Depends on:** A0.
- **Effort:** 1.5.
- **Risk:** medium-high.
  - The first Chromium-toolchain build needs about 10–20 GB of disk and 1–2 h per target, so it runs on James's own hosts, one at a time (E1).
  - The Linux libc++ ABI, which the proof already handled (E2).
  - If a build on those hosts proves infeasible, the fallback is LiveKit's `libwebrtc` Rust crate with its prebuilt binaries (`docs/spikes/desktop-webrtc-engine.md`, O3).
- **Device or James:** **James** runs the build script on the Ubuntu dev host and on JamieAIWindows. The orchestrator gives the go.

#### A6b. Desktop Peer link core, the Library audio device module, and Linux audio
- **Scope:**
  - **The `fac_rtc_*` C ABI over libwebrtc's native API:**
    - the factory, PeerConnection, transceivers, SDP and ICE (as Signals), ICE restart and stats;
    - per-remote `AudioTrackSinkInterface` levels;
    - observers to Dart through `NativeCallable.listener`.
  - **The Library audio device module** (`webrtc::AudioDeviceModule`):
    - its record thread drains the A2 send ring into `RecordedDataIsAvailable`, with counted silence on underrun;
    - its playout thread pulls `NeedMorePlayData` (the mix of every remote) into the A2 receive ring;
    - it opens no device;
    - there is no audio processing module (A6a phase 2 builds the factory from `PeerConnectionFactoryDependencies` with no audio processing builder; `CreatePeerConnectionFactory` with a null module installs the built-in one), and every `AudioOptions` processing flag is off (A6b).
  - The Pulse pump reads the receive ring in the same tick it writes, so the Speex reference is exactly what is played.
  - Meeting Format at the device rate, replacing the fixed 24 kHz for Media plane Sessions.
  - The shim is shared with A7 and B5.
  - **A null audio device module must stay impossible.** The archive links libwebrtc's platform module (PulseAudio), which libwebrtc creates when the factory has no `adm`; the shim refuses to create a factory without its own module (A6a phase 2). A6b may rebuild the archive as r3 with `rtc_include_internal_audio_device=false` so that the platform module is not in the archive at all.
  - **Turning the `fac_rtc` hook on by default** (A6a phase 2 ships it opt-in, `hooks.user_defines.flutter_ai_communications_webrtc.fac_rtc`) means every Linux app build of a host needs clang 19 or newer, `ld.lld` 19 or newer, `nm` and network access to the release asset, or the `libwebrtc_archive` define pointing at a local copy. Do that in the PR where Dart code first needs `fac_rtc`, and tell hosts in its CHANGELOG entry.
- **Packages:** `_webrtc` (common C++, linux), `_linux`.
- **Platform:** Linux.
- **Tests:**
  - Linux CI, headless with a PulseAudio null sink: the A4 loopback assertions.
  - The echo e2e (`docs/echo-e2e.md`) with Far-end audio in the reference.
  - **No WebRTC device:** during the loopback, `pactl list short source-outputs` and `sink-inputs` show only the Session's own streams, and an `strace` of the test opens no Pulse or ALSA stream from `fac_rtc`.
- **Receipts:** a Linux head with real audio.
- **Depends on:** A1, A2, A3, A6a.
- **Effort:** 2.5.
- **Risk:** medium.
  - Threading of the module's callbacks against the worker thread.
  - Drift between the module's 10 ms threads and the Pulse clock, handled by the A2 trim.
  - Speex's 200 ms tail.
- **Device or James:** a real Linux head, **James**.

#### A7. Windows Device-audio Peer link (staged)
- **Scope:**
  - **The shim on Windows,** with libwebrtc's platform audio device module (Core Audio) and the default audio processing module (AEC3) doing capture, echo cancellation and playout.
  - **Device pointing:**
    - `SetRecordingDevice` and `SetPlayoutDevice` take the index whose `RecordingDeviceName` or `PlayoutDeviceName` GUID equals the Session's resolved WASAPI endpoint id.
    - VERIFY that the GUID is the endpoint id. If it is not, map by name.
    - The device is re-pointed on every Route convergence.
  - Far-end level from a pre-gain sink drives Duck on the Session's AI voice.
  - The AI tap stays on the Session's WASAPI capture.
  - If the platform module cannot open the microphone, that is a typed Peer link value, and no prompt is shown (F18).
- **Packages:** `_webrtc` (windows), `_windows`.
- **Platform:** Windows.
- **Tests:**
  - Fake-adapter tests: a resolved Pair change re-points the module, and the AI tap is unchanged.
  - An integration loopback on the Windows head with VB-Audio Cable set as the Communications default.
  - The module's device log equals the resolved Pair.
- **Depends on:** A1, A6a, A6b.
- **Effort:** 1.
- **Risk:** medium-high. The GUID mapping (E6), and AI voice leaking on speakers until C1.
- **Device or James:** the Windows head is JamieAIWindows (decided 2026-12-05; it was read-only in the spike, so the access A7 needs is confirmed at start). **James** listens.

#### A8. Withdrawn (2026-12-05)
- This was the upstream `webrtc-sdk/libwebrtc` change (`SetAudioRecording` and `SetAudioPlayout`) and the pin bump that would follow it.
- James ruled out changing libwebrtc. A6a and A6b replace it: Linux and Windows-after-C1 use the Library audio device module, so libwebrtc never opens a device, and nothing upstream is needed.
- Effort: 0 (was 0.5 plus the upstream wait).

#### A9. Web capture on an AudioWorklet
- **Scope:**
  - Replace the `AnalyserNode` `Timer.periodic` polling with an AudioWorklet that delivers gap-free frames.
  - VERIFY the spike's side finding that duplex connects the mic to the speakers, and fix it.
  - Add the CI browser job that #166 asks for.
- **Packages:** `_web`.
- **Platform:** web.
- **Tests:**
  - Browser tests in Chrome with `--use-file-for-fake-audio-capture=seq_48k_mono.wav`: `session.capture` decodes to a continuous index sequence (no gap, no overlap), and the rate is exact over 60 s.
  - Mute gives zeros.
- **Depends on:** A0.
- **Effort:** 1.25.
- **Risk:** medium.
- **Device or James:** none. Chrome runs in CI.

#### A10. Web Peer link
- **Scope:**
  - `RTCPeerConnection` through `package:web`.
  - Send: the worklet reads the A1 connector frames (a SharedArrayBuffer ring, or `postMessage` without cross-origin isolation) into `createMediaStreamDestination`.
  - Far-end audio through an `HTMLAudioElement` the library owns, with `setSinkId`.
  - A silent analysis branch for level and Duck, and a GainNode on AI voice.
- **Packages:** `_webrtc` (web), `_web`.
- **Platform:** web.
- **Tests:** in headless Chrome, a loopback of two Peer links in one page with the fake-capture fixture gives the A4 correlation and delay assertions on the Playback tap, plus the Duck depth.
- **Receipts:** echo listening on Chrome, Edge, Firefox and Safari.
- **Depends on:** A1, A3, A9.
- **Effort:** 1.25.
- **Risk:** medium-high. Browser AEC differs between browsers (spike K6).
- **Device or James:** **James listens** on the four browsers.

#### A11. Synthetic endpoint events (debug, #170)
- **Scope:**
  - A debug decorator over the adapter's `endpointCatalog` and `osRouteChanges`, driven by `ext.fac.endpoint`: add, remove, move the default, change capabilities, emit a route change.
  - Selecting a Synthetic Endpoint re-labels the injected stream, using that Endpoint's marker tone.
- **Packages:** `flutter_ai_communications/lib/src/debug/`.
- **Platform:** all six (Dart).
- **Tests:**
  - The `endpointCatalog` contract suite runs against the decorator.
  - Adding a more-preferred Synthetic Endpoint moves the Desired Pair.
  - The Peer link send sequence numbers stay continuous and no stream is replaced (ADR-0004).
  - The marker tone in the loopback Playback tap switches from `marker_1` to `marker_2`.
  - Explicit selection expiry follows the removal.
- **Depends on:** PR1 (#168, merged as #178), A1. The loopback assertion also needs A4, A5, A6b or A10 on that platform.
- **Effort:** 1.
- **Risk:** low.
- **Device or James:** none. It does not move a real route; that stays human.

### Phase B: Video (the initiative is done here)

#### B1. Video on the Peer link (Dart seams)
- **Scope:**
  - The Peer link sends the camera Send track from the Video sink and the screen Send track from the Screen video sink.
  - It follows Camera-off (`replaceTrack(null)`, no renegotiation), Mute-video (black frames) and screen start and stop.
  - Screen motion maps to the degradation preference.
  - System audio on screen send rides its own audio track (ADR-0023).
  - `RemoteMedia.videoSurface` per inbound track.
  - `setSend` camera and screen consent.
- **Packages:** `_webrtc`, `_platform_interface`, `_test_support`.
- **Platform:** none; fake adapter.
- **Tests:**
  - With the fake: Camera-off, Mute-video, a screen stop, a camera switch and a native reset each keep the transceivers and replace no stream.
  - The system-audio track never appears in `session.capture` (the fixture tone is absent from it).
  - Each inbound fake track gives one Video surface.
- **Depends on:** A1.
- **Effort:** 1.
- **Risk:** low.
- **Device or James:** none.

#### B2. Injected camera source and Injected screen source (debug, #169, #173)
- **Scope:**
  - Native frame entry at the head of each Production video path:
    - Android: I420 into the `AndroidCameraGraph` consumer.
    - Apple: a `CVPixelBuffer` generator into the graph's delegate.
    - Windows: the `CameraGraph` frame callback.
    - Linux: beside V4L2.
    - Web: `canvas.captureStream()`.
  - Frames come from Y4M in the Debug harness directory or from a counter pattern.
  - The screen source runs no picker and no permission.
  - `ext.fac.injectVideo` and `ext.fac.injectScreen`, plus markers.
- **Packages:** `flutter_ai_communications/lib/src/debug/`, the six platform packages, each with its own debug-only folder and debug entry under the same guard and marker list (F22).
- **Platform:** all six.
- **Tests:**
  - With `counter_720p30.y4m`, the Session Video surface and a Still decode the counter: fps within ±10% of 30, and no repeated counter beyond the Native Video Format's cadence.
  - Blur still runs: the Still differs from the source frame wherever a mask applies.
  - The release-AOT guard stays green.
- **Depends on:** PR1 (#168, merged as #178).
- **Effort:** 3.
- **Risk:** medium, because it is six native graphs.
- **Device or James:** none for CI.

#### B3. Apple video on the Peer link
- **Scope:**
  - An `RTCVideoSource` as the capturer delegate, fed from the camera and screen Production paths (ADR-0013).
  - Inbound `RTCVideoTrack` to a Flutter texture Video surface.
- **Packages:** `_webrtc` (darwin), `_ios`, `_macos`.
- **Platform:** iOS and macOS.
- **Tests:**
  - A Simulator and macOS loopback with B2 sources: the inbound Video surface decodes the counter, freshness is ≤ 300 ms, and the A/V offset against the A4 audio marker is ≤ 80 ms.
  - Camera-off and screen stop.
- **Receipts:** `screen-send-orchestration` and a real camera on an iPhone and a Mac. ReplayKit and TCC sheets go through `fac-os-sheets`.
- **Depends on:** A4, B1, B2.
- **Effort:** 1.25.
- **Risk:** medium.
- **Device or James:** real devices, and OS sheets.

#### B4. Android video on the Peer link
- **Scope:** `createVideoSource` through `CapturerObserver` from the Production path; inbound to a texture.
- **Packages:** `_webrtc` (android), `_android`.
- **Platform:** Android.
- **Tests:** the B3 loopback assertions on an emulator, and blur fps on the send path (#115 baseline).
- **Receipts:** a real camera and MediaProjection through `fac-os-sheets`.
- **Depends on:** A5, B1, B2.
- **Effort:** 1.25.
- **Risk:** medium.
- **Device or James:** a real device.

#### B5. Windows and Linux video on the Peer link
- **Scope:**
  - **Send:** a `webrtc::AdaptedVideoTrackSource` in the `fac_rtc` shim, fed from `CameraGraph` and the screen graph (I420 through the build's libyuv). Windows reuses `attachProductionVideoPathNative`.
  - **Receive:** a `VideoSinkInterface<VideoFrame>` per inbound track writes a Flutter texture.
  - **Codecs:** VP8 and VP9 in software, and no H.264 on Windows and Linux (F16, decided 2026-12-05). Revisit only if interop demands it.
  - Windows video goes through the library even while its audio is a Device-audio Peer link.
- **Packages:** `_webrtc` (windows, linux), `_windows`, `_linux`.
- **Platform:** Windows and Linux.
- **Tests:** the B3 loopback assertions, headless on Linux CI, and Xvfb for real screen capture.
- **Receipts:** a Windows head and a Linux head with a real camera.
- **Depends on:** A6b, A7, B1, B2.
- **Effort:** 2.
- **Risk:** medium. Software encoding CPU for 1080p screen share (E3).
- **Device or James:** **James** (heads).

#### B6. Web video on the Peer link
- **Scope:** add the Production-path `MediaStreamTrack` after the Video processor (or `canvas.captureStream()`); inbound video element to a Video surface.
- **Packages:** `_webrtc` (web), `_web`.
- **Platform:** web.
- **Tests:** the B3 loopback assertions in headless Chrome.
- **Receipts:** real camera and `getDisplayMedia` in four browsers.
- **Depends on:** A10, B1, B2.
- **Effort:** 0.75.
- **Risk:** low to medium.
- **Device or James:** **James** on the browsers.

#### B7. TruCom cutover, retire ADR-0032, six-platform receipts
- **Scope:**
  - Support TruCom's switch to the section 3 API.
  - Remove `processWebrtcVideoTrack`, the host-addTrack `WebrtcVideoSink` path and `mapSendTrack` from the narrative.
  - Rewrite `docs/host-webrtc-narrative.md` and the webrtc README. Mark ADR-0032 superseded.
  - Run `real-device-orchestration` and `screen-send-orchestration` on all six platforms.
  - Diff the first TruCom SDP against today's: Opus DTX off, and the codec set (spike K10). That includes a desktop Peer link against the server's .NET peer, so VP8 or VP9 is negotiated (F16). If it cannot be, that is the interop case that reopens H.264.
- **Packages:** `_webrtc`, docs, example.
- **Platform:** all six.
- **Tests:** the example meeting runs on the Peer link with every debug source. The TruCom E2E suite runs from virtual sources.
- **Depends on:** B3–B6, A11.
- **Effort:** 1.25.
- **Risk:** medium (integration).
- **Device or James:** **James**: real device switching and listening on every platform.

### Phase C: Follow-ons (not in the initiative's 28 weeks)

| PR | Scope | Depends on | Effort (engineer-weeks) | Device or James |
| --- | --- | --- | --- | --- |
| C1 | Windows echo cancellation in the Session's capture, with Session playback as the reference. It comes after the audio phase (phase A) and uses AEC3 (`webrtc::AudioProcessing`) from the shipped A6a binary (decided 2026-12-05; the Voice Capture DSP is not pursued). Switch the Windows factory to the Library audio device module and the Capture stream, and remove the exception to ADR-0003 | A7 | about 1.5 | JamieAIWindows, **James listens** |
| C2 | Native DSP core: Mute, the Sound floor, the Render gate and Duck move into `_media_core` C at the native rate, beside the resampler that A2 already holds. This removes the Dart round trip. `session.capture` becomes a copy of native bytes. Its own ADR | A2, A4, A5, A6b | about 1.5 (was about 2; the resampler moved to A2) | Receipts on every platform |
| C3 | Music mode: stereo and the full rate, floor and noise suppression off, a music Opus bitrate. The AI tap downmixes and resamples in one stage | C2 | about 1.5 | **James listens** |
| C4 | macOS open Echo path in meetings: run AEC3 as a Capture processor before the Capture stream (spike K4). Half-duplex is accepted for now (F7), so this stays a follow-on | James schedules it | TBD | **James** |

## 6. Dependency order

| PR | Depends on |
| --- | --- |
| A0 | nothing |
| A1 | A0 |
| A2 (rings and the native-rate resampler) | A0 |
| A3 | PR1 (#168, merged as #178) |
| A4 | A1, A2, A3 |
| A5 | A1, A2, A3 |
| A6a | A0, and the orchestrator's go |
| A6b | A1, A2, A3, A6a |
| A7 | A1, A6a, A6b |
| A8 | withdrawn |
| A9 | A0 |
| A10 | A1, A3, A9 |
| A11 | PR1 (#168, merged as #178), A1 (its loopback assertion also needs that platform's A4, A5, A6b or A10) |
| B1 | A1 |
| B2 | PR1 (#168, merged as #178) |
| B3 | A4, B1, B2 |
| B4 | A5, B1, B2 |
| B5 | A6b, A7, B1, B2 |
| B6 | A10, B1, B2 |
| B7 (TruCom cutover) | B3, B4, B5, B6, A11 |

The table is the source of truth; there is no separate diagram to drift from it.

Some PRs can run in parallel:
- A1, A2, A6a and A9, once A0 lands;
- A4, A5 and A6b, once A1, A2 and A3 land (A6b also needs A6a);
- B2, as soon as PR1 lands.

## 7. Flags: contradictions with existing ADRs and non-negotiables

| # | Conflict | Resolution here |
| --- | --- | --- |
| F1 | ADR-0018: the host constructs the PeerConnection | Superseded by ADR-0036 |
| F2 | ADR-0028 ("the host constructs PeerConnection and addTracks Send tracks") and ADR-0030 ("PeerConnection inside FAC [is] out of this library") | Amended by ADR-0036. Signaling, Topic state and the rejected Media-over-QUIC and data-channel items still stand |
| F3 | ADR-0003 says one Capture stream and the same bytes; the AI tap and the Meeting Format are two Formats | Amended: the same frames, same processing, same instants, at most one Conversion path per consumer |
| F4 | ADR-0003 says the wire is the Capture stream; the Windows Device-audio Peer link sends libwebrtc's capture | A stated, time-limited exception, removed by C1 (after the audio phase, with AEC3 from the shipped binary). ADR-0036 also lets WebRTC's audio processing run on this link only |
| F5 | ADR-0008 and the Conversion path rule (never two converters on one edge): after a mid-Session native rate change, the AI tap had two conversions in series | **Resolved (2026-12-05):** C2's native-rate resampler moved into A2. The AI tap and each Peer link convert from the native frames, so no edge ever has two converters. No exception remains |
| F6 | ADR-0032: host-track processing | Stays until B7, then superseded |
| F7 | "Full duplex allowed" against ADR-0033: on a macOS mismatched Pair, the Render gate silences capture while Far-end audio plays, so the meeting is half-duplex for the local user | **Resolved (2026-12-05):** half-duplex is acceptable for now. ADR-0033 is unchanged, and C4 stays a follow-on |
| F8 | ADR-0035 (PR1) calls #171 a "render tap"; this glossary names it **Playback tap**, because `CONTEXT.md` uses "playback" for that edge, and lists "render tap" and "playout tap" under `_Avoid_` | aligned: PR1 (#168, merged as #178) uses Playback tap |
| F9 | `CONTEXT.md` **Session purpose** lists "audio mode" under `_Avoid_` | The new option is named **Music mode**, with no "audio mode" type |
| F10 | AGENTS.md (Layout): native C goes "inside the non-web packages that need it, not a root FFI stub" | `_media_core` is a non-web workspace package used by the plugin's native code, not a root stub. The `fac_rtc` shim and its hook live inside `_webrtc`, the package that needs them. Compliant, flagged for review |
| F11 | Non-negotiable: microphone and camera permission are requested in `start()`, and screen permission at pick or share | A Peer link never prompts. `open` on a Session without the needed direction sends nothing for that direction (consent is the host's) |
| F12 | Non-negotiable: one live Session per manager | Several Peer links bind to that one Session. No second Session |
| F13 | "Workspace-only packages", read as every new package being a workspace member with `publish_to: none` | `_webrtc` depending on an unpublished `_media_core` means `_webrtc` cannot go to pub.dev either. That is consistent with #101 (consumed by git). **Resolved (2026-12-05):** `_media_core` is `publish_to: none` and the webrtc package stays off pub.dev |
| F14 | The Duck trigger is "a remote human". The library cannot tell a human from an agent on the wire | Every remote counts as human by default, and the host marks agents (`setRemoteHuman`). **Resolved (2026-12-05):** every remote counts as human, and TruCom marks AI participants |
| F15 | ADR-0035 and the debug terms did not exist when this plan was drafted | **Resolved by PR1 (#168, merged as #178):** ADR-0035 exists, and Injected capture source, Debug harness, Injected Endpoint, Endpoint override, Capture source seam and Playback tap are in `CONTEXT.md`. This PR adds only Silent render, Injected camera source, Injected screen source, Synthetic endpoint event and the Media plane terms |
| F16 | Desktop video codecs. A stock libwebrtc build has VP8, VP9 and AV1 in software. H.264 needs `rtc_use_h264` with OpenH264 and FFmpeg, which raises a licence question | **Resolved (2026-12-05):** VP8 and VP9 only on Windows and Linux, no H.264. B7's SDP diff confirms that TruCom and the server's .NET peer negotiate VP8 or VP9. Revisit only if interop demands it |
| F17 | flutter_webrtc stays a dependency for the Apple and Android binaries, so its own Windows and Linux plugin still ships a second `libwebrtc` beside the library's | VERIFY its size and whether it loads at plugin registration. Option: depend on webrtc-sdk's Maven AAR and SwiftPM `WebRTC` directly and drop flutter_webrtc (about 0.25 engineer-weeks). **Resolved (2026-12-05):** keep flutter_webrtc for the mobile binaries for now |
| F18 | Non-negotiable: the microphone is requested inside `start()`. The Windows Device-audio Peer link's platform module opens the microphone later | Windows desktop apps get no runtime prompt. Access follows the privacy setting that the Session's own WASAPI capture already passed in `start()`. A failure is a typed Peer link value. A Peer link never prompts. Linux and every other platform open no WebRTC device |
| F19 | AGENTS.md non-negotiable: "Transport, visualizer, and VOD see the same bytes". The Meeting Format and the AI tap are two Formats, and the Device-audio Peer link bypasses the stream | This PR rewords it to "the same frames, each at its edge Format with at most one Conversion path (ADR-0003 as amended by ADR-0036); the Windows Device-audio Peer link is the stated exception". **Resolved (2026-12-05):** James accepted the wording (AGENTS.md carries it) |
| F20 | ADR-0008: the Transport receives "the declared edge Format". A Media plane Session has two capture edge Formats: the capture Format and the Meeting Format | ADR-0008 is amended by ADR-0036: both are declared edges, and each gets one Conversion path, with no exception (F5 resolved) |
| F21 | James's rule: no libwebrtc patch or upstream change unless it fixes a libwebrtc bug, with his approval | A8 is withdrawn. A6a builds unmodified libwebrtc on James's own hosts, and third-party patched archives (including LiveKit's) are development-only unless James approves one as a new decision |
| F22 | AGENTS.md (Non-negotiables) says the Debug harness is "one folder (`packages/flutter_ai_communications/lib/src/debug/`)". A3 and B2 put debug code in the six platform packages too (native frame entry, Playback tap), and ADR-0036 says "one debug folder" | **Resolved (James, 2026-12-06).** One debug-only folder per package that needs one, each exported only through that package's debug entry, imported only by the example, all covered by the same `tool/debug_harness_guard.dart`, marker list and release and profile scan, with one guarded host `install` call. AGENTS.md's bullet and ADR-0035 are reworded to match. The guard's folder check is generalised in the first PR that adds a non-core debug folder (A3 or B2) |

## 8. Decisions for James

Ten are resolved (James, 2026-12-05 and 2026-12-06) and C3 is deferred. Nothing is open.

1. **F7: resolved.** A macOS mismatched Pair being half-duplex in meetings (ADR-0033) is acceptable for now. C4 stays a follow-on.
2. **F14: resolved.** Every remote counts as human for Duck by default, and TruCom marks AI participants.
3. **F13: resolved.** `_media_core` is `publish_to: none`, and the webrtc package stays off pub.dev.
4. **A6a build runner: resolved.** No cloud or paid large runner. Unmodified libwebrtc is built on James's own hosts (the Ubuntu dev host for Linux, JamieAIWindows for Windows) by a script that produces prebuilt artifacts attached to a FAC release. `df -h` is checked first (10–20 GB per target), and heavy builds run one at a time. If that is infeasible, stop and ask James: the LiveKit Rust crate ships a patched libwebrtc, so it is an option only if he explicitly approves it as a new decision. A6a does not start until the orchestrator says go. No upstream libwebrtc change unless it fixes a genuine libwebrtc bug, with James's explicit approval.
5. **A7 and C1: resolved.** The Windows head is JamieAIWindows. C1 (Windows echo cancellation) comes after the audio phase and uses AEC3 from the shipped binary. Windows speakers leak AI voice until C1.
6. **C3: not a decision for now.** Music mode details (stereo, whether AEC stays on, the Opus bitrate) wait until C2. This was never a blocker, and it stays a follow-on.
7. **F5: resolved.** C2's native-rate resampler is pulled into phase A (A2), so the AI tap never has two converters. The two-conversion exception is removed (ADR-0036, ADR-0008, `CONTEXT.md`, F20). The initiative goes from 27.75 to 28.25 engineer-weeks (A2 +0.5, C2 -0.5 outside the initiative).
8. **F19: resolved.** The reworded AGENTS.md one-capture-stream non-negotiable is accepted.
9. **F16: resolved.** VP8 and VP9 only on Windows and Linux, no H.264. Revisit only if interop demands it.
10. **F17: resolved.** Keep flutter_webrtc for the mobile binaries for now.
11. **F22: resolved (2026-12-06).** One debug-only folder per package that needs one, under one guard, one marker list and one `install` call. See the F22 row in section 7.
