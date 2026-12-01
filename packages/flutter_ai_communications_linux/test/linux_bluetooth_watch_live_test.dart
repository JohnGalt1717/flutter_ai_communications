import 'dart:async';
import 'dart:io';

import 'package:flutter_ai_communications_linux/src/linux_bluetooth_identity.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ProcessResult> _busctl(List<String> args) =>
    Process.run('busctl', ['--system', ...args]);

void main() {
  test('BlueZ really reports a device identity change', () async {
    // This renames a real remembered Bluetooth device and puts it back, so it
    // is opt-in: FAC_LIVE_BLUEZ=1 flutter test test/linux_bluetooth_watch_live_test.dart
    if (Platform.environment['FAC_LIVE_BLUEZ'] != '1') {
      markTestSkipped('set FAC_LIVE_BLUEZ=1 to rename a real BlueZ device');
      return;
    }
    // A remembered device and a user who may rename it: otherwise skip.
    final tree = await _busctl([
      'tree',
      '--list',
      'org.bluez',
    ]).catchError((_) => ProcessResult(0, 1, '', ''));
    final device = tree.exitCode != 0
        ? null
        : tree.stdout
              .toString()
              .split('\n')
              .map((line) => line.trim())
              .where((line) => RegExp(r'/dev_[0-9A-F_]+$').hasMatch(line))
              .firstOrNull;
    if (device == null || !File('/usr/bin/gdbus').existsSync()) {
      markTestSkipped('no BlueZ device or no gdbus on this host');
      return;
    }
    final before = await _busctl([
      'get-property',
      'org.bluez',
      device,
      'org.bluez.Device1',
      'Alias',
    ]);
    final original = parseBusctlString(before.stdout.toString());
    final nameResult = await _busctl([
      'get-property',
      'org.bluez',
      device,
      'org.bluez.Device1',
      'Name',
    ]);
    final name = parseBusctlString(nameResult.stdout.toString());
    // Without an alias set BlueZ reports the name (or the address): restore
    // that as an empty alias, which resets it, not as an alias that sticks.
    final restoreTo = original == name || original.contains(':')
        ? ''
        : original;
    Future<ProcessResult> rename(String alias) => _busctl([
      'set-property',
      'org.bluez',
      device,
      'org.bluez.Device1',
      'Alias',
      's',
      alias,
    ]);
    addTearDown(() => rename(restoreTo));

    final source = BlueZBluetoothIdentitySource();
    var seen = Completer<void>();
    final subscription = source.changes.listen((_) {
      if (!seen.isCompleted) {
        seen.complete();
      }
    });
    addTearDown(subscription.cancel);
    await source.prepare();
    source.startWatch();
    addTearDown(source.stopWatch);
    // Starting the watch re-reads once; that one is not the rename.
    await seen.future;
    seen = Completer<void>();
    // gdbus takes a moment to subscribe and says nothing when it has, so the
    // rename is repeated until one is seen (a test-only wait; the watch is not).
    var got = false;
    for (var i = 0; i < 10 && !got; i++) {
      final renamed = await rename('fac-live-alias-$i');
      if (renamed.exitCode != 0) {
        markTestSkipped('this user may not rename the device');
        return;
      }
      got = await seen.future
          .then((_) => true)
          .timeout(const Duration(seconds: 3), onTimeout: () => false);
      seen = Completer<void>();
    }
    expect(got, isTrue, reason: 'no change raised for a BlueZ rename');
    // The read reflects a rename made after the watch started, not the original.
    expect(
      source.current().map((d) => d.name),
      anyElement(startsWith('fac-live-alias-')),
    );
  });
}
