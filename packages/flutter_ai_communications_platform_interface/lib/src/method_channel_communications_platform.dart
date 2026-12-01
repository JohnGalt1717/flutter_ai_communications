import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'camera_permission.dart';
import 'endpoint_catalog_replay.dart';
import 'flutter_ai_communications_platform.dart';
import 'isolation.dart';
import 'microphone_permission.dart';
import 'native_graph_start.dart';
import 'native_processor_result.dart';
import 'video_processor_codec.dart';
import 'platform_events.dart';
import 'screen_permission.dart';
import 'still_frame.dart';

/// Method/EventChannel adapter shared by iOS and Android.
///
/// Capture, Isolation, Coverage, focus, and OS-route events land on
/// broadcast controllers that survive native teardown (ADR-0004).
class MethodChannelCommunicationsPlatform
    extends FlutterAiCommunicationsPlatform {
  /// Creates a channel adapter.
  MethodChannelCommunicationsPlatform({
    required this.platformName,
    MethodChannel? methodChannel,
    EventChannel? captureChannel,
    EventChannel? eventsChannel,
  }) : _methods =
           methodChannel ??
           const MethodChannel('flutter_ai_communications/methods'),
       _capture =
           captureChannel ??
           const EventChannel('flutter_ai_communications/capture'),
       _events =
           eventsChannel ??
           const EventChannel('flutter_ai_communications/events') {
    nativeCapture = _captureOut.stream;
  }

  /// Federated adapter name.
  @override
  final String platformName;

  final MethodChannel _methods;
  final EventChannel _capture;
  final EventChannel _events;

  final StreamController<Uint8List> _captureOut =
      StreamController<Uint8List>.broadcast();
  final StreamController<List<Endpoint>> _catalogOut =
      StreamController<List<Endpoint>>.broadcast();
  final StreamController<IsolationEvent> _isolationOut =
      StreamController<IsolationEvent>.broadcast();
  final StreamController<void> _processorUnavailableOut =
      StreamController<void>.broadcast();
  final StreamController<CoverageHint> _pathOut =
      StreamController<CoverageHint>.broadcast();
  final StreamController<AudioFocusState> _focusOut =
      StreamController<AudioFocusState>.broadcast();
  final StreamController<OsRouteChange> _routeOut =
      StreamController<OsRouteChange>.broadcast();

  StreamSubscription<dynamic>? _captureSub;
  StreamSubscription<dynamic>? _eventsSub;
  IsolationEvent _lastIsolation = const IsolationEvent(IsolationState.unknown);
  PairingSnapshot _lastObserved = const PairingSnapshot();

  @override
  IsolationEvent get lastIsolation => _lastIsolation;

  @override
  Stream<void> get processorUnavailable => _processorUnavailableOut.stream;

  @override
  PairingSnapshot get lastObservedRoute => _lastObserved;

  @override
  Future<List<Endpoint>> enumerateEndpoints() async {
    _ensureListening();
    final raw = await _methods.invokeMethod<List<dynamic>>(
      'enumerateEndpoints',
    );
    return _readEndpoints(raw);
  }

  @override
  Future<void> beginCatalogObservation() async {
    _ensureListening();
    try {
      await _methods.invokeMethod<void>('beginCatalogObservation');
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> endCatalogObservation() async {
    try {
      await _methods.invokeMethod<void>('endCatalogObservation');
    } on MissingPluginException {
      return;
    }
  }

  @override
  Stream<List<Endpoint>> get endpointCatalog {
    _ensureListening();
    return replayEndpointCatalog(_catalogOut.stream, enumerateEndpoints);
  }

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async {
    _ensureListening();
    final value = await _methods.invokeMethod<String>(
      'requestMicrophonePermission',
    );
    return switch (value) {
      'denied' => MicrophonePermission.denied,
      'restricted' => MicrophonePermission.restricted,
      _ => MicrophonePermission.granted,
    };
  }

  NativeFormatReport _lastNativeFormats = const NativeFormatReport();

  @override
  NativeFormatReport get lastNativeFormats => _lastNativeFormats;

  @override
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    _ensureListening();
    final value = await _methods.invokeMethod<Object?>('startNative', {
      'captureId': captureId,
      'renderId': renderId,
      'captureFormat': _formatMap(captureFormat),
      'playbackFormat': _formatMap(playbackFormat),
      'noiseCancelling': noiseCancelling,
    });
    if (value == 'unavailable') {
      return NativeGraphStart.unavailable;
    }
    if (value == 'failed') {
      return NativeGraphStart.failed;
    }
    if (value is Map) {
      return _startedFromMap(Map<Object?, Object?>.from(value));
    }
    return _startedFromEdges(captureFormat, playbackFormat);
  }

  NativeGraphStart _startedFromEdges(
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
  ) {
    _lastNativeFormats = NativeFormatReport(
      capture: captureFormat,
      playback: playbackFormat,
    );
    return NativeGraphStart.started;
  }

  NativeGraphStart _startedFromMap(Map<Object?, Object?> map) {
    final status = map['status'] as String? ?? 'started';
    if (status == 'unavailable') {
      return NativeGraphStart.unavailable;
    }
    if (status == 'failed') {
      return NativeGraphStart.failed;
    }
    _adoptReport(map);
    return NativeGraphStart.started;
  }

  void _adoptReport(Map<Object?, Object?> map) {
    _lastNativeFormats = NativeFormatReport(
      capture:
          _formatFrom(map['nativeCaptureFormat']) ??
          _formatFrom(map['captureFormat']),
      playback:
          _formatFrom(map['nativePlaybackFormat']) ??
          _formatFrom(map['playbackFormat']),
      failures: _failuresFrom(map['formatFailures']),
      echoPath: EchoPath.fromWire(map['echoPath']),
    );
  }

  List<FormatCandidateFailure> _failuresFrom(Object? raw) {
    if (raw is! List) {
      return const [];
    }
    return [
      for (final item in raw)
        if (item is Map)
          if (_formatFrom(item) case final format?)
            FormatCandidateFailure(
              format: format,
              reason: item['reason'] as String? ?? 'unsupported',
            ),
    ];
  }

  Map<String, Object?>? _formatMap(AudioFormat? format) {
    if (format == null) {
      return null;
    }
    return {
      'encoding': format.encoding.name,
      'sampleRate': format.sampleRate,
      'channels': format.channels,
    };
  }

  AudioFormat? _formatFrom(Object? value) {
    if (value is! Map) {
      return null;
    }
    String? encodingName;
    Object? sampleRateRaw;
    Object? channelsRaw;
    value.forEach((key, item) {
      switch (key.toString()) {
        case 'encoding':
          encodingName = item?.toString();
        case 'sampleRate':
          sampleRateRaw = item;
        case 'channels':
          channelsRaw = item;
      }
    });
    final sampleRate = _asInt(sampleRateRaw);
    if (encodingName == null || sampleRate == null) {
      return null;
    }
    final encoding = AudioEncoding.values.where((e) => e.name == encodingName);
    if (encoding.isEmpty) {
      return null;
    }
    return AudioFormat(
      encoding: encoding.first,
      sampleRate: sampleRate,
      channels: _asInt(channelsRaw) ?? 1,
    );
  }

  @override
  Future<void> stopNative() {
    _ensureListening();
    return _methods.invokeMethod<void>('stopNative');
  }

  @override
  Future<void> pauseNative() {
    _ensureListening();
    return _methods.invokeMethod<void>('pauseNative');
  }

  @override
  Future<void> resumeNative() {
    _ensureListening();
    return _methods.invokeMethod<void>('resumeNative');
  }

  @override
  late final Stream<Uint8List> nativeCapture;

  @override
  Future<void> play(Uint8List bytes) {
    _ensureListening();
    return _methods.invokeMethod<void>('play', bytes);
  }

  @override
  Future<void> selectEndpoints({String? captureId, String? renderId}) async {
    _ensureListening();
    final value = await _methods.invokeMethod<Object?>('selectEndpoints', {
      'captureId': captureId,
      'renderId': renderId,
    });
    if (value is Map) {
      _adoptReport(Map<Object?, Object?>.from(value));
      return;
    }
    if (value == 'failed' || value == 'route_failed') {
      throw PlatformException(
        code: 'route_failed',
        message: 'selectEndpoints failed',
      );
    }
  }

  @override
  Stream<IsolationEvent> get isolation {
    _ensureListening();
    return _isolationOut.stream;
  }

  @override
  Future<void> openIsolationSettings() {
    _ensureListening();
    return _methods.invokeMethod<void>('openIsolationSettings');
  }

  @override
  Future<void> flushPlayback() {
    _ensureListening();
    return _methods.invokeMethod<void>('flushPlayback');
  }

  @override
  Stream<CoverageHint> get pathCoverage {
    _ensureListening();
    return _pathOut.stream;
  }

  @override
  Stream<AudioFocusState> get audioFocus {
    _ensureListening();
    return _focusOut.stream;
  }

  @override
  Stream<OsRouteChange> get osRouteChanges {
    _ensureListening();
    return _routeOut.stream;
  }

  VideoSurface? _lastVideoSurface;
  VideoFormat? _lastNativeVideoFormat;
  final StreamController<VideoSurface?> _videoSurfaceOut =
      StreamController<VideoSurface?>.broadcast();
  var _lastCameraFrameCount = 0;
  var _lastCameraLiveFrames = 0;
  VideoSurface? _lastScreenSurface;
  VideoFormat? _lastScreenNativeFormat;
  String? _lastScreenUnavailableReason;
  final StreamController<VideoSurface?> _screenSurfaceOut =
      StreamController<VideoSurface?>.broadcast();
  final Map<String, VideoSurface> _screenPreviews = {};
  final StreamController<String> _screenPreviewReadyOut =
      StreamController<String>.broadcast();
  final StreamController<List<ScreenSource>> _screenCatalogOut =
      StreamController<List<ScreenSource>>.broadcast();
  final StreamController<List<CameraEndpoint>> _cameraCatalogOut =
      StreamController<List<CameraEndpoint>>.broadcast();

  @override
  VideoSurface? get lastVideoSurface => _lastVideoSurface;

  @override
  Stream<VideoSurface?> get videoSurfaces {
    _ensureListening();
    return _videoSurfaceOut.stream;
  }

  @override
  VideoFormat? get lastNativeVideoFormat => _lastNativeVideoFormat;

  @override
  int get lastCameraFrameCount => _lastCameraFrameCount;

  @override
  int get lastCameraLiveFrames => _lastCameraLiveFrames;

  @override
  Future<List<CameraEndpoint>> enumerateCameras() async {
    _ensureListening();
    try {
      final raw = await _methods.invokeMethod<List<dynamic>>(
        'enumerateCameras',
      );
      return _readCameras(raw);
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog async* {
    _ensureListening();
    yield await enumerateCameras();
    yield* _cameraCatalogOut.stream;
  }

  @override
  Future<CameraPermission> requestCameraPermission() async {
    _ensureListening();
    try {
      final value = await _methods.invokeMethod<String>(
        'requestCameraPermission',
      );
      return switch (value) {
        'denied' => CameraPermission.denied,
        'restricted' => CameraPermission.restricted,
        _ => CameraPermission.granted,
      };
    } on MissingPluginException {
      return CameraPermission.denied;
    }
  }

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
    _ensureListening();
    try {
      final value = await _methods.invokeMethod<Object?>('startCameraNative', {
        'cameraId': cameraId,
        'width': videoFormat?.width ?? VideoFormat.defaultFormat.width,
        'height': videoFormat?.height ?? VideoFormat.defaultFormat.height,
        'frameRate':
            videoFormat?.frameRate ?? VideoFormat.defaultFormat.frameRate,
        'enabled': enabled,
        'muted': muted,
      });
      if (value is Map) {
        final status = value['status'] as String? ?? 'started';
        if (status != 'started') {
          _lastVideoSurface = null;
          _lastNativeVideoFormat = null;
          return status == 'failed'
              ? NativeGraphStart.failed
              : NativeGraphStart.unavailable;
        }
        final handle = value['textureId'] as int? ?? value['handle'] as int?;
        final kindName = value['kind'] as String?;
        final width = value['width'] as int?;
        final height = value['height'] as int?;
        final quarterTurns = value['quarterTurns'] as int? ?? 0;
        _lastVideoSurface = handle == null
            ? null
            : VideoSurface(
                handle: handle,
                kind: kindName == 'htmlElement'
                    ? VideoSurfaceKind.htmlElement
                    : VideoSurfaceKind.texture,
                width: width,
                height: height,
                quarterTurns: quarterTurns,
              );
        final frameRate = value['frameRate'] as int?;
        _lastNativeVideoFormat = width != null && height != null
            ? VideoFormat(
                width: width,
                height: height,
                frameRate: frameRate ?? 30,
              )
            : videoFormat ?? VideoFormat.defaultFormat;
        return NativeGraphStart.started;
      }
      _lastVideoSurface = null;
      _lastNativeVideoFormat = null;
      return NativeGraphStart.unavailable;
    } on MissingPluginException {
      _lastVideoSurface = null;
      _lastNativeVideoFormat = null;
      return NativeGraphStart.unavailable;
    }
  }

  @override
  Future<void> stopCameraNative() async {
    _lastVideoSurface = null;
    _lastNativeVideoFormat = null;
    try {
      await _methods.invokeMethod<void>('stopCameraNative');
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> selectCameraNative(String cameraId) async {
    try {
      await _methods.invokeMethod<void>('selectCameraNative', {
        'cameraId': cameraId,
      });
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setCameraEnabledNative(bool enabled) async {
    try {
      await _methods.invokeMethod<void>('setCameraEnabledNative', {
        'enabled': enabled,
      });
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setMuteVideoNative(bool muted) async {
    try {
      await _methods.invokeMethod<void>('setMuteVideoNative', {'muted': muted});
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) async {
    try {
      final value = await _methods.invokeMethod<Object?>(
        'setVideoProcessorNative',
        videoProcessorToMap(processor),
      );
      return switch (value) {
        'invalid' => NativeProcessorResult.invalid,
        'unavailable' => NativeProcessorResult.unavailable,
        'ready' => NativeProcessorResult.ready,
        _ => NativeProcessorResult.unavailable,
      };
    } on MissingPluginException {
      return NativeProcessorResult.unavailable;
    } on PlatformException {
      return NativeProcessorResult.unavailable;
    }
  }

  @override
  Future<void> pollCameraNative() async {
    try {
      final value = await _methods.invokeMethod<Object?>('cameraGraphStats');
      if (value is Map) {
        _lastCameraFrameCount = _readInt(value['frameCount']) ?? 0;
        _lastCameraLiveFrames = _readInt(value['liveFrames']) ?? 0;
      }
    } on MissingPluginException {
      _lastCameraFrameCount = 0;
      _lastCameraLiveFrames = 0;
    }
  }

  @override
  VideoSurface? get lastScreenSurface => _lastScreenSurface;

  @override
  Stream<VideoSurface?> get screenSurfaces {
    _ensureListening();
    return _screenSurfaceOut.stream;
  }

  @override
  VideoFormat? get lastScreenNativeFormat => _lastScreenNativeFormat;

  @override
  String? get lastScreenUnavailableReason => _lastScreenUnavailableReason;

  @override
  Stream<List<ScreenSource>> get screenSourceCatalog async* {
    _ensureListening();
    yield await enumerateScreenSources();
    yield* _screenCatalogOut.stream;
  }

  @override
  Future<List<ScreenSource>> enumerateScreenSources() async {
    _ensureListening();
    try {
      final raw = await _methods.invokeMethod<List<dynamic>>(
        'enumerateScreenSources',
      );
      return _readScreenSources(raw);
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<ScreenPermission> requestScreenPermission() async {
    _ensureListening();
    try {
      final value = await _methods.invokeMethod<String>(
        'requestScreenPermission',
      );
      return switch (value) {
        'denied' => ScreenPermission.denied,
        'restricted' => ScreenPermission.restricted,
        _ => ScreenPermission.granted,
      };
    } on MissingPluginException {
      return ScreenPermission.denied;
    }
  }

  @override
  Future<NativeGraphStart> beginScreenPickNative() async {
    _ensureListening();
    try {
      final value = await _methods.invokeMethod<Object?>(
        'beginScreenPickNative',
      );
      _screenPreviews
        ..clear()
        ..addAll(_readPreviewMap(value));
      return _screenPreviews.isEmpty
          ? NativeGraphStart.unavailable
          : NativeGraphStart.started;
    } on MissingPluginException {
      _screenPreviews.clear();
      return NativeGraphStart.unavailable;
    }
  }

  @override
  Future<void> endScreenPickNative() async {
    forgetScreenPreviews();
    try {
      await _methods.invokeMethod<void>('endScreenPickNative');
    } on MissingPluginException {
      return;
    }
  }

  /// Drops cached Screen preview handles. Native teardown is a separate call.
  void forgetScreenPreviews() {
    _screenPreviews.clear();
  }

  @override
  Future<void> indicateScreenSourceNative(String? sourceId) async {
    try {
      await _methods.invokeMethod<void>('indicateScreenSourceNative', {
        'sourceId': sourceId,
      });
    } on MissingPluginException {
      return;
    }
  }

  @override
  VideoSurface? screenPreviewNative(String sourceId) =>
      _screenPreviews[sourceId];

  @override
  Stream<String> get screenPreviewReady {
    _ensureListening();
    return _screenPreviewReadyOut.stream;
  }

  @override
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) async {
    _ensureListening();
    try {
      final value = await _methods
          .invokeMethod<Object?>('startScreenShareNative', {
            'sourceId': sourceId,
            'includeSystemAudio': includeSystemAudio,
            'cursor': cursor,
            'motion': motion,
          });
      if (value is Map) {
        final status = value['status'] as String? ?? 'started';
        if (status != 'started') {
          _lastScreenSurface = null;
          _lastScreenNativeFormat = null;
          _lastScreenUnavailableReason = value['reason'] as String? ?? status;
          return status == 'failed'
              ? NativeGraphStart.failed
              : NativeGraphStart.unavailable;
        }
        final handle = value['textureId'] as int? ?? value['handle'] as int?;
        final kindName = value['kind'] as String?;
        final width = value['width'] as int?;
        final height = value['height'] as int?;
        _lastScreenSurface = handle == null
            ? null
            : VideoSurface(
                handle: handle,
                kind: kindName == 'htmlElement'
                    ? VideoSurfaceKind.htmlElement
                    : VideoSurfaceKind.texture,
                width: width,
                height: height,
              );
        final frameRate = value['frameRate'] as int?;
        _lastScreenNativeFormat = width != null && height != null
            ? VideoFormat(
                width: width,
                height: height,
                frameRate: frameRate ?? 5,
              )
            : null;
        _lastScreenUnavailableReason = null;
        return NativeGraphStart.started;
      }
      _lastScreenSurface = null;
      _lastScreenNativeFormat = null;
      _lastScreenUnavailableReason = 'none';
      return NativeGraphStart.unavailable;
    } on MissingPluginException {
      _lastScreenSurface = null;
      _lastScreenNativeFormat = null;
      _lastScreenUnavailableReason = 'none';
      return NativeGraphStart.unavailable;
    }
  }

  @override
  Future<void> stopScreenShareNative() async {
    _lastScreenSurface = null;
    _lastScreenNativeFormat = null;
    try {
      await _methods.invokeMethod<void>('stopScreenShareNative');
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<bool> setIncludeSystemAudioNative(bool enabled) async {
    try {
      final value = await _methods.invokeMethod<Object?>(
        'setIncludeSystemAudioNative',
        {'enabled': enabled},
      );
      return value == true;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> setScreenMotionNative(bool motion) async {
    try {
      await _methods.invokeMethod<void>('setScreenMotionNative', {
        'motion': motion,
      });
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setScreenCursorNative(bool cursor) async {
    try {
      await _methods.invokeMethod<void>('setScreenCursorNative', {
        'cursor': cursor,
      });
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<StillFrame?> captureStillNative() async {
    try {
      return StillFrame.fromChannel(
        await _methods.invokeMethod<Object?>('captureStillNative'),
      );
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<StillFrame?> captureScreenStillNative() async {
    try {
      return StillFrame.fromChannel(
        await _methods.invokeMethod<Object?>('captureScreenStillNative'),
      );
    } on MissingPluginException {
      return null;
    }
  }

  Map<String, VideoSurface> _readPreviewMap(Object? value) {
    if (value is! Map) {
      return {};
    }
    final raw = value['previews'] ?? value;
    if (raw is! Map) {
      return {};
    }
    final previews = <String, VideoSurface>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String) {
        continue;
      }
      final handle = switch (entry.value) {
        int n => n,
        Map map => map['textureId'] as int? ?? map['handle'] as int?,
        _ => null,
      };
      if (handle != null) {
        final map = entry.value is Map ? entry.value as Map : null;
        previews[key] = VideoSurface(
          handle: handle,
          width: map?['width'] as int?,
          height: map?['height'] as int?,
        );
      }
    }
    return previews;
  }

  List<ScreenSource> _readScreenSources(List<dynamic>? raw) =>
      ScreenSource.listFromChannel(raw);

  int? _readInt(Object? value) => switch (value) {
    int n => n,
    num n => n.toInt(),
    _ => null,
  };

  List<CameraEndpoint> _readCameras(List<dynamic>? raw) {
    if (raw == null) {
      return const [];
    }
    return [
      for (final item in raw)
        if (item is Map)
          CameraEndpoint(
            id: item['id'] as String? ?? '',
            name: item['name'] as String? ?? '',
            facing: switch (item['facing'] as String?) {
              'user' => CameraFacing.user,
              'environment' => CameraFacing.environment,
              'external' => CameraFacing.external,
              _ => CameraFacing.unspecified,
            },
            modes: [
              for (final mode in item['modes'] as List<dynamic>? ?? const [])
                if (mode is Map)
                  VideoFormat(
                    width: mode['width'] as int? ?? 0,
                    height: mode['height'] as int? ?? 0,
                    frameRate: mode['frameRate'] as int? ?? 30,
                  ),
            ],
          ),
    ];
  }

  /// EventChannels need ServicesBinding. Plugin [registerWith] runs first.
  void _ensureListening() {
    _captureSub ??= _capture.receiveBroadcastStream().listen(_onCaptureEvent);
    _eventsSub ??= _events.receiveBroadcastStream().listen(_onControlEvent);
  }

  void _onCaptureEvent(dynamic event) {
    final bytes = switch (event) {
      Uint8List data => data,
      ByteData data => data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      ),
      TypedData data => Uint8List.view(
        data.buffer,
        data.offsetInBytes,
        data.lengthInBytes,
      ),
      _ => null,
    };
    if (bytes != null) {
      _captureOut.add(bytes);
    }
  }

  void _onControlEvent(dynamic event) {
    if (event is! Map) {
      return;
    }
    final type = event['type'] as String?;
    final payload = event['payload'];
    switch (type) {
      case 'catalog':
        _catalogOut.add(_readEndpoints(payload as List<dynamic>?));
      case 'cameraCatalog':
        _cameraCatalogOut.add(_readCameras(payload as List<dynamic>?));
      case 'cameraFormat':
        if (payload is Map) {
          final width = _asInt(payload['width']);
          final height = _asInt(payload['height']);
          final surface = _lastVideoSurface;
          if (width != null && height != null && surface != null) {
            _lastVideoSurface = VideoSurface(
              handle: surface.handle,
              kind: surface.kind,
              width: width,
              height: height,
              quarterTurns: _asInt(payload['quarterTurns']) ?? 0,
            );
            _lastNativeVideoFormat = VideoFormat(
              width: width,
              height: height,
              frameRate: _lastNativeVideoFormat?.frameRate ?? 30,
            );
            _videoSurfaceOut.add(_lastVideoSurface);
          }
        }
      case 'screenCatalog':
        _screenCatalogOut.add(_readScreenSources(payload as List<dynamic>?));
      case 'screenFormat':
        if (payload is Map) {
          final width = _asInt(payload['width']);
          final height = _asInt(payload['height']);
          final surface = _lastScreenSurface;
          if (width != null && height != null && surface != null) {
            _lastScreenSurface = VideoSurface(
              handle: surface.handle,
              kind: surface.kind,
              width: width,
              height: height,
            );
            _lastScreenNativeFormat = VideoFormat(
              width: width,
              height: height,
              frameRate: _lastScreenNativeFormat?.frameRate ?? 5,
            );
            _screenSurfaceOut.add(_lastScreenSurface);
          }
        }
      case 'screenPreview':
        if (payload is Map) {
          final id = payload['id'] as String?;
          final textureId = _asInt(payload['textureId']);
          if (id != null && textureId != null) {
            _screenPreviews[id] = VideoSurface(handle: textureId);
            _screenPreviewReadyOut.add(id);
          }
        }
      case 'isolation':
        _lastIsolation = IsolationEvent(
          _isolationState(payload as String? ?? 'unknown'),
        );
        _isolationOut.add(_lastIsolation);
      case 'processor':
        if (payload == 'unavailable') {
          _processorUnavailableOut.add(null);
        }
      case 'path':
        if (payload is Map) {
          final alive = payload['alive'] == true;
          _pathOut.add(
            CoverageHint(alive: alive, reason: payload['reason'] as String?),
          );
        }
      case 'focus':
        _focusOut.add(
          payload == 'interrupted'
              ? AudioFocusState.interrupted
              : AudioFocusState.active,
        );
      case 'route':
        if (payload is Map) {
          final change = OsRouteChange(
            captureId: payload['captureId'] as String?,
            renderId: payload['renderId'] as String?,
            generation: switch (payload['generation']) {
              final int value => value,
              final num value => value.toInt(),
              _ => null,
            },
          );
          _lastObserved = PairingSnapshot(
            captureId: change.captureId ?? _lastObserved.captureId,
            renderId: change.renderId ?? _lastObserved.renderId,
          );
          _routeOut.add(change);
        }
    }
  }

  List<Endpoint> _readEndpoints(List<dynamic>? raw) {
    if (raw == null) {
      return const [];
    }
    return raw.whereType<Map>().map(_endpointFromMap).toList();
  }

  Endpoint _endpointFromMap(Map map) {
    return Endpoint(
      id: map['id'] as String,
      name: map['name'] as String,
      routeClass: _routeClass(map['routeClass'] as String?),
      isCapture: _asBool(map['isCapture']),
      pairId: map['pairId'] as String?,
      identityHints: _strings(map['identityHints']),
      capabilities: _capabilities(map['capabilities']),
      osDefault: _asBool(map['osDefault']),
    );
  }

  List<String> _strings(Object? raw) {
    if (raw is! List) {
      return const [];
    }
    return [
      for (final value in raw)
        if (value is String && value.isNotEmpty) value,
    ];
  }

  EndpointCapabilities _capabilities(Object? raw) {
    if (raw is! Map) {
      return const EndpointCapabilities();
    }
    return EndpointCapabilities(
      aec: raw['aec'] == true,
      ns: raw['ns'] == true,
      agc: raw['agc'] == true,
      formFactor: _formFactor(raw['formFactor'] as String?),
      carConnected: raw['carConnected'] == true,
    );
  }

  EndpointFormFactor _formFactor(String? name) => switch (name) {
    'headset' => EndpointFormFactor.headset,
    'speaker' => EndpointFormFactor.speaker,
    'handset' => EndpointFormFactor.handset,
    'car' => EndpointFormFactor.car,
    _ => EndpointFormFactor.unknown,
  };

  RouteClass _routeClass(String? name) => switch (name) {
    'handset' => RouteClass.handset,
    'speakerphone' => RouteClass.speakerphone,
    'bluetooth' => RouteClass.bluetooth,
    'wired' => RouteClass.wired,
    'car' => RouteClass.car,
    _ => RouteClass.speakerphone,
  };

  IsolationState _isolationState(String name) => switch (name) {
    'on' => IsolationState.on,
    'off' => IsolationState.off,
    'required' => IsolationState.required,
    'unavailable' => IsolationState.unavailable,
    _ => IsolationState.unknown,
  };

  /// Cancels channel subscriptions. Tests only.
  Future<void> dispose() async {
    await _captureSub?.cancel();
    await _eventsSub?.cancel();
    await _captureOut.close();
    await _catalogOut.close();
    await _isolationOut.close();
    await _pathOut.close();
    await _focusOut.close();
    await _routeOut.close();
    await _videoSurfaceOut.close();
    await _screenSurfaceOut.close();
    await _cameraCatalogOut.close();
  }
}

int? _asInt(Object? value) {
  return switch (value) {
    final int n => n,
    final num n => n.round(),
    final String s => int.tryParse(s),
    _ => null,
  };
}

bool _asBool(Object? value) {
  return switch (value) {
    true => true,
    1 => true,
    _ => false,
  };
}
