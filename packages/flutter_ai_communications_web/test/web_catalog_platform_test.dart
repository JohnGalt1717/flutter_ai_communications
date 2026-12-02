import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_ai_communications_web/src/media_devices_source.dart';
import 'package:flutter_ai_communications_web/src/web_catalog_platform.dart';
import 'package:flutter_test/flutter_test.dart';

/// `navigator.mediaDevices` without a browser. `listens` and `cancels` count
/// the `addEventListener` and `removeEventListener` calls the real source
/// makes on its first listener and its last cancel.
final class _FakeMediaDevices implements MediaDevicesSource {
  _FakeMediaDevices([this.devices = const []]);

  List<WebMediaDevice> devices;
  Object? enumerateError;
  Completer<void>? gate;
  var enumerateCalls = 0;
  var listens = 0;
  var cancels = 0;

  late final StreamController<void> _changes = StreamController<void>.broadcast(
    onListen: () => listens++,
    onCancel: () => cancels++,
  );

  @override
  Stream<void> get deviceChanges => _changes.stream;

  @override
  Future<List<WebMediaDevice>> enumerateDevices() async {
    enumerateCalls++;
    final read = List<WebMediaDevice>.of(devices);
    final wait = gate;
    if (wait != null) {
      await wait.future;
    }
    final error = enumerateError;
    if (error != null) {
      throw error;
    }
    return read;
  }

  /// The browser fires `devicechange`.
  void fire() => _changes.add(null);

  Future<void> close() => _changes.close();
}

/// A subclass that holds and releases the watch the way the audio graph does.
final class _GraphPlatform extends WebCatalogPlatform {
  _GraphPlatform(super.devices);

  void startGraph() => holdDeviceWatch();

  void stopGraph() => releaseDeviceWatch();

  @override
  void onDeviceChange() => deviceChanges++;

  var deviceChanges = 0;

  Future<List<Endpoint>> requestPermission() => refreshCatalog();
}

WebMediaDevice _mic(
  String id,
  String label,
  String group, {
  String kind = 'audioinput',
}) => WebMediaDevice(kind: kind, deviceId: id, label: label, groupId: group);

List<WebMediaDevice> _devicesOf(List<Endpoint> endpoints) => [
  for (final endpoint in endpoints)
    _mic(
      endpoint.id,
      endpoint.name,
      endpoint.pairId,
      kind: endpoint.isCapture ? 'audioinput' : 'audiooutput',
    ),
  for (final endpoint in endpoints.where((e) => e.osDefault))
    _mic(
      'default',
      'Default - ${endpoint.name}',
      endpoint.pairId,
      kind: endpoint.isCapture ? 'audioinput' : 'audiooutput',
    ),
];

/// The contract harness: the browser is the fake source, and the adapter is
/// [WebCatalogPlatform] reading it.
final class _Harness extends EndpointCatalogHarness {
  _Harness(List<Endpoint> initial) : this._(initial, _FakeMediaDevices());

  _Harness._(super.initial, this.source)
    : platform = WebCatalogPlatform(source) {
    source.devices = _devicesOf(catalog);
  }

  final _FakeMediaDevices source;

  @override
  final WebCatalogPlatform platform;

  @override
  Future<void> change(List<Endpoint> next) async {
    catalog = List.of(next);
    source.enumerateError = null;
    source.devices = _devicesOf(next);
    source.fire();
  }

  @override
  Future<void> changeRoute({String? captureId, String? renderId}) {
    throw StateError('the browser has no OS route event');
  }

  @override
  List<String> get observationCalls => const [];

  @override
  Future<void> breakEnumerate() async {
    source.enumerateError = StateError('enumerate failed');
  }

  @override
  Future<void> dispose() => source.close();
}

Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

const _labeled = [
  WebMediaDevice(
    kind: 'audioinput',
    deviceId: 'default',
    label: 'Default - USB Headset',
    groupId: 'usb',
  ),
  WebMediaDevice(
    kind: 'audioinput',
    deviceId: 'communications',
    label: 'Communications - USB Headset',
    groupId: 'usb',
  ),
  WebMediaDevice(
    kind: 'audioinput',
    deviceId: 'usb-in',
    label: 'USB Headset',
    groupId: 'usb',
  ),
  WebMediaDevice(
    kind: 'audioinput',
    deviceId: 'built-in-in',
    label: 'Built-in Microphone',
    groupId: 'built-in',
  ),
  WebMediaDevice(
    kind: 'audiooutput',
    deviceId: 'default',
    label: 'Default - Built-in Speakers',
    groupId: 'built-in',
  ),
  WebMediaDevice(
    kind: 'audiooutput',
    deviceId: 'usb-out',
    label: 'USB Headset',
    groupId: 'usb',
  ),
  WebMediaDevice(
    kind: 'audiooutput',
    deviceId: 'built-in-out',
    label: 'Built-in Speakers',
    groupId: 'built-in',
  ),
];

const _beforePermission = [
  WebMediaDevice(kind: 'audioinput', deviceId: ''),
  WebMediaDevice(kind: 'audiooutput', deviceId: ''),
  WebMediaDevice(kind: 'videoinput', deviceId: ''),
];

void main() {
  endpointCatalogContract(
    'WebCatalogPlatform over a fake MediaDevicesSource',
    (initial) async => _Harness(initial),
    notApplicable: {
      EndpointCatalogCase.routeChanged:
          'the browser has no OS route event; the observed route is the '
          'live graph (track settings and applied sink), which needs '
          'getUserMedia and an AudioContext, not the catalog source',
      EndpointCatalogCase.capabilityChanged:
          'enumerateDevices reports no aec, ns, agc or form factor, so a web '
          'Endpoint never carries capabilities that could change',
      EndpointCatalogCase.observationForwarded:
          'the browser has no voice-port observation; begin and end are the '
          'platform no-ops',
    },
  );

  group('the one devicechange listener', () {
    test('is registered once for any number of subscribers and removed on '
        'the last cancel', () async {
      final source = _FakeMediaDevices(_labeled);
      final platform = WebCatalogPlatform(source);
      expect(source.listens, 0, reason: 'nothing listens before a subscriber');

      final first = platform.endpointCatalog.listen((_) {});
      final second = platform.endpointCatalog.listen((_) {});
      final cameras = platform.cameraCatalog.listen((_) {});
      await _settle();
      expect(source.listens, 1, reason: 'one addEventListener for all three');
      expect(source.cancels, 0);

      await first.cancel();
      await second.cancel();
      await _settle();
      expect(source.cancels, 0, reason: 'the camera catalog still listens');

      await cameras.cancel();
      await _settle();
      expect(source.cancels, 1, reason: 'the last cancel removes it');

      final again = platform.endpointCatalog.listen((_) {});
      await _settle();
      expect(source.listens, 2, reason: 'a later subscriber registers again');
      await again.cancel();
      await source.close();
    });

    test(
      'the audio graph holds it after the last catalog subscriber leaves',
      () async {
        final source = _FakeMediaDevices(_labeled);
        final platform = _GraphPlatform(source);
        final catalog = platform.endpointCatalog.listen((_) {});
        platform.startGraph();
        await _settle();
        expect(source.listens, 1, reason: 'the graph shares the one listener');

        await catalog.cancel();
        await _settle();
        expect(source.cancels, 0, reason: 'the running graph still needs it');

        source.fire();
        await _settle();
        expect(platform.deviceChanges, 1, reason: 'the graph hears the change');

        platform.stopGraph();
        platform.stopGraph();
        await _settle();
        expect(
          source.cancels,
          1,
          reason: 'released once, extra release is a no-op',
        );
        await source.close();
      },
    );

    test('a failed re-read is an error event and the next change still '
        'arrives', () async {
      final source = _FakeMediaDevices(_labeled);
      final platform = WebCatalogPlatform(source);
      final seen = <List<Endpoint>>[];
      final errors = <Object>[];
      final subscription = platform.endpointCatalog.listen(
        seen.add,
        onError: errors.add,
      );
      await _settle();
      expect(seen, hasLength(1));

      source.enumerateError = StateError('enumerate failed');
      source.fire();
      await _settle();
      expect(errors, hasLength(1), reason: 'the failure reaches the stream');

      source.enumerateError = null;
      source.devices = const [];
      source.fire();
      await _settle();
      expect(seen.last, isEmpty, reason: 'the next change is pushed');
      await subscription.cancel();
      await source.close();
    });

    test(
      'an older read that finishes after a newer one pushes nothing',
      () async {
        final source = _FakeMediaDevices(_labeled);
        final platform = WebCatalogPlatform(source);
        final seen = <List<Endpoint>>[];
        final subscription = platform.endpointCatalog.listen(seen.add);
        await _settle();
        seen.clear();

        final gate = Completer<void>();
        source.gate = gate;
        source.fire();
        await _settle();
        source.gate = null;
        source.devices = const [];
        source.fire();
        await _settle();
        expect(seen, hasLength(1), reason: 'the newer read pushed');
        expect(seen.single, isEmpty);

        gate.complete();
        await _settle();
        expect(seen, hasLength(1), reason: 'the older read pushed nothing');
        await subscription.cancel();
        await source.close();
      },
    );

    test('there is no timer: time passing re-reads nothing', () {
      fakeAsync((async) {
        final source = _FakeMediaDevices(_labeled);
        final platform = WebCatalogPlatform(source);
        final subscription = platform.endpointCatalog.listen((_) {});
        async.flushMicrotasks();
        final reads = source.enumerateCalls;
        async.elapse(const Duration(hours: 1));
        expect(source.enumerateCalls, reads);
        expect(async.pendingTimers, isEmpty);
        unawaited(subscription.cancel());
      });
    });
  });

  group('the catalog before and after permission', () {
    test('a browser that withholds identity gives an empty catalog, not an '
        'error', () async {
      final source = _FakeMediaDevices(_beforePermission);
      final platform = WebCatalogPlatform(source);
      expect(await platform.enumerateEndpoints(), isEmpty);
      final seen = <List<Endpoint>>[];
      final errors = <Object>[];
      final subscription = platform.endpointCatalog.listen(
        seen.add,
        onError: errors.add,
      );
      await _settle();
      expect(seen, [isEmpty], reason: 'the replay is an empty value');
      expect(errors, isEmpty);
      await subscription.cancel();
      await source.close();
    });

    test(
      'a grant that fires devicechange pushes the labeled catalog',
      () async {
        final source = _FakeMediaDevices(_beforePermission);
        final platform = WebCatalogPlatform(source);
        final seen = <List<Endpoint>>[];
        final subscription = platform.endpointCatalog.listen(seen.add);
        await _settle();

        source.devices = _labeled;
        source.fire();
        await _settle();
        expect(seen, hasLength(2));
        expect(seen.last.map((e) => e.id), [
          'usb-in',
          'built-in-in',
          'usb-out',
          'built-in-out',
        ]);
        await subscription.cancel();
        await source.close();
      },
    );

    test('a grant that fires no devicechange pushes when the permission '
        'request re-reads, and not twice', () async {
      final source = _FakeMediaDevices(_beforePermission);
      final platform = _GraphPlatform(source);
      final seen = <List<Endpoint>>[];
      final subscription = platform.endpointCatalog.listen(seen.add);
      await _settle();

      source.devices = _labeled;
      final read = await platform.requestPermission();
      await _settle();
      expect(read, hasLength(4));
      expect(seen, hasLength(2), reason: 'the replay, then the grant');

      await platform.requestPermission();
      await _settle();
      expect(seen, hasLength(2), reason: 'nothing changed, so nothing pushed');
      await subscription.cancel();
      await source.close();
    });

    test('permission the browser already holds shows in the first replay, '
        'with no start and no request', () async {
      final platform = WebCatalogPlatform(_FakeMediaDevices(_labeled));
      final seen = <List<Endpoint>>[];
      final subscription = platform.endpointCatalog.listen(seen.add);
      await _settle();
      expect(seen.first, hasLength(4));
      await subscription.cancel();
    });

    test('a device with an id and no label is named by its id', () async {
      final platform = WebCatalogPlatform(
        _FakeMediaDevices([_mic('abc', '', 'g')]),
      );
      final catalog = await platform.enumerateEndpoints();
      expect(catalog.single.name, 'abc');
      expect(catalog.single.pairId, 'g');
    });
  });

  group('osDefault and the browser limits', () {
    test('the default pseudo device marks the real device, and the pseudo '
        'devices are not Endpoints', () async {
      final platform = WebCatalogPlatform(_FakeMediaDevices(_labeled));
      final catalog = await platform.enumerateEndpoints();
      expect(catalog.map((e) => e.id), isNot(contains('default')));
      expect(catalog.map((e) => e.id), isNot(contains('communications')));
      expect(
        [
          for (final endpoint in catalog)
            if (endpoint.osDefault) endpoint.id,
        ],
        ['usb-in', 'built-in-out'],
      );
    });

    test('a browser without the pseudo device marks no Endpoint', () async {
      final platform = WebCatalogPlatform(
        _FakeMediaDevices([
          for (final device in _labeled)
            if (device.deviceId != 'default' &&
                device.deviceId != 'communications')
              device,
        ]),
      );
      final catalog = await platform.enumerateEndpoints();
      expect(catalog, hasLength(4));
      expect(catalog.where((e) => e.osDefault), isEmpty);
    });

    test(
      'a pseudo device whose group matches no real device marks nothing',
      () async {
        final platform = WebCatalogPlatform(
          _FakeMediaDevices([
            _mic('default', 'Default - Gone', 'gone'),
            _mic('usb-in', 'USB Headset', 'usb'),
          ]),
        );
        final catalog = await platform.enumerateEndpoints();
        expect(catalog.map((e) => e.id), ['usb-in']);
        expect(catalog.single.osDefault, isFalse);
      },
    );

    test('the same group pairs a microphone and a speaker', () async {
      final platform = WebCatalogPlatform(_FakeMediaDevices(_labeled));
      final catalog = await platform.enumerateEndpoints();
      final byId = {for (final endpoint in catalog) endpoint.id: endpoint};
      expect(byId['usb-in']!.pairId, byId['usb-out']!.pairId);
      expect(byId['usb-in']!.pairId, isNot(byId['built-in-out']!.pairId));
    });

    test(
      'a moved default is pushed in the catalog with the new marks',
      () async {
        final source = _FakeMediaDevices(_labeled);
        final platform = WebCatalogPlatform(source);
        final seen = <List<Endpoint>>[];
        final subscription = platform.endpointCatalog.listen(seen.add);
        await _settle();

        source.devices = [
          for (final device in _labeled)
            if (device.deviceId == 'default' && device.kind == 'audioinput')
              _mic('default', 'Default - Built-in Microphone', 'built-in')
            else
              device,
        ];
        source.fire();
        await _settle();
        expect(
          [
            for (final endpoint in seen.last)
              if (endpoint.osDefault) endpoint.id,
          ],
          ['built-in-in', 'built-in-out'],
        );
        await subscription.cancel();
        await source.close();
      },
    );
  });
}
