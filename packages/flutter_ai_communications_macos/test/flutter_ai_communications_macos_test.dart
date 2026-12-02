import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications_macos/flutter_ai_communications_macos.dart';
import 'package:flutter_ai_communications_macos/src/audio_backend.dart';
import 'package:flutter_ai_communications_macos/src/macos_voice_processing_policy.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('macOS adapter registers and names itself macos', () {
    FlutterAiCommunicationsPlatform.debugReset();
    FlutterAiCommunicationsMacos.registerWith();
    expect(
      FlutterAiCommunicationsPlatform.instance,
      isA<FlutterAiCommunicationsMacos>(),
    );
    expect(FlutterAiCommunicationsPlatform.instance.platformName, 'macos');
    FlutterAiCommunicationsPlatform.debugReset();
  });

  test('the native plugin observes capabilities after start', () {
    expect(
      FlutterAiCommunicationsMacos().observesCapabilitiesAfterStart,
      isTrue,
    );
    expect(
      FlutterAiCommunicationsMacos(
        backend: _RecordingBackend(),
      ).observesCapabilitiesAfterStart,
      isFalse,
    );
  });

  test('macOS Isolation is unavailable', () {
    final adapter = FlutterAiCommunicationsMacos(backend: _RecordingBackend());
    expect(adapter.lastIsolation.state, IsolationState.unavailable);
  });

  test('macOS duplex policy keeps capture and playback on one engine', () {
    expect(MacosVoiceProcessingPolicy.usesSingleDuplexEngine, isTrue);
    expect(MacosVoiceProcessingPolicy.playbackMustShareCaptureEngine, isTrue);
    expect(
      MacosVoiceProcessingPolicy.mixerMustConnectToOutputOnSameEngine,
      isTrue,
    );
    expect(MacosVoiceProcessingPolicy.isolationState, 'unavailable');
  });

  test('capture-only does not attach playback', () {
    expect(MacosVoiceProcessingPolicy.wantsCapture('usb-in', null), isTrue);
    expect(MacosVoiceProcessingPolicy.wantsPlayback('usb-in', null), isFalse);
  });

  test('playback-only does not attach capture', () {
    expect(MacosVoiceProcessingPolicy.wantsCapture(null, 'usb-out'), isFalse);
    expect(MacosVoiceProcessingPolicy.wantsPlayback(null, 'usb-out'), isTrue);
  });

  test('start and select report Observed from bound native devices', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsMacos(backend: backend);
    final seen = <OsRouteChange>[];
    final sub = adapter.osRouteChanges.listen(seen.add);
    addTearDown(() async {
      await sub.cancel();
      await adapter.stopNative();
    });

    expect(adapter.lastObservedRoute.captureId, isNull);
    expect(adapter.lastObservedRoute.renderId, isNull);

    final started = await adapter.startNative(
      captureId: 'usb-in',
      renderId: 'usb-out',
    );
    expect(started, NativeGraphStart.started);
    expect(adapter.lastObservedRoute.captureId, 'usb-in');
    expect(adapter.lastObservedRoute.renderId, 'usb-out');
    expect(seen, isNotEmpty);
    expect(seen.last.captureId, 'usb-in');
    expect(seen.last.renderId, 'usb-out');
    expect(seen.last.generation, isNotNull);

    await adapter.selectEndpoints(
      captureId: 'built-in-in',
      renderId: 'built-in-out',
    );
    expect(adapter.lastObservedRoute.captureId, 'built-in-in');
    expect(adapter.lastObservedRoute.renderId, 'built-in-out');
    expect(seen.last.captureId, 'built-in-in');
    expect(seen.last.renderId, 'built-in-out');

    await adapter.selectEndpoints(captureId: 'usb-in', renderId: 'usb-out');
    expect(adapter.lastObservedRoute.captureId, 'usb-in');
    expect(adapter.lastObservedRoute.renderId, 'usb-out');
    expect(seen.last.captureId, 'usb-in');
    expect(seen.last.renderId, 'usb-out');
  });

  test('capture-only start does not bind render', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsMacos(backend: backend);
    addTearDown(adapter.stopNative);

    final started = await adapter.startNative(captureId: 'usb-in');
    expect(started, NativeGraphStart.started);
    expect(adapter.lastObservedRoute.captureId, 'usb-in');
    expect(adapter.lastObservedRoute.renderId, isNull);
  });

  test('playback-only start does not bind capture', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsMacos(backend: backend);
    addTearDown(adapter.stopNative);

    final started = await adapter.startNative(renderId: 'usb-out');
    expect(started, NativeGraphStart.started);
    expect(adapter.lastObservedRoute.captureId, isNull);
    expect(adapter.lastObservedRoute.renderId, 'usb-out');
  });

  test('bind failure does not report the requested UID', () async {
    final backend = _RecordingBackend()..failBind = true;
    final adapter = FlutterAiCommunicationsMacos(backend: backend);
    addTearDown(adapter.stopNative);

    final started = await adapter.startNative(
      captureId: 'usb-in',
      renderId: 'usb-out',
    );
    expect(started, NativeGraphStart.failed);
    expect(adapter.lastObservedRoute.captureId, isNot('usb-in'));
    expect(adapter.lastObservedRoute.renderId, isNot('usb-out'));
  });

  test(
    'startNative arms no timer; the Observed route is pushed by the backend event',
    () async {
      var timersCreated = 0;
      final backend = _RecordingBackend();
      final adapter = FlutterAiCommunicationsMacos(backend: backend);
      final seen = <OsRouteChange>[];
      final sub = adapter.osRouteChanges.listen(seen.add);
      addTearDown(() async {
        await sub.cancel();
        await adapter.stopNative();
        await backend.deviceEvents.close();
      });

      final started = await runZoned(
        () => adapter.startNative(captureId: 'usb-in', renderId: 'usb-out'),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            timersCreated++;
            return parent.createTimer(zone, duration, callback);
          },
          createPeriodicTimer: (self, parent, zone, period, callback) {
            timersCreated++;
            return parent.createPeriodicTimer(zone, period, callback);
          },
        ),
      );
      expect(started, NativeGraphStart.started);
      expect(timersCreated, 0, reason: 'a timer would poll the backend');

      backend.bound = const PairingSnapshot(
        captureId: 'built-in-in',
        renderId: 'built-in-out',
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        adapter.lastObservedRoute.captureId,
        'usb-in',
        reason: 'nothing noticed the move before the backend event',
      );

      backend.deviceEvents.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(adapter.lastObservedRoute.captureId, 'built-in-in');
      expect(adapter.lastObservedRoute.renderId, 'built-in-out');
      expect(seen.last.captureId, 'built-in-in');
      expect(seen.last.renderId, 'built-in-out');
    },
  );

  test(
    'a failing enumerate on a device event is logged and the route is still pushed (#159)',
    () async {
      final backend = _RecordingBackend();
      final adapter = FlutterAiCommunicationsMacos(backend: backend);
      final seen = <OsRouteChange>[];
      final records = <LogRecord>[];
      final routeSub = adapter.osRouteChanges.listen(seen.add);
      final logSub = Logger.root.onRecord.listen(records.add);
      addTearDown(() async {
        await routeSub.cancel();
        await logSub.cancel();
        await adapter.stopNative();
        await backend.deviceEvents.close();
      });
      await adapter.startNative(captureId: 'usb-in', renderId: 'usb-out');

      final failure = StateError('enumerate failed');
      backend.enumerateError = failure;
      backend.bound = const PairingSnapshot(
        captureId: 'built-in-in',
        renderId: 'built-in-out',
      );
      backend.deviceEvents.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(seen.last.captureId, 'built-in-in');
      expect(seen.last.renderId, 'built-in-out');
      final warning = records.singleWhere(
        (record) => record.level == Level.WARNING,
      );
      expect(warning.loggerName, 'FlutterAiCommunicationsMacos');
      expect(warning.error, same(failure));
    },
  );

  endpointCatalogContract(
    'FlutterAiCommunicationsMacos injected backend',
    (initial) => _MacosBackendHarness(initial).started(),
    notApplicable: {
      EndpointCatalogCase.observationForwarded:
          'the injected backend has no begin/end observation; the channel path below covers it',
    },
  );

  endpointCatalogContract('FlutterAiCommunicationsMacos over the channels', (
    initial,
  ) async {
    late FlutterAiCommunicationsMacos adapter;
    return MethodChannelEndpointCatalogHarness(
      initial,
      create: () => adapter = FlutterAiCommunicationsMacos(),
      disposePlatform: () => adapter.stopNative(),
    );
  });
}

final class _RecordingBackend with DeviceWatchSupport implements AudioBackend {
  PairingSnapshot bound = const PairingSnapshot();
  var failBind = false;
  final deviceEvents = StreamController<void>.broadcast();

  @override
  Stream<void> get deviceChanges => deviceEvents.stream;

  List<Endpoint> catalog = const [
    Endpoint(
      id: 'usb-in',
      name: 'USB Audio',
      routeClass: RouteClass.wired,
      isCapture: true,
      pairId: 'usb',
    ),
    Endpoint(
      id: 'usb-out',
      name: 'USB Audio',
      routeClass: RouteClass.wired,
      isCapture: false,
      pairId: 'usb',
    ),
    Endpoint(
      id: 'built-in-in',
      name: 'MacBook Pro Microphone',
      routeClass: RouteClass.speakerphone,
      isCapture: true,
      pairId: _builtInPairId,
    ),
    Endpoint(
      id: 'built-in-out',
      name: 'MacBook Pro Speakers',
      routeClass: RouteClass.speakerphone,
      isCapture: false,
      pairId: _builtInPairId,
    ),
  ];

  Object? enumerateError;

  @override
  List<Endpoint> enumerate() {
    final error = enumerateError;
    if (error != null) {
      throw error;
    }
    return catalog;
  }

  @override
  MicrophonePermission probePermission() => MicrophonePermission.granted;

  @override
  NativeGraphStart start({
    String? captureId,
    String? renderId,
    bool noiseCancelling = true,
  }) {
    if (failBind) {
      bound = const PairingSnapshot();
      return NativeGraphStart.failed;
    }
    final capture = captureId == null || captureId.isEmpty ? null : captureId;
    final render = renderId == null || renderId.isEmpty ? null : renderId;
    final wantCapture = capture != null || render == null;
    final wantRender = render != null || capture == null;
    bound = PairingSnapshot(
      captureId: wantCapture ? capture ?? 'built-in-in' : null,
      renderId: wantRender ? render ?? 'built-in-out' : null,
    );
    return NativeGraphStart.started;
  }

  @override
  void stop() {}

  @override
  void pause() {}

  @override
  void resume() {}

  @override
  void play(Uint8List bytes) {}

  @override
  void select({String? captureId, String? renderId}) {
    bound = PairingSnapshot(
      captureId: captureId ?? bound.captureId,
      renderId: renderId ?? bound.renderId,
    );
  }

  @override
  PairingSnapshot get observed => bound;

  @override
  void flush() {}

  @override
  Stream<Uint8List> get capture => const Stream.empty();

  @override
  void dispose() {}
}

/// Drives the macOS (injected backend) adapter through its backend double's device events, with
/// the graph started first as a live Session has it.
final class _MacosBackendHarness extends EndpointCatalogHarness {
  _MacosBackendHarness(List<Endpoint> initial)
    : this._(initial, _RecordingBackend()..catalog = List.of(initial));

  _MacosBackendHarness._(super.initial, this.backend)
    : platform = FlutterAiCommunicationsMacos(backend: backend);

  final _RecordingBackend backend;

  @override
  final FlutterAiCommunicationsMacos platform;

  Future<_MacosBackendHarness> started() async {
    await platform.startNative(captureId: 'usb-in', renderId: 'usb-out');
    return this;
  }

  @override
  Future<void> change(List<Endpoint> next) async {
    catalog = List.of(next);
    backend.enumerateError = null;
    backend.catalog = List.of(next);
    backend.deviceEvents.add(null);
  }

  @override
  Future<void> changeRoute({String? captureId, String? renderId}) async {
    backend.bound = PairingSnapshot(captureId: captureId, renderId: renderId);
    backend.deviceEvents.add(null);
  }

  @override
  List<String> get observationCalls => const [];

  @override
  Future<void> breakEnumerate() async {
    backend.enumerateError = StateError('enumerate failed');
  }

  @override
  Future<void> dispose() async {
    await platform.stopNative();
    await backend.deviceEvents.close();
  }
}

/// Pair key the native plugin gives the built-in microphone and speakers.
const _builtInPairId = 'built-in';
