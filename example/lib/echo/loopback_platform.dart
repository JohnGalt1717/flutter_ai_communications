import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications/flutter_ai_communications.dart';

/// Host loopback Pair. Play bytes become capture bytes after the inner
/// adapter accepts them. Analog speaker → microphone is not this path.
final class LoopbackCommunicationsPlatform
    extends FlutterAiCommunicationsPlatform {
  /// Wraps a real (or fake) adapter. The loopback Pair stays off the catalog
  /// unless [includeInCatalog] is true (Prove / echo tests).
  LoopbackCommunicationsPlatform(this.inner, {this.includeInCatalog = false}) {
    _innerCapture = inner.nativeCapture.listen(_onInnerCapture);
    _innerCatalog = inner.endpointCatalog.listen(
      _onInnerCatalog,
      onError: _catalog.addError,
    );
  }

  /// Capture Endpoint id.
  static const captureId = 'loopback-in';

  /// Render Endpoint id.
  static const renderId = 'loopback-out';

  /// Pair identity.
  static const pairId = 'loopback';

  /// Replaces the registered adapter with a loopback wrapper.
  static LoopbackCommunicationsPlatform wrapRegistered({
    bool includeInCatalog = false,
  }) {
    final current = FlutterAiCommunicationsPlatform.instance;
    if (current is LoopbackCommunicationsPlatform) {
      if (current.includeInCatalog == includeInCatalog) {
        return current;
      }
      unawaited(current.dispose());
      final rewrapped = LoopbackCommunicationsPlatform(
        current.inner,
        includeInCatalog: includeInCatalog,
      );
      FlutterAiCommunicationsPlatform.instance = rewrapped;
      return rewrapped;
    }
    final wrapped = LoopbackCommunicationsPlatform(
      current,
      includeInCatalog: includeInCatalog,
    );
    FlutterAiCommunicationsPlatform.instance = wrapped;
    return wrapped;
  }

  /// The real platform adapter.
  final FlutterAiCommunicationsPlatform inner;

  /// When true, [loopbackPair] is published as catalog Endpoints.
  final bool includeInCatalog;

  final StreamController<Uint8List> _capture =
      StreamController<Uint8List>.broadcast();
  final StreamController<List<Endpoint>> _catalog =
      StreamController<List<Endpoint>>.broadcast();
  StreamSubscription<Uint8List>? _innerCapture;
  StreamSubscription<List<Endpoint>>? _innerCatalog;
  var _running = false;
  var _paused = false;
  var _captureIsLoopback = false;
  String? _captureId;
  String? _renderId;

  static const List<Endpoint> loopbackPair = [
    Endpoint(
      id: captureId,
      name: 'Loopback',
      routeClass: RouteClass.wired,
      isCapture: true,
      pairId: pairId,
    ),
    Endpoint(
      id: renderId,
      name: 'Loopback',
      routeClass: RouteClass.wired,
      isCapture: false,
      pairId: pairId,
    ),
  ];

  @override
  String get platformName => inner.platformName;

  @override
  IsolationEvent get lastIsolation => inner.lastIsolation;

  @override
  NativeFormatReport get lastNativeFormats => inner.lastNativeFormats;

  @override
  PairingSnapshot get lastObservedRoute => inner.lastObservedRoute;

  @override
  Future<List<Endpoint>> enumerateEndpoints() async {
    final catalog = await inner.enumerateEndpoints();
    if (!includeInCatalog) {
      return catalog;
    }
    return [...catalog, ...loopbackPair];
  }

  @override
  bool get observesCapabilitiesAfterStart =>
      inner.observesCapabilitiesAfterStart;

  @override
  Future<void> beginCatalogObservation() => inner.beginCatalogObservation();

  @override
  Future<void> endCatalogObservation() => inner.endCatalogObservation();

  @override
  Stream<List<Endpoint>> get endpointCatalog =>
      replayEndpointCatalog(_catalog.stream, enumerateEndpoints);

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async {
    try {
      final permission = await inner.requestMicrophonePermission();
      if (permission == MicrophonePermission.granted) {
        return permission;
      }
    } on Object {
      // Analog grant is optional for the host loopback Pair.
    }
    return MicrophonePermission.granted;
  }

  @override
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    _captureId = captureId;
    _renderId = renderId;
    _captureIsLoopback = captureId == LoopbackCommunicationsPlatform.captureId;
    final innerCapture = captureId == LoopbackCommunicationsPlatform.captureId
        ? null
        : captureId;
    final innerRender = renderId == LoopbackCommunicationsPlatform.renderId
        ? null
        : renderId;
    NativeGraphStart started = NativeGraphStart.unavailable;
    try {
      started = await inner.startNative(
        captureId: innerCapture,
        renderId: innerRender,
        captureFormat: captureFormat,
        playbackFormat: playbackFormat,
        noiseCancelling: noiseCancelling,
      );
    } on Object {
      started = NativeGraphStart.failed;
    }
    if (started == NativeGraphStart.started || _captureIsLoopback) {
      _running = true;
      _paused = false;
      _catalog.add(await enumerateEndpoints());
      return NativeGraphStart.started;
    }
    return started;
  }

  @override
  Future<void> stopNative() async {
    _running = false;
    _paused = false;
    await inner.stopNative();
  }

  @override
  Future<void> pauseNative() async {
    _paused = true;
    await inner.pauseNative();
  }

  @override
  Future<void> resumeNative() async {
    await inner.resumeNative();
    _paused = false;
  }

  @override
  Stream<Uint8List> get nativeCapture => _capture.stream;

  @override
  Future<void> play(Uint8List bytes) {
    final accepted = inner.play(bytes);
    if (_running && !_paused && _captureIsLoopback) {
      _capture.add(Uint8List.fromList(bytes));
    }
    return accepted;
  }

  @override
  Future<void> selectEndpoints({String? captureId, String? renderId}) async {
    if (captureId != null) {
      _captureId = captureId;
      _captureIsLoopback =
          captureId == LoopbackCommunicationsPlatform.captureId;
    }
    if (renderId != null) {
      _renderId = renderId;
    }
    final innerCapture = _captureId == LoopbackCommunicationsPlatform.captureId
        ? null
        : _captureId;
    final innerRender = _renderId == LoopbackCommunicationsPlatform.renderId
        ? null
        : _renderId;
    await inner.selectEndpoints(captureId: innerCapture, renderId: innerRender);
  }

  @override
  Stream<IsolationEvent> get isolation => inner.isolation;

  @override
  Future<void> openIsolationSettings() => inner.openIsolationSettings();

  @override
  Future<void> flushPlayback() => inner.flushPlayback();

  @override
  Stream<CoverageHint> get pathCoverage => inner.pathCoverage;

  @override
  Stream<AudioFocusState> get audioFocus => inner.audioFocus;

  @override
  Stream<OsRouteChange> get osRouteChanges => inner.osRouteChanges;

  @override
  Future<List<CameraEndpoint>> enumerateCameras() => inner.enumerateCameras();

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog => inner.cameraCatalog;

  @override
  Future<CameraPermission> requestCameraPermission() =>
      inner.requestCameraPermission();

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) => inner.startCameraNative(
    cameraId: cameraId,
    videoFormat: videoFormat,
    enabled: enabled,
    muted: muted,
  );

  @override
  Future<void> stopCameraNative() => inner.stopCameraNative();

  @override
  Future<void> selectCameraNative(String cameraId) =>
      inner.selectCameraNative(cameraId);

  @override
  Future<void> setCameraEnabledNative(bool enabled) =>
      inner.setCameraEnabledNative(enabled);

  @override
  Future<void> setMuteVideoNative(bool muted) =>
      inner.setMuteVideoNative(muted);

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) => inner.setVideoProcessorNative(processor);

  @override
  VideoSurface? get lastVideoSurface => inner.lastVideoSurface;

  @override
  Stream<VideoSurface?> get videoSurfaces => inner.videoSurfaces;

  @override
  VideoFormat? get lastNativeVideoFormat => inner.lastNativeVideoFormat;

  @override
  int get lastCameraFrameCount => inner.lastCameraFrameCount;

  @override
  int get lastCameraLiveFrames => inner.lastCameraLiveFrames;

  @override
  Future<void> pollCameraNative() => inner.pollCameraNative();

  @override
  Future<List<ScreenSource>> enumerateScreenSources() =>
      inner.enumerateScreenSources();

  @override
  Stream<List<ScreenSource>> get screenSourceCatalog =>
      inner.screenSourceCatalog;

  @override
  Future<ScreenPermission> requestScreenPermission() =>
      inner.requestScreenPermission();

  @override
  Future<NativeGraphStart> beginScreenPickNative() =>
      inner.beginScreenPickNative();

  @override
  Future<void> endScreenPickNative() => inner.endScreenPickNative();

  @override
  Future<void> indicateScreenSourceNative(String? sourceId) =>
      inner.indicateScreenSourceNative(sourceId);

  @override
  VideoSurface? screenPreviewNative(String sourceId) =>
      inner.screenPreviewNative(sourceId);

  @override
  Stream<String> get screenPreviewReady => inner.screenPreviewReady;

  @override
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) => inner.startScreenShareNative(
    sourceId: sourceId,
    includeSystemAudio: includeSystemAudio,
    cursor: cursor,
    motion: motion,
  );

  @override
  Future<void> stopScreenShareNative() => inner.stopScreenShareNative();

  @override
  Future<bool> setIncludeSystemAudioNative(bool enabled) =>
      inner.setIncludeSystemAudioNative(enabled);

  @override
  Future<void> setScreenMotionNative(bool motion) =>
      inner.setScreenMotionNative(motion);

  @override
  Future<void> setScreenCursorNative(bool cursor) =>
      inner.setScreenCursorNative(cursor);

  @override
  VideoSurface? get lastScreenSurface => inner.lastScreenSurface;

  @override
  Stream<VideoSurface?> get screenSurfaces => inner.screenSurfaces;

  @override
  VideoFormat? get lastScreenNativeFormat => inner.lastScreenNativeFormat;

  @override
  String? get lastScreenUnavailableReason => inner.lastScreenUnavailableReason;

  /// Releases the inner capture subscription.
  Future<void> dispose() async {
    await _innerCapture?.cancel();
    await _innerCatalog?.cancel();
    _innerCapture = null;
    _innerCatalog = null;
    await _capture.close();
    await _catalog.close();
  }

  void _onInnerCapture(Uint8List bytes) {
    if (_running && !_paused && !_captureIsLoopback) {
      _capture.add(bytes);
    }
  }

  void _onInnerCatalog(List<Endpoint> catalog) {
    _catalog.add(includeInCatalog ? [...catalog, ...loopbackPair] : catalog);
  }
}
