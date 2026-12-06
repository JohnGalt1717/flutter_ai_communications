import 'dart:typed_data';

import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'camera_permission.dart';
import 'capture_source.dart';
import 'endpoint_override.dart';
import 'injected_video.dart';
import 'isolation.dart';
import 'microphone_permission.dart';
import 'native_graph_start.dart';
import 'native_processor_result.dart';
import 'platform_events.dart';
import 'screen_permission.dart';
import 'still_frame.dart';

/// The platform seam for the Audio manager.
///
/// Platform packages extend this class and register themselves. New Session
/// methods default to [UnimplementedError] so older adapters still load.
abstract class FlutterAiCommunicationsPlatform extends PlatformInterface {
  /// Creates a platform interface token holder.
  FlutterAiCommunicationsPlatform() : super(token: _token);

  static final Object _token = Object();

  static FlutterAiCommunicationsPlatform? _instance;

  /// The current platform adapter, if one has registered.
  static FlutterAiCommunicationsPlatform get instance {
    final instance = _instance;
    if (instance == null) {
      throw StateError(
        'FlutterAiCommunicationsPlatform.instance has not been set. '
        'Register a platform adapter or inject a fake in tests.',
      );
    }
    return instance;
  }

  /// Sets the current platform adapter.
  static set instance(FlutterAiCommunicationsPlatform instance) {
    PlatformInterface.verify(instance, _token);
    _instance = instance;
  }

  /// Whether a platform adapter has registered.
  static bool get isRegistered => _instance != null;

  /// Clears the registered adapter. Tests only.
  static void debugReset() {
    _instance = null;
  }

  /// Platform identifier used to prove the federated wiring resolved.
  String get platformName;

  /// Snapshot of capture and render Endpoints.
  Future<List<Endpoint>> enumerateEndpoints() {
    throw UnimplementedError('enumerateEndpoints() has not been implemented.');
  }

  /// Holds an observation session so the Endpoint catalog includes voice ports.
  /// Other platforms may no-op. Default implementation is a no-op.
  Future<void> beginCatalogObservation() async {}

  /// Ends catalog observation. Must not tear down a live Session. Default no-op.
  Future<void> endCatalogObservation() async {}

  /// Whether Endpoint capabilities (aec/ns/agc) are observed on the running
  /// graph, so the catalog changes once [startNative] succeeds. The manager
  /// enumerates again after start only when this is true. Defaults to false.
  bool get observesCapabilitiesAfterStart => false;

  /// Live Endpoint catalog (ADR-0034). A new subscriber gets the current
  /// catalog first, then every change: an Endpoint added or removed, the OS
  /// default moved, or an Endpoint's capabilities changed. A failed first
  /// [enumerateEndpoints] is an error event on the stream.
  ///
  /// Defaults to a single [enumerateEndpoints] snapshot, for an adapter with
  /// no change source. An adapter with one overrides this and keeps the
  /// replay (see [replayEndpointCatalog]).
  Stream<List<Endpoint>> get endpointCatalog async* {
    yield await enumerateEndpoints();
  }

  /// Requests the microphone and waits for the OS answer.
  Future<MicrophonePermission> requestMicrophonePermission() {
    throw UnimplementedError(
      'requestMicrophonePermission() has not been implemented.',
    );
  }

  /// Starts the native capture/render graph.
  ///
  /// [captureFormat] and [playbackFormat] are the Session edge Formats.
  /// After [NativeGraphStart.started], [lastNativeFormats] holds the
  /// negotiated Native Formats.
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) {
    throw UnimplementedError('startNative() has not been implemented.');
  }

  /// Native Formats from the last start, reset, or Endpoint apply.
  NativeFormatReport get lastNativeFormats => const NativeFormatReport();

  /// Stops the native graph. Does not replace Session streams.
  Future<void> stopNative() {
    throw UnimplementedError('stopNative() has not been implemented.');
  }

  /// Tears down and rebuilds the native graph without replacing Session streams.
  Future<NativeGraphStart> resetNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    await stopNative();
    return startNative(
      captureId: captureId,
      renderId: renderId,
      captureFormat: captureFormat,
      playbackFormat: playbackFormat,
      noiseCancelling: noiseCancelling,
    );
  }

  /// Pauses native capture and render without tearing down Session streams.
  Future<void> pauseNative() {
    throw UnimplementedError('pauseNative() has not been implemented.');
  }

  /// Resumes native capture and render on the same graph.
  Future<void> resumeNative() {
    throw UnimplementedError('resumeNative() has not been implemented.');
  }

  /// Raw capture frames from the native graph.
  Stream<Uint8List> get nativeCapture {
    throw UnimplementedError('nativeCapture has not been implemented.');
  }

  /// Where a Session built on this adapter reads its capture frames
  /// (ADR-0035). The OS capture, [nativeCapture], unless an adapter or a
  /// decorator of one overrides it. Read once, when a Session starts.
  CaptureSource get captureSource => OsCaptureSource(this);

  /// `start()` calls this once no live Session is in the way and before it asks
  /// the adapter for anything, whatever the direction (ADR-0035). A decorator
  /// that decides per Session takes its decision here. Default: nothing.
  void beginSessionStart() {}

  /// `start()` calls this when that start ends. [attached] says whether a
  /// Session was attached; a decorator drops what it took in
  /// [beginSessionStart] when none was. Default: nothing.
  void endSessionStart({required bool attached}) {}

  /// An Endpoint pick imposed on `start()` before the saved ranking
  /// (ADR-0035), or null for none, which is the default.
  EndpointOverride? get endpointOverride => null;

  /// Renders [bytes] on the current render Endpoint.
  Future<void> play(Uint8List bytes) {
    throw UnimplementedError('play() has not been implemented.');
  }

  /// Applies an ephemeral Endpoint pick. Must not persist preference.
  Future<void> selectEndpoints({String? captureId, String? renderId}) {
    throw UnimplementedError('selectEndpoints() has not been implemented.');
  }

  /// Isolation detection. Platforms that cannot detect emit unavailable.
  Stream<IsolationEvent> get isolation {
    throw UnimplementedError('isolation has not been implemented.');
  }

  /// Runtime Video processor fallback to none (model/inference failure).
  ///
  /// Apply-time unavailable still returns [NativeProcessorResult.unavailable].
  /// This stream covers failures after a successful apply (ADR-0017).
  Stream<void> get processorUnavailable => const Stream.empty();

  /// Last Isolation event. Session replays this when it attaches.
  IsolationEvent get lastIsolation =>
      const IsolationEvent(IsolationState.unknown);

  /// Opens the system Isolation UI when the platform supports it.
  Future<void> openIsolationSettings() {
    throw UnimplementedError(
      'openIsolationSettings() has not been implemented.',
    );
  }

  /// Drops queued playback immediately (local barge-in).
  Future<void> flushPlayback() {
    throw UnimplementedError('flushPlayback() has not been implemented.');
  }

  /// Audio-path Coverage from the native graph (route death).
  Stream<CoverageHint> get pathCoverage => const Stream.empty();

  /// Phone-call / audio-focus interruptions.
  Stream<AudioFocusState> get audioFocus => const Stream.empty();

  /// OS-forced Endpoint changes.
  Stream<OsRouteChange> get osRouteChanges => const Stream.empty();

  /// Last Observed Pair reported by the platform, if any.
  ///
  /// Command completion is not observation. Adapters update this only from
  /// native route state.
  PairingSnapshot get lastObservedRoute => const PairingSnapshot();

  /// Snapshot of Camera Endpoints. Defaults unimplemented so older adapters load.
  Future<List<CameraEndpoint>> enumerateCameras() {
    throw UnimplementedError('enumerateCameras() has not been implemented.');
  }

  /// Live Camera Endpoint catalog. Defaults to a single [enumerateCameras]
  /// snapshot so older adapters still load.
  Stream<List<CameraEndpoint>> get cameraCatalog async* {
    yield await enumerateCameras();
  }

  /// Requests the camera and waits for the OS answer.
  Future<CameraPermission> requestCameraPermission() {
    throw UnimplementedError(
      'requestCameraPermission() has not been implemented.',
    );
  }

  /// Requests the camera for one start of [cameraId], or, when it is null, of
  /// whichever camera [preference] resolves to, and waits for the OS answer.
  /// Defaults to [requestCameraPermission]; a decorator that serves some
  /// cameras without the OS (the Debug harness' injected camera, ADR-0035)
  /// overrides it, so no OS ask and no device probe happens for those.
  Future<CameraPermission> requestCameraPermissionFor({
    String? cameraId,
    CameraPreference preference = const CameraPreference(),
  }) => requestCameraPermission();

  /// Starts the native camera graph. Does not fail the audio Session.
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) {
    throw UnimplementedError('startCameraNative() has not been implemented.');
  }

  /// Stops the native camera graph without ending the Session.
  Future<void> stopCameraNative() async {}

  /// Ephemeral camera pick. Must not persist Camera preference.
  Future<void> selectCameraNative(String cameraId) {
    throw UnimplementedError('selectCameraNative() has not been implemented.');
  }

  /// Camera-off when [enabled] is false; hardware may stop.
  Future<void> setCameraEnabledNative(bool enabled) {
    throw UnimplementedError(
      'setCameraEnabledNative() has not been implemented.',
    );
  }

  /// Mute-video substitutes black frames; the graph stays up.
  Future<void> setMuteVideoNative(bool muted) {
    throw UnimplementedError('setMuteVideoNative() has not been implemented.');
  }

  /// Applies a Video processor on the live Production video path.
  ///
  /// Does not restart the Session. Invalid still or intensity is [invalid].
  /// Missing segmentation is [unavailable]; the caller falls back to none.
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) async => NativeProcessorResult.unavailable;

  /// Live Camera Video surface size. Defaults to empty for older adapters.
  Stream<VideoSurface?> get videoSurfaces => const Stream.empty();

  /// Last Video surface from camera start, if any.
  ///
  /// Transport plugins bind natively to this Production video path. They do
  /// not copy frames through Dart. [attachProductionVideoPathNative] is the
  /// native hook Session calls per Video sink.
  VideoSurface? get lastVideoSurface => null;

  /// Native consumer of the Production video path. Frames stay native.
  ///
  /// [token] identifies one Video sink. Default is a no-op so adapters
  /// without a Transport plugin still load. Camera preview does not call this.
  Future<void> attachProductionVideoPathNative({required String token}) async {}

  /// Tears down the native consumer registered by
  /// [attachProductionVideoPathNative]. Idempotent for unknown tokens.
  Future<void> detachProductionVideoPathNative({required String token}) async {}

  /// Native consumer of the screen-send Production video path.
  ///
  /// [token] identifies one Screen video sink. Default is a no-op so adapters
  /// without a Transport plugin still load.
  Future<void> attachScreenProductionVideoPathNative({
    required String token,
  }) async {}

  /// Tears down the native consumer registered by
  /// [attachScreenProductionVideoPathNative]. Idempotent for unknown tokens.
  Future<void> detachScreenProductionVideoPathNative({
    required String token,
  }) async {}

  /// One JPEG/PNG grab of the camera Production path after Isolation /
  /// Video processor. Null when the path is not feeding.
  Future<StillFrame?> captureStillNative() async => null;

  /// One JPEG/PNG grab of the screen-send Production path. Null when
  /// screen send is not running. Not a Screen preview.
  Future<StillFrame?> captureScreenStillNative() async => null;

  /// Negotiated Native Video Format from the last camera start.
  VideoFormat? get lastNativeVideoFormat => null;

  /// Native captured frames since the last camera start. Not a Dart byte tap.
  int get lastCameraFrameCount => 0;

  /// Frames that contained non-black pixels. Proves the sensor is live.
  int get lastCameraLiveFrames => 0;

  /// Refreshes [lastCameraFrameCount] and [lastCameraLiveFrames] from native.
  Future<void> pollCameraNative() async {}

  /// Snapshot of Screen sources. Older adapters omit screen send.
  Future<List<ScreenSource>> enumerateScreenSources() async => const [];

  /// Live Screen source catalog. Defaults to a single snapshot.
  Stream<List<ScreenSource>> get screenSourceCatalog async* {
    yield await enumerateScreenSources();
  }

  /// Requests screen recording and waits for the OS answer.
  Future<ScreenPermission> requestScreenPermission() async =>
      ScreenPermission.denied;

  /// Requests screen recording for one start of [sourceId] and waits for the
  /// OS answer. Defaults to [requestScreenPermission]; a decorator that serves
  /// some sources without the OS (the Debug harness' injected source,
  /// ADR-0035) overrides it, so no sheet opens for those.
  Future<ScreenPermission> requestScreenPermissionFor(String sourceId) =>
      requestScreenPermission();

  /// Opens Screen pick thumbs. Does not send.
  Future<NativeGraphStart> beginScreenPickNative() async =>
      NativeGraphStart.unavailable;

  /// Tears down Screen pick thumbs.
  Future<void> endScreenPickNative() async {}

  /// Draws or clears the Share frame. Does not send.
  Future<void> indicateScreenSourceNative(String? sourceId) async {}

  /// Screen preview handle for [sourceId] during Screen pick, if any.
  VideoSurface? screenPreviewNative(String sourceId) => null;

  /// Source ids whose Screen preview thumb became ready during pick.
  Stream<String> get screenPreviewReady => const Stream.empty();

  /// Starts the screen Production video path. Does not fail the Session.
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) async => NativeGraphStart.unavailable;

  /// Stops screen send without ending the Session.
  Future<void> stopScreenShareNative() async {}

  /// Live Include-sound toggle.
  Future<bool> setIncludeSystemAudioNative(bool enabled) async => false;

  /// Live Screen motion toggle.
  Future<void> setScreenMotionNative(bool motion) async {}

  /// Live cursor capture toggle.
  Future<void> setScreenCursorNative(bool cursor) async {}

  /// Last local send Video surface from screen start, if any.
  VideoSurface? get lastScreenSurface => null;

  /// Live screen-send Video surface size. The host sizes the tile from this.
  Stream<VideoSurface?> get screenSurfaces => const Stream.empty();

  /// Negotiated Native Video Format from the last screen start.
  VideoFormat? get lastScreenNativeFormat => null;

  /// Why the last screen start did not run, if known.
  String? get lastScreenUnavailableReason => null;

  /// The Production video paths this adapter can feed from injected frames
  /// instead of a device (ADR-0035). Empty by default and in every release
  /// build: an injected path is a debug-build capability of the adapter.
  Set<InjectedVideoKind> get injectedVideoKinds => const {};

  /// Starts the [kind] Production video path with no device behind it: the
  /// camera graph opens no camera, the screen graph captures no display and
  /// asks no OS permission. Frames arrive through
  /// [pushInjectedVideoFrameNative] and then run through the same Video
  /// processor, Video surface, still grab and native consumers as device
  /// frames. After [NativeGraphStart.started], [lastVideoSurface] and
  /// [lastNativeVideoFormat] (camera) or [lastScreenSurface] and
  /// [lastScreenNativeFormat] (screen) describe the path. Stop is
  /// [stopCameraNative] or [stopScreenShareNative], as for a device.
  ///
  /// Only the Debug harness calls this, on the adapter it decorates. Defaults
  /// to [NativeGraphStart.unavailable].
  Future<NativeGraphStart> startInjectedVideoNative(
    InjectedVideoKind kind, {
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async => NativeGraphStart.unavailable;

  /// Delivers one injected frame to the running [kind] path: [rgba] is
  /// `width * height * 4` bytes, row-major, at the size the path started at.
  /// Returns whether the path took it (false when no injected [kind] path is
  /// running or the size differs). Defaults to false.
  Future<bool> pushInjectedVideoFrameNative(
    InjectedVideoKind kind, {
    required Uint8List rgba,
    required int width,
    required int height,
  }) async => false;
}
