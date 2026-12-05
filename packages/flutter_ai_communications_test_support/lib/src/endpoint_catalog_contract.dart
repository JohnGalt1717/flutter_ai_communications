import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_communications_platform.dart';

/// One behavior of the `endpointCatalog` contract (ADR-0034).
enum EndpointCatalogCase {
  /// A new subscriber gets the current catalog first.
  replay,

  /// An Endpoint the OS adds is pushed.
  add,

  /// An Endpoint the OS removes is pushed.
  remove,

  /// A move of the OS default Endpoint is pushed in the catalog.
  defaultChanged,

  /// A move of the live route reaches `osRouteChanges` and `lastObservedRoute`.
  routeChanged,

  /// A change of an Endpoint's capabilities is pushed in the catalog.
  capabilityChanged,

  /// Two subscribers each get the replay and every change.
  twoSubscribers,

  /// Repeated begin and end do not throw, end without begin is harmless, and
  /// the stream carries the replay and changes after them.
  observationHarmless,

  /// Every begin and end reaches the adapter's source, in order and one for
  /// one, so a platform that counts depth stays balanced.
  observationForwarded,

  /// Nothing is pushed while nothing changes.
  quiet,

  /// A failed first enumerate is an error event on the stream.
  enumerateFailure,
}

/// Drives one adapter's own change source for [endpointCatalogContract].
///
/// The OS side is whatever the adapter reads: a fake method/event channel, a
/// backend double, or the fake platform. The harness never calls the adapter's
/// catalog stream itself.
abstract class EndpointCatalogHarness {
  /// Starts from the OS catalog [initial].
  EndpointCatalogHarness(List<Endpoint> initial) : catalog = List.of(initial);

  /// The OS catalog right now.
  List<Endpoint> catalog;

  /// The adapter under test.
  FlutterAiCommunicationsPlatform get platform;

  /// The OS changes its catalog to [next]; the adapter's own source reports it.
  Future<void> change(List<Endpoint> next);

  /// The OS moves the live route.
  Future<void> changeRoute({String? captureId, String? renderId});

  /// The OS default capture and render move to the given Endpoints.
  Future<void> changeDefault({String? captureId, String? renderId}) {
    return change([
      for (final endpoint in catalog)
        switch (endpoint.isCapture ? captureId : renderId) {
          final String id => _copy(endpoint, osDefault: id == endpoint.id),
          null => endpoint,
        },
    ]);
  }

  /// Endpoint [id] now reports [capabilities].
  Future<void> changeCapabilities(
    String id,
    EndpointCapabilities capabilities,
  ) {
    return change([
      for (final endpoint in catalog)
        endpoint.id == id
            ? _copy(endpoint, capabilities: capabilities)
            : endpoint,
    ]);
  }

  /// The `begin` and `end` observation calls the adapter's source received, in
  /// order. An adapter whose platform has no observation depth returns an empty
  /// list and lists [EndpointCatalogCase.observationForwarded] as not
  /// applicable.
  List<String> get observationCalls;

  /// Makes the adapter's enumerate of the OS catalog throw until the next
  /// [change], which is the OS recovering.
  Future<void> breakEnumerate();

  /// Releases the adapter and the drivers.
  Future<void> dispose();
}

Endpoint _copy(
  Endpoint endpoint, {
  EndpointCapabilities? capabilities,
  bool? osDefault,
}) => Endpoint(
  id: endpoint.id,
  name: endpoint.name,
  routeClass: endpoint.routeClass,
  isCapture: endpoint.isCapture,
  pairId: endpoint.pairId,
  capabilities: capabilities ?? endpoint.capabilities,
  identityHints: endpoint.identityHints,
  osDefault: osDefault ?? endpoint.osDefault,
);

/// [EndpointCatalogHarness] over [FakeCommunicationsPlatform].
final class FakeEndpointCatalogHarness extends EndpointCatalogHarness {
  /// Creates the fake platform with [initial] as its catalog.
  FakeEndpointCatalogHarness(super.initial)
    : platform = FakeCommunicationsPlatform(catalog: initial);

  @override
  final FakeCommunicationsPlatform platform;

  @override
  Future<void> change(List<Endpoint> next) async {
    catalog = List.of(next);
    platform.catalogSnapshotError = null;
    platform.publishCatalog(next);
  }

  @override
  Future<void> changeDefault({String? captureId, String? renderId}) async {
    platform.publishDefaultChanged(captureId: captureId, renderId: renderId);
    catalog = List.of(platform.catalog);
  }

  @override
  Future<void> changeCapabilities(
    String id,
    EndpointCapabilities capabilities,
  ) async {
    platform.publishCapabilitiesChanged(id, capabilities);
    catalog = List.of(platform.catalog);
  }

  @override
  Future<void> changeRoute({String? captureId, String? renderId}) async {
    platform.publishRouteChanged(captureId: captureId, renderId: renderId);
  }

  @override
  List<String> get observationCalls => [
    for (final call in platform.catalogObservationLog)
      if (call == 'beginCatalogObservation')
        'begin'
      else if (call == 'endCatalogObservation')
        'end',
  ];

  @override
  Future<void> breakEnumerate() async {
    platform.catalogSnapshotError = StateError('enumerate failed');
  }

  @override
  Future<void> dispose() => platform.dispose();
}

/// [EndpointCatalogHarness] over the shared method and event channels that
/// [MethodChannelCommunicationsPlatform] reads (iOS, Android, macOS).
///
/// Replaces the native side with a mock method handler and a mock stream
/// handler, so the adapter's own channel code runs.
final class MethodChannelEndpointCatalogHarness extends EndpointCatalogHarness {
  /// Mocks the channels, then builds the adapter with [create].
  MethodChannelEndpointCatalogHarness(
    super.initial, {
    required FlutterAiCommunicationsPlatform Function() create,
    required this._disposePlatform,
  }) {
    TestWidgetsFlutterBinding.ensureInitialized();
    _messenger.setMockMethodCallHandler(_methods, (call) async {
      switch (call.method) {
        case 'enumerateEndpoints':
          if (_failEnumerate) {
            throw PlatformException(code: 'enumerateFailed');
          }
          return [for (final endpoint in catalog) _wire(endpoint)];
        case 'beginCatalogObservation':
          _observation.add('begin');
        case 'endCatalogObservation':
          _observation.add('end');
      }
      return null;
    });
    _messenger.setMockStreamHandler(
      _events,
      MockStreamHandler.inline(
        onListen: (arguments, sink) => _sink = sink,
        onCancel: (arguments) => _sink = null,
      ),
    );
    platform = create();
  }

  static const _methods = MethodChannel('flutter_ai_communications/methods');
  static const _events = EventChannel('flutter_ai_communications/events');

  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final Future<void> Function() _disposePlatform;
  final List<String> _observation = [];
  MockStreamHandlerEventSink? _sink;
  var _failEnumerate = false;

  @override
  late final FlutterAiCommunicationsPlatform platform;

  @override
  Future<void> change(List<Endpoint> next) async {
    catalog = List.of(next);
    _failEnumerate = false;
    await _push('catalog', [for (final endpoint in next) _wire(endpoint)]);
  }

  @override
  Future<void> changeRoute({String? captureId, String? renderId}) {
    return _push('route', {'captureId': captureId, 'renderId': renderId});
  }

  @override
  List<String> get observationCalls => List.of(_observation);

  @override
  Future<void> breakEnumerate() async => _failEnumerate = true;

  Future<void> _push(String type, Object? payload) async {
    final sink = _sink;
    if (sink == null) {
      fail('The adapter never listened to the events channel.');
    }
    sink.success({'type': type, 'payload': payload});
  }

  @override
  Future<void> dispose() async {
    await _disposePlatform();
    _messenger.setMockMethodCallHandler(_methods, null);
    _messenger.setMockStreamHandler(_events, null);
  }

  static Map<String, Object?> _wire(Endpoint endpoint) => {
    'id': endpoint.id,
    'name': endpoint.name,
    'routeClass': endpoint.routeClass.name,
    'isCapture': endpoint.isCapture,
    'pairId': endpoint.pairId,
    'identityHints': endpoint.identityHints,
    'osDefault': endpoint.osDefault,
    'capabilities': {
      'aec': endpoint.capabilities.aec,
      'ns': endpoint.capabilities.ns,
      'agc': endpoint.capabilities.agc,
      'formFactor': endpoint.capabilities.formFactor.name,
      'carConnected': endpoint.capabilities.carConnected,
    },
  };
}

const _usbIn = Endpoint(
  id: 'usb-in',
  name: 'USB Headset',
  routeClass: RouteClass.wired,
  isCapture: true,
  pairId: 'usb',
  osDefault: true,
);
const _usbOut = Endpoint(
  id: 'usb-out',
  name: 'USB Headset',
  routeClass: RouteClass.wired,
  isCapture: false,
  pairId: 'usb',
  osDefault: true,
);
const _builtInIn = Endpoint(
  id: 'built-in-in',
  name: 'Built-in Microphone',
  routeClass: RouteClass.speakerphone,
  isCapture: true,
  pairId: 'built-in',
);
const _builtInOut = Endpoint(
  id: 'built-in-out',
  name: 'Built-in Speakers',
  routeClass: RouteClass.speakerphone,
  isCapture: false,
  pairId: 'built-in',
);
const _btIn = Endpoint(
  id: 'bt-in',
  name: 'Bluetooth Headset',
  routeClass: RouteClass.bluetooth,
  isCapture: true,
  pairId: 'bt',
);
const _btOut = Endpoint(
  id: 'bt-out',
  name: 'Bluetooth Headset',
  routeClass: RouteClass.bluetooth,
  isCapture: false,
  pairId: 'bt',
);

const _withoutBluetooth = [_usbIn, _usbOut, _builtInIn, _builtInOut];
const _withBluetooth = [..._withoutBluetooth, _btIn, _btOut];
const _headsetCapabilities = EndpointCapabilities(
  aec: true,
  ns: true,
  agc: true,
  formFactor: EndpointFormFactor.headset,
);

/// A contract case an adapter does not satisfy today.
///
/// The case runs. It must fail on the expectation whose `reason` contains
/// [failsAt]; any other failure, and any error from building the harness, is a
/// real failure. When the case passes, the test fails and asks for this entry
/// to be removed, so the entry leaves with the fix.
final class KnownFailing {
  /// Names the [issue] that fixes the case and the expectation it fails at.
  const KnownFailing(this.issue, {required this.failsAt});

  /// The issue that fixes the case, for example `#135`.
  final String issue;

  /// Text from the `reason` of the expectation the case fails at.
  final String failsAt;
}

/// Builds a harness whose OS catalog starts as [initial].
typedef EndpointCatalogHarnessFactory =
    Future<EndpointCatalogHarness> Function(List<Endpoint> initial);

/// What one subscriber to `endpointCatalog` saw.
final class _Watch {
  _Watch(Stream<List<Endpoint>> catalog) {
    final subscription = catalog.listen(seen.add, onError: errors.add);
    addTearDown(subscription.cancel);
  }

  final List<List<Endpoint>> seen = [];
  final List<Object> errors = [];
}

/// Lets every already-issued asynchronous step of an adapter finish. It waits
/// on event-loop turns only; nothing here depends on elapsed time.
Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// [seen] starts with `expected.first` (the replay), ends with `expected.last`,
/// and holds only catalogs from [expected], never going back to an earlier one.
void _expectReplayThenChanges(
  List<List<Endpoint>> seen,
  List<List<Endpoint>> expected,
) {
  expect(seen, isNotEmpty, reason: 'a replay arrives');
  expect(seen.first, expected.first, reason: 'replay comes first');
  expect(seen.last, expected.last, reason: 'the last change is the last event');
  var at = 0;
  for (final catalog in seen) {
    final index = expected.indexWhere((e) => listEquals(e, catalog), at);
    expect(index, greaterThanOrEqualTo(0), reason: 'unexpected $catalog');
    at = index;
  }
}

/// Registers the `endpointCatalog` contract (ADR-0034) for one adapter.
///
/// [create] builds a harness whose OS catalog starts as the given list. Every
/// case runs and asserts. A case the adapter fails today is in [knownFailing].
/// A case that cannot apply to the platform is in [notApplicable] with the
/// reason; it is reported as skipped with that reason.
void endpointCatalogContract(
  String adapter,
  EndpointCatalogHarnessFactory create, {
  Map<EndpointCatalogCase, KnownFailing> knownFailing = const {},
  Map<EndpointCatalogCase, String> notApplicable = const {},
}) {
  group('endpointCatalog contract: $adapter', () {
    void contractCase(
      EndpointCatalogCase which,
      String name,
      Future<void> Function(EndpointCatalogHarnessFactory open) body,
    ) {
      final known = knownFailing[which];
      final reasonSkipped = notApplicable[which];
      test(
        known == null ? name : 'KNOWN FAILING (${known.issue}): $name',
        () async {
          final harnesses = <EndpointCatalogHarness>[];
          Future<EndpointCatalogHarness> open(List<Endpoint> initial) async {
            try {
              final harness = await create(initial);
              harnesses.add(harness);
              return harness;
            } on Object catch (error, stack) {
              Error.throwWithStackTrace(
                StateError('The harness could not be built: $error'),
                stack,
              );
            }
          }

          addTearDown(() async {
            for (final harness in harnesses) {
              await harness.dispose();
            }
          });
          if (known == null) {
            await body(open);
            return;
          }
          try {
            await body(open);
          } on TestFailure catch (failure) {
            if (failure.message?.contains(known.failsAt) ?? false) {
              return;
            }
            rethrow;
          }
          fail(
            '${which.name} now passes. Remove it from knownFailing '
            '(${known.issue}).',
          );
        },
        skip: reasonSkipped == null ? null : 'not applicable: $reasonSkipped',
      );
    }

    contractCase(
      EndpointCatalogCase.replay,
      'a new subscriber gets the current catalog first',
      (open) async {
        final harness = await open(_withBluetooth);
        final watch = _Watch(harness.platform.endpointCatalog);
        await _settle();
        expect(watch.seen, isNotEmpty, reason: 'a replay arrives');
        expect(
          watch.seen.first,
          _withBluetooth,
          reason: 'the replay is the current catalog',
        );
      },
    );

    contractCase(EndpointCatalogCase.add, 'an added Endpoint is pushed', (
      open,
    ) async {
      final harness = await open(_withoutBluetooth);
      final watch = _Watch(harness.platform.endpointCatalog);
      await _settle();
      await harness.change(_withBluetooth);
      await _settle();
      _expectReplayThenChanges(watch.seen, [_withoutBluetooth, _withBluetooth]);
    });

    contractCase(EndpointCatalogCase.remove, 'a removed Endpoint is pushed', (
      open,
    ) async {
      final harness = await open(_withBluetooth);
      final watch = _Watch(harness.platform.endpointCatalog);
      await _settle();
      await harness.change(_withoutBluetooth);
      await _settle();
      _expectReplayThenChanges(watch.seen, [_withBluetooth, _withoutBluetooth]);
    });

    contractCase(
      EndpointCatalogCase.defaultChanged,
      'a moved OS default is pushed in the catalog',
      (open) async {
        final harness = await open(_withBluetooth);
        final watch = _Watch(harness.platform.endpointCatalog);
        await _settle();
        await harness.changeDefault(
          captureId: 'built-in-in',
          renderId: 'built-in-out',
        );
        await _settle();
        final next = List.of(harness.catalog);
        expect(
          [
            for (final endpoint in next)
              if (endpoint.osDefault) endpoint.id,
          ],
          ['built-in-in', 'built-in-out'],
          reason: 'the harness moved the default',
        );
        _expectReplayThenChanges(watch.seen, [_withBluetooth, next]);
      },
    );

    contractCase(
      EndpointCatalogCase.routeChanged,
      'a moved route reaches osRouteChanges and lastObservedRoute',
      (open) async {
        final harness = await open(_withBluetooth);
        final routes = <OsRouteChange>[];
        final subscription = harness.platform.osRouteChanges.listen(routes.add);
        addTearDown(subscription.cancel);
        await _settle();
        await harness.changeRoute(
          captureId: 'built-in-in',
          renderId: 'built-in-out',
        );
        await _settle();
        expect(
          routes,
          isNotEmpty,
          reason: 'osRouteChanges delivers the route change',
        );
        expect(routes.last.captureId, 'built-in-in', reason: 'route capture');
        expect(routes.last.renderId, 'built-in-out', reason: 'route render');
        expect(
          harness.platform.lastObservedRoute.captureId,
          'built-in-in',
          reason: 'lastObservedRoute capture',
        );
        expect(
          harness.platform.lastObservedRoute.renderId,
          'built-in-out',
          reason: 'lastObservedRoute render',
        );
      },
    );

    contractCase(
      EndpointCatalogCase.capabilityChanged,
      'a changed capability is pushed in the catalog',
      (open) async {
        final harness = await open(_withBluetooth);
        final watch = _Watch(harness.platform.endpointCatalog);
        await _settle();
        await harness.changeCapabilities('usb-in', _headsetCapabilities);
        await _settle();
        final next = List.of(harness.catalog);
        expect(
          next.firstWhere((e) => e.id == 'usb-in').capabilities,
          _headsetCapabilities,
          reason: 'the harness changed the capability',
        );
        _expectReplayThenChanges(watch.seen, [_withBluetooth, next]);
      },
    );

    contractCase(
      EndpointCatalogCase.twoSubscribers,
      'two subscribers each get the replay and every change',
      (open) async {
        final harness = await open(_withoutBluetooth);
        final first = _Watch(harness.platform.endpointCatalog);
        await _settle();
        await harness.change(_withBluetooth);
        await _settle();
        final second = _Watch(harness.platform.endpointCatalog);
        await _settle();
        expect(
          second.seen,
          isNotEmpty,
          reason: 'a late subscriber is replayed',
        );
        expect(
          second.seen.first,
          _withBluetooth,
          reason:
              'a late subscriber replays the current catalog, not the first',
        );
        await harness.change(_withoutBluetooth);
        await _settle();
        _expectReplayThenChanges(first.seen, [
          _withoutBluetooth,
          _withBluetooth,
          _withoutBluetooth,
        ]);
        _expectReplayThenChanges(second.seen, [
          _withBluetooth,
          _withoutBluetooth,
        ]);
      },
    );

    contractCase(
      EndpointCatalogCase.observationHarmless,
      'repeated begin and end observation and an end alone are harmless',
      (open) async {
        final harness = await open(_withBluetooth);
        final platform = harness.platform;
        await platform.endCatalogObservation();
        await platform.beginCatalogObservation();
        await platform.beginCatalogObservation();
        await platform.endCatalogObservation();
        await platform.endCatalogObservation();
        final watch = _Watch(platform.endpointCatalog);
        await _settle();
        await harness.change(_withoutBluetooth);
        await _settle();
        _expectReplayThenChanges(watch.seen, [
          _withBluetooth,
          _withoutBluetooth,
        ]);
      },
    );

    contractCase(
      EndpointCatalogCase.observationForwarded,
      'begin and end observation reach the source one for one, in order',
      (open) async {
        final harness = await open(_withBluetooth);
        final platform = harness.platform;
        await platform.endCatalogObservation();
        await platform.beginCatalogObservation();
        await platform.beginCatalogObservation();
        await platform.endCatalogObservation();
        await platform.endCatalogObservation();
        expect(harness.observationCalls, [
          'end',
          'begin',
          'begin',
          'end',
          'end',
        ], reason: 'observation calls are forwarded');
      },
    );

    contractCase(
      EndpointCatalogCase.quiet,
      'nothing is pushed while nothing changes',
      (open) async {
        final harness = await open(_withBluetooth);
        final watch = _Watch(harness.platform.endpointCatalog);
        await _settle();
        await _settle();
        expect(watch.seen, [_withBluetooth], reason: 'the replay and no more');
      },
    );

    contractCase(
      EndpointCatalogCase.enumerateFailure,
      'a failed first enumerate is an error event and later changes still arrive',
      (open) async {
        final harness = await open(_withBluetooth);
        await harness.breakEnumerate();
        final watch = _Watch(harness.platform.endpointCatalog);
        await _settle();
        expect(watch.errors, hasLength(1), reason: 'one error event');
        expect(watch.seen, isEmpty, reason: 'no catalog after a failure');
        await harness.change(_withoutBluetooth);
        await _settle();
        expect(watch.seen, [
          _withoutBluetooth,
        ], reason: 'a later push still arrives');
      },
    );
  });
}
