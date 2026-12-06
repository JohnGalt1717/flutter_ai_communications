# flutter_ai_communications_webrtc

WebRTC **Transport plugin** for `flutter_ai_communications`.

> ADR-0036: this package will own the PeerConnection (a Peer link) and the
> host will only carry its Signals. The text below is the shipped API until
> that lands (`docs/plans/media-plane-pr-breakdown.md`).

Attach `WebrtcVideoSink` to a live Session after StartReady or `enableVideo`.
The sink yields a camera **Send track** on `localVideos` and a screen Send
track on `localScreens` while screen send is running. The host `addTrack`s
each handle separately on a PeerConnection the host constructs. This package
does not create PeerConnections. Signaling, roster, chat, and tile layout
stay in the host.

Local self-view is `Session.videoSurface` (Texture / HtmlElementView). Do not
import `RTCVideoView` for local preview. Native Production frames stay native
(ADR-0013).

A host that sends its own flutter_webrtc camera track calls
`processWebrtcVideoTrack(track.id, processor)` to run FAC's blur or replace on
that track in place (Android, iOS, macOS). Keep a new track `enabled = false`
until the call returns `applied`, before addTrack or replaceTrack. When it
returns `unavailable`, keep the track disabled (ADR-0032).

See `docs/host-webrtc-narrative.md`.

## Native `fac_rtc` library (Linux x64, opt-in; A6a phase 2, ADR-0036)

`hook/build.dart` is a Native Assets build hook. On Linux x64, when you turn it
on, it downloads the library's own unmodified libwebrtc (release
`libwebrtc-m150.7871.6-r2`, pinned by sha256 in `hook/src/libwebrtc_pin.dart`;
the hook refuses the archive before extracting it if the hash differs),
compiles `src/fac_rtc.cc` against it, and links **one** shared library,
`fac_rtc`, that exports only `fac_rtc_*` (the build fails otherwise). The shim
creates a PeerConnection factory whose only audio device is the Library audio
device module: it records from a Dart-fed send ring, plays into a receive ring,
and opens no microphone or speaker. The Dart side
(`lib/src/native/`) is internal and not exported yet; the Peer link API is A6b.

It is **off by default** and does nothing on any other OS (and for web), so no
host needs clang, lld 19 and the network for a library nothing calls yet. Turn
it on in the pubspec of the app or workspace root (hooks cannot see environment
variables, so a user-define is the only switch):

```yaml
hooks:
  user_defines:
    flutter_ai_communications_webrtc:
      fac_rtc: true                      # build fac_rtc on Linux x64
      libwebrtc_archive: /path/a.tar.xz  # optional: offline copy, still verified
      lld: /path/to/ld.lld               # optional: an lld 19 or newer
```

Linux needs `clang` (19 or newer; checked with 21), **`ld.lld` 19 or newer**
(Chromium's objects carry ELF CREL relocations that GNU ld and gold cannot
read), `tar` and `xz`, and `nm` from binutils (the hook checks the exported
symbols with it and fails the build if it is missing). The hook looks for lld in this order: the `lld` define
(it must work, no fallback), `ld.lld` and `ld.lld-N` on the PATH, then
`/usr/lib/llvm-N/bin/ld.lld`. On Ubuntu: `sudo apt install clang-19 lld-19`.
The archive does not ship an lld; a machine that built libwebrtc has one in its
checkout (`third_party/llvm-build/Release+Asserts/bin/ld.lld`). The archive is
cached under `.dart_tool/hooks_runner/shared/`. See `DEVELOPER.md` at the
repository root to build and check it locally.
