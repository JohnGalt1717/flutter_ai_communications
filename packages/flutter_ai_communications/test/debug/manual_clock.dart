import 'dart:async';

/// A frame clock and a wall clock a test moves by hand, so a real-time tick
/// never lands between two assertions.
final class ManualClock {
  /// The time the rate limiter sees.
  Duration now = Duration.zero;

  final List<_ManualTimer> _timers = [];

  /// The `periodic` of an `InjectedCaptureSource`: a timer that fires only
  /// when [tick] says so.
  Timer periodic(Duration period, void Function(Timer) callback) {
    final timer = _ManualTimer(callback);
    _timers.add(timer);
    return timer;
  }

  /// Fires every live frame timer [frames] times.
  void tick([int frames = 1]) {
    for (var i = 0; i < frames; i++) {
      for (final timer in List.of(_timers)) {
        timer.fire();
      }
    }
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this._callback);

  final void Function(Timer) _callback;
  var _active = true;
  var _ticks = 0;

  void fire() {
    if (_active) {
      _ticks++;
      _callback(this);
    }
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => _ticks;
}
