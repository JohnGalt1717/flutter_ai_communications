import 'dart:async';

import 'package:flutter_ai_communications_linux/src/linux_bluetooth_identity.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

// Lines as `gdbus monitor --system --dest org.bluez` prints them.
const _connected =
    "/org/bluez/hci0/dev_AA_BB: org.freedesktop.DBus.Properties.PropertiesChanged ('org.bluez.Device1', {'Connected': <true>}, @as [])";
const _alias =
    "/org/bluez/hci0/dev_AA_BB: org.freedesktop.DBus.Properties.PropertiesChanged ('org.bluez.Device1', {'Alias': <'Headphones'>}, @as [])";
const _rssi =
    "/org/bluez/hci0/dev_AA_BB: org.freedesktop.DBus.Properties.PropertiesChanged ('org.bluez.Device1', {'RSSI': <int16 -61>}, @as [])";
const _added =
    "/: org.freedesktop.DBus.ObjectManager.InterfacesAdded (objectpath '/org/bluez/hci0/dev_AA_BB', {'org.bluez.Device1': {'Alias': <'Headphones'>}})";
const _adapterAdded =
    "/: org.freedesktop.DBus.ObjectManager.InterfacesAdded (objectpath '/org/bluez/hci0', {'org.bluez.Adapter1': {'Alias': <'host'>}})";
const _removed =
    "/: org.freedesktop.DBus.ObjectManager.InterfacesRemoved (objectpath '/org/bluez/hci0/dev_AA_BB', ['org.bluez.Device1'])";
const _adapterProperty =
    "/org/bluez/hci0: org.freedesktop.DBus.Properties.PropertiesChanged ('org.bluez.Adapter1', {'Discovering': <true>}, @as [])";

void main() {
  test('only a device appearing, going away or changing identity counts', () {
    expect(isBluezIdentityChange(_connected), isTrue);
    expect(isBluezIdentityChange(_alias), isTrue);
    expect(isBluezIdentityChange(_added), isTrue);
    expect(isBluezIdentityChange(_removed), isTrue);
    expect(isBluezIdentityChange(_rssi), isFalse);
    expect(isBluezIdentityChange(_adapterAdded), isFalse);
    expect(isBluezIdentityChange(_adapterProperty), isFalse);
    expect(
      isBluezIdentityChange('The name org.bluez is owned by :1.3'),
      isFalse,
    );
  });

  test('a BlueZ change re-reads the devices and raises one change', () async {
    final lines = StreamController<String>();
    addTearDown(lines.close);
    var reads = 0;
    final source = BlueZBluetoothIdentitySource(
      enumerate: () async {
        reads++;
        return [BluetoothIdentity(name: 'Headphones $reads')];
      },
      signals: () => lines.stream,
    );
    final changes = StreamIterator(source.changes);
    addTearDown(changes.cancel);
    await source.prepare();
    expect(source.current().single.name, 'Headphones 1');
    source.startWatch();
    addTearDown(source.stopWatch);
    // Starting the watch re-reads once: a change while nobody watched is no signal.
    expect(await changes.moveNext(), isTrue);
    expect(reads, 2);

    lines.add(_rssi);
    lines.add(_adapterProperty);
    await Future<void>.delayed(Duration.zero);
    expect(reads, 2, reason: 'noise does not re-read');

    lines.add(_connected);
    expect(await changes.moveNext(), isTrue);
    expect(reads, 3);
    expect(source.current().single.name, 'Headphones 3');
  });

  test(
    'signals that arrive during a read are one more read, not one each',
    () async {
      final lines = StreamController<String>();
      addTearDown(lines.close);
      final gate = Completer<void>();
      var reads = 0;
      final source = BlueZBluetoothIdentitySource(
        enumerate: () async {
          reads++;
          if (reads == 1) {
            await gate.future;
          }
          return const [];
        },
        signals: () => lines.stream,
      );
      final changes = StreamIterator(source.changes);
      addTearDown(changes.cancel);
      source.startWatch();
      addTearDown(source.stopWatch);

      lines.add(_connected);
      await Future<void>.delayed(Duration.zero);
      for (var i = 0; i < 5; i++) {
        lines.add(_alias);
      }
      await Future<void>.delayed(Duration.zero);
      expect(reads, 1, reason: 'the first read is still running');
      gate.complete();
      expect(await changes.moveNext(), isTrue);
      expect(
        reads,
        2,
        reason: 'five signals during one read are one more read',
      );
    },
  );

  test('stopWatch cancels the signal stream', () async {
    var cancelled = false;
    final lines = StreamController<String>(onCancel: () => cancelled = true);
    addTearDown(lines.close);
    final source = BlueZBluetoothIdentitySource(
      enumerate: () async => const [],
      signals: () => lines.stream,
    );
    source.startWatch();
    source.stopWatch();
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, isTrue);
  });
}
