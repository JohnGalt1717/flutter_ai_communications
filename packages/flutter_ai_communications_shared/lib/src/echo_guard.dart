/// Whether the native graph cancels the Session's own render out of capture.
enum EchoPath {
  /// The platform does not say. The Session adds no echo policy.
  unreported,

  /// Native echo cancellation is active on the route.
  cancelled,

  /// Capture can hear render and nothing cancels it.
  open;

  /// Parses the wire name a native graph reports. `null` is [unreported].
  ///
  /// Any other name is a contract break and throws a [FormatException].
  static EchoPath fromWire(Object? raw) => switch (raw) {
    null => unreported,
    'cancelled' => cancelled,
    'open' => open,
    _ => throw FormatException('Unknown echoPath', raw),
  };
}

/// Render gate: half-duplex protection on an open [EchoPath].
///
/// While the Session renders, plus [tail], capture is silence and local
/// Barge-in is not detected. A path that is not open is never gated.
final class EchoGuard {
  /// Creates a guard. [enabled] is the Session's Noise cancelling option.
  EchoGuard({
    this.enabled = true,
    this.tail = defaultTail,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Room and device buffer time that outlasts the last rendered sample.
  static const Duration defaultTail = Duration(milliseconds: 500);

  /// Whether the Session asked for Noise cancelling.
  final bool enabled;

  /// How long capture stays silent after the last rendered sample.
  final Duration tail;

  final DateTime Function() _clock;
  DateTime? _renderedAt;

  /// Echo path from the last native start, reset, or Endpoint apply.
  EchoPath path = EchoPath.unreported;

  /// Whether the Render gate applies on this route.
  bool get isActive => enabled && path == EchoPath.open;

  /// Local Barge-in is allowed only when the Echo path is not open.
  bool get allowsLocalBargeIn => !isActive;

  /// Stamps that the Session just rendered or flushed audio.
  void markRendering() {
    _renderedAt = _clock();
  }

  /// Whether capture is silence right now.
  ///
  /// [remaining] is the playback queue left to render. A queue that is not
  /// empty gates; an empty queue gates until [tail] after the last stamp.
  bool isGating(Duration remaining) {
    if (!isActive) {
      return false;
    }
    final now = _clock();
    if (remaining > Duration.zero) {
      _renderedAt = now;
      return true;
    }
    final at = _renderedAt;
    return at != null && now.difference(at) < tail;
  }
}
