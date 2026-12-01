# Changelog

## 0.0.1

* `CommunicationsManager.bindPreference` no longer stops the live Session. A Session that follows the bound Endpoint preference keeps capturing and playing and re-resolves its route at once, so a headset connected mid-chat becomes the selected device when the host saves it first. An Explicit pick still wins, and a Session started with its own `SessionPreference.endpoints` keeps that order. The route change logs `pipeline.route.desired` and `pipeline.route.applied` at Info with `cause=preference`. A paused Session takes the new order at resume instead of changing the native route while paused (catalog changes and `select` follow the same rule). An order with no Endpoint present leaves the route alone and reports `noUsablePair`, as a catalog change does. A failed native route change logs a warning (`pipeline.preference.bound result=selectFailed`), does not fail the bind, and is retried by convergence (a failed convergence select, including the one at resume, logs `pipeline.route.applied result=selectFailed` and is retried the same way). `Session.settings` carries only an Explicit pick and the Session's own `SessionPreference.endpoints`, so a meeting started from lobby settings keeps following the bound order (#124).
* macOS enables VoiceProcessingIO only when capture and render are the same hardware Pair (built-in, one Bluetooth or USB headset), reports the Echo path it has (`cancelled` or `open`) in the start, reset, and Endpoint-apply result, and reports Endpoint aec/ns/agc as observed: true only for the capture and render Endpoints VoiceProcessingIO is bound to on the running graph. A PCIe (`pci`) transport is no longer the built-in Pair or a speakerphone Route class. The Session re-classifies its Acoustic profile when a catalog push changes the selected capture Endpoint's capabilities, and the manager passes the post-start catalog to the Session. On an open Echo path with Noise cancelling on, the Session applies the Render gate: silence frames while it renders plus a 500 ms tail, the open-air Baseline sound floor, and no local Barge-in; with Noise cancelling off nothing is gated. macOS logs `fac.audio config ...` (`gate=` follows Noise cancelling) and the Session logs `pipeline.echo.path` at start (#122, ADR-0033). The macOS plugin's `MacRoutePolicy` package declares `swift-tools-version: 6.0`, so building the macOS plugin needs a Swift 6 toolchain (Xcode 16 or newer), as the iOS plugin does for `IosRoutePolicy`.
* iOS, macOS, web, and Linux `startNative` report the Native Format the graph actually opened. Session conversion uses that report instead of assuming the requested edge Format.
* iOS speakerphone ↔ handset `selectEndpoints` applies the port override on the live graph and does not restart the engine. Accessory input changes may still rebuild.
* Web render selection closes and reopens `AudioContext` so a live pick and the next Session apply the Desired sink. Observed render is the applied sink, never the requested id.
* Federated Audio manager workspace with iOS, Android, Web, macOS, Windows, and Linux adapters.
* Android adapter migrates to built-in Kotlin (AGP 9).
* iOS adapter is Swift Package Manager only. There is no CocoaPods podspec.
* iOS and Android catalogs advertise handset only when a receiver/earpiece exists.
* iOS Isolation reads `AVCaptureDevice.preferredMicrophoneMode`.
* iOS speakerphone and handset enable VoiceProcessingIO, stay Session-mono, and do not pin a built-in data source. Isolation follows the active Mic Mode so Automatic on speakerphone is required, not on.
* iOS playback buffers match the player connection (Session mono), not the stereo mixer.
* iOS capture EventChannel payloads hop to the platform thread.
* Exclusive native Orchestration suite passed on physical iOS, physical Android, macOS, Windows, and Linux (WSLg). Chrome exclusive also passed.
* macOS production duplex uses one native AVAudioEngine. Isolation is unavailable, so the Session raises the Sound floor.
* Isolation refuse / missing / unavailable raises the adaptive Sound floor after the host prompt.
* Host Endpoint preference is ordered render rows, each with an ordered capture list. A webcam mic plus USB render is one row; AirPods is a later row.
* Windows, Linux, and macOS Endpoint catalogs follow OS device notifications instead of a two-second poll.
