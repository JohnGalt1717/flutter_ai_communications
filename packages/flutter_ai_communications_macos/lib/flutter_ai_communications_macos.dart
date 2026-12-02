import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

import 'src/audio_backend.dart';
import 'src/macos_camera_facing.dart';
import 'src/macos_voice_processing_policy.dart';
import 'src/screen_channel.dart';

/// macOS adapter.
///
/// Production uses one native duplex AVAudioEngine via MethodChannel (same
/// seam as iOS). Isolation is unavailable, so the Session raises the Sound
/// floor. Inject [backend] only in tests.
final class FlutterAiCommunicationsMacos
    extends FlutterAiCommunicationsPlatform {
  /// Creates the macOS adapter.
  ///
  /// When [backend] is omitted, production MethodChannel / native duplex is
  /// used. Tests inject a fake [AudioBackend]. Screen uses a MethodChannel
  /// graph; tests inject [screen].
  FlutterAiCommunicationsMacos({
    AudioBackend? backend,
    MethodChannelScreenBackend? screen,
  }) : _backend = backend,
       _channel = backend == null
           ? MethodChannelCommunicationsPlatform(platformName: 'macos')
           : null,
       _screen = screen ?? MethodChannelScreenBackend() {
    assert(
      MacosVoiceProcessingPolicy.usesSingleDuplexEngine,
      'macOS must keep capture and playback on one duplex engine',
    );
  }

  /// Registers the production MethodChannel adapter.
  static void registerWith() {
    FlutterAiCommunicationsPlatform.instance = FlutterAiCommunicationsMacos();
  }

  static final _log = Logger('FlutterAiCommunicationsMacos');

  final AudioBackend? _backend;
  final MethodChannelCommunicationsPlatform? _channel;
  final MethodChannelScreenBackend _screen;
  final StreamController<IsolationEvent> _isolation =
      StreamController<IsolationEvent>.broadcast();
  final StreamController<List<Endpoint>> _catalog =
      StreamController<List<Endpoint>>.broadcast();
  final StreamController<CoverageHint> _path =
      StreamController<CoverageHint>.broadcast();
  final StreamController<OsRouteChange> _routes =
      StreamController<OsRouteChange>.broadcast();
  IsolationEvent _lastIsolation = const IsolationEvent(
    IsolationState.unavailable,
  );
  PairingSnapshot _observed = const PairingSnapshot();
  StreamSubscription<void>? _deviceWatch;
  var _running = false;
  var _generation = 0;

  @override
  String get platformName => 'macos';

  /// The native plugin reports aec/ns/agc for the devices VoiceProcessingIO is
  /// bound to on the running graph.
  @override
  bool get observesCapabilitiesAfterStart => _channel != null;

  @override
  IsolationEvent get lastIsolation => _channel?.lastIsolation ?? _lastIsolation;

  @override
  PairingSnapshot get lastObservedRoute =>
      _channel?.lastObservedRoute ?? _observed;

  @override
  NativeFormatReport get lastNativeFormats =>
      _channel?.lastNativeFormats ?? const NativeFormatReport();

  @override
  Stream<OsRouteChange> get osRouteChanges =>
      _channel?.osRouteChanges ?? _routes.stream;

  @override
  Future<List<Endpoint>> enumerateEndpoints() async {
    final channel = _channel;
    if (channel != null) {
      return channel.enumerateEndpoints();
    }
    return _backend!.enumerate();
  }

  @override
  Stream<List<Endpoint>> get endpointCatalog {
    final channel = _channel;
    if (channel != null) {
      return channel.endpointCatalog;
    }
    return replayEndpointCatalog(_catalog.stream, enumerateEndpoints);
  }

  @override
  Future<void> beginCatalogObservation() async {
    await _channel?.beginCatalogObservation();
  }

  @override
  Future<void> endCatalogObservation() async {
    await _channel?.endCatalogObservation();
  }

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async {
    final channel = _channel;
    if (channel != null) {
      return channel.requestMicrophonePermission();
    }
    return _backend!.probePermission();
  }

  @override
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    final channel = _channel;
    if (channel != null) {
      return channel.startNative(
        captureId: captureId,
        renderId: renderId,
        captureFormat: captureFormat,
        playbackFormat: playbackFormat,
        noiseCancelling: noiseCancelling,
      );
    }

    // Isolation unavailable on macOS → Session raises Sound floor.
    final backend = _backend;
    if (backend == null) {
      return NativeGraphStart.failed;
    }
    _lastIsolation = const IsolationEvent(IsolationState.unavailable);
    _isolation.add(_lastIsolation);
    final started = backend.start(
      captureId: captureId,
      renderId: renderId,
      noiseCancelling: noiseCancelling,
    );
    if (started == NativeGraphStart.started) {
      _running = true;
      _generation++;
      _catalog.add(backend.enumerate());
      _path.add(const CoverageHint.ok());
      _emitObserved(force: true);
      _deviceWatch ??= backend.deviceChanges.listen((_) {
        List<Endpoint>? endpoints;
        try {
          endpoints = backend.enumerate();
        } on Object catch (error, stack) {
          // The route is pushed even when the catalog cannot be read.
          _log.warning('enumerate failed on a device change', error, stack);
        }
        if (endpoints != null) {
          _catalog.add(endpoints);
        }
        _emitObserved();
      });
      backend.startDeviceWatch();
    }
    return started;
  }

  @override
  Future<void> stopNative() async {
    final channel = _channel;
    if (channel != null) {
      return channel.stopNative();
    }
    _deviceWatch?.cancel();
    _deviceWatch = null;
    _backend?.stopDeviceWatch();
    _running = false;
    _backend!.stop();
  }

  @override
  Future<void> pauseNative() async {
    final channel = _channel;
    if (channel != null) {
      return channel.pauseNative();
    }
    _backend!.pause();
  }

  @override
  Future<void> resumeNative() async {
    final channel = _channel;
    if (channel != null) {
      return channel.resumeNative();
    }
    _backend!.resume();
  }

  @override
  Stream<Uint8List> get nativeCapture {
    final channel = _channel;
    if (channel != null) {
      return channel.nativeCapture;
    }
    return _backend!.capture;
  }

  @override
  Future<void> play(Uint8List bytes) async {
    final channel = _channel;
    if (channel != null) {
      return channel.play(bytes);
    }
    _backend!.play(bytes);
  }

  @override
  Future<void> selectEndpoints({String? captureId, String? renderId}) async {
    final channel = _channel;
    if (channel != null) {
      return channel.selectEndpoints(captureId: captureId, renderId: renderId);
    }
    _backend!.select(captureId: captureId, renderId: renderId);
    if (_running) {
      _emitObserved(force: true);
    }
  }

  void _emitObserved({bool force = false}) {
    final next = _backend!.observed;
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
  Stream<IsolationEvent> get isolation {
    final channel = _channel;
    if (channel != null) {
      return channel.isolation;
    }
    return _isolation.stream;
  }

  @override
  Future<void> openIsolationSettings() async {
    final channel = _channel;
    if (channel != null) {
      return channel.openIsolationSettings();
    }
    _lastIsolation = const IsolationEvent(IsolationState.unavailable);
    _isolation.add(_lastIsolation);
  }

  @override
  Future<void> flushPlayback() async {
    final channel = _channel;
    if (channel != null) {
      return channel.flushPlayback();
    }
    _backend!.flush();
  }

  @override
  Stream<CoverageHint> get pathCoverage {
    final channel = _channel;
    if (channel != null) {
      return channel.pathCoverage;
    }
    return _path.stream;
  }

  @override
  Stream<AudioFocusState> get audioFocus {
    final channel = _channel;
    if (channel != null) {
      return channel.audioFocus;
    }
    return const Stream.empty();
  }

  @override
  Future<List<CameraEndpoint>> enumerateCameras() async {
    final cameras = await _channel?.enumerateCameras() ?? const [];
    return overlayMacosCameraFacing(cameras);
  }

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog async* {
    final channel = _channel;
    if (channel == null) {
      yield const [];
      return;
    }
    await for (final cameras in channel.cameraCatalog) {
      yield overlayMacosCameraFacing(cameras);
    }
  }

  @override
  Future<CameraPermission> requestCameraPermission() async {
    return _channel?.requestCameraPermission() ?? CameraPermission.denied;
  }

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
    return _channel?.startCameraNative(
          cameraId: cameraId,
          videoFormat: videoFormat,
          enabled: enabled,
          muted: muted,
        ) ??
        NativeGraphStart.unavailable;
  }

  @override
  Future<void> stopCameraNative() async {
    await _channel?.stopCameraNative();
  }

  @override
  Future<void> selectCameraNative(String cameraId) async {
    await _channel?.selectCameraNative(cameraId);
  }

  @override
  Future<void> setCameraEnabledNative(bool enabled) async {
    await _channel?.setCameraEnabledNative(enabled);
  }

  @override
  Future<void> setMuteVideoNative(bool muted) async {
    await _channel?.setMuteVideoNative(muted);
  }

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) async {
    return await _channel?.setVideoProcessorNative(processor) ??
        NativeProcessorResult.unavailable;
  }

  @override
  VideoSurface? get lastVideoSurface => _channel?.lastVideoSurface;

  @override
  VideoFormat? get lastNativeVideoFormat => _channel?.lastNativeVideoFormat;

  @override
  int get lastCameraFrameCount => _channel?.lastCameraFrameCount ?? 0;

  @override
  int get lastCameraLiveFrames => _channel?.lastCameraLiveFrames ?? 0;

  @override
  Future<void> pollCameraNative() async {
    await _channel?.pollCameraNative();
  }

  @override
  Future<List<ScreenSource>> enumerateScreenSources() => _screen.enumerate();

  @override
  Future<ScreenPermission> requestScreenPermission() =>
      _screen.requestPermission();

  @override
  Future<NativeGraphStart> beginScreenPickNative() => _screen.beginPick();

  @override
  Future<void> endScreenPickNative() async {
    await _screen.endPick();
    _channel?.forgetScreenPreviews();
  }

  @override
  Future<void> indicateScreenSourceNative(String? sourceId) =>
      _screen.indicate(sourceId);

  @override
  VideoSurface? screenPreviewNative(String sourceId) =>
      _screen.previews[sourceId] ?? _channel?.screenPreviewNative(sourceId);

  @override
  Stream<String> get screenPreviewReady =>
      _channel?.screenPreviewReady ?? const Stream.empty();

  @override
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) {
    return _screen.start(
      sourceId: sourceId,
      includeSystemAudio: includeSystemAudio,
      cursor: cursor,
      motion: motion,
    );
  }

  @override
  Future<void> stopScreenShareNative() => _screen.stop();

  @override
  Future<bool> setIncludeSystemAudioNative(bool enabled) =>
      _screen.setIncludeSystemAudio(enabled);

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

  @override
  Future<StillFrame?> captureStillNative() =>
      _channel?.captureStillNative() ?? Future<StillFrame?>.value();

  @override
  Future<StillFrame?> captureScreenStillNative() => _screen.captureStill();
}
