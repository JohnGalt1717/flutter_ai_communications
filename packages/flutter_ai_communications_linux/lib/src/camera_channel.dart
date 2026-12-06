import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'camera_backend.dart';

/// Whether a `/dev` inotify event should re-enumerate Camera Endpoints.
///
/// V4L2 streaming writes `/dev/video*` as MODIFY; those must not re-enter
/// `enumerateCameras` on the GTK thread while capture holds the device.
bool linuxVideoNodeCatalogChange({required String path, required int type}) {
  final name = path.split('/').last;
  if (!name.startsWith('video')) {
    return false;
  }
  return type == FileSystemEvent.create ||
      type == FileSystemEvent.delete ||
      type == FileSystemEvent.move;
}

/// MethodChannel camera graph. Audio stays on Pulse FFI.
/// Camera hotplug is `/dev/video*` inotify. EventChannel carries
/// processorUnavailable only (ADR-0017).
final class MethodChannelCameraBackend implements CameraBackend {
  /// Creates a channel backend.
  MethodChannelCameraBackend({MethodChannel? methods, EventChannel? events})
    : _methods =
          methods ?? const MethodChannel('flutter_ai_communications/methods'),
      _events =
          events ?? const EventChannel('flutter_ai_communications/events');

  final MethodChannel _methods;
  final EventChannel _events;
  final StreamController<void> _processorUnavailableOut =
      StreamController<void>.broadcast();
  StreamSubscription<dynamic>? _eventsSub;
  final StreamController<List<CameraEndpoint>> _catalogOut =
      StreamController<List<CameraEndpoint>>.broadcast();
  StreamSubscription<FileSystemEvent>? _devWatch;
  var _catalogBusy = false;
  var _catalogQueued = false;
  VideoSurface? _lastSurface;
  VideoFormat? _lastFormat;
  var _frameCount = 0;
  var _liveFrames = 0;

  @override
  VideoSurface? get lastSurface => _lastSurface;

  @override
  VideoFormat? get lastFormat => _lastFormat;

  @override
  int get frameCount => _frameCount;

  @override
  int get liveFrames => _liveFrames;

  @override
  Stream<void> get processorUnavailable {
    _ensureEvents();
    return _processorUnavailableOut.stream;
  }

  void _ensureEvents() {
    _eventsSub ??= _events.receiveBroadcastStream().listen(_onEvent);
  }

  void _onEvent(dynamic event) {
    if (event is! Map) {
      return;
    }
    if (event['type'] == 'processor' && event['payload'] == 'unavailable') {
      _processorUnavailableOut.add(null);
    }
  }

  @override
  Stream<List<CameraEndpoint>> get catalog async* {
    _ensureWatch();
    yield await enumerate();
    yield* _catalogOut.stream;
  }

  void _ensureWatch() {
    try {
      _devWatch ??= Directory('/dev').watch().listen((change) {
        if (linuxVideoNodeCatalogChange(path: change.path, type: change.type)) {
          unawaited(_emitDevCatalog());
        }
      });
    } on Object {
      // Host without a watchable /dev.
    }
  }

  Future<void> _emitDevCatalog() async {
    if (_catalogBusy) {
      _catalogQueued = true;
      return;
    }
    _catalogBusy = true;
    try {
      do {
        _catalogQueued = false;
        _catalogOut.add(await enumerate());
      } while (_catalogQueued);
    } finally {
      _catalogBusy = false;
    }
  }

  @override
  Future<List<CameraEndpoint>> enumerate() async {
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
  Future<CameraPermission> requestPermission() async {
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
  Future<NativeGraphStart> start({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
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
      return _readStart(value, videoFormat);
    } on MissingPluginException {
      _lastSurface = null;
      _lastFormat = null;
      return NativeGraphStart.unavailable;
    }
  }

  NativeGraphStart _readStart(Object? value, VideoFormat? requested) {
    if (value is Map) {
      final status = value['status'] as String? ?? 'started';
      if (status != 'started') {
        _lastSurface = null;
        _lastFormat = null;
        return status == 'failed'
            ? NativeGraphStart.failed
            : NativeGraphStart.unavailable;
      }
      final handle = _readInt(value['textureId']) ?? _readInt(value['handle']);
      final width = _readInt(value['width']);
      final height = _readInt(value['height']);
      _lastSurface = handle == null
          ? null
          : VideoSurface(handle: handle, width: width, height: height);
      final frameRate = _readInt(value['frameRate']);
      _lastFormat = width != null && height != null
          ? VideoFormat(
              width: width,
              height: height,
              frameRate: frameRate ?? 30,
            )
          : requested ?? VideoFormat.defaultFormat;
      return NativeGraphStart.started;
    }
    _lastSurface = null;
    _lastFormat = null;
    return NativeGraphStart.unavailable;
  }

  /// Debug builds only: `kDebugMode` is a compile-time constant, so a release
  /// or profile AOT build drops this method and its channel names.
  @override
  Future<NativeGraphStart> startInjected({
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async {
    if (!kDebugMode) {
      return NativeGraphStart.unavailable;
    }
    try {
      final value = await _methods
          .invokeMethod<Object?>('startInjectedCameraNative', {
            'width': format.width,
            'height': format.height,
            'frameRate': format.frameRate,
            'enabled': enabled,
            'muted': muted,
          });
      return _readStart(value, format);
    } on MissingPluginException {
      _lastSurface = null;
      _lastFormat = null;
      return NativeGraphStart.unavailable;
    }
  }

  @override
  Future<bool> pushInjectedFrame(Uint8List rgba, int width, int height) async {
    if (!kDebugMode) {
      return false;
    }
    try {
      return await _methods.invokeMethod<bool>('pushInjectedFrameNative', {
            'kind': 'camera',
            'width': width,
            'height': height,
            'rgba': rgba,
          }) ==
          true;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> stop() async {
    _lastSurface = null;
    _lastFormat = null;
    try {
      await _methods.invokeMethod<void>('stopCameraNative');
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> select(String cameraId) async {
    try {
      await _methods.invokeMethod<void>('selectCameraNative', {
        'cameraId': cameraId,
      });
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    try {
      await _methods.invokeMethod<void>('setCameraEnabledNative', {
        'enabled': enabled,
      });
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setMuted(bool muted) async {
    try {
      await _methods.invokeMethod<void>('setMuteVideoNative', {'muted': muted});
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<NativeProcessorResult> setVideoProcessor(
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
  Future<StillFrame?> captureStill() async {
    try {
      return StillFrame.fromChannel(
        await _methods.invokeMethod<Object?>('captureStillNative'),
      );
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> pollStats() async {
    try {
      final value = await _methods.invokeMethod<Object?>('cameraGraphStats');
      if (value is Map) {
        _frameCount = _readInt(value['frameCount']) ?? 0;
        _liveFrames = _readInt(value['liveFrames']) ?? 0;
      }
    } on MissingPluginException {
      _frameCount = 0;
      _liveFrames = 0;
    }
  }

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
                    width: _readInt(mode['width']) ?? 0,
                    height: _readInt(mode['height']) ?? 0,
                    frameRate: _readInt(mode['frameRate']) ?? 30,
                  ),
            ],
          ),
    ];
  }

  int? _readInt(Object? value) => switch (value) {
    int n => n,
    num n => n.toInt(),
    _ => null,
  };
}
