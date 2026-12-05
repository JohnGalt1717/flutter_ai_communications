import 'dart:typed_data';

import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'flutter_ai_communications_platform.dart';

/// Where the frames behind the one Capture stream come from (ADR-0035).
///
/// The Session subscribes to its platform adapter's capture source once, when
/// it is built, and owns everything after that: conversion to the capture
/// Format, Mute as silence, the Sound floor, Barge-in, the Echo path and the
/// broadcast Capture stream. A source supplies bytes and nothing else, so
/// Transport, visualizer and VOD still see the same bytes (ADR-0003).
///
/// The default is [OsCaptureSource]. A source never replaces a live Session or
/// its streams (ADR-0004): the adapter's source is read when a Session starts.
abstract interface class CaptureSource {
  /// Whether [frames] are in the platform's Native Format and go through the
  /// Session's Conversion path (the OS capture), or already in the Session
  /// capture Format and skip it.
  bool get framesAreNative;

  /// The frames for one Session. [edge] is that Session's capture Format.
  Stream<Uint8List> frames(AudioFormat edge);
}

/// The default [CaptureSource]: the platform adapter's own native capture.
final class OsCaptureSource implements CaptureSource {
  /// Reads [platform]'s `nativeCapture`.
  const OsCaptureSource(this._platform);

  final FlutterAiCommunicationsPlatform _platform;

  @override
  bool get framesAreNative => true;

  @override
  Stream<Uint8List> frames(AudioFormat edge) => _platform.nativeCapture;
}
