import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

/// No-op change watch for sources that never change.
mixin BluetoothWatchSupport {
  /// Raised after identities were re-read because the source saw a change.
  Stream<void> get changes => const Stream.empty();

  /// Starts listening for [changes].
  void startWatch() {}

  /// Stops listening for [changes].
  void stopWatch() {}
}

/// Cached Bluetooth identities. Denial or failure yields an empty list.
abstract class BluetoothIdentitySource {
  /// Last identities. Empty when denied or unavailable.
  List<BluetoothIdentity> current();

  /// Enumerate BlueZ remembered/connected devices. No extra OS prompt.
  Future<void> prepare();

  /// Raised after identities were re-read because the source saw a change.
  Stream<void> get changes;

  /// Starts listening for [changes].
  void startWatch();

  /// Stops listening for [changes].
  void stopWatch();
}

/// No Bluetooth data. Pulse names only.
final class EmptyBluetoothIdentitySource
    with BluetoothWatchSupport
    implements BluetoothIdentitySource {
  /// Creates an empty source.
  const EmptyBluetoothIdentitySource();

  @override
  List<BluetoothIdentity> current() => const [];

  @override
  Future<void> prepare() async {}
}

/// Creates the Bluetooth identity source for this host.
BluetoothIdentitySource createBluetoothIdentitySource() {
  if (Platform.isLinux) {
    return BlueZBluetoothIdentitySource();
  }
  return const EmptyBluetoothIdentitySource();
}

/// Maps a Bluetooth Class of Device to a form factor.
EndpointFormFactor linuxFormFactorFromClassOfDevice(int classOfDevice) =>
    formFactorFromBluetoothClassOfDevice(classOfDevice);

/// Brand token from a Bluetooth SIG company identifier.
String? manufacturerHintFromCompanyId(int companyId) => switch (companyId) {
  0x004C => 'Apple',
  0x012D => 'Sony',
  0x00E0 => 'Google',
  0x0075 => 'Samsung',
  0x005A => 'JBL',
  0x0026 => 'Jabra',
  0x0094 => 'Sennheiser',
  _ => null,
};

/// Parses `busctl get-property` string values (`s "Alias"`).
String parseBusctlString(String raw) {
  final trimmed = raw.trim();
  final match = RegExp(r'^s\s+"(.*)"\s*$', dotAll: true).firstMatch(trimmed);
  if (match != null) {
    return match.group(1)!.replaceAll(r'\"', '"');
  }
  if (trimmed == 's ""' || trimmed == 's') {
    return '';
  }
  return '';
}

/// Parses `busctl get-property` uint32 values (`u 1056`).
int parseBusctlUint(String raw) {
  final match = RegExp(r'^u\s+(0x[0-9a-fA-F]+|\d+)').firstMatch(raw.trim());
  if (match == null) {
    return 0;
  }
  final token = match.group(1)!;
  return token.startsWith('0x') || token.startsWith('0X')
      ? int.parse(token.substring(2), radix: 16)
      : int.parse(token);
}

/// Company identifiers from BlueZ `ManufacturerData` GVariant text.
List<int> parseBluezManufacturerCompanyIds(String raw) {
  final ids = <int>[];
  for (final match in RegExp(r'(\d+)\s*<').allMatches(raw)) {
    ids.add(int.parse(match.group(1)!));
  }
  return ids;
}

/// Property names whose change alters what we show for a device. Not
/// `ManufacturerData`: it changes with every advertisement while scanning.
const _identityKeys = ['Connected', 'Alias', 'Name', 'Class', 'Paired'];

/// Whether a `gdbus monitor` line from `org.bluez` changes a device identity.
///
/// A device appearing or going away (`InterfacesAdded`, `InterfacesRemoved`),
/// or one of its identity properties changing (`PropertiesChanged`). Signal
/// noise such as RSSI updates is not a change.
bool isBluezIdentityChange(String line) {
  if (line.contains('InterfacesAdded') || line.contains('InterfacesRemoved')) {
    return line.contains('org.bluez.Device1');
  }
  if (!line.contains("PropertiesChanged ('org.bluez.Device1'")) {
    return false;
  }
  return _identityKeys.any((key) => line.contains("'$key'"));
}

/// BlueZ signal lines from `gdbus monitor`: an ordinary match on the system
/// bus, so it needs no privilege (`busctl monitor` is denied to a user).
Stream<String> bluezSignalLines() async* {
  final gdbus = File('/usr/bin/gdbus').existsSync()
      ? '/usr/bin/gdbus'
      : 'gdbus';
  final process = await Process.start(gdbus, [
    'monitor',
    '--system',
    '--dest',
    'org.bluez',
  ]);
  unawaited(process.stderr.drain<void>());
  try {
    yield* process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
  } finally {
    process.kill();
  }
}

/// BlueZ remembered/connected devices via `busctl`. No radio inquiry.
final class BlueZBluetoothIdentitySource implements BluetoothIdentitySource {
  /// Creates a source. [signals] defaults to [bluezSignalLines].
  BlueZBluetoothIdentitySource({
    Future<List<BluetoothIdentity>> Function()? enumerate,
    Stream<String> Function()? signals,
  }) : _enumerate = enumerate ?? enumerateBluezDevices,
       _signals = signals ?? bluezSignalLines;

  final Future<List<BluetoothIdentity>> Function() _enumerate;
  final Stream<String> Function() _signals;
  final StreamController<void> _changes = StreamController<void>.broadcast();

  List<BluetoothIdentity> _cache = const [];
  var _prepared = false;
  StreamSubscription<String>? _watch;
  var _refreshing = false;
  var _dirty = false;
  var _readTicket = 0;

  @override
  List<BluetoothIdentity> current() => _cache;

  @override
  Future<void> prepare() async {
    if (_prepared) {
      return;
    }
    _prepared = true;
    await _read();
  }

  @override
  Stream<void> get changes => _changes.stream;

  @override
  void startWatch() {
    if (_watch != null) {
      return;
    }
    _watch = _signals().listen(
      (line) {
        if (isBluezIdentityChange(line)) {
          unawaited(_refresh());
        }
      },
      onError: (Object error, StackTrace stack) {
        _log.warning('BlueZ signal watch failed', error, stack);
        _watch = null;
      },
      onDone: () {
        // gdbus ended (it follows a bluetoothd restart itself, so this is rare):
        // the next startWatch starts it again.
        _watch = null;
      },
    );
    // A change made while nobody was watching is not a signal.
    unawaited(_refresh());
  }

  @override
  void stopWatch() {
    unawaited(_watch?.cancel());
    _watch = null;
  }

  /// Re-reads the devices. A change that arrives while a read runs asks for
  /// one more read after it, so a burst of signals is one or two reads.
  Future<void> _refresh() async {
    if (_refreshing) {
      _dirty = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _dirty = false;
        await _read();
        _prepared = true;
        _changes.add(null);
      } while (_dirty && _watch != null);
    } finally {
      _refreshing = false;
    }
  }

  /// Reads the devices. Only the newest read is kept, so a slow older read
  /// (the first [prepare]) cannot overwrite a newer one.
  Future<void> _read() async {
    final ticket = ++_readTicket;
    var devices = const <BluetoothIdentity>[];
    try {
      devices = await _enumerate();
    } on Object catch (error, stack) {
      _log.fine('BlueZ identity enumerate failed', error, stack);
    }
    if (ticket == _readTicket) {
      _cache = devices;
    }
  }

  static final _log = Logger('LinuxBluetoothIdentity');
}

final _devicePath = RegExp(r'^/org/bluez/hci\d+/dev_[0-9A-Fa-f_]+$');

/// Remembered BlueZ devices. Missing bluetoothd yields an empty list.
Future<List<BluetoothIdentity>> enumerateBluezDevices({
  Future<ProcessResult> Function(List<String> args)? runBusctl,
}) async {
  final run =
      runBusctl ??
      (args) => Process.run('busctl', args, stdoutEncoding: systemEncoding);
  final tree = await run(['--system', 'tree', '--list', 'org.bluez']);
  if (tree.exitCode != 0) {
    return const [];
  }
  final paths = tree.stdout
      .toString()
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      // Device objects only: their GATT services, characteristics and
      // descriptors are also under `/dev_...`.
      .where((line) => _devicePath.hasMatch(line))
      .toList();
  if (paths.isEmpty) {
    return const [];
  }
  final items = <BluetoothIdentity>[];
  for (final path in paths) {
    final identity = await _deviceAt(run, path);
    if (identity != null) {
      items.add(identity);
    }
  }
  return items;
}

/// One device. Each property is its own call: `busctl get-property` fails the
/// whole call when any property is missing, and a BLE device has no `Class`.
Future<BluetoothIdentity?> _deviceAt(
  Future<ProcessResult> Function(List<String> args) run,
  String path,
) async {
  Future<String> property(String name) async {
    final result = await run([
      '--system',
      'get-property',
      'org.bluez',
      path,
      'org.bluez.Device1',
      name,
    ]);
    return result.exitCode == 0 ? result.stdout.toString() : '';
  }

  final values = [
    for (final name in const [
      'Alias',
      'Name',
      'Address',
      'Class',
      'ManufacturerData',
    ])
      await property(name),
  ];
  final alias = parseBusctlString(values[0]);
  final name = parseBusctlString(values[1]);
  final address = parseBusctlString(values[2]);
  final classOfDevice = parseBusctlUint(values[3]);
  final hints = <String>[];
  for (final id in parseBluezManufacturerCompanyIds(values[4])) {
    final hint = manufacturerHintFromCompanyId(id);
    if (hint != null && !hints.contains(hint)) {
      hints.add(hint);
    }
  }
  final advertised = alias.isNotEmpty ? alias : name;
  if (advertised.isEmpty && address.isEmpty) {
    return null;
  }
  return BluetoothIdentity(
    name: advertised,
    classOfDevice: classOfDevice,
    address: address,
    hints: hints,
  );
}
