# Spike: FAC owns the WebRTC media plane (audio first)

Status: research spike, 2026-12-05. Design only. Nothing here is built or run on a device. This doc does not change an ADR or `CONTEXT.md`. Terms marked *(proposed)* must go through `/domain-modeling` before any code.

> Copied from branch `t3/spike-webrtc-audio-media-plane` (1add2c2) so ADR-0036 cites a file on the same branch. Decisions since: ADR-0036 replaces the 48 kHz contract (5.2) with 24 kHz for the AI and the device rate for the meeting. James ruled out any libwebrtc change (2026-12-05), so section 3.3's wrapper design, its upstream fix, and risk K2 are superseded by `docs/spikes/desktop-webrtc-engine.md`: Windows and Linux use the library's own stack on unmodified libwebrtc with its own audio device module.

Question (from the FAC unification plan, section 5.1, risk R1): FAC owns all WebRTC media. That covers capture, playout, device selection and the PeerConnection media plane. TruCom keeps only UI and signaling. One FAC Capture stream (ADR-0003) feeds both the AI backend stream and a WebRTC audio track. Remote audio plays through FAC playout, so echo cancellation and routing stay FAC's. Is this feasible on iOS, Android, web, macOS, Windows and Linux, and how?

Later scope added three more questions: injected video and screen sources, simulated device and route events, and mobile injection paths. It also asked exactly what in FAC blocks full E2E automation, and asked for R4 (virtual devices in the Windows and macOS catalogs).

## 0. Answer

**Feasible on all six platforms, using the WebRTC binaries FAC already pulls in through flutter_webrtc. No fork is needed.** The key fact is that FAC will own the PeerConnection, so FAC builds its own PeerConnection factory natively and picks its own audio device. flutter_webrtc's missing "push PCM into a track" API stops mattering, because we never use flutter_webrtc's factory or Dart API.

| Platform | (a) Send FAC Capture stream bytes as a WebRTC audio track | (b) Remote audio out through FAC playout | Mic/speaker opened by WebRTC? | Verdict |
| --- | --- | --- | --- | --- |
| iOS | FAC's own `RTCPeerConnectionFactory` with a custom `RTCAudioDevice`. FAC calls `deliverRecordedData` with connector frames | The same `RTCAudioDevice`: FAC's engine pulls `getPlayoutData` (already mixed) from an `AVAudioSourceNode` on its own output, so VoiceProcessingIO sees the far end | No: the device is FAC's | **Feasible, clean.** Also works on the Simulator |
| macOS | Same as iOS (the same Swift code) | Same as iOS. An open Echo path still gets the Render gate (see risk K4) | No | **Feasible, clean** |
| Android | FAC's own `PeerConnectionFactory` with `JavaAudioDeviceModule` in *recordingless* mode (`setAudioRecordEnabled(false)`). An `AudioBufferCallback` fills every 10 ms buffer from the connector | `PeerConnection.setAudioPlayout(false)`: the `NullAudioPoller` keeps decoding at 48 kHz. A remote `AudioTrack.addSink` gets PCM, which FAC writes to its own `USAGE_VOICE_COMMUNICATION` AudioTrack | No `AudioRecord`, no WebRTC `AudioTrack` | **Feasible, clean** |
| Windows | FAC's own `RTCPeerConnectionFactory` (libwebrtc wrapper) with `CreateAudioSource(kCustom)` + `CaptureFrame`. This skips the ADM and WebRTC's APM | Remote `RTCAudioTrack::AddSink` plus `SetVolume(0)`. The sink sees audio before the gain is applied | **Yes, today:** the ADM still opens the default mic and speaker while sending or receiving. Fixing it needs a small upstream wrapper change (section 3.3) | **Feasible with a known wart.** The wart is removable upstream. Separate gap: Windows has no library AEC (K3) |
| Linux | Same as Windows | Same as Windows. Speex AEC keeps working, because the far-end reference is what FAC writes to Pulse | Same wart as Windows | **Feasible with the same wart** |
| Web | An `AudioWorkletNode` (fed from the Capture stream) into a `MediaStreamAudioDestinationNode`, then `RTCPeerConnection.addTrack` | FAC plays the remote track through an `HTMLAudioElement` it owns (`setSinkId` for routing) and taps a copy into its graph for levels. That keeps the browser AEC's far-end reference | Browser-owned | **Feasible, but FAC web capture must be rewritten first.** Today it polls an `AnalyserNode` on a timer, which is not gap-free (section 3.4) |

**Rejected:**
- Letting flutter_webrtc own capture while FAC owns only selection. That breaks ADR-0003, the fake mic, and one-graph AEC (section 4).
- A flutter_webrtc fork (not needed).
- dart:ffi straight into libwebrtc (it is a C++ ABI, so a C shim is needed anyway).
- A pure-Dart WebRTC stack (no NetEq, congestion control or simulcast, and months of work).

**The one structural cost:** floor, Mute, and the Render gate run in Dart (`flutter_ai_communications/lib/src/session.dart:1188`, `:1288-1295`). So the Capture stream exists in Dart, and the connector has to hand Dart bytes back to native. Dart FFI into a native ring buffer does that, with the WebRTC clock draining the ring. It adds roughly 20–40 ms of send latency. A later option moves floor, Mute and the gate to native C (Native Assets), which removes the round trip without breaking ADR-0003 (section 5.3).

## 1. Evidence base (versions)

| Thing | Version | Where read |
| --- | --- | --- |
| flutter_webrtc | 1.7.0 (latest on pub.dev, 2026-11-27). FAC pins `>=1.6.2 <1.7.0` today (`packages/flutter_ai_communications_webrtc/pubspec.yaml`) | pub.dev archive, unpacked |
| webrtc-sdk (Android AAR, Apple xcframework) | `150.7871.09` (flutter_webrtc 1.7.0). The Android pin in FAC is `150.7871.01` | GitHub `webrtc-sdk/webrtc` branch `m150_release`. Apple headers came from the shipped `WebRTC.xcframework.zip` (checksum matched flutter_webrtc's Package.swift) |
| libwebrtc (Windows/Linux C++ wrapper) | `m150.7871.09` (`third_party/libwebrtc_version.ini` in flutter_webrtc 1.7.0) | GitHub `webrtc-sdk/libwebrtc` branch `main` |
| LiveKit Swift SDK (prior art) | 2.20.1, `livekit/webrtc-xcframework` 150.7871.08 | GitHub |
| FAC | `83e311a` (this branch's base) | this worktree |

Every claim below cites one of these. Anything not read in source is marked **VERIFY**.

## 2. What FAC has today (relevant facts)

| | iOS | Android | macOS | Windows | Linux | Web |
| --- | --- | --- | --- | --- | --- | --- |
| Capture API | `AVAudioEngine` input tap, 1024 frames (`ios/.../FlutterAiCommunicationsPlugin.swift:471,525`) | `AudioRecord` with `VOICE_COMMUNICATION` (`android/.../FlutterAiCommunicationsPlugin.kt:568-575`) | One duplex `AVAudioEngine`, 1024-frame tap (`macos/.../FlutterAiCommunicationsPlugin.swift:532-591`) | WASAPI shared mode in Dart FFI, driven by a 10 ms Dart `Timer` (`windows/lib/src/wasapi_windows.dart:368-370,471-498`) | Pulse async API in Dart FFI, `NativeCallable.listener` (`linux/lib/src/pulse_backend.dart:1187-1199`) | `getUserMedia` → `AnalyserNode`, polled by a Dart `Timer.periodic` (`web/lib/flutter_ai_communications_web.dart:333-381`) |
| Native edge rate | Engine input rate (negotiated) | Requested rate, then a fallback list (`AndroidCapturePolicy.kt:13-15`) | **Fixed at 24 kHz** (`:83`) | 24k, then 48k, then 16k (`:419`) | **Fixed at 24 kHz** (`pulse_backend.dart:18-20`) | `AudioContext.sampleRate` |
| AEC | VoiceProcessingIO (`IosVoiceProcessingPolicy.swift:32-53`) | Platform effects through `VOICE_COMMUNICATION` and `MODE_IN_COMMUNICATION` | VoiceProcessingIO only on a same-device Pair, otherwise an open path plus the Render gate (ADR-0033) | **None library-owned.** Only `AudioCategory_Communications`, best-effort (`wasapi_windows.dart:394-412`) | Speex. The reference is the PCM FAC writes to Pulse (`pulse_backend.dart:513-521,1399-1405`) | Browser defaults (no constraints set, `:253-259`) |
| Playout entry | MethodChannel `play` → `scheduleBuffer` | `"play"` → AudioTrack `MODE_STREAM` | `play` → `scheduleBuffer`, buffers dropped beyond 12 (`:82,1016-1071`) | Dart FFI. Writes beyond the 20 ms of free space are **dropped** (`:153-177`) | Dart FFI, at most 100 ms queued in the daemon | `AudioBufferSourceNode`s |
| Floor, Mute, Render gate | **Dart**: `session.dart:1188` (Mute = zero frames), `:1288-1295` (gate, then floor) | same | same | same | same, plus Speex in the adapter first | same |
| Native capture or playout hook for another plugin | **None on any platform.** The only cross-plugin native link is video (`webrtc/android/.../TrackProcessor.kt:8-9`) | | | | | |
| Production video path wired to WebRTC | No. The host's flutter_webrtc camera is sent (ADR-0032). `attachProductionVideoPathNative` is implemented only on Windows (`windows_plugin.cpp:209`). The platform-interface default is a no-op (`flutter_ai_communications_platform.dart:270`) | | | | | |

Two side findings from this read, outside the spike, that should be filed as issues:
- **Web duplex appears to route the mic to the speakers:** `analyser.connect(context.destination)` when playback is wanted (`web/lib/flutter_ai_communications_web.dart:338-339`). VERIFY in a browser.
- **The plan's claim that "FAC's Linux backend already honors the OS bridge" (section 0.2) does not hold for a capture Session.**
  - `PULSE_SOURCE` applies only when `pa_stream_connect_record` gets a null device (`pulse_backend.dart:1260-1262`).
  - `CommunicationsManager` always passes the resolved catalog id (`communications_manager.dart:195-227`).
  - The `.monitor` source the harness uses is filtered out of the catalog (`pulse_backend.dart:659-661`).
  - So FAC captures the real default source. On a head with no real source, `start()` returns `StartUnavailable`.
  - Zero-code fix for Layer A: expose the null sink as a real source with `pactl load-module module-remap-source master=vf_mic_ROLE.monitor source_name=vf_mic_ROLE_src`, then `pactl set-default-source vf_mic_ROLE_src`. It then lists as a normal source and is the OS default. VERIFY on a Linux head.

## 3. Per platform

### 3.1 iOS and macOS (shared Swift)

**Shipped binary** (`WebRTC.xcframework`, 150.7871.09, the same headers for iOS and macOS):
- `RTCPeerConnectionFactory.h:59-62`: `initWithEncoderFactory:decoderFactory:audioDevice:` takes an `id<RTCAudioDevice>`. The protocol is public in `RTCAudioDevice.h`.
- The device drives the timing: it calls the delegate's `deliverRecordedData` (send) and `getPlayoutData` (receive, already mixed across remote tracks). An internal buffer re-cuts input into 10 ms (`sdk/objc/native/src/objc_audio_device.mm:449,495,529`).
- Int16 interleaved. Rate and buffer come from the device's `deviceInputSampleRate` and `inputIOBufferDuration`. Use mono: the pre-filled path passes `num_frames` as samples (`:449`), which looks wrong for stereo.
- Each block must be called from one thread until `notifyAudioInput/OutputInterrupted` (`:436,509`).
- The device reports no built-in AEC (`:730`), so WebRTC turns on its software APM by default (`media/engine/webrtc_voice_engine.cc:538-541`). FAC must call `[track setAudioProcessingOptions:[RTCAudioProcessingOptions rawOptions]]` (`RTCAudioTrack.h:145`). Otherwise AEC3 runs a second time on audio VoiceProcessingIO already cancelled. VERIFY that `rawOptions` turns off every APM stage.
- `RTCAudioDevice.h`: "Implementation is fully responsible for configuring application's AVAudioSession." That is exactly FAC's ownership model.

**Design:**
- **Send:** the connector ring (section 5.2) is drained by a FAC thread that calls `deliverRecordedData` every 10 ms. It is clocked by FAC's input tap callback, so there is no drift against the mic. The injected source clocks itself the same way.
- **Receive:** an `AVAudioSourceNode` in FAC's existing `AVAudioEngine` calls `getPlayoutData` on the render thread and mixes into `mainMixerNode`. The far end then sits in VoiceProcessingIO's reference path, and routing is the engine's output, which FAC already controls. The output hardware is the clock. Remote audio never crosses Dart.
- The Session still needs playback state for barge-in, the Render gate and the visualizer, so the node reports level and active state to Dart as events (section 5.4).
- Works on the Simulator. Manual rendering does not (below).

**Alternative (rejected), manual rendering inside flutter_webrtc's factory:**
- `RTCAudioDeviceModule setManualRenderingMode:` (`RTCAudioDeviceModule.h:363`), plus an engine observer that inserts a source node (`configureInputFromSource:…`, `:185`), plus `RTCAudioTrack addRenderer:` (`:121`) for remote PCM as `AVAudioPCMBuffer`. This is LiveKit's recipe (`client-sdk-swift` 2.20.1 `Sources/LiveKit/Audio/Manager/AudioManager.swift:405-415`, `MixerEngineObserver.swift:174-226,336-358`).
- Rejected because:
  - It returns -1 on the Simulator (`RTCAudioDeviceModule.mm:555-558`).
  - It renders on a wall-clock 10 ms sleep loop that is not tied to FAC's hardware clock (`audio_engine_device.mm:3207-3259`).
  - It takes flutter_webrtc's single weak observer slot (`FlutterWebRTCPlugin.m:483-485`).
  - It only makes sense if flutter_webrtc keeps the PeerConnection, which James's direction removes.

**Rejected, capture post-processing injection:**
- `RTCAudioCustomProcessingDelegate` runs after AEC (`modules/audio_processing/audio_processing_impl.cc:1428`) and its buffer is writable, so samples could be overwritten.
- But it only fires while the WebRTC ADM records. That opens the mic and a second VoiceProcessingIO unit against FAC's own graph.

**AVAudioSession:** flutter_webrtc changes the session from its own Dart calls unless `+[FlutterWebRTCPlugin setAudioSessionManagementEnabled:NO]` (`FlutterWebRTCPlugin.h:72`). FAC makes no flutter_webrtc Dart calls, and flutter_webrtc creates its factory lazily on the first Dart call (`lib/src/native/utils.dart:29`). FAC should still set the flag at plugin registration, as a guard against a host that also imports flutter_webrtc.

### 3.2 Android

**webrtc-sdk `m150_release`:**
- `sdk/android/api/org/webrtc/audio/JavaAudioDeviceModule.java:494`: `setAudioRecordEnabled(boolean)` → `WebRtcAudioRecord.setUseAudioRecord`.
- With it false, no `AudioRecord` is created (`WebRtcAudioRecord.java:578`, `:728-730`: "Disabling useAudioRecord allows for 'recordingless' recording, where we emit audio buffers to be mixed in by client").
- The record thread then zero-fills its buffer and calls `AudioBufferCallback.onBuffer(buffer, …)`. Changes to that buffer "will be published on the audio track" (`JavaAudioDeviceModule.java:373-381`), then `nativeDataIsRecorded` (`WebRtcAudioRecord.java:252-307`).
- With no `AudioRecord.read`, nothing else paces the loop. **FAC's `onBuffer` is the clock:** it blocks until the ring has 10 ms. On a 20 ms timeout it writes silence, so the stream never stalls.
- `PeerConnection.java:951-963`: `setAudioPlayout(boolean)` and `setAudioRecording(boolean)`.
- `audio/audio_state.cc:62-80,195-215`: with playout disabled and receiving streams present, `NullAudioPoller` calls `NeedMorePlayData` every 10 ms at 48 kHz mono. So decoding, and the remote sinks, keep running with no WebRTC `AudioTrack` (speaker) open.
- `audio/channel_receive.cc:454-472`: the per-track sink fires *before* the output gain.
- `sdk/android/api/org/webrtc/AudioTrack.java:105`: `addSink(AudioTrackSink)`, where `onData(ByteBuffer, bitsPerSample, sampleRate, channels, frames, ts)` delivers decoded PCM per remote track.
- `AudioTrack.java:78`: `setAudioProcessingOptions(...)` (echoCancellation, noiseSuppression, autoGainControl, highPassFilter). Set them all false on FAC's local track. In recordingless mode the APM would otherwise run AEC3 against the NullAudioPoller reference on audio the platform already cancelled.

**Design:**
- FAC builds its own `PeerConnectionFactory.builder().setAudioDeviceModule(jadm)`, with a recordingless `jadm` and `setInputSampleRate` equal to the Session capture rate.
- Every `PeerConnection` gets `setAudioPlayout(false)`.
- Remote tracks get a sink that mixes (sum with saturation) into a native playout input on FAC's existing `USAGE_VOICE_COMMUNICATION` AudioTrack. That AudioTrack is new API in `flutter_ai_communications_android` (section 5.4), so the platform AEC sees the far end on the same voice-communication output.
- The NullAudioPoller is a timer, not the device clock. FAC's playout input needs a small jitter ring with drift trim (drop or duplicate a 1 ms slice when the ring passes its bounds).

**Coexistence:**
- flutter_webrtc's `AudioSwitchManager` (audio focus and mode) starts only from its own `getUserMedia` (`GetUserMediaImpl.java:384`) or its own PeerConnection observer (`PeerConnectionObserver.java:544`). FAC uses neither.
- `PeerConnectionFactory.initialize` is process-global. Two factories in one process are allowed. VERIFY on a device, together with recordingless start on API 24 through 36.

### 3.3 Windows and Linux (libwebrtc C++ wrapper)

**libwebrtc `main`:**
- `include/libwebrtc.h:60`: `LibWebRTC::CreateRTCPeerConnectionFactory()`.
- `include/rtc_peerconnection_factory.h`: `CreateAudioSource(label, RTCAudioSource::SourceType::kCustom, RTCAudioOptions)`.
- `include/rtc_audio_source.h`: `CaptureFrame(data, bits, rate, channels, frames)`.
- `src/rtc_peerconnection_factory_impl.cc:218-238`: a custom source gets a `LocalAudioSource` with a **null** audio transport ("you can put custom audio frame via LocalAudioSource::CaptureFrame(...)"). Its frames go straight to the send stream's sink. They skip the ADM transport and the APM, which is what ADR-0003 wants: the bytes sent are the Capture stream.
- flutter_webrtc already uses this for screen-share loopback (`common/cpp/src/flutter_screen_capture.cc:530-531`, `windows/application_loopback_capturer.cc:706`, `linux/pulse_loopback_capturer.cc:309`), with a 20 ms feeder and a 160 ms prebuffer.
- `include/rtc_audio_track.h`: `AddSink(AudioTrackSink*)` and `SetVolume(double)`. In `src/rtc_audio_track_impl.cc`, `SetVolume` goes to the source volume (the receive-stream gain). The sink is pre-gain (`channel_receive.cc:454-472`), so `SetVolume(0)` silences WebRTC's speaker while the sink still gets full-level PCM.
- Video: `CreateCustomVideoSource` plus `RTCVideoSource::OnCapturedFrame` (`include/rtc_video_source.h:22`).

**The wart:**
- The factory always creates `kPlatformDefaultAudio` (`rtc_peerconnection_factory_impl.cc:143-157`).
- `AudioState::AddSendingStream` starts ADM recording whenever a send stream exists and recording is enabled (`audio/audio_state.cc:136-163`). On Windows with built-in AEC available, it starts playout too.
- So libwebrtc opens the default mic (and the playout device) even though FAC's custom source supplies every sent byte. The custom transport drops that mic data, because only `kMicrophone` sources are registered (`src/internal/custom_audio_transport_impl.cc`).
- Effects: CPU, a second capture of a possibly different device, and on Bluetooth a forced switch to the hands-free profile when the OS default is a BT headset.
- The wrapper does not expose `SetAudioRecording` or `SetAudioPlayout` (`include/rtc_peerconnection.h` has neither).

**Mitigation now:** use `RTCAudioDevice::SetRecordingDevice`/`SetPlayoutDevice` (`include/rtc_audio_device.h`) to point the ADM at the same Pair FAC resolved, which avoids a profile flip. Map by name; VERIFY that the mapping holds.

**Fix (small, upstream): superseded (no libwebrtc change, ADR-0036).**
- A PR to `webrtc-sdk/libwebrtc` adding `RTCPeerConnection::SetAudioRecording(bool)`/`SetAudioPlayout(bool)` (about 10 lines; upstream `PeerConnectionInterface` has both). With playout off, `NullAudioPoller` drives decoding exactly as on Android.
- A stale branch `feat/support-dummy-io` (3 ahead and 58 behind `main`, adds `audio_device_dummy.cc`) shows the maintainers have considered this.
- After it merges, flutter_webrtc must ship a libwebrtc that contains it, then FAC widens its pin.
- (Superseded.) Fallback if upstream stalls: build the libwebrtc wrapper ourselves through `webrtc-sdk/webrtc-build`. That is a full Chromium-toolchain build per OS and architecture, and a standing cost.

**FFI:**
- FAC's Windows and Linux audio is Dart FFI, but libwebrtc is a C++ API. FAC needs a small C shim in `flutter_ai_communications_webrtc/{windows,linux}` (CMake, linking the `libwebrtc` that flutter_webrtc downloads into its `third_party/libwebrtc/lib`). The shim exposes `fac_rtc_*` C functions: factory, PeerConnection, SDP/ICE, `send_pcm`, a remote-PCM ring read.
- Remote PCM reaches FAC playout when the existing Dart pump reads the shim's ring through FFI in the same tick it writes WASAPI or Pulse. On Linux the Speex reference is still exactly what is played.
- The shim also sets remote volume to 0.

### 3.4 Web

- The browser owns the PeerConnection, so FAC web creates `RTCPeerConnection` through `package:web`. `dart_webrtc` is not needed.
- **Send:** an `AudioWorkletNode` reads Capture stream frames from a `SharedArrayBuffer` ring (or `port.postMessage` when cross-origin isolation is off), outputs into `AudioContext.createMediaStreamDestination()`, and `addTrack(dest.stream.getAudioTracks()[0])`. The browser encodes Opus.
- `MediaStreamTrackGenerator` (Chrome-only breakout box) is an alternative. It is not portable, so it is not the default.
- **Prerequisite: rewrite FAC web capture on an AudioWorklet.** Today `getFloatTimeDomainData` on a `Timer.periodic` gives no continuity guarantee: chunks can gap or overlap. That is not a valid send stream, and not a valid AI stream either.
- **Receive and echo:**
  - Chromium feeds Web Audio output to its AEC only when "Chrome-wide echo cancellation" is on. That depends on OS, version and vendor (Edge differs). Playback through a media element of a remote WebRTC track is always in the reference.
  - Sources are secondary (Zoom developer forum, vercel/ai#23573); VERIFY in Chrome, Edge, Firefox and Safari.
  - So FAC plays the remote stream through an `HTMLAudioElement` it owns. `setSinkId` keeps render routing FAC's. FAC also taps `createMediaStreamSource(remote)` into a silent analysis branch for levels and barge-in.
  - Chrome also needs the remote track attached to a media element before Web Audio receives it, which this design already does.

## 4. Rejected alternatives

| Candidate | Why not |
| --- | --- |
| flutter_webrtc owns capture (`getUserMedia`), FAC owns only selection | Breaks ADR-0003: the sent bytes are the ADM's, not the Capture stream (no Sound floor, no Render gate, Mute becomes `track.enabled` rather than FAC's silence frames), and the visualizer and VOD diverge from the wire. Breaks the fake mic (Layer B cannot reach the ADM; only the Android/Apple hooks above could, which is this design anyway). Keeps two capture owners (plan R2) and two playout graphs, so AI voice played by FAC is missing from WebRTC's AEC reference and leaks into the meeting. It is today's state |
| Fork flutter_webrtc to add an external-PCM source | Unneeded once FAC owns the factory. A fork is a standing rebase cost on a fast-moving plugin (seven releases from 1.6.2 on 2026-09-07 to 1.7.0 on 2026-11-27) |
| dart:ffi straight into libwebrtc | iOS and Android ship ObjC and Java SDKs; desktop ships a C++ ABI (not FFI-callable). A native shim is unavoidable; 3.3 keeps it small and desktop-only |
| Pure-Dart or "WebRTC-lite" stack (ICE, DTLS-SRTP, Opus in Dart or a small C lib) | Has to rebuild NetEq (jitter buffer and loss concealment), GCC congestion control, simulcast, FEC and hardware video codecs before it reaches Teams/Zoom-class quality. FAC owns video on the same PeerConnection, so the gap is months, not weeks |
| flutter_webrtc capture post-processing injection (writable buffer after AEC) | The ADM must still record, so the mic is opened twice and a second VoiceProcessingIO or `AudioRecord` contends with FAC's (3.1). Android also has `ExternalAudioProcessingFactory` with the same problem |
| Apple manual rendering in flutter_webrtc's factory | 3.1: no Simulator, wall-clock pacing, takes flutter_webrtc's single observer slot. Workable as a fallback only if FAC had to share flutter_webrtc's factory |

## 5. Recommended architecture

### 5.1 Ownership

```text
TruCom (host)                       FAC
--------------                      ------------------------------------------------
UI, consent, roster, chat           Session: capture, playout, Endpoint catalog,
media.signal transport  <--Signal-- │  preference, floor, Mute, Render gate (Dart)
                        --Signal--> Peer link (proposed): FAC-owned PeerConnection(s)
AI backend client  <- session.capture   ├─ Audio send edge: Capture stream -> native ring -> WebRTC clock
                                        ├─ Remote audio: decoded PCM -> native playout input -> OS AEC reference
                                        ├─ Camera / screen Send tracks: Production video path -> FAC video source
                                        └─ Inbound video: FAC Video surface per remote track
```

- **One PeerConnection factory per Session, created natively by FAC with FAC's audio device.** Every Peer link of that Session shares it, so the same Capture stream feeds every PeerConnection's audio sender. An example is a meeting PC plus a Visit-ear PC.
- **The binaries come from flutter_webrtc, which stays a dependency, used for packaging only:**
  - the Android AAR is already `compileOnly` (`packages/flutter_ai_communications_webrtc/android/build.gradle.kts`);
  - the Apple `WebRTC` product is already linked (`ios/.../Package.swift`);
  - desktop links its downloaded `libwebrtc`.
- FAC never calls flutter_webrtc's Dart API, so no second copy of WebRTC ships. A host that keeps flutter_webrtc for something else must stay on FAC's pinned range.
- **The AI backend is unchanged:** it subscribes to `session.capture`. The "connector" James describes is the Audio send edge plus `session.capture` fan-out. It is not a second tap.

### 5.2 Format contract for the Audio send edge (the harness child's requirement)

- **What the edge carries:** exactly the Capture stream's bytes. That means floor-applied and Mute as zero frames, in the capture Format, in 10 ms frames.
- **Recommended meeting capture Format: 48 kHz mono PCM16.** Opus encodes at 48 kHz internally.
  - Today macOS and Linux fix the edge at 24 kHz (`macos/...Plugin.swift:83`, `pulse_backend.dart:18-20`). A 24 kHz stream is still valid Opus input, because WebRTC resamples, but it is band-limited to 12 kHz.
  - Raising the edge to 48 kHz for Sessions with a Peer link is a small adapter change. The AI backend keeps its 24 kHz through a single Conversion path at its consumer (ADR-0008 "convert at edges"). DECIDE: keep one Capture Format per Session and convert only for AI, or keep 24 kHz everywhere.
- **The rate is fixed for the life of the Session.** A native reset or route change that changes the native rate is converted at the adapter edge, so the send edge never sees a rate change. This matches ADR-0004.
- **Never a gap longer than a real mic would have:**
  - The native ring targets 40 ms, with a 120 ms ceiling (drop oldest).
  - The WebRTC-side clock (Android `onBuffer`, the Apple device thread, the desktop feeder) never waits more than 20 ms: on underrun it emits a 10 ms silence frame and counts it, and Session status warns above a threshold.
  - Opus DTX is off by default, so remote VAD (Fulcrum's server peers) sees a steady stream. This is CONTEXT's Mute rule.
- **The injected source (Layer B) is paced by elapsed monotonic time,** not by tick count: frames owed = elapsed × rate. Between injections it sends silence. That keeps its average rate exact even when a Dart timer jitters.

### 5.3 Send path through Dart (and the later native option)

Steps 1–3 are the same on every platform:
1. Native capture.
2. Dart (`_onNativeCapture` → Mute, floor, gate → `session.capture`).
3. The connector subscriber hands each chunk to `fac_send_ring_write(ptr, len)` over FFI (`@Native` or `DynamicLibrary.process()`). It does not use a platform channel.

4. The WebRTC clock drains the ring:

| Platform | What drains the ring |
| --- | --- |
| iOS, macOS | Device thread, then `deliverRecordedData` |
| Android | `onBuffer` |
| Windows, Linux | Feeder, then `CaptureFrame` |
| Web | AudioWorklet |

**Latency and resilience:**
- Added latency is Dart event delivery (1–5 ms) plus the ring cushion (about 20–40 ms).
- Dart jank above the cushion becomes counted silence, not a stall.

**Later option** (separate ADR, not needed for v1):
- Move Mute, the Sound floor and the Render gate into a shared native C DSP library built with Native Assets (AGENTS.md already allows this). Each adapter applies them before the bytes leave native code.
- The send edge then reads native bytes directly, and Dart's `session.capture` becomes a copy of those same bytes. ADR-0003 holds, with one stream and the same bytes.

### 5.4 Receive path

**Remote PCM enters FAC playout without crossing Dart on iOS, macOS and Android.** Each platform plugin gains a native **Playout input**. It mixes with the Session's own `play()` bytes, so AI voice and humans share one output and one AEC reference.

| Platform | What the Playout input is |
| --- | --- |
| iOS, macOS | An `AVAudioSourceNode` |
| Android | A native write into the existing AudioTrack |
| Windows, Linux | FFI ring read by the Dart pump |
| Web | Element-owned (see web section above) |

**What the Session learns.** It gets far-end activity and level as events, about 50 per second, so these keep working:
- the Render gate (`EchoGuard`, `shared/lib/src/echo_guard.dart:51`);
- the visualizer;
- barge-in.

**Barge-in policy.** Local barge-in flushes AI playback and **never** the remote humans. DECIDE whether a remote human talking ducks AI voice.

**Fixes this depends on:**
- macOS drops scheduled buffers beyond 12 (`:82,1016-1071`).
- Windows drops writes beyond 20 ms of free space (`wasapi_windows.dart:153-177`).

Both are fine for AI voice bursts. They must not apply to the Playout input, which is pulled at the device clock and never dropped.

### 5.5 Video on the same Peer link (needed by the automation scope)

FAC-owned sources replace ADR-0032's host-track processing, and ADR-0013 holds again. Each Production video path ends in a FAC video source:

| Platform | Video source |
| --- | --- |
| Android | `PeerConnectionFactory.createVideoSource(isScreencast)` → `getCapturerObserver().onFrameCaptured(VideoFrame)` (`sdk/android/api/org/webrtc/VideoSource.java:39-61`, `PeerConnectionFactory.java:472-482`) |
| iOS, macOS | `RTCVideoSource` as `RTCVideoCapturerDelegate` (`capturer:didCaptureVideoFrame:`) |
| Windows, Linux | `CreateCustomVideoSource` → `OnCapturedFrame` (`include/rtc_peerconnection_factory.h`, `rtc_video_source.h:22`) |
| Web | The camera or screen `MediaStreamTrack` FAC already holds, or `canvas.captureStream()` after the Video processor |

Today only Windows has `attachProductionVideoPathNative` (`windows_plugin.cpp:209`), so this is new wiring on five platforms. Inbound video renders into FAC Video surfaces (Texture ids), and the host no longer imports `RTCVideoView`.

### 5.6 API sketch (Dart; names are *(proposed)* until `CONTEXT.md` has them)

```dart
// package:flutter_ai_communications_webrtc
final class PeerLink {
  /// Creates a FAC-owned PeerConnection bound to the live Session. Expected
  /// failures are values (no Session, Session is lobby, factory unavailable).
  static Future<PeerLinkResult> open(Session session, PeerLinkConfig config);

  /// Messages the host must carry to the far side over its own signaling
  /// (TruCom: media.signal). FAC never opens a socket.
  Stream<Signal> get outbound;            // SignalDescription(offer|answer|pranswer, sdp), SignalCandidate(candidate, sdpMid, sdpMLineIndex, usernameFragment), SignalEndOfCandidates
  Future<SignalResult> deliver(Signal remote); // host passes what the far side sent

  /// Which Session edges ride this link. The audio send edge always carries
  /// session.capture (ADR-0003); there is no other audio source to pick.
  Future<void> setSend({bool audio = true, bool camera = true, bool screen = true});

  Stream<PeerLinkState> get state;        // new, connecting, connected, disconnected, failed, closed (+ ICE detail)
  Stream<RemoteMedia> get remotes;        // per remote stream: id, hasAudio, audio level, Video surface (or null)
  Future<void> restartIce();
  Future<PeerLinkStats> stats();          // RTT, loss, jitter, send/underrun silence counts
  Future<void> close();                   // never ends the Session or replaces its streams (ADR-0004)
}

final class PeerLinkConfig {
  final List<IceServer> iceServers;
  final bool polite;                      // perfect-negotiation role, decided by the host's protocol
  final AudioSendOptions audio;           // opus: dtx=false, fec=true, maxBitrate
  final VideoSendOptions camera, screen;  // codec preference, simulcast layers, Screen motion maps to degradationPreference
}
```

**What TruCom calls:**
- `start()` the meeting Session as today.
- `PeerLink.open`.
- Pipe `outbound` to `media.signal` and `media.signal` to `deliver`.
- Lay out `remotes` Video surfaces.
- `close` on leave.

TruCom stops calling `getUserMedia`, `Helper.selectAudioInput/Output`, `enumerateDevices` and the microphone permission APIs (plan 2(a)3), and it stops constructing `RTCPeerConnection`. Consent stays in TruCom: the host decides whether to call `open` and `setSend`.

**What FAC owns:** the factory, PeerConnection, transceivers, codecs, the ADM/device, the send edge, remote audio playout, video sources and sinks, ICE restart, and the stats surface.

## 6. Full E2E automation: what blocks it in FAC, and the path

Target: every TruCom and AI surface driven end to end by virtual sources, with only real device switching and real listening left to humans.

### 6.1 Blockers (FAC), in dependency order

| # | Blocker | Evidence | Fix | Effort (engineer-weeks) |
| --- | --- | --- | --- | --- |
| B1 | No `CaptureSource` seam and no injected capture source | grep: none (audit Q8) | Plan PR 1 (ADR-0035) | 2 (already planned) |
| B2 | FAC does not own the PeerConnection, and there is no WebRTC audio send or receive | ADR-0018, `docs/host-webrtc-narrative.md` | This doc, sections 3 and 5 | see section 7 |
| B3 | The Production video path does not reach the wire. The camera sent is the host's flutter_webrtc track | `attachProductionVideoPathNative` exists on Windows only | Section 5.5 | in section 7 |
| B4 | No injected video source (camera) or injected screen source | audit Q7: no fake camera or test pattern anywhere | Section 6.2 | 3 |
| B5 | No playout tap or null render on a real head, so there is no way to assert what was heard without a speaker, or to keep a device silent (iPad volume rule) | audit Q3 | Debug **Playout tap** *(proposed)*: post-mix PCM of the Playout input written to the configured inject directory, plus a debug null render | 0.5 |
| B6 | No on-device synthetic catalog or route events. `FakeCommunicationsPlatform` and the test-support harness need `TestWidgetsFlutterBinding` | `test_support/lib/src/endpoint_catalog_contract.dart:180-250` | Section 6.3 | 1 |
| B7 | Web capture is not gap-free (AnalyserNode polling) | `web/...dart:346-381` | AudioWorklet rewrite (section 3.4) | 1.5 |
| B8 | Release guard CI job | plan 2(d) | Plan PR 1 | (planned) |
| B9 | **Linux** Layer A does not reach FAC capture (`PULSE_SOURCE` is ignored when an id is resolved, and `.monitor` is hidden) | Section 2 side finding | `module-remap-source` (zero code), or Layer B | 0 to 0.2 |
| B10 | **macOS** Layer A cannot work: BlackHole is hidden by both transport (`virt`) and name (`macos/...Plugin.swift:1406-1431`) | Section 6.4 | Use Layer B on macOS. Do not relax the filter for release | 0 |

### 6.2 Injected video and screen sources (debug-only, same guard as Layer B)

**What it is:**
- An **Injected video source** *(proposed)* replaces the camera device at the head of the camera Production video path. An **Injected screen source** *(proposed)* does the same for the screen path.
- Everything after it is real: Video processor (blur still runs), local Video surface, Still, the FAC video source on the Peer link, and the Send track.

**Frame content:**
- From a Y4M or I420 file inside the configured inject directory, or a generated pattern.
- Each frame carries a burned-in frame counter and timecode barcode, so the far side (the C# runner, through server ingest or a loopback Peer link) can assert freshness, fps and A/V offset.

**Mechanism** (native, at the existing frame entry of each graph; frames never cross Dart, per ADR-0013):

| Platform | Mechanism |
| --- | --- |
| Android | A Kotlin source posts I420 at the requested Video Format to the same consumer `AndroidCameraGraph`'s `ImageReader` feeds |
| iOS, macOS | A `CVPixelBuffer` generator on a `DispatchSourceTimer` into the graph's sample-buffer delegate |
| Windows | Feed into `CameraGraph`'s frame callback, beside `IMFSourceReader` |
| Linux | Same, beside V4L2 |
| Web | `canvas.captureStream()`, or `VideoTrackGenerator` where available |

**Screen:**
- The injected screen source must not call the OS picker or the permission sheet (ReplayKit, MediaProjection, TCC), because the injected path skips them.
- The real permission flow stays an Appium (`fac-os-sheets`) or human check, as AGENTS.md already requires.
- Desktop real capture under Xvfb or a virtual display stays usable for Linux CI.

Debug only: compiled behind `kDebugMode`, exported only from `debug.dart`, with markers added to the release-AOT guard (`InjectedVideoSource`, `InjectedScreenSource`).

### 6.3 Simulated device and route events

**What it is:**
- A debug **Synthetic endpoint event** *(proposed)* decorator wraps the real platform adapter's `endpointCatalog` and `osRouteChanges`.
- `ext.fac.endpoint` adds or removes a virtual Endpoint, moves `osDefault`, changes capabilities, or emits a route change.

**Coverage:**
- Synthetic Endpoints are backed by the injected capture source and the Playout tap. Selecting one re-labels the injected stream, so its bytes carry a per-Endpoint marker tone or tag.
- This drives everything above the native graph for real:
  - Endpoint preference walking;
  - Explicit selection expiry;
  - Route convergence bookkeeping;
  - Session status;
  - Peer link continuity (ADR-0004: no stream replaced).
- It does not exercise native route convergence, meaning actually moving the OS route. That stays the human or real-device check.

### 6.4 Mobile (no OS bridge)

- iOS and Android rely on Layer B for both AI voice and WebRTC. Once the Audio send edge exists, the injected bytes reach the Peer link with no extra work.
- For assertions:
  - the Playout tap records what FAC would have rendered;
  - the injected video and screen sources feed the camera and screen paths;
  - synthetic events stand in for plugging a headset.
- Run with the null render so the device stays silent and its volume is never changed.

### 6.5 R4: virtual devices on Windows and macOS

**Windows:**
- **Nothing is filtered.** Every `DEVICE_STATE_ACTIVE` endpoint is listed (`windows/lib/src/wasapi_windows.dart:638-685`), so **VB-Audio Cable appears in the catalog** and can be explicitly selected.
- Its Route class comes from name and enumerator matching (`route_class.dart:6-35`). If its enumerator is `ROOT`, it may classify as speakerphone with pairId `built-in` (inferred).
- `osDefault` is read for the **eCommunications** role (`wasapi_windows.dart:698`), and a default change re-resolves the live Session (`windows/windows/audio_device_watch.cpp:147`, `session.dart:1474-1518`).
- So setting the **Communications** default externally (for example `nircmd setdefaultsounddevice "CABLE Output" 2`) makes VB-Cable the mic for an empty-preference Session.
- VERIFY on JamieAIWindows (read-only today):
  - the enumerator string;
  - the Route class it gets;
  - that role 2 is what FAC reads.

**macOS:**
- **BlackHole is hidden twice:** transport `virt` and name `blackhole` (`macos/...Plugin.swift:1406-1431`). The same applies to VB-Audio, Soundflower, Teams and Zoom virtual devices, and aggregates.
- An external default switch (`SwitchAudioSource`) does not help. The resolver never sees the device, so the `osDefault` pair is incomplete and resolution walks the remaining hardware Pairs instead.
- **Use Layer B on macOS.** The Mac was not touched for this spike.

**Linux:** see B9.

## 7. Effort and risk

### 7.1 Effort (one engineer who knows FAC; a Claude implementer is not faster on device receipts)

| Work | Weeks |
| --- | --- |
| Terms, ADR, Peer link Dart API, Signal types, perfect negotiation, stats, contract tests with a fake Peer link adapter | 2 |
| Audio send edge (FFI ring, pacing, silence accounting) and Playout input seam in the platform interface | 1.5 |
| iOS and macOS: FAC factory, `RTCAudioDevice` on FAC's engine, Playout input node, session ownership, `rawOptions` | 2.5 |
| Android: FAC factory, recordingless ADM, sinks, mixer, Playout input, APM off | 2 |
| Windows and Linux: C shim over the libwebrtc wrapper, CMake against flutter_webrtc's binary, FFI, ADM device mirroring, upstream PR (superseded: no libwebrtc change, ADR-0036) | 3 |
| Web: AudioWorklet capture rewrite (B7), `RTCPeerConnection`, worklet send, element receive | 2.5 |
| Video on the Peer link (5.5) on six platforms, inbound Video surfaces | 5 |
| Debug: injected video and screen sources (B4), Playout tap and null render (B5), synthetic events (B6) | 4.5 |
| Device receipts on six platforms (`real-device-orchestration`, `screen-send-orchestration`), TruCom migration support | 3 |
| **Total** | **about 26** (audio-only Peer link on all six platforms: about 11.5) |

Not included: the Windows AEC (K3), about 2 weeks.

### 7.2 Risks

| # | Risk | Level | Mitigation |
| --- | --- | --- | --- |
| K1 | Send latency up 20–40 ms through the Dart round trip, and silence on Dart jank | Medium | Ring cushion plus counted silence now; native DSP option (5.3) later |
| K2 | Windows and Linux ADM still opens the default mic and speaker until the upstream wrapper change ships | Medium | Superseded (no libwebrtc change, ADR-0036): the library's own device module opens no device |
| K3 | **Windows has no library AEC.** Today libwebrtc's AEC3 protects TruCom meetings on Windows; after the move the Capture stream on speakers carries echo | **High** for Windows speakers | Add AEC to FAC Windows capture (the Windows Voice Capture DSP, `CLSID_CWMAudioAEC`, which libwebrtc's own Windows ADM uses as its built-in AEC; VERIFY) before TruCom on Windows moves. Until then, headsets only or the Render gate |
| K4 | **macOS open Echo path becomes half-duplex in meetings** (ADR-0033 Render gate). Teams uses software AEC on mismatched pairs | Medium (product) | DECIDE with James: accept, or run WebRTC's APM AEC3 on that path. The second breaks "the bytes sent are the Capture stream" unless the AEC moves before the Capture stream |
| K5 | Linux Speex AEC (200 ms tail) is weaker than AEC3 | Low to medium | Existing behaviour; measure with the echo e2e (`docs/echo-e2e.md`) |
| K6 | Web AEC with element playback differs by browser | Medium | Element playback by design; VERIFY on Chrome, Edge, Firefox and Safari |
| K7 | The FAC factory reaches into flutter_webrtc's binary, so FAC must pin flutter_webrtc and webrtc-sdk in lockstep (already true for ADR-0032) | Low | One pin; bump with device receipts |
| K8 | Drift between the NullAudioPoller (a timer) and the FAC output device on Android and desktop | Low | Jitter ring with 1 ms trim at the Playout input |
| K9 | Two factories in one process if a host also uses flutter_webrtc. Field trials are process-global (`configureFieldTrials`); on Apple, `RTCAudioSession` is a singleton | Low | Hosts must not run flutter_webrtc media beside FAC; FAC sets `setAudioSessionManagementEnabled:NO` |
| K10 | TruCom and the server must agree on Opus settings (DTX off) and on video codecs once FAC owns them | Low | `PeerLinkConfig` defaults match today's TruCom SDP; diff the SDP in the first receipt |

## 8. The ADR to supersede ADR-0018 (draft, next free number after the planned ADR-0035)

```markdown
# The Transport plugin owns the PeerConnection; the host owns signaling

Supersedes ADR-0018. Amends ADR-0032 (host-track processing becomes unnecessary once the camera Send track is FAC's) and restores ADR-0013 for the WebRTC call.

ADR-0018 let the host construct the PeerConnection and addTrack FAC's Send tracks. Audio never worked that way: flutter_webrtc has no public way to push external PCM into a track, so hosts captured the microphone a second time with getUserMedia, outside the Capture stream, the sound floor, Mute, the injected source and FAC's echo graph. Video went the same way (ADR-0032). The result was two capture owners and two playout graphs in every meeting.

The Transport plugin now creates the PeerConnection factory natively with FAC's own audio device and owns every PeerConnection of the Session (a Peer link). The Capture stream is the only audio source of every Peer link: each 10 ms frame the Session emits, floor-applied and with Mute as silence, is the frame WebRTC encodes. Remote audio is decoded by WebRTC and played by the Session's own render graph, so the OS echo canceller sees the far end and render routing stays the Session's. Each send source's Production video path ends in a FAC video source; inbound video lands on FAC Video surfaces. The host owns signaling, consent, roster, chat and layout: it carries the Peer link's outbound Signals over its own transport and delivers the far side's. Session and Peer link never open a socket.

Per platform the audio device is: iOS and macOS a custom RTCAudioDevice on the Session's engine; Android a recordingless JavaAudioDeviceModule with playout disabled and per-track sinks; Windows and Linux a custom libwebrtc audio source and per-track sinks; web an AudioWorklet into a MediaStreamDestination and an element FAC owns for the far end. WebRTC's own audio processing is off on every path: the Capture stream is already processed.

## Considered options

- flutter_webrtc owns capture and FAC owns selection: rejected; the bytes on the wire would not be the Capture stream (ADR-0003), the injected source could not reach the wire, and AI voice would be missing from WebRTC's echo reference.
- Fork flutter_webrtc for an external-PCM source: unnecessary once FAC owns the factory.
- A pure-Dart WebRTC stack: no NetEq, congestion control or simulcast.

## Consequences

- flutter_webrtc stays a dependency only for its WebRTC binaries; FAC pins it and the webrtc-sdk build in lockstep.
- Until libwebrtc exposes SetAudioRecording/SetAudioPlayout, Windows and Linux open the default devices beside FAC's; FAC points them at the resolved Pair.
- The send path crosses Dart once (FFI into a native ring); underruns become counted silence frames, never a stall.
- Windows needs library echo cancellation before meetings move there.
- `CONTEXT.md`: Transport plugin, Send track, Transport, Video sink and Session lose "host-owned PeerConnection"; new terms Peer link, Signal, Audio send edge, Playout input.
```

## 9. `CONTEXT.md` changes to propose (through `/domain-modeling`, before code)

**New terms:**
- **Peer link**: a FAC-owned PeerConnection bound to one Session.
- **Signal**: an SDP or ICE message the Peer link emits or accepts, carried by the host.
- **Audio send edge**: the native consumer of the Capture stream that WebRTC encodes.
- **Playout input**: the native entry where decoded remote audio joins Session playback.
- **Injected video source**, **Injected screen source**, **Synthetic endpoint event**, **Playout tap**: all debug-only, beside the planned Injected capture source.

**Edits to existing entries:**
- **Transport plugin**: owns the PeerConnection; no longer "does not create PeerConnection types".
- **Transport**: `_Avoid_ PeerConnection (the host owns that object)` changes.
- **Send track**: becomes FAC's own track, no longer something the host addTracks.
- **Video sink**: drop "Session has no PeerConnection or MediaStream types" for the plugin. Session itself still has none.

## 10. Open decisions for James and the FAC orchestrator

1. **Capture Format for meeting Sessions:** resolved (ADR-0036): 24 kHz for the AI tap, the device rate for the meeting. 48 kHz with AI converted at its edge was replaced (5.2).
2. **macOS open Echo path in meetings:** keep half-duplex, or add AEC3 before the Capture stream (K4).
3. **Windows AEC before the TruCom Windows move (K3):** yes or no, and whether to use the Voice Capture DSP.
4. **Barge-in:** does a remote human speaking duck AI voice (5.4)?
5. **Order:** an audio-only Peer link first (about 11.5 weeks), then video and the automation sources? I recommend yes. TruCom can keep its flutter_webrtc video PC only during that window, behind the same signaling, which ADR-0018 already allows.

## Sources

- flutter_webrtc 1.7.0 (pub.dev archive):
  - `android/src/main/java/com/cloudwebrtc/webrtc/MethodCallHandlerImpl.java:241-412`
  - `audio/AudioProcessingController.java`
  - `common/darwin/Classes/FlutterWebRTCPlugin.m:425-500`
  - `common/cpp/src/flutter_screen_capture.cc:530`
  - `third_party/libwebrtc_version.ini`
  - `CHANGELOG.md`
- webrtc-sdk/webrtc `m150_release`:
  - `sdk/android/api/org/webrtc/audio/JavaAudioDeviceModule.java`
  - `sdk/android/src/java/org/webrtc/audio/WebRtcAudioRecord.java`
  - `sdk/android/src/java/org/webrtc/audio/WebRtcAudioTrack.java`
  - `sdk/android/api/org/webrtc/{AudioTrack,AudioTrackSink,PeerConnection,PeerConnectionFactory,VideoSource}.java`
  - `audio/audio_state.cc`
  - `audio/channel_receive.cc`
  - `sdk/objc/native/src/objc_audio_device.mm`
  - `sdk/objc/api/peerconnection/RTCAudioDeviceModule.mm`
  - `modules/audio_device/audio_engine_device.mm`
  - `modules/audio_processing/audio_processing_impl.cc`
  - `media/engine/webrtc_voice_engine.cc`
- `WebRTC.xcframework` 150.7871.09 headers: `RTCPeerConnectionFactory.h`, `RTCAudioDevice.h`, `RTCAudioDeviceModule.h`, `RTCAudioTrack.h`, `RTCAudioRenderer.h`.
- webrtc-sdk/libwebrtc `main`:
  - `include/{libwebrtc,rtc_peerconnection_factory,rtc_audio_source,rtc_audio_track,rtc_audio_device,rtc_audio_processing,rtc_types,rtc_video_source,rtc_peerconnection}.h`
  - `src/rtc_peerconnection_factory_impl.cc`
  - `src/rtc_audio_track_impl.cc`
  - `src/internal/custom_audio_transport_impl.cc`
  - branch `feat/support-dummy-io`
- livekit/client-sdk-swift 2.20.1: `Sources/LiveKit/Audio/Manager/AudioManager.swift`, `Sources/LiveKit/Audio/MixerEngineObserver.swift`, `Docs/audio.md`.
- Web AEC (secondary; VERIFY): [vercel/ai#23573](https://github.com/vercel/ai/issues/23573), [Zoom developer forum on Chrome-wide AEC](https://devforum.zoom.us/t/issupportchromewideaec-sniffs-browser-name-version-breaking-echo-cancellation-on-microsoft-edge/145288), [webrtc/samples#1243](https://github.com/webrtc/samples/issues/1243).
- FAC `83e311a`: files cited inline.
