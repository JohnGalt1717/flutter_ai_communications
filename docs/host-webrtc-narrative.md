# Host narrative: WebRTC Transport plugin

> ADR-0036 supersedes the ownership below: the Transport plugin will own the PeerConnection (a Peer link) and the host will carry its Signals. This narrative describes the shipped API until plan PR B7 (`docs/plans/media-plane-pr-breakdown.md`) rewrites it.
>
> During phase A of that plan the example keeps `FlutterWebRtcLoopback` for video only. Its audio loopback moves to two library Peer links on the example's Session. B7 removes `FlutterWebRtcLoopback`.

The Communications manager does not own a PeerConnection. The host does.
`flutter_ai_communications_webrtc` attaches as a Video sink and yields a
**Send track**. The host `addTrack`s that handle on its own PeerConnection.
Local self-view stays `Session.videoSurface`. `RTCVideoView` is for inbound
streams only.

Do not attach this plugin in the lobby Session.

## Attach after Join

```text
result = await manager.start(purpose: 'meeting', settings: settings)
sink = WebrtcVideoSink()
sink.attach(session)
sink.localVideos.listen((track) {
  if (track == null) {
    // Camera-off: host removeTrack
    return
  }
  // Mute-video: track.muteVideo is true; Production path already sends black
  // frames. Same track.id until generation changes (replaceTrack).
  hostPeerConnection.addTrack(mapSendTrack(track))
})
sink.localScreens.listen((track) {
  if (track == null) {
    // Screen send stopped: host removeTrack
    return
  }
  // Second Send track. addTrack once; replaceTrack when generation changes.
  // The server never sees a PIP.
  hostPeerConnection.addTrack(mapSendTrack(track))
})
session.capture.listen(hostPeerConnection.addAudio)  // same Capture stream
```

`mapSendTrack` is host code that turns `WebrtcSendTrack` (surface handle,
generation, Mute-video) into a flutter_webrtc `MediaStreamTrack`. This
library does not import those types. Native bind uses
`attachProductionVideoPathNative` (Session already calls it). Frames do not
copy through Dart.

## Local preview vs inbound

| Surface | Widget |
| --- | --- |
| Local send | `Session.videoSurface` Texture / HtmlElementView |
| Inbound remote | host `RTCVideoView` (or equivalent) per inbound Video surface |

Loopback proof: host adds the Send track to a loopback PeerConnection and
renders the inbound track on `RTCVideoView`. That is host code. Identity of
that loopback is not native Production-path proof.

The example meeting constructs a host-owned loopback PeerConnection pair
(`FlutterWebRtcLoopback`). It `addTrack`s each Send track the sink yields
and renders inbound video with `RTCVideoView`. Local self-view stays
`Session.videoSurface`. Widget tests inject `FakeHostWebRtcLoopback` so they
do not create a native PeerConnection. Mapping a Send track to a
flutter_webrtc `MediaStreamTrack` is host `mapSendTrack`; native frames stay
on `attachProductionVideoPathNative`. Until that mapper supplies a track,
the inbound tile falls back to the Send track Video surface (processed
Production frames) so the stage is not empty.

## Blur on the host camera track

A host that opens its own flutter_webrtc camera (`getUserMedia`) hands that
track to FAC's Video processor in place (ADR-0032):

```text
track.enabled = false   // a new track stays off until the processor is applied
status = await processWebrtcVideoTrack(track.id, BlurVideoProcessor(intensity: 50))
track.enabled = status == WebrtcTrackProcessing.applied   // fail closed
await sender.replaceTrack(track)   // or addTrack, after the processor
await processWebrtcVideoTrack(track.id, NoneVideoProcessor())   // blur off
```

Same track and sender: no replaceTrack, no renegotiation for the toggle.
Call it again for each new camera track (device switch, Camera-off then on),
before that track reaches a sender. Android, iOS, and macOS have the native
bridge; web, Windows, and Linux return `unavailable` for blur and replace.
Call it again after every camera switch, even one that keeps the track, so
the old person mask is dropped. On Android, `applied` means the track's
first frames went through the processor; no frames within 2 s is
`unavailable`. Also listen to `webrtcTrackProcessingUnavailable`: the
processor gave up (black frames), or it turned out not to be on the camera
path. Then the plugin disabled the track natively while Dart `enabled` still
reads true. Never just re-enable that track: dispose it, or process it
again and enable it only on `applied`.

## Detach

```text
sink.detach()
session.stop()
```

Detach does not end the Session or replace the Capture stream.

Server ingest for an interview file taps the same three edges: `session.capture`,
the camera Send track, and the screen Send track. FAC does not write a local
interview file. Stills (`session.captureStill` / `session.captureScreenStill`)
are one native JPEG/PNG grab of those Production paths, not a JPEG pump on
this bus.

## Out of this package

- Creating `RTCPeerConnection`
- Signaling, ICE, roster, chat, meeting grid
- A second camera via `getUserMedia` (that would not be the Production path)
- Client MP4, compositing camera and screen, continuous JPEG on the control plane
