import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'fac_endpoint_override.dart';
import 'video_frames.dart' show hardMaxFrameHeight, hardMaxFrameWidth;

/// What a host may configure on the Debug harness (ADR-0035).
///
/// Nothing here can turn the harness on. It runs only in a debug build
/// (`kDebugMode`) where the host calls install; [enabled] can only narrow that.
final class FacDebugOptions {
  /// Creates options.
  const FacDebugOptions({
    this.enabled = true,
    this.injectDirectory,
    this.captureName,
    this.renderName,
    this.cameraName,
    this.screenName,
    this.cameraFormat = defaultCameraFormat,
    this.screenFormat = defaultScreenFormat,
    this.override,
    this.lockOverride = false,
    this.tapRealSessions = false,
    this.maxInlineBytes = defaultMaxInlineBytes,
    this.maxFileBytes = defaultMaxFileBytes,
    this.maxQueued = const Duration(seconds: 120),
    this.frameDuration = const Duration(milliseconds: 20),
    this.playbackCapacity = defaultPlaybackCapacity,
    this.maxPlaybackBytes = defaultMaxPlaybackBytes,
    this.maxCallsPerSecond = 20,
  });

  /// Inline `data` default limit, decoded bytes.
  static const defaultMaxInlineBytes = 256 * 1024;

  /// File default limit, bytes.
  static const defaultMaxFileBytes = 8 * 1024 * 1024;

  /// Playback tap default record size, bytes.
  static const defaultPlaybackCapacity = 8 * 1024 * 1024;

  /// `ext.fac.playback` default bytes per call.
  static const defaultMaxPlaybackBytes = 256 * 1024;

  /// Shortest frame an option can ask for.
  static const minFrameDuration = Duration(milliseconds: 5);

  /// Longest frame an option can ask for.
  static const maxFrameDuration = Duration(milliseconds: 100);

  /// Ceiling no option can raise: queued injected audio.
  static const hardMaxQueued = Duration(seconds: 120);

  /// Ceiling no option can raise: calls per second.
  static const hardMaxCallsPerSecond = 100;

  /// Ceiling no option can raise: decoded inline bytes.
  static const hardMaxInlineBytes = 1024 * 1024;

  /// Ceiling no option can raise: file bytes.
  static const hardMaxFileBytes = 32 * 1024 * 1024;

  /// Ceiling no option can raise: the Playback tap record.
  static const hardPlaybackCapacity = 64 * 1024 * 1024;

  /// Ceiling no option can raise: bytes per `ext.fac.playback` call.
  static const hardMaxPlaybackBytes = 1024 * 1024;

  /// Size and rate of the injected camera path when the Session asks for none
  /// the harness can serve: 640×360 at 10 fps. Frames are small by design.
  static const defaultCameraFormat = VideoFormat(
    width: 640,
    height: 360,
    frameRate: 10,
  );

  /// Size and rate of the injected screen path: 960×540 at 5 fps.
  static const defaultScreenFormat = VideoFormat(
    width: 960,
    height: 540,
    frameRate: 5,
  );

  /// A host-side switch that can only turn the harness off in a debug build.
  /// False registers nothing. True never enables a non-debug build.
  final bool enabled;

  /// The one directory `ext.fac.inject` may read named files from. Null turns
  /// file injection off. Only a bare file name is accepted, never a path.
  final String? injectDirectory;

  /// Display name of the injected microphone Endpoint. The library holds no
  /// display text (ADR-0005), so null shows its id.
  final String? captureName;

  /// Display name of the silent output Endpoint, or null for its id.
  final String? renderName;

  /// Display name of the injected camera in the Camera catalog, or null for
  /// its id (ADR-0005: the library holds no display text).
  final String? cameraName;

  /// Display name of the injected screen in the Screen source catalog, or null
  /// for its id.
  final String? screenName;

  /// The injected camera path's size and rate when the Session asks for none.
  /// Held to the hard frame limits and to 1 up to 30 fps.
  final VideoFormat cameraFormat;

  /// The injected screen path's size and rate. Held to the hard frame limits
  /// and to 1 up to 30 fps.
  final VideoFormat screenFormat;

  /// The Endpoint override in force from install on, or null for none.
  final FacEndpointOverride? override;

  /// Whether `ext.fac.override` may change [override]. True refuses every
  /// change with `locked`, so a host that starts virtual-only keeps it.
  final bool lockOverride;

  /// Whether the Playback tap also records a Session on real devices. Off by
  /// default: only a Session on the injected Endpoints is recorded.
  final bool tapRealSessions;

  /// Largest decoded inline `data` payload. Clamped to [hardMaxInlineBytes].
  final int maxInlineBytes;

  /// Largest file read. Clamped to [hardMaxFileBytes].
  final int maxFileBytes;

  /// The most injected audio the source queues. Clamped to one second up to
  /// [hardMaxQueued].
  final Duration maxQueued;

  /// Time one capture frame covers. Clamped to [minFrameDuration] up to
  /// [maxFrameDuration].
  final Duration frameDuration;

  /// Bytes the Playback tap keeps. Clamped to [hardPlaybackCapacity].
  final int playbackCapacity;

  /// Most bytes one `ext.fac.playback` call returns. Clamped to
  /// [hardMaxPlaybackBytes].
  final int maxPlaybackBytes;

  /// Most calls per second across every `ext.fac.*` extension, held to 1 up to
  /// [hardMaxCallsPerSecond]. Excess calls are refused with `rateLimited`.
  final int maxCallsPerSecond;

  /// [frameDuration] inside [minFrameDuration] and [maxFrameDuration].
  Duration get effectiveFrameDuration => frameDuration < minFrameDuration
      ? minFrameDuration
      : frameDuration > maxFrameDuration
      ? maxFrameDuration
      : frameDuration;

  /// [maxQueued] inside one second and [hardMaxQueued].
  Duration get effectiveMaxQueued => maxQueued < const Duration(seconds: 1)
      ? const Duration(seconds: 1)
      : maxQueued > hardMaxQueued
      ? hardMaxQueued
      : maxQueued;

  /// [cameraFormat] held to the hard frame limits and the frame-rate range.
  VideoFormat get effectiveCameraFormat => _held(cameraFormat);

  /// [screenFormat] held to the hard frame limits and the frame-rate range.
  VideoFormat get effectiveScreenFormat => _held(screenFormat);

  static VideoFormat _held(VideoFormat format) => VideoFormat(
    width: format.width.clamp(1, hardMaxFrameWidth),
    height: format.height.clamp(1, hardMaxFrameHeight),
    frameRate: format.frameRate.clamp(1, 30),
  );

  /// [maxCallsPerSecond] inside 1 and [hardMaxCallsPerSecond].
  int get effectiveMaxCallsPerSecond =>
      maxCallsPerSecond.clamp(1, hardMaxCallsPerSecond);
}
