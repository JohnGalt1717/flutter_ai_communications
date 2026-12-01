import 'dart:async';
import 'dart:io';

import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Windows, real host: an OS endpoint change reaches the catalog stream by a
/// push (the plugin's native IMMNotificationClient watch), and the app survives
/// it. Not a CI test: it needs someone to change the default playback device
/// while it waits (`.agents/workflows/windows-audio-device-watch.md`).
///
/// Set `FAC_DEVICE_WATCH_LOG` to a file path to run it. It writes `WATCH READY`
/// once the seed catalog arrived, then one line per push, and waits for the file
/// `FAC_DEVICE_WATCH_DONE` (default: the log path plus `.done`) to exist.
/// `FAC_DEVICE_WATCH_MIN_PUSHES` (default 2) is how many pushes after the seed
/// must have arrived. `FAC_DEVICE_WATCH_CYCLES` runs the start/stop test instead.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final logPath = Platform.environment['FAC_DEVICE_WATCH_LOG'];
  final cycles = int.tryParse(
    Platform.environment['FAC_DEVICE_WATCH_CYCLES'] ?? '',
  );

  testWidgets('a default or endpoint change is pushed to the catalog stream', (
    tester,
  ) async {
    final log = File(logPath!);
    void say(String line) => log.writeAsStringSync(
      '${DateTime.now().toIso8601String()} $line\n',
      mode: FileMode.append,
      flush: true,
    );
    final done = File(
      Platform.environment['FAC_DEVICE_WATCH_DONE'] ?? '$logPath.done',
    );
    final minimum = int.parse(
      Platform.environment['FAC_DEVICE_WATCH_MIN_PUSHES'] ?? '2',
    );

    final platform = FlutterAiCommunicationsPlatform.instance;
    var pushes = 0;
    final seed = Completer<void>();
    final subscription = platform.endpointCatalog.listen((catalog) {
      if (!seed.isCompleted) {
        say(
          'seed: ${[for (final e in catalog) '${e.isCapture ? 'in' : 'out'}:${e.name}'].join(' | ')}',
        );
        seed.complete();
        return;
      }
      pushes++;
      say(
        'push #$pushes: ${catalog.length} endpoints, '
        'default out: ${[for (final e in catalog)
          if (!e.isCapture && e.osDefault) e.name].join(',')}',
      );
    });
    addTearDown(subscription.cancel);

    await seed.future.timeout(const Duration(seconds: 30));
    say('WATCH READY');
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline) && !done.existsSync()) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(seconds: 2));
    say('end: $pushes pushes after the seed (app alive)');

    expect(pushes, greaterThanOrEqualTo(minimum));
  }, skip: logPath == null || cycles != null);

  // The lifetime of the native watch: listening and cancelling over and over
  // while the OS changes the default device must neither crash nor lose the
  // watch (`FAC_DEVICE_WATCH_CYCLES` cycles; flip the default meanwhile).
  testWidgets(
    'starting and stopping the watch while the default changes is safe',
    (tester) async {
      final log = File(logPath!);
      void say(String line) => log.writeAsStringSync(
        '${DateTime.now().toIso8601String()} $line\n',
        mode: FileMode.append,
        flush: true,
      );
      final platform = FlutterAiCommunicationsPlatform.instance;
      say('CYCLES READY');
      var pushes = 0;
      for (var cycle = 0; cycle < cycles!; cycle++) {
        final subscription = platform.endpointCatalog.listen((_) => pushes++);
        await tester.pump(const Duration(milliseconds: 40));
        await subscription.cancel();
        await tester.pump(const Duration(milliseconds: 10));
      }
      say('end: $cycles cycles, $pushes pushes (app alive)');

      // The watch still works after all of that.
      final after = Completer<void>();
      var seed = true;
      final last = platform.endpointCatalog.listen((_) {
        if (seed) {
          seed = false;
          return;
        }
        if (!after.isCompleted) {
          after.complete();
        }
      });
      addTearDown(last.cancel);
      await tester.pump(const Duration(milliseconds: 500));
      say('AFTER READY');
      await after.future.timeout(const Duration(seconds: 20));
      say('a change after the cycles was pushed');
    },
    skip: logPath == null || cycles == null,
  );
}
