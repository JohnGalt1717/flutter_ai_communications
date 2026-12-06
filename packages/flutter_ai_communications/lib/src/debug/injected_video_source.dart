import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

import 'video_frames.dart';

/// Why an injected video frame was or was not accepted. Expected failures are
/// values.
enum FacVideoInjectOutcome {
  /// The frame is held and shows from the next tick.
  accepted,

  /// Zero or negative size, or bytes that are not `width * height * 4`.
  malformed,

  /// The frame is wider or taller than the hard limits.
  tooLarge,

  /// The adapter has no injected path of this kind.
  unsupported,
}

/// The result of one [InjectedVideoSource.setRgba].
final class FacVideoInjectResult {
  /// Creates a result.
  const FacVideoInjectResult(this.outcome, {this.width = 0, this.height = 0});

  /// What happened.
  final FacVideoInjectOutcome outcome;

  /// Pixel width of the held frame, when accepted.
  final int width;

  /// Pixel height of the held frame, when accepted.
  final int height;

  /// Whether the frame is held.
  bool get accepted => outcome == FacVideoInjectOutcome.accepted;
}

/// Hands one frame to the native path: the platform adapter's
/// `pushInjectedVideoFrameNative`. Returns whether the path took it.
typedef FacVideoPush =
    Future<bool> Function(Uint8List rgba, int width, int height);

/// The Injected camera source or the Injected screen source (ADR-0035): a
/// debug-only frame source for one native Production video path.
///
/// It holds one frame (a test pattern that carries a frame counter until
/// [setRgba] replaces it) and, while
/// its path runs, pushes that frame at the path's frame rate, scaled to the
/// path's size. The native path then runs it through the same Video
/// processor, Video surface and consumers as a device frame, so a Video sink
/// or a Transport plugin cannot tell it from a camera or a screen. The source
/// never opens a device: it has no way to.
final class InjectedVideoSource {
  /// Creates a source for [kind].
  InjectedVideoSource({
    required this.kind,
    Logger? logger,
    @visibleForTesting Timer Function(Duration, void Function(Timer))? periodic,
  }) : _logger = logger ?? Logger('fac.debug'),
       _periodic = periodic ?? Timer.periodic;

  /// Slowest frame rate a path runs at.
  static const minFrameRate = 1;

  /// Fastest frame rate a path runs at, whatever an option asks for.
  static const maxFrameRate = 30;

  /// Which Production video path this feeds.
  final InjectedVideoKind kind;

  final Logger _logger;
  final Timer Function(Duration, void Function(Timer)) _periodic;

  Uint8List? _frame;
  int _frameWidth = 0;
  int _frameHeight = 0;
  int _version = 0;

  Timer? _timer;
  FacVideoPush? _push;
  VideoFormat? _path;
  Uint8List? _scaled;
  int _scaledVersion = -1;
  var _inFlight = false;
  var _counter = 0;
  var _pushed = 0;
  var _dropped = 0;
  var _frames = 0;

  /// Whether a path is running and this source is feeding it.
  bool get isActive => _timer != null;

  /// The size and rate of the running path, or null.
  VideoFormat? get path => isActive ? _path : null;

  /// Frames the native path took since this source was built.
  int get framesPushed => _pushed;

  /// Ticks skipped because the last push was still in flight, or refused.
  int get framesDropped => _dropped;

  /// Frames accepted by [setRgba] since this source was built.
  int get framesSet => _frames;

  /// Size of the frame held, or null while the test pattern shows.
  ({int width, int height})? get heldSize =>
      _frame == null ? null : (width: _frameWidth, height: _frameHeight);

  /// Holds [rgba], `width * height * 4` bytes, as the frame to show. Nothing
  /// is copied through the path until a tick, and a frame of another size
  /// than the path is scaled to it.
  FacVideoInjectResult setRgba(
    Uint8List rgba, {
    required int width,
    required int height,
  }) {
    if (width < 1 || height < 1 || rgba.length != width * height * 4) {
      return const FacVideoInjectResult(FacVideoInjectOutcome.malformed);
    }
    if (width > hardMaxFrameWidth || height > hardMaxFrameHeight) {
      return const FacVideoInjectResult(FacVideoInjectOutcome.tooLarge);
    }
    _frame = Uint8List.fromList(rgba);
    _frameWidth = width;
    _frameHeight = height;
    _version++;
    _frames++;
    _logger.fine('${kind.name} frame held ${width}x$height');
    return FacVideoInjectResult(
      FacVideoInjectOutcome.accepted,
      width: width,
      height: height,
    );
  }

  /// Goes back to the test pattern.
  void clearFrame() {
    _frame = null;
    _version++;
  }

  /// Starts feeding a path of [path] (size and rate) through [push]. The first
  /// frame goes at once, so the Video surface is never black until a tick.
  void start(VideoFormat path, FacVideoPush push) {
    stop();
    final rate = path.frameRate.clamp(minFrameRate, maxFrameRate);
    _path = path;
    _push = push;
    _scaledVersion = -1;
    _counter = 0;
    _timer = _periodic(
      Duration(microseconds: Duration.microsecondsPerSecond ~/ rate),
      (_) => unawaited(_tick()),
    );
    unawaited(_tick());
  }

  /// Stops feeding. Idempotent.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _push = null;
    _path = null;
    _scaled = null;
    _scaledVersion = -1;
  }

  /// Stops and drops the held frame.
  void dispose() {
    stop();
    _frame = null;
  }

  Future<void> _tick() async {
    final push = _push;
    final path = _path;
    if (push == null || path == null) {
      return;
    }
    if (_inFlight) {
      _dropped++;
      return;
    }
    _inFlight = true;
    try {
      final frame = _frame;
      if (frame == null) {
        // The generated pattern carries a frame counter, so it is new every
        // tick; the counter wraps at 16 bits.
        _scaled = facTestPatternRgba(
          path.width,
          path.height,
          counter: _counter,
        );
        _counter = (_counter + 1) & 0xFFFF;
      } else if (_scaledVersion != _version || _scaled == null) {
        _scaled = facScaleRgba(
          frame,
          _frameWidth,
          _frameHeight,
          path.width,
          path.height,
        );
        _scaledVersion = _version;
      }
      final took = await push(_scaled!, path.width, path.height);
      if (took) {
        _pushed++;
      } else {
        _dropped++;
      }
    } on Object catch (error, stack) {
      _dropped++;
      _logger.warning('${kind.name} frame push failed', error, stack);
    } finally {
      _inFlight = false;
    }
  }
}
