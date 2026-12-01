import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ai_communications_windows/src/wasapi_device_events.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WasapiDeviceChangeWatch', () {
    test(
      'a pushed event is one tick, and a second start listens once',
      () async {
        final source = StreamController<Object?>.broadcast();
        final watch = WasapiDeviceChangeWatch(events: () => source.stream);
        addTearDown(watch.dispose);
        var ticks = 0;
        watch.changes.listen((_) => ticks++);

        watch
          ..start()
          ..start();
        expect(watch.isRunning, isTrue);
        source.add({'kind': 'default'});
        source.add({'kind': 'added'});
        await Future<void>.delayed(Duration.zero);

        expect(ticks, 2);
        expect(source.hasListener, isTrue);
      },
    );

    test('stop cancels the listener: no event after it is a tick', () async {
      final source = StreamController<Object?>.broadcast();
      final watch = WasapiDeviceChangeWatch(events: () => source.stream);
      addTearDown(watch.dispose);
      var ticks = 0;
      watch.changes.listen((_) => ticks++);

      watch.start();
      watch.stop();
      source.add({'kind': 'removed'});
      await Future<void>.delayed(Duration.zero);

      expect(ticks, 0);
      expect(watch.isRunning, isFalse);
      expect(source.hasListener, isFalse);

      // It can start again.
      watch.start();
      source.add({'kind': 'state'});
      await Future<void>.delayed(Duration.zero);
      expect(ticks, 1);
    });

    test('nothing polls: ten minutes without an event are no tick', () {
      fakeAsync((async) {
        final source = StreamController<Object?>.broadcast();
        final watch = WasapiDeviceChangeWatch(events: () => source.stream);
        var ticks = 0;
        watch.changes.listen((_) => ticks++);
        watch.start();

        async.elapse(const Duration(minutes: 10));
        expect(ticks, 0);

        source.add({'kind': 'property'});
        async.flushMicrotasks();
        expect(ticks, 1);
        watch.dispose();
      });
    });

    test(
      'an error from the native side is logged and the watch goes on',
      () async {
        final records = _captureLogs();
        final source = StreamController<Object?>.broadcast();
        final watch = WasapiDeviceChangeWatch(events: () => source.stream);
        addTearDown(watch.dispose);
        var ticks = 0;
        watch.changes.listen((_) => ticks++);
        watch.start();

        source.addError(StateError('the watch failed'));
        source.add({'kind': 'default'});
        await Future<void>.delayed(Duration.zero);

        expect(ticks, 1);
        expect(watch.isRunning, isTrue);
        expect(
          records.where(
            (r) =>
                r.level == Level.WARNING &&
                r.message == 'Audio device watch failed' &&
                r.error is StateError,
          ),
          hasLength(1),
        );
      },
    );

    test('a native start that fails is logged, and the watch is not running '
        'and can start again', () async {
      final records = _captureLogs();
      const channel = EventChannel('flutter_ai_communications/audio_devices');
      var listens = 0;
      var fail = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            channel,
            MockStreamHandler.inline(
              onListen: (arguments, events) {
                listens++;
                if (fail) {
                  // What the plugin does when MMDevice registration fails.
                  events.error(
                    code: 'audio_device_watch_failed',
                    message: 'The audio device watch could not start.',
                  );
                  events.endOfStream();
                }
              },
            ),
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockStreamHandler(channel, null),
      );
      final watch = WasapiDeviceChangeWatch();
      addTearDown(watch.dispose);
      var ticks = 0;
      watch.changes.listen((_) => ticks++);

      watch.start();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(listens, 1);
      expect(watch.isRunning, isFalse);
      expect(
        records.where(
          (r) =>
              r.level == Level.WARNING &&
              r.message == 'Audio device watch failed' &&
              r.error is PlatformException &&
              (r.error! as PlatformException).code ==
                  'audio_device_watch_failed',
        ),
        hasLength(1),
      );

      // A later start listens again, and the native side works this time.
      fail = false;
      watch.start();
      await Future<void>.delayed(Duration.zero);
      expect(listens, 2);
      expect(watch.isRunning, isTrue);
      expect(ticks, 0);
    });

    test('dispose closes the ticks and ignores a later start', () async {
      final source = StreamController<Object?>.broadcast();
      final watch = WasapiDeviceChangeWatch(events: () => source.stream);
      final done = Completer<void>();
      watch.changes.listen((_) {}, onDone: done.complete);

      watch.start();
      watch.dispose();
      await done.future;
      watch.start();

      expect(watch.isRunning, isFalse);
      expect(source.hasListener, isFalse);
    });

    test(
      'the default source is the plugin channel; cancel reaches native',
      () async {
        const channel = EventChannel('flutter_ai_communications/audio_devices');
        var listening = false;
        MockStreamHandlerEventSink? sink;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockStreamHandler(
              channel,
              MockStreamHandler.inline(
                onListen: (arguments, events) {
                  listening = true;
                  sink = events;
                },
                onCancel: (arguments) => listening = false,
              ),
            );
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockStreamHandler(channel, null),
        );
        final watch = WasapiDeviceChangeWatch();
        addTearDown(watch.dispose);
        var ticks = 0;
        watch.changes.listen((_) => ticks++);

        watch.start();
        await Future<void>.delayed(Duration.zero);
        expect(listening, isTrue);
        // One burst: a default change is a notification per role, plus churn.
        sink!.success([
          {
            'kind': 'default',
            'deviceId': '{0.0.0.00000000}.{x}',
            'flow': 0,
            'role': 0,
            'state': 0,
          },
          {
            'kind': 'default',
            'deviceId': '{0.0.0.00000000}.{x}',
            'flow': 0,
            'role': 1,
            'state': 0,
          },
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(ticks, 1);

        watch.stop();
        await Future<void>.delayed(Duration.zero);
        expect(listening, isFalse);
      },
    );
  });
}

/// The records the code under test logs, from now until the test ends.
List<LogRecord> _captureLogs() {
  final previous = Logger.root.level;
  Logger.root.level = Level.ALL;
  final records = <LogRecord>[];
  final subscription = Logger.root.onRecord.listen(records.add);
  addTearDown(() {
    unawaited(subscription.cancel());
    Logger.root.level = previous;
  });
  return records;
}
