import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

/// Why an injection was or was not accepted. Expected failures are values.
enum FacInjectOutcome {
  /// The PCM is queued behind the Capture stream.
  accepted,

  /// No Session is reading this source, so there is no capture Format yet.
  noSession,

  /// The Session capture Format or the injected Format is not one this source
  /// converts (mono PCM16, G.711 and the supported rates only).
  unsupportedFormat,

  /// No bytes, or a byte count that is not whole PCM16 samples.
  malformed,

  /// The queue cannot take the whole clip. Nothing was queued.
  queueFull,
}

/// The result of one [InjectedCaptureSource.inject].
final class FacInjectResult {
  /// Creates a result.
  const FacInjectResult(this.outcome, {this.queued = Duration.zero});

  /// What happened.
  final FacInjectOutcome outcome;

  /// Audio still queued after this call, silence excluded.
  final Duration queued;

  /// Whether the clip was queued.
  bool get accepted => outcome == FacInjectOutcome.accepted;
}

/// The Injected capture source (ADR-0035): a debug-only [CaptureSource] whose
/// frames are PCM pushed with [inject], and silence at the Session capture
/// Format on every frame tick when nothing is queued.
///
/// The Session reads it through the one platform seam, so Mute, the Sound
/// floor, Barge-in and the Capture stream stay the Session's. Frames that
/// reach a paused Session are dropped, as a stopped OS microphone would.
final class InjectedCaptureSource implements CaptureSource {
  /// Creates a source that ticks every [frameDuration] and holds at most
  /// [maxQueued] of injected audio.
  InjectedCaptureSource({
    Duration frameDuration = const Duration(milliseconds: 20),
    Duration maxQueued = const Duration(seconds: 120),
    Logger? logger,
    @visibleForTesting Timer Function(Duration, void Function(Timer))? periodic,
  }) : _periodic = periodic ?? Timer.periodic,
       frameDuration = _clamp(
         frameDuration,
         const Duration(milliseconds: 5),
         const Duration(milliseconds: 100),
       ),
       maxQueued = _clamp(
         maxQueued,
         const Duration(seconds: 1),
         const Duration(seconds: 120),
       ),
       _logger = logger ?? Logger('fac.debug');

  static Duration _clamp(Duration value, Duration low, Duration high) =>
      value < low
      ? low
      : value > high
      ? high
      : value;

  /// Time one frame covers, 5 to 100 ms. A real microphone delivers 10 to 20 ms frames, and
  /// this source never leaves a longer gap while a Session reads it.
  final Duration frameDuration;

  /// The most injected audio the queue holds, one to 120 seconds.
  final Duration maxQueued;

  final Logger _logger;

  /// The frame clock. A test passes one it fires by hand.
  final Timer Function(Duration, void Function(Timer)) _periodic;
  final ListQueue<Uint8List> _frames = ListQueue<Uint8List>();

  StreamController<Uint8List>? _controller;
  Timer? _timer;
  AudioFormat? _edge;
  Uint8List _silence = Uint8List(0);
  int _frameBytes = 0;
  int _clips = 0;

  @override
  bool get framesAreNative => false;

  /// The capture Format of the Session reading this source, if one is.
  AudioFormat? get edge => isActive ? _edge : null;

  /// Whether a Session is reading frames now.
  bool get isActive => _controller?.hasListener ?? false;

  /// Injected audio still queued.
  Duration get queued => frameDuration * _frames.length;

  /// Clips accepted since this source was built.
  int get clips => _clips;

  @override
  Stream<Uint8List> frames(AudioFormat edge) {
    _closeController();
    if (!_supports(edge)) {
      _logger.warning('capture Format not supported by the injected source');
      _edge = null;
      return const Stream<Uint8List>.empty();
    }
    _edge = edge;
    _frames.clear();
    _frameBytes = _bytesPerFrame(edge);
    _silence = AudioTranscoder().transcode(
      Uint8List(_samplesPerFrame(edge) * 2),
      AudioFormat.pcm16le(sampleRate: _pcmRate(edge)),
      edge,
      end: true,
    );
    late final StreamController<Uint8List> controller;
    controller = StreamController<Uint8List>(
      onListen: () {
        _timer = _periodic(frameDuration, (_) => _tick(controller));
      },
      onCancel: () {
        if (identical(_controller, controller)) {
          _timer?.cancel();
          _timer = null;
          _controller = null;
        }
      },
    );
    _controller = controller;
    return controller.stream;
  }

  /// Queues [pcm], mono PCM16 little-endian in [format] (at the Session
  /// capture sample rate when null), to play out as capture frames. The whole
  /// clip is queued or none of it.
  FacInjectResult inject(Uint8List pcm, {AudioFormat? format}) {
    final edge = _edge;
    if (!isActive || edge == null) {
      return const FacInjectResult(FacInjectOutcome.noSession);
    }
    final source = format ?? _pcm16Of(edge);
    if (!_isPcm16(source) || !source.isSupported) {
      return FacInjectResult(
        FacInjectOutcome.unsupportedFormat,
        queued: queued,
      );
    }
    if (pcm.isEmpty || pcm.length.isOdd) {
      return FacInjectResult(FacInjectOutcome.malformed, queued: queued);
    }
    final Uint8List converted;
    try {
      converted = AudioTranscoder().transcode(pcm, source, edge, end: true);
    } on Object catch (error, stack) {
      _logger.warning('inject conversion failed', error, stack);
      return FacInjectResult(
        FacInjectOutcome.unsupportedFormat,
        queued: queued,
      );
    }
    final count = (converted.length + _frameBytes - 1) ~/ _frameBytes;
    final room = maxQueued.inMicroseconds ~/ frameDuration.inMicroseconds;
    if (count == 0) {
      return FacInjectResult(FacInjectOutcome.malformed, queued: queued);
    }
    if (_frames.length + count > room) {
      return FacInjectResult(FacInjectOutcome.queueFull, queued: queued);
    }
    for (var offset = 0; offset < converted.length; offset += _frameBytes) {
      final length = converted.length - offset < _frameBytes
          ? converted.length - offset
          : _frameBytes;
      // The last frame is padded with silence to a whole frame.
      final frame = Uint8List.fromList(_silence)
        ..setRange(0, length, converted, offset);
      _frames.add(frame);
    }
    _clips++;
    _logger.fine(
      'injected ${converted.length} bytes, '
      'queued ${queued.inMilliseconds} ms',
    );
    return FacInjectResult(FacInjectOutcome.accepted, queued: queued);
  }

  /// Drops every queued frame. Silence continues.
  void clear() => _frames.clear();

  /// Stops the frame clock and drops the queue. Idempotent.
  void dispose() {
    _closeController();
    _frames.clear();
    _edge = null;
  }

  void _tick(StreamController<Uint8List> controller) {
    if (controller.isClosed || !controller.hasListener) {
      return;
    }
    controller.add(
      _frames.isEmpty ? Uint8List.fromList(_silence) : _frames.removeFirst(),
    );
  }

  void _closeController() {
    _timer?.cancel();
    _timer = null;
    final controller = _controller;
    _controller = null;
    if (controller != null && !controller.isClosed) {
      unawaited(controller.close());
    }
  }

  static bool _supports(AudioFormat edge) =>
      edge.isSupported && edge.encoding != AudioEncoding.opus;

  static bool _isPcm16(AudioFormat format) =>
      format.encoding == AudioEncoding.pcm16le && format.channels == 1;

  static AudioFormat _pcm16Of(AudioFormat edge) =>
      _isPcm16(edge) ? edge : AudioFormat.pcm16le(sampleRate: edge.sampleRate);

  static int _pcmRate(AudioFormat edge) => _pcm16Of(edge).sampleRate;

  int _samplesPerFrame(AudioFormat edge) =>
      edge.sampleRate * frameDuration.inMicroseconds ~/ 1000000;

  int _bytesPerFrame(AudioFormat edge) =>
      _samplesPerFrame(edge) * (_isPcm16(edge) ? 2 : 1);
}
