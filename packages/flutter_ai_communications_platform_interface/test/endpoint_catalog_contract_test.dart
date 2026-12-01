import 'dart:async';

import 'package:flutter_ai_communications_platform_interface/endpoint_catalog_contract.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  endpointCatalogContract('FakeCommunicationsPlatform', (initial) async {
    return FakeEndpointCatalogHarness(initial);
  });

  endpointCatalogContract('MethodChannelCommunicationsPlatform', (
    initial,
  ) async {
    late MethodChannelCommunicationsPlatform adapter;
    return MethodChannelEndpointCatalogHarness(
      initial,
      create: () =>
          adapter = MethodChannelCommunicationsPlatform(platformName: 'test'),
      disposePlatform: () => adapter.dispose(),
    );
  });

  group('replayEndpointCatalog', () {
    const first = [
      Endpoint(
        id: 'a',
        name: 'A',
        routeClass: RouteClass.wired,
        isCapture: true,
      ),
    ];
    const second = [
      Endpoint(
        id: 'b',
        name: 'B',
        routeClass: RouteClass.wired,
        isCapture: false,
      ),
    ];

    test('a push that beats the snapshot replaces it', () async {
      final changes = StreamController<List<Endpoint>>.broadcast();
      addTearDown(changes.close);
      final snapshot = Completer<List<Endpoint>>();
      final seen = <List<Endpoint>>[];
      final subscription = replayEndpointCatalog(
        changes.stream,
        () => snapshot.future,
      ).listen(seen.add);
      addTearDown(subscription.cancel);
      changes.add(second);
      snapshot.complete(first);
      await Future<void>.delayed(Duration.zero);
      expect(seen, [second]);
    });

    test('a snapshot error is an error event and changes follow', () async {
      final changes = StreamController<List<Endpoint>>.broadcast();
      addTearDown(changes.close);
      final errors = <Object>[];
      final seen = <List<Endpoint>>[];
      final subscription = replayEndpointCatalog(
        changes.stream,
        () async => throw StateError('no catalog'),
      ).listen(seen.add, onError: errors.add);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      changes.add(second);
      await Future<void>.delayed(Duration.zero);
      expect(errors.single, isA<StateError>());
      expect(seen, [second]);
    });

    test('a closed source closes every subscriber', () async {
      final changes = StreamController<List<Endpoint>>.broadcast();
      final done = Completer<void>();
      replayEndpointCatalog(
        changes.stream,
        () async => first,
      ).listen((_) {}, onDone: done.complete);
      await changes.close();
      await done.future;
    });
  });

  group('the default catalog stream', () {
    test('replays one snapshot', () async {
      final platform = _SnapshotOnlyPlatform(const [
        Endpoint(
          id: 'a',
          name: 'A',
          routeClass: RouteClass.wired,
          isCapture: true,
        ),
      ]);
      expect(await platform.endpointCatalog.first, platform.catalog);
    });

    test('surfaces a failed enumerate as a stream error', () async {
      final platform = _SnapshotOnlyPlatform(const [])..failing = true;
      await expectLater(platform.endpointCatalog, emitsError(isStateError));
    });
  });
}

final class _SnapshotOnlyPlatform extends FlutterAiCommunicationsPlatform {
  _SnapshotOnlyPlatform(this.catalog);

  final List<Endpoint> catalog;
  var failing = false;

  @override
  String get platformName => 'snapshot-only';

  @override
  Future<List<Endpoint>> enumerateEndpoints() async {
    if (failing) {
      throw StateError('no catalog');
    }
    return catalog;
  }
}
