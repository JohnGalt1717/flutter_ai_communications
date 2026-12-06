import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// Native camera graph used by the Linux adapter.
abstract class CameraBackend {
  /// Snapshot of Camera Endpoints.
  Future<List<CameraEndpoint>> enumerate();

  /// Live Camera Endpoint catalog. Defaults to a single snapshot.
  Stream<List<CameraEndpoint>> get catalog async* {
    yield await enumerate();
  }

  /// Device-node or portal access. Must not leave a graph running.
  Future<CameraPermission> requestPermission();

  /// Starts the Production video path. Missing camera is [NativeGraphStart.unavailable].
  Future<NativeGraphStart> start({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  });

  /// Tears down capture. Does not end the Session.
  Future<void> stop();

  /// Ephemeral camera pick. Must not persist Camera preference.
  Future<void> select(String cameraId);

  /// Camera-off when [enabled] is false; hardware may stop.
  Future<void> setEnabled(bool enabled);

  /// Mute-video substitutes black frames; the graph stays up.
  Future<void> setMuted(bool muted);

  /// Applies a Video processor on the live Production video path.
  Future<NativeProcessorResult> setVideoProcessor(VideoProcessor processor);

  /// Runtime segmentation failure after a successful apply (ADR-0017).
  Stream<void> get processorUnavailable => const Stream.empty();

  /// Last Video surface from camera start, if any.
  VideoSurface? get lastSurface;

  /// Negotiated Native Video Format from the last camera start.
  VideoFormat? get lastFormat;

  /// Native captured frames since the last camera start.
  int get frameCount;

  /// Frames that contained non-black pixels.
  int get liveFrames;

  /// Refreshes [frameCount] and [liveFrames] from native.
  Future<void> pollStats();

  /// One JPEG/PNG grab of the camera Production path. Null when not feeding.
  Future<StillFrame?> captureStill() async => null;

  /// Starts the Production video path with no camera behind it (ADR-0035). Only
  /// a debug build of the native graph takes it; the default is unavailable.
  Future<NativeGraphStart> startInjected({
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async => NativeGraphStart.unavailable;

  /// Hands one RGBA frame to the injected path. False when it is not running.
  Future<bool> pushInjectedFrame(Uint8List rgba, int width, int height) async =>
      false;
}
