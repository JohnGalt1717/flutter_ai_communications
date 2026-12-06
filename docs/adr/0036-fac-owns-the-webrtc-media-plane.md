# The library owns the WebRTC media plane; the host owns signaling

Status: accepted (James, 2026-12-05; F22 decided 2026-12-06). Nothing is open.
- Supersedes ADR-0018.
- Amends ADR-0003, ADR-0008, ADR-0028 and ADR-0030.
- Retires ADR-0032 once library video reaches the wire.
- Restores ADR-0013 on calls.
- Resolves #174 with a different design: a library-owned Peer link, not an audio Send track the host adds to its own PeerConnection.

Evidence:
- `docs/spikes/webrtc-audio-media-plane.md`, the media-plane spike.
- `docs/spikes/desktop-webrtc-engine.md`, the Windows and Linux engine, including a throwaway proof.

The PR order is in `docs/plans/media-plane-pr-breakdown.md`.

## Context

Under ADR-0018 the host constructed the PeerConnection and called addTrack with the library's Send tracks. Audio never worked that way:
- flutter_webrtc has no public way to push external PCM into a track.
- So hosts captured the microphone a second time with `getUserMedia`.
- That capture was outside the Capture stream, the Sound floor, Mute, the Injected capture source and the Session's echo graph.
- Hosts also played the far end through a second graph. AI voice was missing from WebRTC's echo reference and leaked into the meeting.

Video went the same way (ADR-0032). Every meeting had two capture owners and two playback graphs, and no automated run could reach the wire.

## Decision

The WebRTC Transport plugin now owns the Media plane. It builds the PeerConnection factory natively, with its own audio device:
- **iOS, macOS and Android:** from the webrtc-sdk binaries flutter_webrtc already ships, through each SDK's public API.
- **Windows and Linux:** from unmodified Google libwebrtc, which the library builds on its own hosts (see *Windows and Linux engine*).

Nothing needs a fork, a libwebrtc patch or a flutter_webrtc Dart API.

The plugin owns every Peer link of the Session: transceivers, codecs, the ICE agent, ICE restart and stats. Capture, playback, device selection and permission stay with the Session.

The host (TruCom) owns UI, consent, roster, chat, the AI backend protocol and signaling. It carries each Peer link's Signals over its own transport and delivers the far side's. Neither the Session nor a Peer link opens a socket.

The Session still has no PeerConnection or MediaStream types. The Peer link lives in the plugin package.

## Audio

- **One Capture stream, one Capture connector.** Each frame passes Mute, the Sound floor and the Render gate once. Then the Capture connector hands it:
  - to every Peer link, at the Meeting Format;
  - to the AI tap, at the Session's capture Format.

  No consumer gets a different processing of it.
- **24 kHz is the AI default.** The capture Format stays PCM16 mono 24 kHz by default (`AudioTranscoder.defaultEdge`), so the AI backend keeps subscribing to `session.capture` unchanged.
- **The meeting runs at the device rate.** A Session started with the Media plane captures at the rate the device runs at start, typically 48 kHz. That rate is the Meeting Format.
  - The library does not resample it for the wire. The Opus encoder negotiates its own rate.
  - The AI tap is one on-device conversion from the native capture rate, in one stage. It has no exception: a mid-Session native rate change does not add a second converter (see Consequences).
- **The spike's 48 kHz contract is replaced.** The spike proposed one 48 kHz mono contract for everything. A Session without the Media plane (lobby, AI-only) captures as it does today.
- **Music mode fits without a redesign.**
  - Every frame that crosses the native boundary carries its rate, channel count, sample format, sequence number and flags (silence, underrun), in fixed 10 ms frames.
  - The rings and the resampler are generic over rate and channel count.
  - The AI tap's single converter does downmix and resample as one stage.
  - Music mode itself is only a choice of which processing to switch off. It is designed for here, not built.
- **Send path.** The Session's processing runs in Dart today, so the connector writes each frame over FFI into a native ring. The WebRTC clock drains the ring every 10 ms. What drains it on each platform:

  | Platform | What drains the ring |
  | --- | --- |
  | Apple | A custom `RTCAudioDevice` on the Session's engine |
  | Android | The `onBuffer` callback of a recordingless `JavaAudioDeviceModule` |
  | Windows and Linux | The record thread of the library audio device module |
  | Web | An AudioWorklet |

  On underrun the drain sends a counted silence frame and never stalls, so remote VAD never sees a gap (the Mute rule).
- **Where the native code lives.** The rings and the resampler are C in a workspace-only, non-web package (`flutter_ai_communications_media_core`, `publish_to: none`) built with Native Assets.
- **Moving the processing native.** The native-rate resampler is in the C core from phase A (A2). A later PR (C2) moves Mute, the floor, the gate and Duck into the same core. That removes the Dart round trip, about 20–40 ms, and is required before Music mode.
- **WebRTC's own audio processing is off on every path that sends the Capture stream,** because the Capture stream is already processed. Otherwise AEC3 would run a second time on audio the platform already cancelled.
  - On the Windows and Linux engine, the audio processing module is null.
  - During Windows staging only, the Device-audio Peer link uses the default APM (AEC3); it is not a Capture-stream path.
- **Far-end audio plays through Session playback, beside AI voice.** WebRTC decodes it, and the plugin mixes it into the Session's output:

  | Platform | How Far-end audio reaches Session playback |
  | --- | --- |
  | Apple | An `AVAudioSourceNode` in the Session's engine |
  | Android | The Session's `VOICE_COMMUNICATION` AudioTrack, with WebRTC playout disabled |
  | Windows and Linux | The playout thread of the library audio device module pulls the mix into a ring that the playback pump reads in the same tick it writes the device |
  | Web | An `HTMLAudioElement` the library owns, routed with `setSinkId` |

  - The platform echo canceller therefore references both AI voice and the humans, and render routing stays the Session's.
  - On a Device-audio Peer link, libwebrtc's own device plays Far-end audio instead.
  - On Apple and Android, Far-end audio never crosses Dart. The Session gets Far-end activity and level as events, for the Render gate, the visualizer and Duck.
- **Full duplex.** The local user, AI voice and remote humans may all sound at once.
  - Local Barge-in flushes AI voice only, never Far-end audio.
  - A remote human speaking Ducks AI voice by about 12 dB, and it recovers afterwards.
  - Duck is a Session setting, on by default. It is carried in Session settings, not in the Transport plugin.
  - Duck is a gain on the AI voice input of the native mix, so AI voice that is already queued ducks too.
  - Whether the AI backend also treats remote speech as an interruption is the host's protocol, not the library's.
- **ADR-0033 is unchanged.** An open Echo path still applies the Render gate while Noise cancelling is on, and Far-end audio counts as rendering. On a macOS mismatched Pair that makes the meeting half-duplex for the local user. Accepted for now (F7); C4 is the follow-on.

## Windows and Linux engine

flutter_webrtc's desktop binary is the `webrtc-sdk/libwebrtc` C++ wrapper. It always creates libwebrtc's platform audio device module and has no API to keep that module off the devices. Making it stop would need a libwebrtc change, and James ruled that out (2026-12-05).

So the plugin brings its own stack on Windows and Linux:
- **The binary.** Unmodified Google libwebrtc, at the same milestone as the mobile binaries (m150). The library builds it with `gn` arguments only, by a script run on James's own hosts (the Ubuntu dev host for Linux, JamieAIWindows for Windows), and attaches the artifacts to a FAC release as pinned assets. There is no cloud or paid large runner.
- **The shim.** A small C++ shim with a C ABI (`fac_rtc_*`), compiled and linked by a Native Assets hook in `flutter_ai_communications_webrtc`. Only the `fac_rtc_*` symbols are exported.
- **The library audio device module** is the factory's only audio device. It is libwebrtc's public `webrtc::AudioDeviceModule` interface, implemented over the A2 rings:
  - it records from the send ring;
  - it plays into the receive ring;
  - it opens no microphone or speaker.

  This is the same pattern as `RTCAudioDevice` on Apple and the recordingless module on Android.
- **Interop.** The full libwebrtc stack is unchanged: ICE, DTLS-SRTP, Opus with DTX and FEC, NetEq, GoogCC, and the video codecs. Interop is therefore what Chrome and flutter_webrtc peers already have.
- **The fallback** is to stop and ask James. If building unmodified libwebrtc on those hosts proves infeasible, nothing is shipped from a third-party archive. LiveKit's `libwebrtc` Rust crate has the same design, but it ships a patched libwebrtc, so it is an option only if James explicitly approves it as a new decision.
- **Video codecs.** VP8 and VP9 only. There is no H.264 on Windows and Linux. This is revisited only if interop demands it.

Only a real libwebrtc bug may be fixed upstream, and only with James's explicit approval.

## Windows is staged

Windows has no library echo cancellation. Until it does, a Windows meeting uses a Device-audio Peer link:
- **Audio:** the plugin's factory on Windows uses libwebrtc's platform audio device module and the default audio processing module. That module captures, echo-cancels (AEC3) and plays the meeting audio.
- **Device selection:** the plugin points the module at the Session's resolved Pair by WASAPI endpoint id, and re-points it on every Route convergence. So device selection still follows Endpoint preference and Explicit selection.
- **Permission:** the module opens the microphone after `start()`. Windows desktop apps get no runtime prompt. The privacy setting that governs access is the one the Session's own capture already passed in `start()`. If the module still cannot open the microphone, the Peer link reports that as a typed value. A Peer link never prompts.
- **AI and tests:** the AI tap still comes from the Session's capture. So the Injected capture source drives AI tests on Windows, but not meeting audio. VB-Audio Cable is the OS-level path for meeting audio.
- **Accepted leak:** AI voice played by the Session is not in AEC3's reference during this stage, so on speakers it can leak into the meeting.

This is a time-limited exception to ADR-0003. Windows moves to the Capture stream in the PR that adds Windows echo cancellation; from then on the factory uses the library audio device module, as Linux does. macOS, Linux, iOS, Android and web move first. Windows video goes through the library in the same release as the other platforms.

## Video in the same initiative

Audio and video ship to the host as one initiative. Audio lands first and is independently testable.
- Each send source's Production video path ends in a library video source on every Peer link, so ADR-0013 holds on calls again.
- Inbound video lands on library Video surfaces, and the host stops importing `RTCVideoView`.
- System audio on screen send is its own audio track on each Peer link (the Screen audio track), never mixed into the Capture stream (ADR-0023).
- ADR-0032's host-track processing stays until library video is on the wire on every platform, then it is removed.
- On Windows and Linux, video uses the same engine. The Production video path feeds a native video source, and each inbound track feeds a sink that writes a Flutter texture.

The initiative is done only when camera and screen go through the library, with an Injected camera source and an Injected screen source under ADR-0035's rules.

## Automation

The target is every TruCom and AI surface, end to end, driven from virtual sources:
- the Injected capture source, Injected camera source and Injected screen source;
- Synthetic endpoint events;
- the Playback tap with Silent render;
- a loopback Peer link inside one Session.

Only switching real devices and listening on real devices stay human.

Every debug source follows ADR-0035 (PR1, #168, merged as #178; ADR-0035 MUST 21). The rule:
- it is compiled only under `kDebugMode`;
- it lives in one debug-only folder per package that needs one, each exported only through that package's own debug entry (F22; ADR-0035 is amended);
- it is reached through one guarded host call;
- the release-AOT marker guard proves it is absent from release builds.

## Packaging

- Packages are workspace-only: a new package is a pub workspace member with `resolution: workspace` and `publish_to: none`. `_media_core` is one, and the webrtc package stays off pub.dev.
- flutter_webrtc stays a dependency only for its Apple and Android WebRTC binaries, pinned in lockstep with its webrtc-sdk build, for now. The Windows and Linux libwebrtc is the library's own build, pinned by sha256.
- A host must not run flutter_webrtc media beside the Media plane: field trials and the Apple audio session are process-global.

## Considered options

- **flutter_webrtc owns capture and the library only selects devices.** Rejected:
  - the bytes on the wire are not the Capture stream;
  - the Injected capture source cannot reach the wire;
  - AI voice is missing from the echo reference.

  This is today's state.
- **Fork flutter_webrtc for an external-PCM source.** Unnecessary once the library owns the factory, and a fork is a standing rebase cost.
- **Apple manual rendering in flutter_webrtc's factory.** Rejected: it fails on the Simulator, paces from the wall clock, and takes flutter_webrtc's single observer slot.
- **Windows and Linux on flutter_webrtc's libwebrtc wrapper, with an upstream wrapper change (`SetAudioRecording` and `SetAudioPlayout`).** Rejected: James's rule against libwebrtc changes. Without the change, the wrapper's audio device opens the default devices beside the Session's for good.
- **Windows and Linux on a third-party prebuilt libwebrtc (crow-misia, Shiguredo).** Rejected for shipping: both patch libwebrtc. They are usable only to start development before the library's own build exists.
- **Windows and Linux on LiveKit's Rust `libwebrtc` crate.** Not the fallback: it ships a patched libwebrtc, which the no-patch rule forbids (plan F21). It becomes an option only if James explicitly approves it as a new decision. It also brings a Rust toolchain and a pre-1.0 API.
- **A pure-Dart or lightweight stack (webrtc-rs, str0m, libdatachannel with Opus).** Rejected: none has NetEq-class jitter buffering and loss concealment, and most lack production congestion control. medea-flutter-webrtc had the right design but is archived.
- **One engine on every platform (the library's own libwebrtc on mobile too).** Rejected for now. The mobile SDKs already take a custom audio device through public APIs, and their hardware codecs live in the SDK layers.
- **One 48 kHz mono stream for everything (the spike).** Replaced: the realtime AI defaults to 24 kHz, and the meeting runs at the device rate, so a fixed 48 kHz adds a resample on one side or the other.
- **The host resamples for its AI client.** Rejected: the host would own a converter and could diverge from the wire. The AI tap belongs to the library.
- **Move Windows to the Capture stream now (headsets, or the Render gate on speakers).** Rejected: half-duplex speaker meetings are worse than AEC3 until the library has Windows echo cancellation.

## Consequences

- **ADR-0003 is amended.**
  - The Capture stream reaches its consumers at two Formats. "The same bytes" therefore now means the same frames, at the same instants, with the same processing, each at its edge Format.
  - The Device-audio Peer link is a stated, time-limited exception.
  - The AGENTS.md non-negotiable says the same.
- **ADR-0008 is amended.** A Media plane Session's capture edge has two declared Formats: the capture Format for the AI tap, and the Meeting Format for Peer links.
- **ADR-0008 has no exception for the AI tap.**
  - If the native rate changes mid-Session (for example a route to a 16 kHz hands-free device), the adapter converts to the Meeting Format, so a Peer link never sees a rate change (ADR-0004).
  - The native-rate resampler is in phase A (A2), so the AI tap and each Peer link convert from the native frames. The AI tap keeps one converter on that route.
- **No WebRTC device beside the Session's.** On Linux, and on Windows after its echo cancellation lands, libwebrtc opens no microphone or speaker. During Windows staging it opens exactly the Session's resolved Pair.
- **The library builds desktop libwebrtc, on James's own hosts.**
  - A milestone bump means a script run on those hosts and new pins, about 0.25–0.5 engineer-weeks each.
  - The Windows and Linux binary and the mobile binaries move to a new milestone together.
- **Web capture comes first.** It must move to an AudioWorklet before it can feed a Peer link or a gap-free AI tap.
- **Docs that said the host owns the PeerConnection now point here:**
  - ADR-0028 and ADR-0030;
  - the README and AGENTS.md;
  - `docs/host-webrtc-narrative.md`, `docs/spec-video-v1.md` and `docs/spec-screen-v1.md`;
  - the webrtc package README.

  The shipped API stays until the PRs in the plan land.
- **`CONTEXT.md` adds these terms:** Media plane, Peer link, Signal, Capture connector, Meeting Format, AI tap, Music mode, AI voice, Far-end audio, Duck, Device-audio Peer link, Library audio device module, Screen audio track, Silent render, Injected camera source, Injected screen source, Synthetic endpoint event. The Debug harness terms (Injected capture source, Debug harness, Injected Endpoint, Endpoint override, Capture source seam, Playback tap) came with PR1 (#178).

## Decisions recorded

James decided these on 2026-12-05. They are in the plan's section 8. Ten are resolved and C3 is deferred:
- **Build.** No cloud or paid large runner. Unmodified libwebrtc is built on James's own hosts by a script, and the artifacts go on a FAC release. If that is infeasible, stop and ask James (the LiveKit Rust crate is an option only if he approves it as a new decision). The plan's A6a does not start until the orchestrator says go.
- **No upstream libwebrtc change** unless it fixes a genuine libwebrtc bug, and then only with explicit approval.
- **F5.** The native-rate resampler moves from C2 into phase A (A2), so the AI tap never has two converters. The exception is removed.
- **F7.** A macOS mismatched Pair being half-duplex in meetings (ADR-0033) is acceptable for now. C4 stays a follow-on.
- **F13.** `publish_to: none` for every new package. The webrtc package stays off pub.dev.
- **F14.** Every remote counts as human for Duck. TruCom marks AI participants.
- **F16.** VP8 and VP9 only on Windows and Linux. No H.264 unless interop demands it.
- **F17.** flutter_webrtc stays for the Apple and Android binaries for now.
- **AGENTS.md.** The reworded one-capture-stream non-negotiable is accepted.
- **Windows.** The head is JamieAIWindows. C1 comes after the audio phase and uses AEC3 from the shipped binary.
- **F22 (James, 2026-12-06).** The Debug harness keeps its rules, but gets one debug-only folder per package that needs one, because the injected camera and screen sources and the synthetic endpoint events need native and Dart debug code in several packages. Each folder is exported only through that package's own debug entry and imported only by the example. All are covered by the same `tool/debug_harness_guard.dart`, marker list and release and profile scan, and the host still makes one guarded `install` call. AGENTS.md and ADR-0035 are amended. The guard's folder check is generalised when the first non-core debug folder lands, as part of that PR.
