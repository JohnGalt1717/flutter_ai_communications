# The library owns the WebRTC media plane; the host owns signaling

Status: accepted (James, 2026-12-05). Supersedes ADR-0018. Amends ADR-0003, ADR-0028 and ADR-0030. Retires ADR-0032 once library video reaches the wire. Restores ADR-0013 on calls. Answers #174. Evidence: the spike `docs/spikes/webrtc-audio-media-plane.md` on branch `t3/spike-webrtc-audio-media-plane` (1add2c2). The PR order is in `docs/plans/media-plane-pr-breakdown.md`.

ADR-0018 had the host construct the PeerConnection and addTrack the library's Send tracks. Audio never worked that way. flutter_webrtc has no public way to push external PCM into a track, so hosts captured the microphone a second time with `getUserMedia`. That capture was outside the Capture stream, the Sound floor, Mute, the Injected capture source and the Session's echo graph. Hosts also played the far end through a second graph, so AI voice was missing from WebRTC's echo reference and leaked into the meeting. Video went the same way (ADR-0032). Every meeting had two capture owners and two playback graphs, and no automated run could reach the wire.

The WebRTC Transport plugin now owns the Media plane. It builds the PeerConnection factory natively, with its own audio device, from the WebRTC binaries flutter_webrtc already ships. That needs no fork and no flutter_webrtc Dart API. The plugin owns every Peer link of the Session: transceivers, codecs, the ICE agent, ICE restart and stats. Capture, playback, device selection and permission stay with the Session. The host (TruCom) owns UI, consent, roster, chat, the AI backend protocol and signaling. It carries each Peer link's Signals over its own transport and delivers the far side's. Neither the Session nor a Peer link opens a socket. Session still has no PeerConnection or MediaStream types; the Peer link lives in the plugin package.

## Audio

- **One Capture stream, one Capture connector.** Each frame passes Mute, the Sound floor and the Render gate once. Then the Capture connector hands it to every Peer link at the Meeting Format and to the AI tap at the Session's capture Format. No consumer gets a different processing of it.
- **24 kHz is the AI default.** The capture Format stays PCM16 mono 24 kHz by default (`AudioTranscoder.defaultEdge`), so the AI backend keeps subscribing to `session.capture` unchanged.
- **The meeting runs at the device rate.** A Session started with the Media plane captures at the rate the device runs at start, typically 48 kHz: the Meeting Format. The library does not resample it for the wire, and the Opus encoder negotiates its own rate. The AI tap is one on-device resample from the Meeting Format.
- **The spike's 48 kHz contract is replaced.** The spike proposed a single 48 kHz mono contract for everything. A Session without the Media plane (lobby, AI-only) captures as it does today.
- **Music mode fits without a redesign.**
  - Every frame that crosses the native boundary carries its rate, channel count, sample format, sequence number and flags (silence, underrun), in fixed 10 ms frames.
  - The rings and the resampler are generic over rate and channel count.
  - The AI tap's single converter does downmix and resample as one stage.
  - Music mode itself is only a choice of which processing to switch off. It is designed for here, not built.
- **Send path.**
  - Today the Session's processing runs in Dart. The connector therefore writes each frame over FFI into a native ring.
  - The WebRTC clock drains the ring every 10 ms:
    - Apple: a custom `RTCAudioDevice` on the Session's engine.
    - Android: the `onBuffer` callback of a recordingless `JavaAudioDeviceModule`.
    - Windows and Linux: the feeder of a custom libwebrtc audio source.
    - Web: an AudioWorklet.
  - On underrun it sends a counted silence frame and never stalls, so remote VAD never sees a gap (the Mute rule).
  - The rings and resampler are C in a workspace-only, non-web package built with Native Assets.
  - A later PR moves Mute, the floor, the gate and Duck into the same C core. That removes the Dart round trip (about 20–40 ms) and is required before Music mode.
- **WebRTC's own audio processing is off** on every library-owned path, because the Capture stream is already processed. Otherwise AEC3 would run a second time on audio the platform already cancelled.
- **Far-end audio plays through Session playback, beside AI voice.**
  - WebRTC decodes it and the plugin mixes it natively into the Session's output:
    - Apple: an `AVAudioSourceNode` in the Session's engine.
    - Android: the Session's `VOICE_COMMUNICATION` AudioTrack, with WebRTC playout disabled.
    - Windows and Linux: a pre-gain track sink with remote volume 0, into a ring the playback pump reads.
    - Web: an `HTMLAudioElement` the library owns, routed with `setSinkId`.
  - The platform echo canceller therefore references both AI voice and the humans, and render routing stays the Session's.
  - On Apple and Android it never crosses Dart. The Session gets Far-end activity and level as events, for the Render gate, the visualizer and Duck.
- **Full duplex.** The local user, AI voice and remote humans may all sound at once.
  - Local Barge-in flushes AI voice only, never Far-end audio.
  - A remote human speaking Ducks AI voice by about 12 dB, and it recovers after. A Session setting turns Duck off.
  - Duck is a gain on the AI voice input of the native mix, so AI voice that is already queued ducks too.
  - Whether the AI backend also treats remote speech as an interruption is the host's protocol, not the library's.
- **ADR-0033 is unchanged.** An open Echo path still applies the Render gate while Noise cancelling is on, and Far-end audio counts as rendering. On a macOS mismatched Pair that makes the meeting half-duplex for the local user. This is flagged, not decided here.

## Windows is staged

Windows has no library echo cancellation. Until it does, a Windows meeting uses a Device-audio Peer link:

- libwebrtc's platform device captures, echo-cancels (AEC3) and plays the meeting audio.
- The plugin points that device at the Session's resolved Pair, so device selection still follows Endpoint preference and Explicit selection.
- The AI tap still comes from the Session's capture. The Injected capture source therefore drives AI tests on Windows, but not meeting audio; VB-Audio Cable is the OS-level path for that.
- AI voice played by the Session is not in AEC3's reference during this stage, so on speakers it can leak into the meeting. That is accepted.

This is a time-limited exception to ADR-0003. Windows moves to the Capture stream in the PR that adds Windows echo cancellation. macOS, Linux, iOS, Android and web move first. Windows video goes through the library in the same release as the other platforms.

## Video in the same initiative

Audio and video ship to the host as one initiative. Audio lands first and is independently testable.

- Each send source's Production video path ends in a library video source on every Peer link, so ADR-0013 holds on calls again.
- Inbound video lands on library Video surfaces, and the host stops importing `RTCVideoView`.
- System audio on screen send is its own Peer link audio track, never mixed into the Capture stream (ADR-0023).
- ADR-0032's host-track processing stays until library video is on the wire on every platform, then it is removed.

The initiative is done only when camera and screen go through the library, with an Injected camera source and an Injected screen source under ADR-0035's rules.

## Automation

The target is every TruCom and AI surface, end to end, driven from virtual sources:

- the Injected capture source, Injected camera source and Injected screen source;
- Synthetic endpoint events;
- the Playback tap with Silent render;
- a loopback Peer link inside one Session.

Only switching real devices and listening on real devices stay human. Every debug source follows ADR-0035 (Fulcrum `Apps/AGENTS.md` MUST 21): `kDebugMode` only, one folder, one guarded host call, and the release-AOT marker guard.

## Packaging

- Packages are workspace-only: a new package is a pub workspace member with `resolution: workspace` and `publish_to: none`.
- flutter_webrtc stays a dependency only for its WebRTC binaries, pinned in lockstep with its webrtc-sdk build.
- A host must not run flutter_webrtc media beside the Media plane: field trials and the Apple audio session are process-global.

## Considered options

- **flutter_webrtc owns capture and the library only selects devices.** Rejected:
  - the bytes on the wire are not the Capture stream;
  - the Injected capture source cannot reach the wire;
  - AI voice is missing from the echo reference.
  This is today's state.
- **Fork flutter_webrtc for an external-PCM source.** Unnecessary once the library owns the factory, and a fork is a standing rebase cost.
- **Apple manual rendering in flutter_webrtc's factory.** Rejected: it fails on the Simulator, paces from the wall clock and takes flutter_webrtc's single observer slot.
- **A pure-Dart WebRTC stack.** Rejected: no NetEq, congestion control, simulcast or hardware codecs.
- **One 48 kHz mono stream for everything (the spike).** Replaced: the realtime AI defaults to 24 kHz, and the meeting runs at the device rate, so a fixed 48 kHz adds a resample on one side or the other.
- **The host resamples for its AI client.** Rejected: the host would own a converter and could diverge from the wire. The AI tap belongs to the library.
- **Move Windows to the Capture stream now (headsets, or the Render gate on speakers).** Rejected: half-duplex speaker meetings are worse than AEC3 until the library has Windows echo cancellation.

## Consequences

- **ADR-0003 is amended.** The Capture stream reaches its consumers at two Formats, so "the same bytes" now means the same frames, at the same instants, with the same processing. The Device-audio Peer link is a stated, time-limited exception.
- **ADR-0008 has one known exception.** If the native rate changes mid-Session (a route to a 16 kHz hands-free device), the adapter converts to the Meeting Format so a Peer link never sees a rate change (ADR-0004). Until the C core processes at the native rate, the AI tap has two conversions in series on that route.
- **Linux and the Windows staging still open devices beside the Session's.** libwebrtc's device module opens the default devices until the wrapper exposes `SetAudioRecording` and `SetAudioPlayout`. Until then the plugin points them at the resolved Pair, and an upstream PR is part of the plan.
- **Web capture comes first.** It must move to an AudioWorklet before it can feed a Peer link or a gap-free AI tap.
- **Docs that said the host owns the PeerConnection point here.** They are ADR-0028, ADR-0030, the README, AGENTS.md, `docs/host-webrtc-narrative.md`, `docs/spec-video-v1.md` and the webrtc package README. The shipped API stays until the PRs in the plan land.
- **`CONTEXT.md` adds new terms:** Media plane, Peer link, Signal, Capture connector, Meeting Format, AI tap, Music mode, AI voice, Far-end audio, Duck, Device-audio Peer link, Injected camera source, Injected screen source, Synthetic endpoint event, Playback tap.
