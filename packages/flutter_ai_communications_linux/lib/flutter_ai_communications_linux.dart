import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode, listEquals;
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

import 'src/audio_backend.dart';
import 'src/audio_factory.dart';
import 'src/camera_backend.dart';
import 'src/camera_channel.dart';
import 'src/screen_channel.dart';
import 'src/linux_bluetooth_identity.dart';

/// Linux adapter. Isolation is unavailable. Pulse / PipeWire via Dart FFI.
///
/// Camera uses a MethodChannel native graph (V4L2 → Texture).
final class FlutterAiCommunicationsLinux
    extends FlutterAiCommunicationsPlatform {
  /// Creates the Linux adapter.
  FlutterAiCommunicationsLinux({
    AudioBackend? backend,
    BluetoothIdentitySource? bluetooth,
    CameraBackend? camera,
    MethodChannelScreenBackend? screen,
  }) : _backend = backend ?? createAudioBackend(),
       _bluetooth = bluetooth ?? createBluetoothIdentitySource(),
       _camera = camera ?? MethodChannelCameraBackend(),
       _screen = screen ?? MethodChannelScreenBackend();

  /// Registers this class as the default instance.
  static void registerWith() {
    FlutterAiCommunicationsPlatform.instance = FlutterAiCommunicationsLinux();
  }

  static final _log = Logger('FlutterAiCommunicationsLinux');

  final AudioBackend _backend;
  final BluetoothIdentitySource _bluetooth;
  final CameraBackend _camera;
  final MethodChannelScreenBackend _screen;
  final StreamController<IsolationEvent> _isolation =
      StreamController<IsolationEvent>.broadcast();
  late final StreamController<List<Endpoint>> _catalog =
      StreamController<List<Endpoint>>.broadcast(
        onListen: _ensureCatalogWatch,
        onCancel: _maybeStopCatalogWatch,
      );
  List<Endpoint>? _handedOut;
  final StreamController<CoverageHint> _path =
      StreamController<CoverageHint>.broadcast();
  final StreamController<OsRouteChange> _routes =
      StreamController<OsRouteChange>.broadcast();
  IsolationEvent _lastIsolation = const IsolationEvent(
    IsolationState.unavailable,
  );
  PairingSnapshot _observed = const PairingSnapshot();
  NativeFormatReport _lastNativeFormats = const NativeFormatReport();
  StreamSubscription<void>? _catalogWatch;
  StreamSubscription<void>? _bluetoothWatch;
  var _running = false;
  var _generation = 0;
  var _includeSound = false;

  @override
  String get platformName => 'linux';

  @override
  IsolationEvent get lastIsolation => _lastIsolation;

  @override
  PairingSnapshot get lastObservedRoute => _observed;

  @override
  NativeFormatReport get lastNativeFormats => _lastNativeFormats;

  @override
  Stream<OsRouteChange> get osRouteChanges => _routes.stream;

  @override
  Future<List<Endpoint>> enumerateEndpoints() async {
    unawaited(_prepareBluetoothCatalog());
    return _enrichedCatalog();
  }

  @override
  Stream<List<Endpoint>> get endpointCatalog =>
      replayEndpointCatalog(_catalog.stream, () async {
        unawaited(_prepareBluetoothCatalog());
        return _enrichedCatalog();
      });

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async =>
      _backend.probePermission();

  @override
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    _lastIsolation = const IsolationEvent(IsolationState.unavailable);
    _isolation.add(_lastIsolation);
    final started = _backend.start(
      captureId: captureId,
      renderId: renderId,
      noiseCancelling: noiseCancelling,
    );
    if (started == NativeGraphStart.started) {
      _running = true;
      _generation++;
      _lastNativeFormats = _backend.nativeFormats;
      _path.add(const CoverageHint.ok());
      _emitObserved(force: true);
      _ensureCatalogWatch();
      _publishCatalog();
      unawaited(_prepareBluetoothCatalog());
    } else {
      _running = false;
      _lastNativeFormats = const NativeFormatReport();
      _path.add(const CoverageHint.dead());
      _emitObserved(force: true);
      _maybeStopCatalogWatch();
    }
    return started;
  }

  @override
  Future<void> stopNative() async {
    _running = false;
    _backend.stop();
    _observed = const PairingSnapshot();
    _lastNativeFormats = const NativeFormatReport();
    _maybeStopCatalogWatch();
  }

  @override
  Future<void> pauseNative() async => _backend.pause();

  @override
  Future<void> resumeNative() async => _backend.resume();

  @override
  Stream<Uint8List> get nativeCapture => _backend.capture;

  @override
  Future<void> play(Uint8List bytes) async => _backend.play(bytes);

  @override
  Future<void> selectEndpoints({String? captureId, String? renderId}) async {
    _backend.select(captureId: captureId, renderId: renderId);
    if (_includeSound && !_backend.startLoopback()) {
      _includeSound = false;
    }
    if (_running) {
      _lastNativeFormats = _backend.nativeFormats;
      _emitObserved(force: true);
    }
  }

  void _ensureCatalogWatch() {
    if (_catalogWatch != null) {
      return;
    }
    _backend.startDeviceWatch();
    _catalogWatch = _backend.deviceChanges.listen((_) {
      _publishCatalog();
    });
    _bluetooth.startWatch();
    _bluetoothWatch = _bluetooth.changes.listen((_) => _publishIfChanged());
  }

  void _maybeStopCatalogWatch() {
    if (_running || _catalog.hasListener) {
      return;
    }
    _catalogWatch?.cancel();
    _catalogWatch = null;
    _backend.stopDeviceWatch();
    unawaited(_bluetoothWatch?.cancel());
    _bluetoothWatch = null;
    _bluetooth.stopWatch();
  }

  Future<void> _prepareBluetoothCatalog() async {
    try {
      await _bluetooth.prepare();
      _publishIfChanged();
    } on Object catch (error, stack) {
      _log.fine('Bluetooth identity prepare failed', error, stack);
    }
  }

  /// Publishes the catalog only when the Bluetooth identity changed it.
  void _publishIfChanged() {
    final handedOut = _handedOut;
    final next = _enrichedCatalog();
    if (!listEquals(handedOut, next)) {
      _publishCatalog(next);
    }
  }

  List<Endpoint> _enrichedCatalog() {
    return _handedOut = mergeBluetoothIdentity(
      _backend.enumerate(),
      _bluetooth.current(),
    );
  }

  void _publishCatalog([List<Endpoint>? catalog]) {
    _catalog.add(catalog ?? _enrichedCatalog());
    if (_running) {
      _emitObserved();
    }
  }

  void _emitObserved({bool force = false}) {
    final next = _backend.observed;
    if (!force && next == _observed) {
      return;
    }
    _observed = next;
    _routes.add(
      OsRouteChange(
        captureId: _observed.captureId,
        renderId: _observed.renderId,
        generation: _generation,
      ),
    );
  }

  @override
  Stream<IsolationEvent> get isolation => _isolation.stream;

  @override
  Future<void> openIsolationSettings() async {
    _lastIsolation = const IsolationEvent(IsolationState.unavailable);
    _isolation.add(_lastIsolation);
  }

  @override
  Future<void> flushPlayback() async => _backend.flush();

  @override
  Stream<CoverageHint> get pathCoverage => _path.stream;

  @override
  Future<List<CameraEndpoint>> enumerateCameras() => _camera.enumerate();

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog => _camera.catalog;

  @override
  Future<CameraPermission> requestCameraPermission() =>
      _camera.requestPermission();

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) {
    return _camera.start(
      cameraId: cameraId,
      videoFormat: videoFormat,
      enabled: enabled,
      muted: muted,
    );
  }

  @override
  Future<void> stopCameraNative() => _camera.stop();

  @override
  Future<void> selectCameraNative(String cameraId) => _camera.select(cameraId);

  @override
  Future<void> setCameraEnabledNative(bool enabled) =>
      _camera.setEnabled(enabled);

  @override
  Future<void> setMuteVideoNative(bool muted) => _camera.setMuted(muted);

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) => _camera.setVideoProcessor(processor);

  @override
  Stream<void> get processorUnavailable => _camera.processorUnavailable;

  @override
  VideoSurface? get lastVideoSurface => _camera.lastSurface;

  @override
  VideoFormat? get lastNativeVideoFormat => _camera.lastFormat;

  @override
  int get lastCameraFrameCount => _camera.frameCount;

  @override
  int get lastCameraLiveFrames => _camera.liveFrames;

  @override
  Future<void> pollCameraNative() => _camera.pollStats();

  @override
  Future<StillFrame?> captureStillNative() => _camera.captureStill();

  @override
  Future<List<ScreenSource>> enumerateScreenSources() => _screen.enumerate();

  @override
  Future<ScreenPermission> requestScreenPermission() =>
      _screen.requestPermission();

  @override
  Future<NativeGraphStart> beginScreenPickNative() => _screen.beginPick();

  @override
  Future<void> endScreenPickNative() => _screen.endPick();

  @override
  Future<void> indicateScreenSourceNative(String? sourceId) =>
      _screen.indicate(sourceId);

  @override
  VideoSurface? screenPreviewNative(String sourceId) =>
      _screen.previews[sourceId];

  @override
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) {
    _includeSound = false;
    _backend.stopLoopback();
    return _screen.start(
      sourceId: sourceId,
      includeSystemAudio: includeSystemAudio,
      cursor: cursor,
      motion: motion,
    );
  }

  @override
  Future<StillFrame?> captureScreenStillNative() => _screen.captureStill();

  @override
  Future<void> stopScreenShareNative() async {
    _includeSound = false;
    _backend.stopLoopback();
    await _screen.stop();
  }

  @override
  Future<bool> setIncludeSystemAudioNative(bool enabled) async {
    if (!enabled) {
      _includeSound = false;
      _backend.stopLoopback();
      return false;
    }
    final ok = _backend.startLoopback();
    _includeSound = ok;
    return ok;
  }

  @override
  Future<void> setScreenMotionNative(bool motion) => _screen.setMotion(motion);

  @override
  Future<void> setScreenCursorNative(bool cursor) => _screen.setCursor(cursor);

  @override
  VideoSurface? get lastScreenSurface => _screen.lastSurface;

  @override
  VideoFormat? get lastScreenNativeFormat => _screen.lastFormat;

  @override
  String? get lastScreenUnavailableReason => _screen.lastUnavailableReason;

  // The injected video seam (ADR-0035). A debug build of the native graph
  // only: the kinds are empty, and the start and push refuse, everywhere else.
  @override
  Set<InjectedVideoKind> get injectedVideoKinds => kDebugMode
      ? const {InjectedVideoKind.camera, InjectedVideoKind.screen}
      : const {};

  @override
  Future<NativeGraphStart> startInjectedVideoNative(
    InjectedVideoKind kind, {
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async {
    if (!kDebugMode) {
      return NativeGraphStart.unavailable;
    }
    return switch (kind) {
      InjectedVideoKind.camera => _camera.startInjected(
        format: format,
        enabled: enabled,
        muted: muted,
      ),
      InjectedVideoKind.screen => _screen.startInjected(format: format),
    };
  }

  @override
  Future<bool> pushInjectedVideoFrameNative(
    InjectedVideoKind kind, {
    required Uint8List rgba,
    required int width,
    required int height,
  }) async {
    if (!kDebugMode) {
      return false;
    }
    return switch (kind) {
      InjectedVideoKind.camera => _camera.pushInjectedFrame(
        rgba,
        width,
        height,
      ),
      InjectedVideoKind.screen => _screen.pushInjectedFrame(
        rgba,
        width,
        height,
      ),
    };
  }
}
