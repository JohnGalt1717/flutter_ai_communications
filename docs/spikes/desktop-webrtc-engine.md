# Spike: the Windows and Linux WebRTC engine without changing libwebrtc

Status: research spike, 2026-12-05. It changes ADR-0036 and `docs/plans/media-plane-pr-breakdown.md` (A6, A7, A8, B5, C1). The only code was a throwaway proof (section 4), which is not committed.

## 0. Question and answer

**The constraint.** James decided on 2026-12-05 that the library does not patch libwebrtc and does not get a change into it upstream. The only exception is a real libwebrtc bug, and fixing even that needs his explicit approval. Plan PR A8 broke this rule. It was a ~10-line upstream change to the `webrtc-sdk/libwebrtc` C++ wrapper that would add `SetAudioRecording` and `SetAudioPlayout`, so that the wrapper's built-in device module stops opening the default microphone and speaker. A missing wrapper API is not a bug. So A8 is withdrawn, and the Windows and Linux design must work without it.

**Answer.** Windows and Linux use the library's own native WebRTC stack. That stack is **unmodified Google libwebrtc**, built from source by a script on James's own hosts (no CI runner), and the plugin talks to it through a small C++ shim with a C ABI (`fac_rtc_*`). The shim creates the PeerConnection factory with **the library's own `webrtc::AudioDeviceModule`**, called the library audio device module in this doc. That module records from the A2 send ring, plays into the A2 receive ring, and opens no device. Passing a module in this way is libwebrtc's public, supported API (`CreatePeerConnectionFactory(..., default_adm, ...)`). It is also the pattern the plan already uses on mobile:
- Apple: `RTCAudioDevice`.
- Android: the recordingless `JavaAudioDeviceModule`.

A throwaway proof on Linux confirmed the approach. It linked a 100-line custom audio device module against a prebuilt m150 `libwebrtc.a` and connected two PeerConnections:
- They connected over ICE and DTLS-SRTP, and a 440 Hz tone travelled through Opus from one module's capture to the other module's playout.
- The tone carried 100% of the received energy.
- No Pulse, ALSA or PipeWire file was opened.
- The stripped binary was 14.2 MB.

**Fallback.** LiveKit's `libwebrtc` Rust crate (`livekit/rust-sdks`, Apache-2.0). It has a synthetic audio device module, push and pull PCM, and AEC3 as a standalone component, with prebuilt binaries for five OSes. The costs are a Rust toolchain in every build and LiveKit's patch set on the webrtc-sdk fork.

iOS, macOS and Android keep the plan's design. It already uses stock public SDK hooks and changes nothing in the library. Web is the browser's stack.

## 1. Evidence base

| Thing | Version | Where read |
| --- | --- | --- |
| webrtc-sdk/libwebrtc (the flutter_webrtc desktop wrapper) | `main` at 2026-12-03 (`58414947`); release `libwebrtc.m150.7871.07` | GitHub source |
| Google WebRTC m150 | `branch-heads/7871` DEPS (libc++ `5abc7f83`, libc++abi `8f11bb1d`) | webrtc.googlesource.com |
| crow-misia/libwebrtc-bin | `150.7871.6.0` (2026-11-22), Apache-2.0 | release assets, `patch/`, `config/` |
| shiguredo-webrtc-build/webrtc-build | `m150.7871.3.x`, `m160.8195.0.0` (2026-12-02), Apache-2.0 | release assets, `patches/` |
| livekit/rust-sdks | `webrtc-sys` 0.3.55, prebuilt tag `webrtc-a545de4` (2026-10-23), Apache-2.0 | GitHub source, release assets |
| webrtc-rs/webrtc | v0.21.2 (2026-11-30), MIT/Apache-2.0 | GitHub |
| algesten/str0m | `main` (2026-12-03), MIT | GitHub README |
| paullouisageneau/libdatachannel | v0.25.0 (2026-11-29), MPL-2.0 | GitHub README |
| instrumentisto/medea-flutter-webrtc | 0.19.0 (2026-04-03), MPL-2.0, **archived** | GitHub, pub.dev |
| pub.dev | `flutter_webrtc` 1.7.0, `native_toolchain_c` 0.19.6, `hooks` 2.2.0, `native_toolchain_rust` 1.1.2, `livekit_client` 2.15.0 | pub.dev API |

## 2. Why the flutter_webrtc desktop binary cannot do it unchanged

These points are from `webrtc-sdk/libwebrtc` at `58414947`:
- **The factory always builds the platform audio device module.** `RTCPeerConnectionFactoryImpl::CreateAudioDeviceModule_w` calls `webrtc::CreateAudioDeviceModule(env_, kPlatformDefaultAudio, false)` and then initialises it eagerly (`src/rtc_peerconnection_factory_impl.cc`). No public API passes in a different module.
- **No public API stops it opening devices.** `include/rtc_peerconnection.h` has no `SetAudioRecording` or `SetAudioPlayout`. `include/rtc_audio_device.h` only selects devices and sets volume.
- **Only the wrapper's API is exported.** The shipped `libwebrtc.dll` and `.so` export the wrapper (`LIB_WEBRTC_API`), so the plugin cannot reach the native `webrtc::` API underneath it.
- **The binary is already patched.** The wrapper applies its own patches to WebRTC, for example `patches/custom_audio_source_m150.patch`. A patch the library wrote, or one it asked for, would fall under James's rule.

So with this binary, the library can only point the built-in module at the Session's resolved Pair. That is the old A6 mitigation, and it would be permanent on Linux. It leaves a second capture and playback stream open beside the Session's. On a Bluetooth default it forces the hands-free profile, and it is still audio the Capture stream does not own.

## 3. Options

Each option is judged on the same criteria:
- whether the library can supply capture PCM and consume playout PCM itself, with its own echo canceller;
- how complete the stack is;
- interop with the browser and flutter_webrtc peers and with the server's .NET peer;
- the video path for phase B;
- how it builds;
- licence and size.

| # | Option | Library supplies capture, consumes playout | Stack completeness (ICE, DTLS-SRTP, Opus, DTX, jitter buffer, BWE) | Video for phase B | Build and size | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| O1 | flutter_webrtc's desktop wrapper as shipped | Partly. The custom source (`kCustom` + `CaptureFrame`) and a pre-gain sink work, but the platform module always opens the default devices (section 2) | Full libwebrtc | `CreateCustomVideoSource` | Already downloaded by flutter_webrtc | **Rejected.** Opens devices beside the Session forever unless libwebrtc changes |
| **O2** | **The library's own stack: unmodified Google libwebrtc built on James's own hosts, the library audio device module, and a `fac_rtc` C shim, on Windows and Linux** | **Yes. The module is the only audio device, so libwebrtc opens nothing. Audio processing is off (null module); the Session's echo canceller stays the only one** | **Full libwebrtc: the same ICE, DTLS-SRTP, Opus with DTX and FEC, NetEq, GoogCC and TWCC, and NACK/RED as Chrome** | **Native `AdaptedVideoTrackSource` and `VideoSinkInterface`; VP8, VP9 and AV1 in a stock build** | **About 14 MB stripped with audio and VP8 (measured). Static link, hidden symbols. Native Assets hook. BSD-3 (WebRTC) plus the BoringSSL, Opus and libvpx licences** | **Recommended** |
| O3 | LiveKit `libwebrtc` and `webrtc-sys` Rust crates | Yes. The `AdmProxy` synthetic mode records nothing and plays out on an internal timer. `NativeAudioSource` pushes PCM, `NativeAudioStream` pulls it per remote track, and `apm.h` exposes AEC3 | Full libwebrtc (webrtc-sdk `m150_release` plus 14 LiveKit patches, including `external_audio_source.patch` on `audio_send_stream.cc`) | `NativeVideoSource`, `NativeVideoStream` | Prebuilt for Windows, Linux, macOS, iOS and Android: zips of 107–264 MB, about 15–20 MB linked. Needs a Rust toolchain on every developer machine and CI (`native_toolchain_rust` 1.1.2). Apache-2.0. Zed uses it on desktop (the build script cites zed-industries/zed#51433) | **Fallback.** Removes the Chromium build, but adds Rust, a pre-1.0 crate API and a third party's patch set |
| O4 | A prebuilt "stock" libwebrtc (crow-misia `libwebrtc-bin`, or Shiguredo `webrtc-build`) instead of the library's own build | Yes, the same as O2 | Full | Same as O2 | Prebuilt: crow-misia Linux x64 is 67 MB `.tar.xz`, Shiguredo Windows x64 is 729 MB `.zip` | **Spike only.** Neither is unmodified: crow-misia applies `4k.patch` to `encoder_stream_factory.cc`, and Shiguredo applies 40+ functional patches. crow-misia's archive also lacked two constructors (section 4). Usable to start A6b before the library's build exists |
| O5 | webrtc-rs | The library would own everything | ICE, DTLS, SRTP and RTP interceptors. No Opus, no NetEq-class jitter buffer or loss concealment, no production BWE | RTP only; codecs are the library's job | Rust | **Rejected.** Teams-class audio needs NetEq and GoogCC; rebuilding them takes months (the spike's pure-Dart rejection again) |
| O6 | str0m (sans-IO Rust) | Same as O5 | ICE, DTLS-SRTP, RTP and a BWE. No codecs, no jitter buffer | RTP only | Rust, MIT | **Rejected.** Same gap as O5 |
| O7 | libdatachannel plus libopus plus the library's own jitter buffer | Same as O5 | ICE (libjuice), DTLS-SRTP (libsrtp), RTP packetizers, NACK and PLI handlers. No jitter buffer, loss concealment or BWE. BUNDLE only | RTP only | C++, MPL-2.0 | **Rejected.** Same gap |
| O8 | medea-flutter-webrtc (Rust and libwebrtc with its own audio device module) | It did support this | Full | Yes | MPL-2.0 | **Rejected.** Archived on 2026-04-14 |
| O9 | GStreamer `webrtcbin` | Through appsrc and appsink | ICE, DTLS-SRTP, `rtpjitterbuffer`, GCC in gst-plugins-rs. Not NetEq | Yes | LGPL, a very large runtime, weak on Windows | **Rejected.** Weaker audio resilience and heavy packaging |

**Interop.** O2 and O3 run the same libwebrtc m150 as Chrome and as the webrtc-sdk binaries in flutter_webrtc. So interop with browser and flutter_webrtc peers is the interop the meeting already has. The server's .NET WebRTC peer is not in this repo. B7's first-SDP diff (spike K10) covers it, as it does on every other platform.

## 4. The throwaway proof (Linux x64, not committed)

What was built:
- **Source:** the crow-misia `150.7871.6.0` prebuilt (`m150.7871@{#6}`), compiled with system clang 21.
- **libc++:** Chromium's libc++ headers at the DEPS revision `5abc7f83`, plus Chromium's `__config_site`. The archive uses the `std::__Cr` ABI.
- **Program, about 200 lines:**
  - `FacAdm` derives from `webrtc_impl::AudioDeviceModuleDefault<AudioDeviceModule>`. A 10 ms thread calls `RecordedDataIsAvailable` with a 48 kHz mono 440 Hz tone, then `NeedMorePlayData`.
  - Two factories come from `CreatePeerConnectionFactory(..., adm, builtin Opus, VP8, nullptr mixer, nullptr audio processing)`.
  - The audio source has every `AudioOptions` processing flag off.
  - Offer, answer and candidates are exchanged in-process.

Result after 5 s:

```text
offer has opus: yes
[A] ice=1 / [B] ice=1 / ice=2 (connected)
A rec callbacks=494  B play callbacks=498  B tone/total energy=1.000
strace openat matches for pulse|asound|snd|pipewire: 0
proof 18.9 MB, stripped 14.2 MB; ldd: libc, libm, libgcc_s only
```

Findings that feed the plan:
- The custom module is enough. libwebrtc needs no change to send the library's PCM, play into the library's ring, or keep its hands off devices.
- **Linux shim builds must use the libc++ the archive was built with.** It is `std::__Cr`, from the checkout's headers plus `__config_site`; the proof did exactly this. The Windows build sets `use_custom_libcxx=false`, as LiveKit's `build_windows.cmd` does, so the MSVC toolchain Flutter already uses can compile the shim.
- The crow-misia archive is missing `RtpStreamConfig::Rtx::Rtx()` and `LossBasedBweV2::Config::Config()`. The proof had to define both. That is a packaging defect in that archive, not a libwebrtc bug, and it is one more reason to build the library's own.

## 5. The recommended design (O2) in the plan's terms

**Binary.**
- A script (`tool/webrtc_build/`, run on James's own hosts, no CI runner) builds `branch-heads/7871` (m150, the same milestone as the webrtc-sdk binaries on mobile) with no patches. Targets: Windows x64 and arm64, Linux x64 and arm64.
- `gn` arguments only: `is_debug=false rtc_include_tests=false rtc_build_examples=false is_component_build=false rtc_enable_protobuf=false symbol_level=0`, plus `use_custom_libcxx=false` on Windows.
- The output is `libwebrtc.a` or `webrtc.lib` plus headers, published as a release asset of this repo with a sha256.
- It is rebuilt only when the library moves to a new milestone.

**Hook.**
- `flutter_ai_communications_webrtc` gets a Native Assets build hook (`native_toolchain_c` 0.19.6) for Windows and Linux only.
- The hook downloads the pinned archive, compiles the `fac_rtc` shim, and links one `fac_rtc` shared library. The link uses `-fvisibility=hidden` and `--exclude-libs,ALL` on Linux, so only `fac_rtc_*` is exported and BoringSSL and Opus symbols cannot collide.
- This is the AGENTS.md rule: native code through hooks inside the non-web package that needs it.

**Audio.** The library audio device module is the factory's only audio device:
- **Record:** a 10 ms thread drains the A2 send ring into `RecordedDataIsAvailable`. On underrun it sends counted silence and never stalls.
- **Playout:** a 10 ms thread calls `NeedMorePlayData`, which returns the mix of every remote track, and writes it into the A2 receive ring. The Dart playback pump reads that ring in the same tick it writes WASAPI or Pulse, so Linux Speex's reference is exactly what plays. The ring's 1 ms drift trim absorbs the module clock against the device.
- **Per-remote level:** each remote track's `AudioTrackSinkInterface` gives a level for Far-end activity and Duck.
- **Processing:** the audio processing module is null, so WebRTC's own processing is off; the Capture stream is already processed.

**Windows staging (A7).**
- The same shim creates the factory with libwebrtc's platform module (`CreateAudioDeviceModule(env, kPlatformDefaultAudio)`, Core Audio) and the default audio processing module (AEC3).
- `SetRecordingDevice` and `SetPlayoutDevice` take the index whose `RecordingDeviceName`/`PlayoutDeviceName` GUID equals the Session's resolved WASAPI endpoint id. VERIFY on a Windows head that the GUID is the endpoint id string. If it is, the old name-mapping risk goes away.
- The device is re-pointed on every Route convergence.

**After C1** Windows switches to the library audio device module, the same as Linux. C1's echo canceller can be AEC3 from the same binary, `webrtc::AudioProcessing` used as a component in the Session's Windows capture, with Session playback as the reverse stream. That makes the Voice Capture DSP route optional, and the binary is already shipped. James picks between them in C1.

**Video (B5).**
- Send: the Production video path feeds a `webrtc::AdaptedVideoTrackSource` subclass (I420 through libyuv, which is in the build).
- Receive: a `VideoSinkInterface<VideoFrame>` per remote track writes into a Flutter texture.
- Codecs: VP8, VP9 and AV1 are software, as in a stock build.
- H.264 needs `rtc_use_h264=true` with `proprietary_codecs` and `ffmpeg_branding="Chrome"`, which brings an OpenH264 and FFmpeg licence question. So H.264 is out (F16); revisit only if interop demands it. The B7 SDP diff checks that TruCom and the server negotiate a codec the desktop build has.

## 6. One engine for every platform?

The question is whether the O2 stack should also replace the webrtc-sdk SDKs on iOS, macOS and Android. **No:**
- **Audio is already clean there.** The plan's `RTCAudioDevice` and the recordingless `JavaAudioDeviceModule` are the same custom-audio-device pattern, through each SDK's public API.
- **Hardware video codecs live in the SDKs, not in the C++ core.** VideoToolbox is in `sdk/objc` and MediaCodec in `sdk/android`. Using the C++ engine on mobile still means building and wiring the SDK layers. That is estimated at 3–4 engineer-weeks with no audio gain.

macOS could share the C++ engine, but it shares its Swift with iOS in A4, so it stays there.

What this costs:
- Two binary lineages at the same milestone: webrtc-sdk m150 on Apple and Android, Google m150 on Windows and Linux.
- The library bumps both together.
- Interop is unaffected.

## 7. Risks

| # | Risk | Level | Mitigation |
| --- | --- | --- | --- |
| E1 | **The library must build Chromium-toolchain WebRTC, on James's own hosts (no CI runner).** A checkout is roughly 10–20 GB, and each target takes 1–2 h | Medium-high (first build) | Build only on a milestone bump, cache the archive as a release asset, and build on James's own hosts (no cloud or paid large runner; decided 2026-12-05). Until then, A6b develops against the crow-misia archive (O4) for Linux. If the build cannot be made to work, fall back to O3 |
| E2 | libc++ ABI: the Linux archive uses `std::__Cr` | Medium | The hook compiles the shim with clang against the checkout's libc++ headers (proven). Windows uses `use_custom_libcxx=false` |
| E3 | Desktop video codecs are software only in a stock build, so 1080p screen share costs CPU | Medium | The Screen motion defaults (5 fps) and the 1080p cap already bound it. Measure in B5 |
| E4 | flutter_webrtc stays a dependency for the Apple and Android binaries, so its own Windows and Linux plugin still ships its `libwebrtc` beside the library's | Low (size) | VERIFY its size and whether it loads at plugin registration. Option for James: depend on the webrtc-sdk Maven and SwiftPM binaries directly and drop flutter_webrtc |
| E5 | The standing cost moves from an upstream wait to the library's own milestone bumps | Low | About 0.25–0.5 engineer-weeks per bump. The library already bumps the flutter_webrtc pin with device receipts |
| E6 | The Windows platform module's GUID might not be the WASAPI endpoint id | Medium | VERIFY in A7. Fall back to name matching, as in the old plan |

## 8. Effort delta (engineer-weeks, one engineer who knows the library)

| PR | Before | After | Why |
| --- | --- | --- | --- |
| A6 (Linux shim over the wrapper) | 1.75 | split | |
| A2: native media core, now with the native-rate resampler | 1.25 | 1.75 | The resampler moved in from C2 (2026-12-05) |
| A6a: desktop WebRTC build and hook (new) | — | 1.5 | Chromium build on James's hosts, archive pinning, Native Assets hook, libc++ setup |
| A6b: desktop Peer link core, the library audio device module, Linux audio | — | 2.5 | The shim now wraps the native API (factory, PeerConnection, transceivers, SDP and ICE, stats, sinks) instead of calling the wrapper |
| A7: Windows Device-audio Peer link | 1 | 1 | The same shim with the platform module; the device is set by endpoint id |
| A8: upstream libwebrtc change | 0.5 + wait | withdrawn | James's rule |
| B5: Windows and Linux video | 1.5 | 2 | A native video source and sink instead of wrapper calls |
| **Initiative** | **25.5** | **28.25 (about 28)** | **+2.75** |
| C1: Windows echo cancellation (follow-on) | about 2 | about 1.5 | AEC3 from the shipped binary, an alternative to the Voice Capture DSP |
| C2: native DSP core (follow-on, outside the initiative) | about 2 | about 1.5 | The resampler moved to A2 |
