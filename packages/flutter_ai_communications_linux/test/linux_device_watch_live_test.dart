import 'dart:async';
import 'dart:io';

import 'package:flutter_ai_communications_linux/src/pulse_backend.dart';
import 'package:flutter_test/flutter_test.dart';

Future<bool> _tool(String name, List<String> args) async {
  try {
    final result = await Process.run(name, args);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

Future<String> _pactl(List<String> args, {String? server}) async {
  final result = await Process.run('pactl', [
    if (server != null) ...['--server', server],
    ...args,
  ]);
  return (result.stdout as String).trim();
}

/// Waits for the next device change, or fails after [within].
Future<void> _nextChange(
  StreamIterator<void> changes, {
  Duration within = const Duration(seconds: 3),
}) async {
  final got = await changes.moveNext().timeout(within, onTimeout: () => false);
  expect(got, isTrue, reason: 'no device change within $within');
}

/// Drains the events one change raised (a sink and its monitor source) so the
/// next wait sees only the next change.
Future<void> _settle(StreamIterator<void> changes) async {
  while (await changes.moveNext().timeout(
    const Duration(milliseconds: 400),
    onTimeout: () => false,
  )) {}
}

/// Live tests touch the host's real Pulse daemon (they load modules and open
/// streams). They run only when the opt-in `FAC_LIVE_AUDIO=1` is set (a plain
/// `flutter test` leaves it unset); CI's macOS runner sets it and has no Pulse
/// server, so there every one skips.
final bool _live = Platform.environment['FAC_LIVE_AUDIO'] == '1';

/// Why a live test skips: the unset opt-in, or (set) what the host lacks.
String _why(String whenLive) =>
    _live ? whenLive : 'the opt-in variable FAC_LIVE_AUDIO=1 is not set';

void main() {
  test('the watch reports a real Pulse sink being added and removed', () async {
    if (!_live || !await _tool('pactl', ['info'])) {
      markTestSkipped(_why('no reachable Pulse server'));
      return;
    }
    final backend = PulseAudioBackend();
    addTearDown(backend.dispose);
    final changes = StreamIterator(backend.deviceChanges);
    addTearDown(changes.cancel);
    backend.startDeviceWatch();
    // Live: the watch says so once, so a change before it was live is not lost.
    await _nextChange(changes);
    final module = await _pactl([
      'load-module',
      'module-null-sink',
      'sink_name=fac_watch_test',
    ]);
    addTearDown(() => _pactl(['unload-module', module]));
    await _nextChange(changes);
    expect(
      await _pactl(['list', 'short', 'sinks']),
      contains('fac_watch_test'),
    );
    await _settle(changes);
    await _pactl(['unload-module', module]);
    await _nextChange(changes);
    expect(
      await _pactl(['list', 'short', 'sinks']),
      isNot(contains('fac_watch_test')),
    );
  });

  test('the watch survives the daemon going away and coming back', () async {
    if (!await _tool('pulseaudio', ['--version'])) {
      // Not behind the opt-in: it runs its own daemon on its own socket.
      markTestSkipped('no pulseaudio binary for an isolated daemon');
      return;
    }
    final root = Directory.systemTemp.createTempSync('fac_pulse_');
    addTearDown(() => root.deleteSync(recursive: true));
    final socket = '${root.path}/native';
    Future<Process> daemon() async {
      final process = await Process.start(
        'pulseaudio',
        [
          '--daemonize=no',
          '--exit-idle-time=-1',
          '-n',
          '-L',
          'module-null-sink',
          '-L',
          'module-native-protocol-unix socket=$socket auth-anonymous=1',
        ],
        environment: {'HOME': root.path, 'XDG_RUNTIME_DIR': root.path},
      );
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      return process;
    }

    final backend = PulseAudioBackend(server: 'unix:$socket');
    addTearDown(backend.dispose);
    final changes = StreamIterator(backend.deviceChanges);
    addTearDown(changes.cancel);
    // The daemon is not running yet: the watch waits, it does not poll.
    backend.startDeviceWatch();
    final first = await daemon();
    addTearDown(() => first.kill(ProcessSignal.sigkill));
    await _nextChange(changes, within: const Duration(seconds: 10));
    first.kill(ProcessSignal.sigkill);
    await first.exitCode;
    if (File(socket).existsSync()) {
      File(socket).deleteSync();
    }
    final second = await daemon();
    addTearDown(() => second.kill(ProcessSignal.sigkill));
    await _nextChange(changes, within: const Duration(seconds: 10));
    // And it is live again: a sink change reaches it.
    await _pactl([
      'load-module',
      'module-null-sink',
      'sink_name=fac_watch_again',
    ], server: 'unix:$socket');
    await _nextChange(changes);
  });
}
