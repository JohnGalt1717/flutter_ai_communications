# Communications

The domain of a communications Session: capture, render, pairing, cameras, screen share, Endpoint preference, Camera preference, sound floor, barge-in, coverage, and in-call Camera preview. The host owns signaling, preference persistence, tile layout, and product UI. A Transport plugin (or host-pumped Transport) moves media on the wire; with WebRTC the Communications manager owns the Media plane and the host carries its Signals. Lobby is a Session whose attachments are diagnostic; join destroys it and starts a new Session.

## Language

**Session**:
The live communications context an app holds. Any combination of audio send, audio playback, camera send, screen send, and inbound video is valid, including video-only and screen-share-only. At most one Session exists at a time. Lobby is a Session with no Transport plugin; meeting is a Session with a Transport plugin. The host stops the lobby Session and starts a new meeting Session, optionally passing Session settings copied from the old one; they are not the same object.
_Avoid_: engine, client, call, chat, Setup

**Communications manager**:
The public module that creates and drives at most one Session and at most one Camera preview. The host attaches signaling, a Transport plugin or other Transport, and optional Coverage source to the Session. With the Media plane (ADR-0036, not yet built), the WebRTC Transport plugin is instead passed to `start()` (`start(transport:)`, plan PR A1), and the host carries its Signals.
_Avoid_: Audio manager, engine, plugin (the manager is not a plugin), recorder

**Endpoint**:
One capture or render audio device the OS exposes, with the richest metadata the platform can give. Missing fields are null and unused; the catalog omits software virtual and aggregate devices that are not a physical capture or render port.
_Avoid_: device (alone), route (alone), input, output (as the type name), camera (that is Camera Endpoint)

**Endpoint catalog**:
The current list of Endpoints the OS exposes and the one `endpointCatalog` stream that keeps it current on every platform. A new subscriber gets the current catalog first (a snapshot, not a change), then every change: an Endpoint added or removed, the OS default moved, or an Endpoint's capabilities changed. A live route move is the OS route event, not a catalog change. Pushed by the OS event, never polled (ADR-0034). On web the source is the browser's `devicechange` event, which says less than an OS: the catalog is empty until the user grants microphone permission (the browser withholds device ids); `osDefault` is derived from Chromium's `default` pseudo device and is absent where the browser lists none; there is no default-change event beyond `devicechange` itself; and `deviceId` rotates per origin and can reset when site data is cleared, so a persisted id can stop matching (ADR-0034, Web).
_Avoid_: device list, device poll, `endpoints()` seed read

**Pair**:
A linked capture Endpoint and render Endpoint that should move together unless the user overrides one side.
_Avoid_: match, group, set

**Route class**:
The communications role of an Endpoint: handset, speakerphone, bluetooth, wired, or car.
_Avoid_: category, type, kind

**Sound floor**:
The amplitude below which capture is treated as non-voice. May be adaptive or a host-set fixed value.
_Avoid_: noise floor, threshold, gate (the gate is the action; the floor is the value)

**Acoustic profile**:
The Communications manager's evidence-backed description of an Endpoint's microphone placement and available echo/noise processing, derived from native capabilities and, when necessary, a known-Endpoint registry.
_Avoid_: known device, brand rule, ANC device

**Hardware noise processing**:
Whether an Endpoint's own hardware already suppresses noise on capture, recorded per known-profile row from manufacturer evidence. It lowers a headset Baseline; it is not Isolation and not Session noise cancelling.
_Avoid_: ANC (as the type name), noise cancellation (as Isolation or OS AEC/NS)

**Baseline sound floor**:
The library-owned starting Sound floor policy selected from an Endpoint's Acoustic profile before adaptive measurement or an explicit user override is applied.
_Avoid_: default noise floor, device matrix

**Capture processor**:
A Session-selected policy that transforms captured frames before the single Capture stream: adaptive floor, profile-scaled floor, fixed floor, or pass-through.
_Avoid_: noise-floor mode, gate type, audio flow

**Profile confidence**:
How strongly an Acoustic profile is supported, from verified native capabilities through a known-profile match down to Route-class fallback.
_Avoid_: score, certainty

**Known-profile registry**:
The shared, file-loaded table of researched advertised-name aliases, Acoustic family, and Hardware noise processing, used when native capabilities are insufficient.
_Avoid_: device matrix, brand list, ANC list

**Barge-in**:
User speech that interrupts playback without clipping the first word.
_Avoid_: interrupt, cutoff, Duck (a gain on AI voice while a remote speaks, not an interruption)

**Isolation**:
The iOS microphone isolation / voice-isolation mode the Session can detect while noise cancelling is on. Automatic Mic Mode may use Isolation on the handset and Standard on speakerphone. The host owns the prompt; the Session can open the system Isolation UI when asked. If Isolation stays off or is unavailable, the Session raises the Sound floor.
_Avoid_: ANC, noise cancellation (headset hardware or OS AEC/NS)

**Coverage**:
Whether the Session can usefully continue, combining audio-path health with host-reported connectivity.
_Avoid_: offline, bad connection, airplane mode (those are Coverage reasons, not Coverage)

**Transport**:
Whatever moves media between Session edges and the network — a host-pumped PCM path or a Transport plugin. Signaling stays host-owned.
_Avoid_: websocket, hub, connection, PeerConnection (that is a Peer link)

**Transport plugin**:
A companion package that binds Session edges to a wire protocol. First is WebRTC; later WebTransport and others. Today the WebRTC Transport plugin yields Send tracks for a host-constructed PeerConnection (ADR-0018) and can run the Video processor on the host's flutter_webrtc camera track (ADR-0032). The target (ADR-0036, built by the media-plane plan) is that it owns the Media plane: it opens Peer links on the live Session, sends the Capture stream and each Production video path on them, plays Far-end audio through Session playback, and yields one Video surface per inbound video stream. It never owns signaling, roster, chat, or tile layout; the host carries its Signals. The plugin package is not the Video sink type.
_Avoid_: Video sink (the Session attachment type), Transport (the movement of media, not the package), PeerConnection (that is a Peer link)

**Send track**:
The outbound video of one Production video path as the Transport plugin sends it on every Peer link of the Session (ADR-0036); before that is built, a handle the host addTracks on its own PeerConnection (ADR-0018). Camera and screen are two Send tracks. Null while Camera-off or while screen send is not running. Mute-video keeps the camera handle. Not a Peer link, not a MediaStream, and not the local Video surface.
_Avoid_: MediaStreamTrack (host flutter_webrtc type), MediaStream, PeerConnection, Video surface (local preview), PIP, stitch

**Format**:
The encoding, sample rate, and channel layout of a Session edge — capture out or playback in. Capture and playback Formats may differ. A Session with the Media plane has two capture edges: the capture Format (the AI tap) and the Meeting Format (every Peer link), both declared, each with its own Conversion path (ADR-0036).
_Avoid_: codec (alone), rate (alone)

**Mute**:
A Session mode where the user's voice is not sent, playback continues, and the Transport still receives silence frames so remote VAD does not stall. The Session is not ended. Mute does not stop system audio on screen send. In-call camera settings do not Mute; audio device changes are a live switch with no audio preview.
_Avoid_: send gate, ghost recording, stop (that ends the Session)

**Pause**:
A Session mode where capture and playback both stop, and the Session object is kept.
_Avoid_: stop (that ends the Session), hold (internal Isolation trick)

**Noise cancelling**:
A Session option that asks the platform for AEC/NS/AGC and, on iOS, Isolation. When Isolation is off or undetectable, the Session emits Isolation events and raises the sound floor. When the platform reports an open Echo path, the Session also applies the Render gate.
_Avoid_: ANC (headset hardware)

**Echo path**:
Whether the Observed Pair's capture can hear the Session's own render, as the native graph reports it after start, reset, or Endpoint apply. Cancelled: native echo cancellation is active on the route (macOS VoiceProcessingIO on a same-device Pair). Open: nothing cancels it, because capture and render are different devices or the platform could not enable processing. Unreported: the platform does not say, and the Session adds no echo policy. Endpoint aec/ns/agc follow it on macOS: they are true only for the Endpoints native echo cancellation is bound to on the running graph, never for what an Endpoint could do with its own Pair.
_Avoid_: echo mode, AEC state, route echo

**Render gate**:
The Session's half-duplex protection on an open Echo path while Noise cancelling is on. While the Session renders, plus a short tail, the Capture stream carries silence frames and local Barge-in is not detected. The Baseline sound floor is also raised to the open-air step. Local Barge-in is allowed whenever the Render gate is not active: the Echo path is not open, or Noise cancelling is off (then nothing is gated, even on an open path).
_Avoid_: mute (that is the user's Mute), Duck (a gain on AI voice, not a capture gate), half-duplex (as the type name), echo suppression

**Isolation event**:
A Session signal that Isolation is required, still off, or unavailable. The host owns every prompt string and dialog.
_Avoid_: Isolation dialog (that is host UI)

**Ephemeral selection**:
A capture Endpoint, render Endpoint, Camera Endpoint, Screen source, or sound floor chosen on a live Session. It does not change the preference the host persisted.
_Avoid_: preference (that is host-owned)

**Endpoint preference**:
The host-persisted ordered list of render Endpoints, each with an ordered list of capture Endpoints. Disabled rows and disabled capture slots stay in place and are skipped. The Communications manager walks render rows from most to least preferred; a row whose render Endpoint is missing or that has no listed capture present is skipped. For the first eligible row it walks that row's capture list until one is present. The same capture Endpoint may appear on many rows. A capture-only Session walks those capture lists in the same row order and does not require the render Endpoint. A playback-only Session walks render rows and ignores capture lists. An empty list uses the OS default render Endpoint with the OS default capture Endpoint as the first row when both are present — they need not share a hardware Pair — then remaining complete hardware Pairs (one row per hardware Pair, capture list the hardware mate). Persistence and editing belong to the host; live resolution and promotion belong to the Communications manager.
_Avoid_: device order, default device

**Camera preference**:
The host-persisted ordered list of enabled Camera Endpoints that the Communications manager continuously resolves from most to least preferred. Independent of Endpoint preference; there is no audio/video Pair. An empty list uses facing and other metadata when present, then the first catalog entry. Persistence belongs to the host; live resolution belongs to the manager. In-session camera picks are Explicit selection and do not write this list.
_Avoid_: device order, default camera, AV preference

**Explicit selection**:
A capture Endpoint, render Endpoint, Camera Endpoint, or Screen source selected for the current Session and not written to preference. Selecting a render Endpoint suspends cross-row Endpoint preference promotion while that render remains available. If that render has a preference row, capture is resolved from that row's list only and is missing until a listed capture is available. If it has no row, capture is resolved from its hardware Pair; if none, by walking capture lists as a capture-only Session does. Selecting a capture Endpoint alone keeps the current render. The user may select any capture Endpoint. A disappearing capture does not expire an Explicit render; capture is resolved again for that render. A host may apply Explicit selection to both current ids without a new pick. The Explicit selection expires when the render Endpoint disappears or the Session ends. Session settings copied from a live Session carry an Explicit selection into the next Session (including the render a capture-only pick kept), and nothing else: a Session that was following Endpoint preference passes on no ids, so its successor keeps following it.
_Avoid_: sticky preference, saved selection, lock

**Desired Pair**:
The Pair selected by an Explicit selection or Endpoint preference and treated as authoritative by the Communications manager.
_Avoid_: requested route, target device

**Applied Pair**:
The Pair most recently sent to the platform for native selection.
_Avoid_: selected device, requested route

**Observed Pair**:
The Pair the platform reports is actually carrying capture and render audio.
_Avoid_: OS preference, current device

**Route convergence**:
The process of making the Observed Pair match the Desired Pair after start, reset, interruption, Endpoint change, or unwanted OS rerouting.
_Avoid_: route restore, route workaround

**Session direction**:
The active edges of a Session, independently combinable: audio send, audio playback, camera send, screen send, inbound video.
_Avoid_: flow type, recorder mode, player mode

**Session purpose**:
A host-provided identifier describing which product operation owns the one live Session, used to diagnose and present an already-active failure.
_Avoid_: audio mode, feature stack

**Native Format**:
The Format a platform audio graph actually accepts after negotiation, which may differ from a Session edge Format and require conversion.
_Avoid_: requested format, backend format

**Format negotiation**:
The selection of a verified Native Format from Endpoint capabilities, preferring an exact Session edge Format and otherwise choosing the best conversion source without relying on failure-first probing when capabilities are available.
_Avoid_: format fallback, retry rate

**Conversion path**:
How a Session edge Format is related to the Native Format: identity, a single Dart converter, or a verified platform converter. Never two converters on the same edge. One known exception: after a mid-Session native rate change on a Media plane Session, the adapter's conversion to the Meeting Format and the AI tap's converter run in series until the native DSP core (ADR-0036; plan F5).
_Avoid_: transcoder chain, resample mode

**Session status**:
The structured current readiness or failure state, including success, warning, or error severity, that a host maps to product-specific UI.
_Avoid_: error string, log state

**Capture stream**:
The Session byte stream — floor-applied, mute as silence, capture Format. Transport plugin, visualizer, VOD, and Test record subscribe to it. With the Media plane, the Capture connector hands the same frames to the AI tap at the capture Format and to every Peer link at the Meeting Format (ADR-0003 as amended by ADR-0036); a Device-audio Peer link is the one time-limited exception that does not send it. Server ingest for an interview file taps this stream together with the camera Send track and the screen Send track. There is no second “pretty” tap. Camera preview has no Capture stream.
_Avoid_: listen (as a distinct stream), visualizer stream (as a distinct stream), mixdown

**Start result**:
The outcome of starting a Session, a Camera preview, or screen send — success, or typed failure. Expected microphone permission failures when audio capture was requested are values, not exceptions. Missing camera, camera permission denied, or no matching Video Format does not fail start(); Session status reports that video is not running and why. Screen permission denial or a failed startScreenShare does not end the Session; Session status reports that screen send is not running and why. The host decides whether that is a product failure (for example proctoring).
_Avoid_: exception (for expected start failures)

**Orchestration**:
The native proof suite that drives the example lobby (permission, device picks, mute, Join) then the meeting Session (route, capture, playback, Camera-off, receipts) on a real head.
_Avoid_: marionette

**Barge-in policy**:
Whether barge-in is detected locally (flush AI voice, keep preroll) or left to the remote VAD. Far-end audio is never flushed.
_Avoid_: interrupt mode

**Camera Endpoint**:
One camera the OS exposes, with the richest metadata the platform can give. Missing fields are null and unused; preference resolution uses whatever is present rather than dropping to a lowest-common-denominator record. `cameras()` is a snapshot; a live catalog stream updates when Camera Endpoints appear or disappear.
_Avoid_: camera device, video device, webcam (as the type name), Endpoint (that is audio)

**Mute-video**:
An in-session mode that keeps the outbound video stream alive and substitutes black frames so remotes still have a live tile. It does not exist in the lobby; lobby is Camera-off or camera on.
_Avoid_: camera-off, stop video (as Camera-off)

**Camera-off**:
Stops the outbound video stream entirely. Remotes see no video (host thumbnail / avatar). Audio continues unless also Mute. The Session is not ended. In-call Camera preview may start only after the Session is Camera-off.
_Avoid_: mute-video, stop (that ends the Session)

**Screen source**:
One display, one window, or an All-displays viewport that can be captured. Distinct from a Camera Endpoint. A Session may send screen-only, camera-only, or both. Kinds a platform cannot offer are omitted, not faked. Window sources advertise the owning application name in addition to the window title. On platforms that refuse a catalog, the catalog is one system-picker Screen source; the OS picker runs when screen send starts and is the UI that lists applications. An inbound presentation is an inbound video stream on a Video surface, not a Screen source in the local catalog. `screenSources()` is a snapshot; a live catalog stream updates during Screen pick and during screen send.
_Avoid_: camera, display camera, monitor (as the type name), application (as a kind), region, display region, tab (a browser tab is a window)

**All-displays**:
A Screen source that is the bounding viewport of every attached display, sent as one path. The OS does not expose this item; the Communications manager stitches per-display captures.
_Avoid_: virtual desktop (OS virtual desktops), span, all screens (Zoom All Screens Mode is every participant sharing, not this)

**Screen pick**:
The host-open picker interval on a live Session. Metadata enumeration does not start it. Screen previews exist only during Screen pick. Screen pick does not send.
_Avoid_: Screen preview (that is a thumb), startScreenShare

**Screen preview**:
A downscaled view of a Screen source for a host picker. Same handle shape as a Video surface (Texture id or view id). Not a Production video path, not a Video surface for send, and not screen send. Exists only during Screen pick. OS-picker platforms have none; the OS picker is the UI.
_Avoid_: Video surface, thumbnail (as the type name), picker chrome (the host draws the picker)

**Share frame**:
A native rectangle the library draws on the real display or window to show which Screen source the host is indicating or the Session is sending. The host picker does not draw it. Library red in v1. No-op on OS-picker platforms. For a window source it is clipped to that window's visible region (hidden when fully covered or off-screen) so it is not painted on another window.
_Avoid_: yellow capture border (OS), picker chrome, highlight

**Screen motion**:
A screen-send option that prefers frame rate over spatial sharpness (Teams Optimize). Off by default so documents stay sharp at low fps. On requests 30 fps and may drop resolution. Not a Video processor. Toggleable on startScreenShare and while sending.
_Avoid_: Optimize (as the type name), video clip mode

**Video surface**:
A Flutter-visible surface the library gives the host for local send preview, Camera preview, or one inbound video stream. One host type; the platform handle is a Texture id on most platforms and a view/element id on web. The host lays out tiles and switches widget implementation; callers do not import `RTCVideoView` or `dart:html` for local self-view. The library does not ship a meeting grid.
_Avoid_: tile, RTCVideoView, Preview Texture (a Texture id is a handle, not the type)

**Video sink**:
A Session attachment that observes the camera Production video path: generation, Mute-video versus Camera-off, Video processor identity, and the local Video surface. Multiple sinks may attach. Detach does not end the Session or replace the Capture stream. A Transport plugin or disk package binds here and consumes frames natively; tests use a fake. Camera preview has no Video sink seam. Session has no PeerConnection or MediaStream types.
_Avoid_: PeerConnection, MediaStream, RTCVideoView, sink (alone), Screen video sink

**Screen video sink**:
A Session attachment that observes the screen-send Production video path. Same snapshot shape as a Video sink. The Transport plugin yields a second Send track from this attachment so the host addTracks screen beside camera. Null while screen send is not running.
_Avoid_: Video sink (that is camera), PIP, stitch, compositing

**Video processor**:
A selected policy that transforms a send path before the local Video surface and the Transport plugin. The family is none, blur with intensity 0–100, and replace with a still image (bytes or asset). Blur and replace run on the Production video path on iOS 18+, macOS 15+ (current and previous), Android (ML Kit selfie segmentation), web (MediaPipe selfie segmentation when the model loads), and Windows (WinML MediaPipe selfie segmentation). Linux, and web or Windows when the model cannot load, fall back to none with a structured warning. Hosts do not inject a processor object. On a WebRTC call the Transport plugin can also run it on the host's flutter_webrtc camera track (Android, iOS, macOS). Frames from it there are processed, stale, or black, never raw; when it cannot be applied the host keeps that track disabled (ADR-0032).
_Avoid_: filter, effect, beauty

**Production video path**:
The native path for one send source (camera or screen): capture, Video processor, local Video surface, and the Transport plugin. Production frames do not copy through Dart. Each send source has its own path.
_Avoid_: Dart frame pump, pretty tap

**Video Format**:
The requested pixel size and frame rate of a video send path. Camera default 1280×720 at 30 fps. Screen send captures the source’s physical pixels (a display is that display; a window is that window, not padded to the monitor; All-displays is the physical bounding viewport). The requested send size is that raster capped at 1920×1080 keeping aspect ratio; default 5 fps, or 30 fps when Screen motion is on. The graph may run a Native Video Format instead.
_Avoid_: Format (that is audio), resolution (alone)

**Native Video Format**:
The Video Format a camera or screen graph actually runs. For a camera, negotiation picks the closest mode to the request: the next higher resolution if any exists, otherwise the next lower; frame rate closest to the request, preferring at least the requested fps when tied. For screen send, the graph scales the physical raster to the requested send size (or smaller if the encoder cannot). No matching mode means that video path is not running, not a failed Session.
_Avoid_: requested format, backend format (that is audio Native Format)

**Session settings**:
The start-able description of a Session: direction, Formats, Video Format, Endpoint and camera Explicit selection, preferences used, Video processor, Mute, Camera-off, Duck, purpose, and the other start arguments. Readable from a live Session and passable to a later start() after that Session is stopped. Does not include a Transport plugin, inbound Video surfaces, live streams, or screen send. Passing settings into start() never starts screen send; the host must startScreenShare again.
_Avoid_: joinFromLobby, promote, clone session

**Camera preview**:
A video-only local graph for in-call camera settings. No Capture stream, no playback, no Transport plugin, no Test record. At most one. It may run beside a Session only when that Session is already Camera-off; audio on that Session continues. Starting Camera preview while the Session is still sending video is a typed failure. The host Apply/Cancel path is stop preview, then selectCamera / setCameraEnabled on the Session (or start a new Session with Session settings). There are no join/apply helper operations. Lobby self-view is the lobby Session’s Video surface, not Camera preview. In-call selectCamera without preview is a live switch; remotes see it.
_Avoid_: Setup, Session, Pre-join preview, audio preview (there is none), joinFromLobby

**Test record**:
A bounded file of the lobby Session Capture stream (Session edge Format: the PCM a host Transport would send, and that a WebRTC plugin would encode). Playback is those bytes through that same Session’s playback on the selected render Endpoint. It is a subscriber to the one Capture stream, not a second tap. There is no in-call Test record and no in-call audio preview. Video Test record is out of v1.
_Avoid_: pretty tap, RTP dump, VOD (VOD is any recording consumer; Test record is this diagnostics clip)

**Still**:
One JPEG or PNG sample of a Production video path, grabbed natively after Isolation and the Video processor — the same frame that path encodes onto a Send track. Requested or capped; not a continuous pump. The host publishes it on its control plane. FAC does not write an interview file.
_Avoid_: MediaSnapshot (host type), screenshot, JPEG pump, calibration tap

**captureStill**:
Session method that samples the camera Production path. Fails closed when that path is not running.
_Avoid_: snapshot (host), getUserMedia frame, calibration tap

**captureScreenStill**:
Session method that samples the screen-send Production path. Fails closed when screen send is not running. Not a Screen preview and not a picker thumb.
_Avoid_: screenshot, picker preview, calibration tap

**Capture source seam**:
The platform-adapter hook that supplies the frames behind the one Capture stream. The default is the OS capture. A Capture source replaces only where the frames come from: Mute, Sound floor, Barge-in, Echo path, the Capture stream and its subscribers are the Session's, whichever source feeds it (ADR-0003, ADR-0035). It is read when a Session starts; it never replaces a live Session or its streams (ADR-0004).
_Avoid_: second tap, mic mock, fake platform, audio input override

**Injected capture source**:
A Capture source whose frames are PCM pushed by debug tooling instead of read from the OS microphone, with silence frames at the Session capture Format whenever nothing is pushed, so the Capture stream never gaps. It exists only in a debug build (ADR-0035).
_Avoid_: fake microphone, virtual mic (that is an OS device), mock capture, test tone

**Injected Endpoint**:
The injected microphone and the silent output the Debug harness adds to the one Endpoint catalog, with stable ids, as one Pair. Chosen the normal way (Endpoint preference, Explicit selection) or by the Endpoint override, a Session on both opens no native graph and no real device: capture comes from the Injected capture source and playback goes to the Playback tap. An Injected Endpoint is never mixed with a real one in one Session. The host supplies the display names; the library holds none (ADR-0005).
_Avoid_: virtual device (that is an OS device), fake Endpoint, loopback

**Playback tap**:
A debug-only, bounded record of the bytes a Session hands to its render Endpoint, read by byte offset through the Dart API or `ext.fac.playback`. For the Injected Endpoint's silent output it is the only place the bytes go. It is not the Capture stream and not a Test record.
_Avoid_: render tap, output tap, speaker capture, recorder

**Endpoint override**:
A debug-only choice of capture and render Endpoint, by id or exact name, taken as an Explicit selection before the saved Endpoint preference every time a Session starts. Virtual-only fails closed: only the Injected Endpoints exist, and a start they cannot meet is refused with a value, never run on a real device (ADR-0035).
_Avoid_: forced route, device pin, preference override

**Debug harness**:
The debug-build-only library a host or example installs on the Communications manager to add the Injected Endpoints and open its VM service extensions (`ext.fac.*`). Compiled behind `kDebugMode` only, never profile or release, enabled by nothing but that mode and the host's own call; a release build must contain none of its symbols or strings (ADR-0035).
_Avoid_: test hook, backdoor, dev mode, debug panel (the harness has no UI)

### Media plane

**Media plane**:
Everything WebRTC carries for one Session: the PeerConnection factory and its audio device, every Peer link, the audio and video each sends, and the Far-end audio and inbound video each receives. The target (ADR-0036, not yet built) is that the Communications manager owns it through the WebRTC Transport plugin, and the host owns signaling, consent, roster, chat, and layout.
_Avoid_: WebRTC client, call engine, meeting stack, host PeerConnection

**Peer link**:
One library-owned PeerConnection bound to the live meeting Session. A Session may hold several (a meeting and a side channel); every one sends the same Capture stream and the same Send tracks. There is no Peer link on a lobby Session, and closing one never ends the Session or replaces its streams (ADR-0004).
_Avoid_: PeerConnection (as the public type), call, connection, peer

**Signal**:
One SDP description, ICE candidate, or end-of-candidates that a Peer link emits for the host to carry to the far side, or that the host delivers from it. The library never opens a signaling socket.
_Avoid_: message, SDP (alone), media.signal (that is a host channel)

**Capture connector**:
The one fan-out of each Capture stream frame, after Mute, the Sound floor, and the Render gate, to its consumers: every Peer link at the Meeting Format, and the AI tap at the Session's capture Format. Every consumer gets the same frames at the same instants; each has at most one Conversion path from them.
_Avoid_: splitter, mixer, second tap, connector (alone)

**Meeting Format**:
The Format a Peer link's audio send takes from the Capture connector: the rate the capture device runs at Session start (typically 48 kHz), mono unless Music mode is on, fixed for the life of the Session. The library does not resample it for the wire; the Opus encoder negotiates its own rate. If the native rate changes mid-Session, the adapter converts the new native rate to the Meeting Format, so a Peer link never sees a change (ADR-0004).
_Avoid_: wire rate, Opus rate, 48 kHz contract

**AI tap**:
The Capture stream as a realtime AI backend subscribes to it: the Session's capture Format, PCM16 mono 24 kHz by default, made by one on-device resample from the Meeting Format (two in series only after a mid-Session native rate change, until the native DSP core; plan F5). The same frames a Peer link sends, not a second tap and not processed differently.
_Avoid_: AI stream, AI mic, second tap, pretty tap

**Music mode**:
A capture option for high-fidelity meeting audio: the device's full rate, stereo where the Endpoint has it, noise suppression and the Sound floor off, and a music Opus bitrate. The AI tap is still one on-device resample to its Format. Off by default (voice capture); designed for, not yet built (ADR-0036).
_Avoid_: audio mode, HD audio, original sound, high-fidelity mode

**AI voice**:
The audio a host hands to Session playback from its AI backend. Barge-in flushes it and Duck lowers it.
_Avoid_: TTS, bot audio, playback (alone)

**Far-end audio**:
Decoded audio from a Peer link's remote participants. It plays through Session playback beside AI voice, so the platform echo canceller hears it and render routing stays the Session's. Barge-in never flushes it. On a Device-audio Peer link, WebRTC's own device plays it instead, so it is not in Session playback.
_Avoid_: remote track, playout, inbound PCM

**Duck**:
Lowering AI voice by about 12 dB while Far-end audio carries a remote human speaking, and restoring it after. It never touches Far-end audio or the Capture stream. On by default; a Session setting turns it off, and the host can mark a remote as not human so its audio never ducks.
_Avoid_: Barge-in (local speech flushing AI voice), Render gate, Mute, attenuation

**Device-audio Peer link**:
A Peer link whose meeting audio WebRTC's own device captures, echo-cancels, and plays, instead of the Capture stream and Session playback. Windows only, until the library has Windows echo cancellation; the device still follows the Session's resolved Pair, and the AI tap still comes from the Session. A time-limited exception to ADR-0003 (ADR-0036).
_Avoid_: legacy mode, fallback, flutter_webrtc audio

**Library audio device module**:
The library's own implementation of libwebrtc's audio device interface on Windows and Linux. It records the Capture stream's frames from the native send ring and plays the mix of Far-end audio into the native receive ring that Session playback reads, and it opens no microphone or speaker. It is what `RTCAudioDevice` is on Apple and the recordingless device is on Android (ADR-0036).
_Avoid_: ADM (alone), dummy device, null device, fake audio device

**Screen audio track**:
The audio track a Peer link sends for system audio on screen send. It is never mixed into the Capture stream (ADR-0023) and stops with screen send.
_Avoid_: system audio stream, desktop audio, mixed audio

**Debug harness**:
The debug-only entry into a running Session for automation: compiled only under `kDebugMode`, in one debug folder, reached through one guarded host call and `ext.fac.*` service extensions, with a directory of files to inject and taps to write. The release-AOT marker guard proves none of it ships (ADR-0035, #168).
_Avoid_: test mode, mock mode, backdoor

**Injected capture source**:
A debug-only source at the head of the Capture stream: PCM from a file in the Debug harness directory or a generated signal, paced like a microphone, in place of the capture device. Everything after it is real: Mute, the Sound floor, the Render gate, the Capture connector, the AI tap, and every Peer link (ADR-0035, #168).
_Avoid_: fake mic, virtual microphone (that is an OS device), mock capture

**Injected camera source**:
A debug-only source at the head of the camera Production video path: frames from a file in the Debug harness directory or a generated pattern that carries a frame counter, in place of the camera. Everything after it is real: Video processor, Video surface, Still, and the Send track on every Peer link.
_Avoid_: fake camera, virtual camera (that is an OS device), test pattern (as the type name)

**Injected screen source**:
The same for the screen-send Production video path. It runs no OS picker and no screen-recording permission; those stay human or OS-sheet checks.
_Avoid_: fake screen, virtual display

**Synthetic endpoint event**:
A debug-only Endpoint catalog or OS route event the Debug harness emits as if the OS had: an Endpoint added or removed, the OS default moved, capabilities changed, or a route moved. Everything above the native graph reacts for real; the OS route does not move.
_Avoid_: fake device, mock event, device switch (that is a real one)

**Playback tap**:
A debug-only copy of exactly what Session playback rendered, AI voice and Far-end audio after mixing and Duck, written to the Debug harness directory. Silent render sends it there instead of to the speaker, so a device under test makes no sound.
_Avoid_: render tap, playout tap, loopback, recording

**Silent render**:
A debug-only Session playback mode that writes to the Playback tap and to no output device, so a device under test makes no sound and its volume is never touched.
_Avoid_: mute (that is the user's Mute), null sink (an OS device)
