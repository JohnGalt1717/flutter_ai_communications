import 'dart:async';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

/// The pushed endpoint changes of the platform thread: one event per burst of
/// MMDevice notifications, a list of {kind, deviceId, flow, role, state} maps
/// (kind is added, removed, state, default or property).
typedef AudioDeviceEvents = Stream<Object?> Function();

Stream<Object?> _nativeAudioDeviceEvents() => const EventChannel(
  'flutter_ai_communications/audio_devices',
).receiveBroadcastStream();

/// Turns the plugin's native audio device events into [changes] ticks.
///
/// The native side registers `IMMNotificationClient` and posts each
/// notification to the platform thread (`audio_device_watch.cpp`); nothing here
/// polls, and no callback enters the Dart VM from another thread (a
/// `NativeCallable.isolateLocal` called by MMDevice's worker thread aborts the
/// process).
final class WasapiDeviceChangeWatch {
  /// Creates a watch over [events]; the plugin's native stream by default.
  WasapiDeviceChangeWatch({AudioDeviceEvents? events})
    : _events = events ?? _nativeAudioDeviceEvents;

  static final _log = Logger('WasapiDeviceChangeWatch');

  final AudioDeviceEvents _events;
  final StreamController<void> _changes = StreamController<void>.broadcast();
  StreamSubscription<Object?>? _subscription;

  /// One tick per OS endpoint change while the watch runs.
  Stream<void> get changes => _changes.stream;

  /// Whether the watch is listening to the OS.
  bool get isRunning => _subscription != null;

  /// Starts listening; a second call does nothing.
  void start() {
    if (_subscription != null || _changes.isClosed) {
      return;
    }
    _subscription = _events().listen(
      (_) {
        if (!_changes.isClosed) {
          _changes.add(null);
        }
      },
      onError: (Object error, StackTrace stack) {
        _log.warning('Audio device watch failed', error, stack);
      },
      // The native side ends the stream when it could not start: the watch is
      // not running then, and a later start tries again.
      onDone: () => _subscription = null,
    );
  }

  /// Stops listening (the native watch is unregistered when the last
  /// listener cancels).
  void stop() {
    final subscription = _subscription;
    _subscription = null;
    unawaited(subscription?.cancel());
  }

  /// Stops and closes [changes].
  void dispose() {
    stop();
    unawaited(_changes.close());
  }
}
