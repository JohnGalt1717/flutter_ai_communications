import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// In-memory adapter for tests. Does not touch a real device.
final class FakeCommunicationsPlatform extends FlutterAiCommunicationsPlatform {
  /// Creates a fake adapter.
  FakeCommunicationsPlatform({
    this.permission = MicrophonePermission.granted,
    this.cameraPermission = CameraPermission.granted,
    this.screenPermission = ScreenPermission.granted,
    this.nativeStart = NativeGraphStart.started,
    List<Endpoint>? catalog,
    List<CameraEndpoint>? cameras,
    List<ScreenSource>? screenSources,
  }) : catalog = List<Endpoint>.of(catalog ?? defaultCatalog),
       cameras = List<CameraEndpoint>.of(cameras ?? defaultCameras),
       screenSources = List<ScreenSource>.of(
         screenSources ?? defaultScreenSources,
       );

  /// Built-in handset and speakerphone Endpoints.
  static const List<Endpoint> defaultCatalog = [
    Endpoint(
      id: 'handset-in',
      name: 'Handset',
      routeClass: RouteClass.handset,
      isCapture: true,
    ),
    Endpoint(
      id: 'handset-out',
      name: 'Handset',
      routeClass: RouteClass.handset,
      isCapture: false,
    ),
    Endpoint(
      id: 'speaker-in',
      name: 'Speakerphone',
      routeClass: RouteClass.speakerphone,
      isCapture: true,
    ),
    Endpoint(
      id: 'speaker-out',
      name: 'Speakerphone',
      routeClass: RouteClass.speakerphone,
      isCapture: false,
    ),
    Endpoint(
      id: 'airpods-in',
      name: 'AirPods',
      routeClass: RouteClass.bluetooth,
      isCapture: true,
      pairId: 'airpods',
    ),
    Endpoint(
      id: 'airpods-out',
      name: 'AirPods',
      routeClass: RouteClass.bluetooth,
      isCapture: false,
      pairId: 'airpods',
    ),
  ];

  /// Built-in display, window, All-displays, and system-picker sources.
  static const List<ScreenSource> defaultScreenSources = [
    ScreenSource(
      id: 'display-0',
      name: 'Display 1',
      kind: ScreenSourceKind.display,
      width: 1920,
      height: 1080,
      canPreview: true,
    ),
    ScreenSource(
      id: 'window-notepad',
      name: 'Notepad',
      kind: ScreenSourceKind.window,
      width: 800,
      height: 600,
      canPreview: true,
    ),
    ScreenSource(
      id: 'all-displays',
      name: 'All displays',
      kind: ScreenSourceKind.allDisplays,
      width: 1920,
      height: 1080,
      canPreview: true,
    ),
    ScreenSource(
      id: 'system-picker',
      name: 'System picker',
      kind: ScreenSourceKind.systemPicker,
    ),
  ];

  /// Built-in front and back cameras.
  static const List<CameraEndpoint> defaultCameras = [
    CameraEndpoint(
      id: 'front',
      name: 'Front',
      facing: CameraFacing.user,
      modes: [VideoFormat.defaultFormat],
    ),
    CameraEndpoint(
      id: 'back',
      name: 'Back',
      facing: CameraFacing.environment,
      modes: [
        VideoFormat(width: 1920, height: 1080, frameRate: 30),
        VideoFormat.defaultFormat,
      ],
    ),
  ];

  /// Permission [requestMicrophonePermission] returns.
  MicrophonePermission permission;

  /// Result of [startNative].
  NativeGraphStart nativeStart;

  /// Current catalog snapshot.
  List<Endpoint> catalog;

  /// Optional error thrown from [startNative].
  Object? startNativeError;

  /// Optional error the first event of [endpointCatalog] fails with, as when
  /// the OS cannot enumerate for a new subscriber. [enumerateEndpoints] is
  /// not affected.
  Object? catalogSnapshotError;

  /// Delay before [startNative] returns. Tests use this to catch wrapper
  /// timeouts that return before the inner adapter finishes.
  Duration startNativeDelay = Duration.zero;

  /// Delay before [beginScreenPickNative] returns.
  Duration beginScreenPickDelay = Duration.zero;

  /// True after [startNative] has fully completed, including [startNativeDelay].
  var startNativeCompleted = false;

  /// Capture frames tests inject.
  final StreamController<Uint8List> captureController =
      StreamController<Uint8List>.broadcast();

  /// Isolation events tests inject.
  final StreamController<IsolationEvent> isolationController =
      StreamController<IsolationEvent>.broadcast();

  /// Runtime processor-unavailable events tests inject.
  final StreamController<void> processorUnavailableController =
      StreamController<void>.broadcast();

  /// Catalog updates tests inject.
  final StreamController<List<Endpoint>> catalogController =
      StreamController<List<Endpoint>>.broadcast();

  /// Native path Coverage tests inject.
  final StreamController<CoverageHint> pathCoverageController =
      StreamController<CoverageHint>.broadcast();

  /// Audio-focus events tests inject.
  final StreamController<AudioFocusState> audioFocusController =
      StreamController<AudioFocusState>.broadcast();

  /// OS-forced route changes tests inject.
  final StreamController<OsRouteChange> osRouteController =
      StreamController<OsRouteChange>.broadcast();

  /// Bytes passed to [play], in order.
  final List<Uint8List> played = <Uint8List>[];

  /// Last ephemeral or start capture id.
  String? selectedCaptureId;

  /// Last ephemeral or start render id.
  String? selectedRenderId;

  /// Whether the native graph is running.
  bool nativeRunning = false;

  /// Whether the native graph is paused.
  bool nativePaused = false;

  /// How many times [startNative] ran.
  int startNativeCalls = 0;

  /// How many times [requestMicrophonePermission] ran.
  int permissionRequests = 0;

  /// When true, apply/start updates [lastObservedRoute] and may emit an OS route.
  bool observeOnApply = true;

  /// Last Observed Pair. Command completion does not write this unless
  /// [observeOnApply] is true.
  PairingSnapshot observedRoute = const PairingSnapshot();

  /// How many times [openIsolationSettings] ran.
  int openIsolationSettingsCalls = 0;

  /// How many times [flushPlayback] ran.
  int flushPlaybackCalls = 0;

  /// Optional error thrown from [stopNative].
  Object? stopNativeError;

  /// When set, [stopNative] waits until this completes.
  Completer<void>? stopNativeGate;

  /// How many times [resetNative] ran.
  int resetNativeCalls = 0;

  /// How many times [selectEndpoints] ran.
  int selectEndpointsCalls = 0;

  /// Optional error thrown from [selectEndpoints].
  Object? selectEndpointsError;

  /// How many times [beginCatalogObservation] ran.
  int beginCatalogObservationCalls = 0;

  /// How many times [endCatalogObservation] ran.
  int endCatalogObservationCalls = 0;

  /// Ordered method names for catalog-observation tests.
  final List<String> catalogObservationLog = <String>[];

  /// Monotonic native graph generation.
  int nativeGeneration = 0;

  /// Native capture Format returned after start. Defaults to the requested edge.
  AudioFormat? nativeCaptureFormat;

  /// Native playback Format returned after start. Defaults to the requested edge.
  AudioFormat? nativePlaybackFormat;

  /// Sample rates the fake graph rejects so start probes the next candidate.
  Set<int> unsupportedCaptureRates = {};

  /// Native capture Format after a Pair change, keyed by capture Endpoint id.
  Map<String, AudioFormat> nativeCaptureByEndpointId = {};

  /// Native playback Format after a Pair change, keyed by render Endpoint id.
  Map<String, AudioFormat> nativePlaybackByEndpointId = {};

  @override
  bool observesCapabilitiesAfterStart = false;

  /// Catalog the fake graph publishes and then enumerates once it has started,
  /// like a platform whose Endpoint capabilities are observed on the running
  /// graph. Null keeps the catalog as it is.
  List<Endpoint>? catalogAfterStart;

  /// Echo path the fake graph reports after start, reset, or Endpoint apply.
  EchoPath nativeEchoPath = EchoPath.unreported;

  AudioFormat? _requestedCaptureFormat;
  AudioFormat? _requestedPlaybackFormat;

  NativeFormatReport _lastNativeFormats = const NativeFormatReport();

  @override
  NativeFormatReport get lastNativeFormats => _lastNativeFormats;

  /// Last Isolation event, replayed when a Session attaches.
  IsolationEvent lastIsolationEvent = const IsolationEvent(
    IsolationState.unknown,
  );

  @override
  IsolationEvent get lastIsolation => lastIsolationEvent;

  /// Injects a capture frame as the native graph would.
  void feedCapture(Uint8List bytes) {
    captureController.add(bytes);
  }

  @override
  String get platformName => 'fake';

  @override
  Future<List<Endpoint>> enumerateEndpoints() async {
    catalogObservationLog.add('enumerateEndpoints');
    return List<Endpoint>.of(catalog);
  }

  @override
  Future<void> beginCatalogObservation() async {
    beginCatalogObservationCalls++;
    catalogObservationLog.add('beginCatalogObservation');
  }

  @override
  Future<void> endCatalogObservation() async {
    endCatalogObservationCalls++;
    catalogObservationLog.add('endCatalogObservation');
  }

  @override
  Stream<List<Endpoint>> get endpointCatalog =>
      replayEndpointCatalog(catalogController.stream, () async {
        final error = catalogSnapshotError;
        if (error != null) {
          throw error;
        }
        return List<Endpoint>.of(catalog);
      });

  /// Replaces the catalog and broadcasts it.
  void publishCatalog(List<Endpoint> next) {
    catalog = List<Endpoint>.of(next);
    catalogController.add(List<Endpoint>.of(catalog));
  }

  /// The OS default capture or render moved: [captureId] becomes the default
  /// capture Endpoint and [renderId] the default render Endpoint, each only
  /// when given. The catalog is republished.
  void publishDefaultChanged({String? captureId, String? renderId}) {
    publishCatalog([
      for (final endpoint in catalog)
        switch (endpoint.isCapture ? captureId : renderId) {
          final String id => _replaced(endpoint, osDefault: id == endpoint.id),
          null => endpoint,
        },
    ]);
  }

  /// The OS moved the live route to [captureId] and [renderId]. Updates
  /// [lastObservedRoute] and emits an [OsRouteChange] on [osRouteController],
  /// without touching the catalog.
  void publishRouteChanged({String? captureId, String? renderId}) {
    observedRoute = PairingSnapshot(captureId: captureId, renderId: renderId);
    osRouteController.add(
      OsRouteChange(
        captureId: captureId,
        renderId: renderId,
        generation: nativeGeneration,
      ),
    );
  }

  /// Endpoint [id] now reports [capabilities] (aec, ns, agc, form factor).
  /// The catalog is republished.
  void publishCapabilitiesChanged(
    String id,
    EndpointCapabilities capabilities,
  ) {
    publishCatalog([
      for (final endpoint in catalog)
        endpoint.id == id
            ? _replaced(endpoint, capabilities: capabilities)
            : endpoint,
    ]);
  }

  Endpoint _replaced(
    Endpoint endpoint, {
    EndpointCapabilities? capabilities,
    bool? osDefault,
  }) => Endpoint(
    id: endpoint.id,
    name: endpoint.name,
    routeClass: endpoint.routeClass,
    isCapture: endpoint.isCapture,
    pairId: endpoint.pairId,
    capabilities: capabilities ?? endpoint.capabilities,
    identityHints: endpoint.identityHints,
    osDefault: osDefault ?? endpoint.osDefault,
  );

  @override
  PairingSnapshot get lastObservedRoute => observedRoute;

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async {
    permissionRequests++;
    return permission;
  }

  @override
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    startNativeCalls++;
    nativeGeneration++;
    startNativeCompleted = false;
    if (startNativeDelay > Duration.zero) {
      await Future<void>.delayed(startNativeDelay);
    }
    startNativeCompleted = true;
    final error = startNativeError;
    if (error != null) {
      throw error;
    }
    if (nativeStart != NativeGraphStart.started) {
      return nativeStart;
    }
    _requestedCaptureFormat = captureFormat;
    _requestedPlaybackFormat = playbackFormat;
    final capture = _presentId(captureId);
    final render = _presentId(renderId);
    final wantCapture = capture != null || render == null;
    final wantRender = render != null || capture == null;
    selectedCaptureId = wantCapture
        ? capture ??
              catalog.where((endpoint) => endpoint.isCapture).firstOrNull?.id
        : null;
    selectedRenderId = wantRender
        ? render ??
              catalog.where((endpoint) => !endpoint.isCapture).firstOrNull?.id
        : null;
    _lastNativeFormats = _formatsFor(
      captureId: selectedCaptureId,
      renderId: selectedRenderId,
    );
    nativeRunning = true;
    nativePaused = false;
    lastIsolationEvent = IsolationEvent(
      noiseCancelling ? IsolationState.off : IsolationState.unavailable,
    );
    isolationController.add(lastIsolationEvent);
    final observed = catalogAfterStart;
    if (observed != null) {
      publishCatalog(observed);
    }
    _maybeObserveApplied();
    return NativeGraphStart.started;
  }

  @override
  Future<void> stopNative() async {
    final gate = stopNativeGate;
    if (gate != null) {
      await gate.future;
    }
    nativeRunning = false;
    nativePaused = false;
    final error = stopNativeError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<NativeGraphStart> resetNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    resetNativeCalls++;
    await stopNative();
    return startNative(
      captureId: captureId,
      renderId: renderId,
      captureFormat: captureFormat,
      playbackFormat: playbackFormat,
      noiseCancelling: noiseCancelling,
    );
  }

  @override
  Future<void> pauseNative() async {
    nativePaused = true;
  }

  @override
  Future<void> resumeNative() async {
    nativePaused = false;
  }

  @override
  Stream<Uint8List> get nativeCapture => captureController.stream;

  @override
  Future<void> play(Uint8List bytes) async {
    if (!nativeRunning || nativePaused) {
      return;
    }
    played.add(bytes);
  }

  @override
  Future<void> selectEndpoints({String? captureId, String? renderId}) async {
    selectEndpointsCalls++;
    final error = selectEndpointsError;
    if (error != null) {
      throw error;
    }
    if (captureId != null) {
      selectedCaptureId = captureId;
    }
    if (renderId != null) {
      selectedRenderId = renderId;
    }
    _lastNativeFormats = _formatsFor(
      captureId: selectedCaptureId,
      renderId: selectedRenderId,
    );
    _maybeObserveApplied();
  }

  NativeFormatReport _formatsFor({String? captureId, String? renderId}) {
    const negotiator = FormatNegotiator();
    final requestedCapture =
        _requestedCaptureFormat ?? AudioTranscoder.defaultEdge;
    final requestedPlayback =
        _requestedPlaybackFormat ?? AudioTranscoder.defaultEdge;
    AudioFormat? capture = captureId == null
        ? null
        : nativeCaptureByEndpointId[captureId] ??
              nativeCaptureFormat ??
              requestedCapture;
    AudioFormat? playback = renderId == null
        ? null
        : nativePlaybackByEndpointId[renderId] ??
              nativePlaybackFormat ??
              requestedPlayback;
    final rejected = <AudioFormat>[];
    if (capture != null &&
        unsupportedCaptureRates.contains(requestedCapture.sampleRate)) {
      rejected.add(requestedCapture);
      if (unsupportedCaptureRates.contains(capture.sampleRate)) {
        capture = negotiator
            .probeOrder(requested: requestedCapture)
            .firstWhere(
              (format) => !unsupportedCaptureRates.contains(format.sampleRate),
              orElse: () => const AudioFormat.pcm16le(sampleRate: 48000),
            );
      }
    }
    return NativeFormatReport(
      capture: capture,
      playback: playback,
      failures: capture == null
          ? const []
          : negotiator.failures(selected: capture, rejected: rejected),
      echoPath: nativeEchoPath,
    );
  }

  String? _presentId(String? id) => id == null || id.isEmpty ? null : id;

  void _maybeObserveApplied() {
    if (!observeOnApply) {
      return;
    }
    publishRouteChanged(
      captureId: selectedCaptureId,
      renderId: selectedRenderId,
    );
  }

  @override
  Stream<IsolationEvent> get isolation => isolationController.stream;

  @override
  Stream<void> get processorUnavailable =>
      processorUnavailableController.stream;

  @override
  Future<void> openIsolationSettings() async {
    openIsolationSettingsCalls++;
  }

  @override
  Future<void> flushPlayback() async {
    flushPlaybackCalls++;
    played.clear();
  }

  @override
  Stream<CoverageHint> get pathCoverage => pathCoverageController.stream;

  @override
  Stream<AudioFocusState> get audioFocus => audioFocusController.stream;

  @override
  Stream<OsRouteChange> get osRouteChanges => osRouteController.stream;

  /// Camera permission [requestCameraPermission] returns.
  CameraPermission cameraPermission;

  /// Current camera catalog.
  List<CameraEndpoint> cameras;

  /// How many times [requestCameraPermission] ran.
  int cameraPermissionRequests = 0;

  /// How many times [startCameraNative] ran.
  int startCameraCalls = 0;

  /// How many times [stopCameraNative] ran.
  int stopCameraCalls = 0;

  /// Whether the camera graph is running.
  bool cameraRunning = false;

  /// Whether the camera is enabled (not Camera-off).
  bool cameraEnabled = true;

  /// Whether Mute-video is substituting black frames.
  bool muteVideo = false;

  /// Result [setVideoProcessorNative] returns.
  NativeProcessorResult processorResult = NativeProcessorResult.ready;

  /// Last processor applied natively.
  VideoProcessor? appliedProcessor;

  /// Tokens passed to [attachProductionVideoPathNative].
  final List<String> attachedProductionVideoPathTokens = <String>[];

  /// Tokens passed to [detachProductionVideoPathNative].
  final List<String> detachedProductionVideoPathTokens = <String>[];

  /// Tokens passed to [attachScreenProductionVideoPathNative].
  final List<String> attachedScreenProductionVideoPathTokens = <String>[];

  /// Tokens passed to [detachScreenProductionVideoPathNative].
  final List<String> detachedScreenProductionVideoPathTokens = <String>[];

  /// 1×1 JPEG used by [captureStillNative] / [captureScreenStillNative].
  static final Uint8List fixtureJpeg = Uint8List.fromList(const [
    0xFF,
    0xD8,
    0xFF,
    0xE0,
    0x00,
    0x10,
    0x4A,
    0x46,
    0x49,
    0x46,
    0x00,
    0x01,
    0x01,
    0x00,
    0x00,
    0x01,
    0x00,
    0x01,
    0x00,
    0x00,
    0xFF,
    0xDB,
    0x00,
    0x43,
    0x00,
    0x08,
    0x06,
    0x06,
    0x07,
    0x06,
    0x05,
    0x08,
    0x07,
    0x07,
    0x07,
    0x09,
    0x09,
    0x08,
    0x0A,
    0x0C,
    0x14,
    0x0D,
    0x0C,
    0x0B,
    0x0B,
    0x0C,
    0x19,
    0x12,
    0x13,
    0x0F,
    0x14,
    0x1D,
    0x1A,
    0x1F,
    0x1E,
    0x1D,
    0x1A,
    0x1C,
    0x1C,
    0x20,
    0x24,
    0x2E,
    0x27,
    0x20,
    0x22,
    0x2C,
    0x23,
    0x1C,
    0x1C,
    0x28,
    0x37,
    0x29,
    0x2C,
    0x30,
    0x31,
    0x34,
    0x34,
    0x34,
    0x1F,
    0x27,
    0x39,
    0x3D,
    0x38,
    0x32,
    0x3C,
    0x2E,
    0x33,
    0x34,
    0x32,
    0xFF,
    0xC0,
    0x00,
    0x0B,
    0x08,
    0x00,
    0x01,
    0x00,
    0x01,
    0x01,
    0x01,
    0x11,
    0x00,
    0xFF,
    0xC4,
    0x00,
    0x14,
    0x00,
    0x01,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x08,
    0xFF,
    0xDA,
    0x00,
    0x08,
    0x01,
    0x01,
    0x00,
    0x00,
    0x3F,
    0x00,
    0x7F,
    0xFF,
    0xD9,
  ]);

  /// How many times [captureStillNative] ran.
  int captureStillCalls = 0;

  /// How many times [captureScreenStillNative] ran.
  int captureScreenStillCalls = 0;

  /// When set, [captureStillNative] throws.
  Object? stillThrow;

  /// When set, [captureScreenStillNative] throws.
  Object? screenStillThrow;

  /// Selected camera id.
  String? selectedCameraId;

  VideoSurface? _lastVideoSurface;
  VideoFormat? _lastNativeVideoFormat;
  final StreamController<VideoSurface?> _videoSurfaceOut =
      StreamController<VideoSurface?>.broadcast();

  @override
  VideoSurface? get lastVideoSurface => _lastVideoSurface;

  @override
  Stream<VideoSurface?> get videoSurfaces => _videoSurfaceOut.stream;

  /// Tests: push a live Camera Video surface size.
  void emitVideoSurface(VideoSurface? surface) {
    _lastVideoSurface = surface;
    if (surface != null) {
      _lastNativeVideoFormat = VideoFormat(
        width: surface.width ?? _lastNativeVideoFormat?.width ?? 1280,
        height: surface.height ?? _lastNativeVideoFormat?.height ?? 720,
        frameRate: _lastNativeVideoFormat?.frameRate ?? 30,
      );
    }
    _videoSurfaceOut.add(surface);
  }

  @override
  VideoFormat? get lastNativeVideoFormat => _lastNativeVideoFormat;

  var _cameraFrameCount = 0;
  var _cameraLiveFrames = 0;

  @override
  int get lastCameraFrameCount => _cameraFrameCount;

  @override
  int get lastCameraLiveFrames => _cameraLiveFrames;

  @override
  Future<List<CameraEndpoint>> enumerateCameras() async {
    deviceCalls.add('enumerateCameras');
    return List<CameraEndpoint>.of(cameras);
  }

  /// Catalog updates tests inject.
  late final StreamController<List<CameraEndpoint>> cameraCatalogController =
      StreamController<List<CameraEndpoint>>.broadcast(
        onListen: () {
          cameraCatalogController.add(List<CameraEndpoint>.of(cameras));
        },
      );

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog {
    deviceCalls.add('cameraCatalog');
    return cameraCatalogController.stream;
  }

  /// Replaces the Camera catalog and broadcasts it.
  void publishCameras(List<CameraEndpoint> next) {
    cameras = List<CameraEndpoint>.of(next);
    cameraCatalogController.add(List<CameraEndpoint>.of(cameras));
  }

  @override
  Future<CameraPermission> requestCameraPermission() async {
    cameraPermissionRequests++;
    deviceCalls.add('requestCameraPermission');
    return cameraPermission;
  }

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
    startCameraCalls++;
    deviceCalls.add('startCameraNative');
    injectedCameraRunning = false;
    if (cameraPermission != CameraPermission.granted) {
      cameraRunning = false;
      _lastVideoSurface = null;
      _lastNativeVideoFormat = null;
      return NativeGraphStart.unavailable;
    }
    final resolved =
        cameras.where((camera) => camera.id == cameraId).firstOrNull ??
        cameras.firstOrNull;
    if (resolved == null) {
      cameraRunning = false;
      _lastVideoSurface = null;
      _lastNativeVideoFormat = null;
      return NativeGraphStart.unavailable;
    }
    selectedCameraId = resolved.id;
    cameraEnabled = enabled;
    muteVideo = muted;
    cameraRunning = enabled;
    const negotiator = VideoFormatNegotiator();
    _lastNativeVideoFormat = negotiator.nearest(
      videoFormat ?? VideoFormat.defaultFormat,
      resolved.modes.isEmpty
          ? const [VideoFormat.defaultFormat]
          : resolved.modes,
    );
    _lastVideoSurface = cameraRunning
        ? VideoSurface(
            handle: 1,
            width: _lastNativeVideoFormat?.width,
            height: _lastNativeVideoFormat?.height,
          )
        : null;
    _cameraFrameCount = cameraRunning ? 8 : 0;
    _cameraLiveFrames = cameraRunning && !muted ? 8 : 0;
    return NativeGraphStart.started;
  }

  @override
  Future<void> stopCameraNative() async {
    stopCameraCalls++;
    injectedCameraRunning = false;
    cameraRunning = false;
    _lastVideoSurface = null;
    _cameraFrameCount = 0;
    _cameraLiveFrames = 0;
  }

  @override
  Future<void> selectCameraNative(String cameraId) async {
    deviceCalls.add('selectCameraNative');
    selectedCameraId = cameraId;
  }

  @override
  Future<void> setCameraEnabledNative(bool enabled) async {
    if (enabled && !injectedCameraRunning) {
      deviceCalls.add('setCameraEnabledNative');
    }
    cameraEnabled = enabled;
    cameraRunning = enabled;
    _lastVideoSurface = enabled
        ? VideoSurface(
            handle: 1,
            width: _lastNativeVideoFormat?.width,
            height: _lastNativeVideoFormat?.height,
          )
        : null;
  }

  @override
  Future<void> setMuteVideoNative(bool muted) async {
    muteVideo = muted;
    if (muted) {
      _cameraLiveFrames = 0;
    }
  }

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) async {
    if (processor is BlurVideoProcessor && !processor.isValid) {
      return NativeProcessorResult.invalid;
    }
    if (processor is ReplaceVideoProcessor && !processor.isValid) {
      return NativeProcessorResult.invalid;
    }
    if (processorResult != NativeProcessorResult.ready) {
      return processorResult;
    }
    appliedProcessor = processor;
    return NativeProcessorResult.ready;
  }

  @override
  Future<void> attachProductionVideoPathNative({required String token}) async {
    attachedProductionVideoPathTokens.add(token);
  }

  @override
  Future<void> detachProductionVideoPathNative({required String token}) async {
    detachedProductionVideoPathTokens.add(token);
  }

  @override
  Future<void> attachScreenProductionVideoPathNative({
    required String token,
  }) async {
    attachedScreenProductionVideoPathTokens.add(token);
  }

  @override
  Future<void> detachScreenProductionVideoPathNative({
    required String token,
  }) async {
    detachedScreenProductionVideoPathTokens.add(token);
  }

  @override
  Future<StillFrame?> captureStillNative() async {
    captureStillCalls++;
    final thrown = stillThrow;
    if (thrown != null) {
      throw thrown;
    }
    if (!cameraRunning) {
      return null;
    }
    return StillFrame(
      bytes: fixtureJpeg,
      width: _lastNativeVideoFormat?.width ?? 1280,
      height: _lastNativeVideoFormat?.height ?? 720,
    );
  }

  @override
  Future<StillFrame?> captureScreenStillNative() async {
    captureScreenStillCalls++;
    if (!injectedScreenRunning) {
      deviceCalls.add('captureScreenStillNative');
    }
    final thrown = screenStillThrow;
    if (thrown != null) {
      throw thrown;
    }
    if (!screenSending) {
      return null;
    }
    return StillFrame(
      bytes: fixtureJpeg,
      width: _lastScreenNativeFormat?.width ?? 1920,
      height: _lastScreenNativeFormat?.height ?? 1080,
    );
  }

  @override
  Future<void> pollCameraNative() async {
    if (cameraRunning && !muteVideo) {
      _cameraFrameCount += 4;
      _cameraLiveFrames += 4;
    } else if (cameraRunning) {
      _cameraFrameCount += 4;
    }
  }

  /// Screen permission [requestScreenPermission] returns.
  ScreenPermission screenPermission;

  /// Current Screen source catalog.
  List<ScreenSource> screenSources;

  /// How many times [requestScreenPermission] ran.
  int screenPermissionRequests = 0;

  /// Whether Screen pick is open.
  bool screenPickOpen = false;

  /// Indicated Screen source id, if any.
  String? indicatedScreenSourceId;

  /// Whether screen send is running.
  bool screenSending = false;

  /// Live Include-sound flag.
  bool includeSystemAudio = false;

  /// Whether the fake can actually loop back system audio.
  bool systemAudioAvailable = true;

  /// Screen motion flag.
  bool screenMotion = false;

  /// Cursor capture flag.
  bool screenCursor = true;

  /// Selected / sending Screen source id.
  String? selectedScreenSourceId;

  /// How many times [startScreenShareNative] ran.
  int startScreenShareCalls = 0;

  /// When set, [startScreenShareNative] fails with this reason.
  String? screenShareStartReason;

  /// When set, [startScreenShareNative] throws instead of returning a value.
  Object? screenShareThrow;

  final Map<String, VideoSurface> _screenPreviews = {};
  VideoSurface? _lastScreenSurface;
  VideoFormat? _lastScreenNativeFormat;
  String? _lastScreenUnavailableReason;

  /// Catalog updates tests inject.
  final StreamController<List<ScreenSource>> screenCatalogController =
      StreamController<List<ScreenSource>>.broadcast();
  final StreamController<String> screenPreviewReadyController =
      StreamController<String>.broadcast();
  final StreamController<VideoSurface?> _screenSurfaceOut =
      StreamController<VideoSurface?>.broadcast();

  @override
  VideoSurface? get lastScreenSurface => _lastScreenSurface;

  @override
  Stream<VideoSurface?> get screenSurfaces => _screenSurfaceOut.stream;

  /// Tests inject a live screen-send size the way native `screenFormat` does.
  void publishScreenFormat({required int width, required int height}) {
    final surface = _lastScreenSurface;
    if (surface == null) {
      return;
    }
    _lastScreenSurface = VideoSurface(
      handle: surface.handle,
      kind: surface.kind,
      width: width,
      height: height,
    );
    final previous = _lastScreenNativeFormat;
    _lastScreenNativeFormat = VideoFormat(
      width: width,
      height: height,
      frameRate: previous?.frameRate ?? 5,
    );
    _screenSurfaceOut.add(_lastScreenSurface);
  }

  @override
  VideoFormat? get lastScreenNativeFormat => _lastScreenNativeFormat;

  @override
  String? get lastScreenUnavailableReason => _lastScreenUnavailableReason;

  @override
  Future<List<ScreenSource>> enumerateScreenSources() async {
    deviceCalls.add('enumerateScreenSources');
    return List<ScreenSource>.of(screenSources);
  }

  @override
  Stream<List<ScreenSource>> get screenSourceCatalog async* {
    deviceCalls.add('screenSourceCatalog');
    yield List<ScreenSource>.of(screenSources);
    yield* screenCatalogController.stream;
  }

  @override
  Stream<String> get screenPreviewReady => screenPreviewReadyController.stream;

  @override
  Future<ScreenPermission> requestScreenPermission() async {
    screenPermissionRequests++;
    deviceCalls.add('requestScreenPermission');
    return screenPermission;
  }

  @override
  Future<NativeGraphStart> beginScreenPickNative() async {
    deviceCalls.add('beginScreenPickNative');
    if (beginScreenPickDelay > Duration.zero) {
      await Future<void>.delayed(beginScreenPickDelay);
    }
    if (screenPermission != ScreenPermission.granted) {
      screenPickOpen = true;
      _screenPreviews.clear();
      return NativeGraphStart.unavailable;
    }
    screenPickOpen = true;
    _screenPreviews
      ..clear()
      ..addEntries(
        screenSources
            .where((source) => source.canPreview)
            .map(
              (source) => MapEntry(
                source.id,
                VideoSurface(handle: 100 + source.id.hashCode.abs() % 50),
              ),
            ),
      );
    for (final id in _screenPreviews.keys) {
      screenPreviewReadyController.add(id);
    }
    return NativeGraphStart.started;
  }

  @override
  Future<void> endScreenPickNative() async {
    screenPickOpen = false;
    _screenPreviews.clear();
    indicatedScreenSourceId = null;
  }

  @override
  Future<void> indicateScreenSourceNative(String? sourceId) async {
    if (sourceId != null) {
      deviceCalls.add('indicateScreenSourceNative');
    }
    indicatedScreenSourceId = sourceId;
  }

  @override
  VideoSurface? screenPreviewNative(String sourceId) {
    deviceCalls.add('screenPreviewNative');
    return _screenPreviews[sourceId];
  }

  @override
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) async {
    startScreenShareCalls++;
    deviceCalls.add('startScreenShareNative');
    injectedScreenRunning = false;
    final thrown = screenShareThrow;
    if (thrown != null) {
      throw thrown;
    }
    final forced = screenShareStartReason;
    if (forced != null) {
      screenSending = false;
      _lastScreenSurface = null;
      _lastScreenNativeFormat = null;
      _lastScreenUnavailableReason = forced;
      return NativeGraphStart.unavailable;
    }
    if (screenPermission != ScreenPermission.granted) {
      screenSending = false;
      _lastScreenSurface = null;
      _lastScreenNativeFormat = null;
      _lastScreenUnavailableReason = screenPermission.name;
      return NativeGraphStart.unavailable;
    }
    var id = sourceId;
    if (id == 'system-picker') {
      id =
          screenSources
              .where((source) => source.kind == ScreenSourceKind.display)
              .firstOrNull
              ?.id ??
          id;
    }
    final source = screenSources.where((item) => item.id == id).firstOrNull;
    if (source == null) {
      screenSending = false;
      _lastScreenSurface = null;
      _lastScreenNativeFormat = null;
      _lastScreenUnavailableReason = 'none';
      return NativeGraphStart.unavailable;
    }
    selectedScreenSourceId = source.id;
    this.includeSystemAudio = includeSystemAudio && systemAudioAvailable;
    screenCursor = cursor;
    screenMotion = motion;
    screenSending = true;
    indicatedScreenSourceId = source.id;
    final requested = ScreenVideoFormat.request(
      width: source.width ?? 1920,
      height: source.height ?? 1080,
      motion: motion,
    );
    _lastScreenNativeFormat = requested;
    _lastScreenSurface = VideoSurface(
      handle: 2,
      width: requested.width,
      height: requested.height,
    );
    _lastScreenUnavailableReason = null;
    return NativeGraphStart.started;
  }

  @override
  Future<void> stopScreenShareNative() async {
    injectedScreenRunning = false;
    screenSending = false;
    selectedScreenSourceId = null;
    includeSystemAudio = false;
    _lastScreenSurface = null;
    _lastScreenNativeFormat = null;
    indicatedScreenSourceId = null;
  }

  @override
  Future<bool> setIncludeSystemAudioNative(bool enabled) async {
    if (enabled) {
      deviceCalls.add('setIncludeSystemAudioNative');
    }
    if (!systemAudioAvailable) {
      includeSystemAudio = false;
      return false;
    }
    includeSystemAudio = enabled;
    return enabled;
  }

  @override
  Future<void> setScreenMotionNative(bool motion) async {
    screenMotion = motion;
  }

  @override
  Future<void> setScreenCursorNative(bool cursor) async {
    screenCursor = cursor;
  }

  // ---- Injected video seam (ADR-0035)

  /// The paths this fake can feed from injected frames. Empty by default, as
  /// every release adapter is; a test turns a kind on.
  Set<InjectedVideoKind> injectedKinds = <InjectedVideoKind>{};

  @override
  Set<InjectedVideoKind> get injectedVideoKinds =>
      Set<InjectedVideoKind>.of(injectedKinds);

  /// Every call that could open a camera or capture a display: its name, in
  /// order. An injected path opens neither, so a test that must open no real
  /// device asserts this stays empty.
  final List<String> deviceCalls = <String>[];

  /// How many times [startInjectedVideoNative] ran, by kind.
  final Map<InjectedVideoKind, int> startInjectedVideoCalls = {
    for (final kind in InjectedVideoKind.values) kind: 0,
  };

  /// Frames the injected paths took, by kind, in order.
  final Map<InjectedVideoKind, List<InjectedFrame>> injectedFrames = {
    for (final kind in InjectedVideoKind.values) kind: <InjectedFrame>[],
  };

  /// Whether the camera graph is the injected one.
  bool injectedCameraRunning = false;

  /// Whether the screen graph is the injected one.
  bool injectedScreenRunning = false;

  @override
  Future<NativeGraphStart> startInjectedVideoNative(
    InjectedVideoKind kind, {
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async {
    if (!injectedKinds.contains(kind)) {
      return NativeGraphStart.unavailable;
    }
    startInjectedVideoCalls[kind] = startInjectedVideoCalls[kind]! + 1;
    injectedFrames[kind]!.clear();
    switch (kind) {
      case InjectedVideoKind.camera:
        injectedCameraRunning = true;
        selectedCameraId = null;
        cameraEnabled = enabled;
        muteVideo = muted;
        cameraRunning = enabled;
        _lastNativeVideoFormat = format;
        _lastVideoSurface = enabled
            ? VideoSurface(
                handle: 11,
                width: format.width,
                height: format.height,
              )
            : null;
        _cameraFrameCount = 0;
        _cameraLiveFrames = 0;
      case InjectedVideoKind.screen:
        injectedScreenRunning = true;
        screenSending = true;
        selectedScreenSourceId = null;
        _lastScreenNativeFormat = format;
        _lastScreenSurface = VideoSurface(
          handle: 12,
          width: format.width,
          height: format.height,
        );
        _lastScreenUnavailableReason = null;
    }
    return NativeGraphStart.started;
  }

  @override
  Future<bool> pushInjectedVideoFrameNative(
    InjectedVideoKind kind, {
    required Uint8List rgba,
    required int width,
    required int height,
  }) async {
    final running = switch (kind) {
      InjectedVideoKind.camera => injectedCameraRunning && cameraRunning,
      InjectedVideoKind.screen => injectedScreenRunning,
    };
    final format = switch (kind) {
      InjectedVideoKind.camera => _lastNativeVideoFormat,
      InjectedVideoKind.screen => _lastScreenNativeFormat,
    };
    if (!running ||
        format == null ||
        format.width != width ||
        format.height != height ||
        rgba.length != width * height * 4) {
      return false;
    }
    injectedFrames[kind]!.add(
      InjectedFrame(Uint8List.fromList(rgba), width, height),
    );
    if (kind == InjectedVideoKind.camera) {
      _cameraFrameCount++;
      if (!muteVideo && rgba.any((byte) => byte > 8)) {
        _cameraLiveFrames++;
      }
    }
    return true;
  }

  /// Closes injected controllers. Tests only.
  Future<void> dispose() async {
    await captureController.close();
    await isolationController.close();
    await processorUnavailableController.close();
    await catalogController.close();
    await pathCoverageController.close();
    await audioFocusController.close();
    await osRouteController.close();
    await screenCatalogController.close();
    await screenPreviewReadyController.close();
    await cameraCatalogController.close();
    await _videoSurfaceOut.close();
    await _screenSurfaceOut.close();
  }
}

/// One frame an injected path took ([FakeCommunicationsPlatform.injectedFrames]).
final class InjectedFrame {
  /// Creates a record.
  const InjectedFrame(this.rgba, this.width, this.height);

  /// RGBA bytes, `width * height * 4`.
  final Uint8List rgba;

  /// Pixel width.
  final int width;

  /// Pixel height.
  final int height;
}
