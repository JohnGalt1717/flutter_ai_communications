import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// A platform adapter that hands every call to [inner] until a subclass
/// overrides it. The Debug harness decorates the real adapter with one.
abstract class ForwardingPlatform extends FlutterAiCommunicationsPlatform {
  /// Wraps [inner].
  ForwardingPlatform(this.inner);

  /// The adapter every call reaches unless a subclass keeps it back.
  final FlutterAiCommunicationsPlatform inner;

  @override
  String get platformName => inner.platformName;

  @override
  Future<List<Endpoint>> enumerateEndpoints() => inner.enumerateEndpoints();

  @override
  void beginSessionStart() => inner.beginSessionStart();

  @override
  void endSessionStart({required bool attached}) =>
      inner.endSessionStart(attached: attached);

  @override
  Future<void> beginCatalogObservation() => inner.beginCatalogObservation();

  @override
  Future<void> endCatalogObservation() => inner.endCatalogObservation();

  @override
  bool get observesCapabilitiesAfterStart =>
      inner.observesCapabilitiesAfterStart;

  @override
  Stream<List<Endpoint>> get endpointCatalog => inner.endpointCatalog;

  @override
  Future<MicrophonePermission> requestMicrophonePermission() =>
      inner.requestMicrophonePermission();

  @override
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) => inner.startNative(
    captureId: captureId,
    renderId: renderId,
    captureFormat: captureFormat,
    playbackFormat: playbackFormat,
    noiseCancelling: noiseCancelling,
  );

  @override
  NativeFormatReport get lastNativeFormats => inner.lastNativeFormats;

  @override
  Future<void> stopNative() => inner.stopNative();

  @override
  Future<NativeGraphStart> resetNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) => inner.resetNative(
    captureId: captureId,
    renderId: renderId,
    captureFormat: captureFormat,
    playbackFormat: playbackFormat,
    noiseCancelling: noiseCancelling,
  );

  @override
  Future<void> pauseNative() => inner.pauseNative();

  @override
  Future<void> resumeNative() => inner.resumeNative();

  @override
  Stream<Uint8List> get nativeCapture => inner.nativeCapture;

  @override
  CaptureSource get captureSource => inner.captureSource;

  @override
  EndpointOverride? get endpointOverride => inner.endpointOverride;

  @override
  Future<void> play(Uint8List bytes) => inner.play(bytes);

  @override
  Future<void> selectEndpoints({String? captureId, String? renderId}) =>
      inner.selectEndpoints(captureId: captureId, renderId: renderId);

  @override
  Stream<IsolationEvent> get isolation => inner.isolation;

  @override
  Stream<void> get processorUnavailable => inner.processorUnavailable;

  @override
  IsolationEvent get lastIsolation => inner.lastIsolation;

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
  PairingSnapshot get lastObservedRoute => inner.lastObservedRoute;

  @override
  Future<List<CameraEndpoint>> enumerateCameras() => inner.enumerateCameras();

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog => inner.cameraCatalog;

  @override
  Future<CameraPermission> requestCameraPermission() =>
      inner.requestCameraPermission();

  @override
  Future<CameraPermission> requestCameraPermissionFor({
    String? cameraId,
    CameraPreference preference = const CameraPreference(),
  }) => inner.requestCameraPermissionFor(
    cameraId: cameraId,
    preference: preference,
  );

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
  Stream<VideoSurface?> get videoSurfaces => inner.videoSurfaces;

  @override
  VideoSurface? get lastVideoSurface => inner.lastVideoSurface;

  @override
  Future<void> attachProductionVideoPathNative({required String token}) =>
      inner.attachProductionVideoPathNative(token: token);

  @override
  Future<void> detachProductionVideoPathNative({required String token}) =>
      inner.detachProductionVideoPathNative(token: token);

  @override
  Future<void> attachScreenProductionVideoPathNative({required String token}) =>
      inner.attachScreenProductionVideoPathNative(token: token);

  @override
  Future<void> detachScreenProductionVideoPathNative({required String token}) =>
      inner.detachScreenProductionVideoPathNative(token: token);

  @override
  Future<StillFrame?> captureStillNative() => inner.captureStillNative();

  @override
  Future<StillFrame?> captureScreenStillNative() =>
      inner.captureScreenStillNative();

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
  Future<ScreenPermission> requestScreenPermissionFor(String sourceId) =>
      inner.requestScreenPermissionFor(sourceId);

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

  @override
  Set<InjectedVideoKind> get injectedVideoKinds => inner.injectedVideoKinds;

  @override
  Future<NativeGraphStart> startInjectedVideoNative(
    InjectedVideoKind kind, {
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) => inner.startInjectedVideoNative(
    kind,
    format: format,
    enabled: enabled,
    muted: muted,
  );

  @override
  Future<bool> pushInjectedVideoFrameNative(
    InjectedVideoKind kind, {
    required Uint8List rgba,
    required int width,
    required int height,
  }) => inner.pushInjectedVideoFrameNative(
    kind,
    rgba: rgba,
    width: width,
    height: height,
  );
}
