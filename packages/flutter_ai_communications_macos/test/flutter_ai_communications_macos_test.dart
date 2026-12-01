import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications_macos/flutter_ai_communications_macos.dart';
import 'package:flutter_ai_communications_macos/src/audio_backend.dart';
import 'package:flutter_ai_communications_macos/src/macos_voice_processing_policy.dart';
import 'package:flutter_ai_communications_macos/src/route_class.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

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
      FlutterAiCommunicationsMacos(backend: _RecordingBackend())
          .observesCapabilitiesAfterStart,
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

  test('built-in speakers pair as speakerphone from transport bltn', () {
    expect(
      macosRouteClass(name: 'MacBook Pro Microphone', transport: 'bltn'),
      RouteClass.speakerphone,
    );
    expect(
      macosPairId(
        routeClass: RouteClass.speakerphone,
        id: 'BuiltInMicrophoneDevice',
        name: 'MacBook Pro Microphone',
        uid: 'BuiltInMicrophoneDevice',
        transport: 'bltn',
      ),
      macosBuiltInPairId,
    );
    expect(
      macosPairId(
        routeClass: RouteClass.speakerphone,
        id: 'BuiltInSpeakerDevice',
        name: 'MacBook Pro Speakers',
        uid: 'BuiltInSpeakerDevice',
        transport: 'bltn',
      ),
      macosBuiltInPairId,
    );
  });

  test('a pci transport is a wired device with its own Pair (#122)', () {
    expect(
      macosRouteClass(name: 'Built-in Microphone', transport: 'pci'),
      RouteClass.wired,
    );
    String pair(String uid, {List<String> related = const []}) => macosPairId(
      routeClass: RouteClass.wired,
      id: uid,
      name: 'PCIe Interface',
      uid: uid,
      transport: 'pci',
      relatedUids: related,
    );
    final builtInSpeakers = macosPairId(
      routeClass: RouteClass.speakerphone,
      id: 'BuiltInSpeakerDevice',
      name: 'MacBook Pro Speakers',
      uid: 'BuiltInSpeakerDevice',
      transport: 'bltn',
    );

    // The card's input and output are one Pair; the speakers are another.
    expect(
      pair('PcieInput', related: ['PcieOutput']),
      pair('PcieOutput', related: ['PcieInput']),
    );
    expect(pair('PcieInput', related: ['PcieOutput']), 'PcieInput|PcieOutput');
    expect(pair('PcieInput'), isNot(builtInSpeakers));
    expect(builtInSpeakers, macosBuiltInPairId);
  });

  test('USB name containing speaker stays wired, not built-in', () {
    expect(
      macosRouteClass(name: 'USB Audio Speakers', transport: 'usb '),
      RouteClass.wired,
    );
    expect(
      macosPairId(
        routeClass: RouteClass.wired,
        id: 'AppleUSBAudioEngine:Generic:USB Audio:1141200:1',
        name: 'USB Audio Speakers',
        uid: 'AppleUSBAudioEngine:Generic:USB Audio:1141200:1',
        transport: 'usb ',
        relatedUids: const [
          'AppleUSBAudioEngine:Generic:USB Audio:1141200:1',
          'AppleUSBAudioEngine:Generic:USB Audio:1141200:2',
        ],
      ),
      'AppleUSBAudioEngine:Generic:USB Audio:1141200:1|'
      'AppleUSBAudioEngine:Generic:USB Audio:1141200:2',
    );
  });

  test('unrelated USB devices with the same name stay separate', () {
    expect(
      macosPairId(
        routeClass: RouteClass.wired,
        id: 'dock-a:3',
        name: 'USB Audio',
        uid: 'dock-a:3',
        transport: 'usb ',
        relatedUids: const ['dock-a:3', 'dock-a:4'],
      ),
      isNot(
        macosPairId(
          routeClass: RouteClass.wired,
          id: 'dock-b:3',
          name: 'USB Audio',
          uid: 'dock-b:3',
          transport: 'usb ',
          relatedUids: const ['dock-b:3', 'dock-b:4'],
        ),
      ),
    );
  });

  test('Bluetooth input and output UIDs share the address Pair identity', () {
    expect(
      macosPairId(
        routeClass: RouteClass.bluetooth,
        id: 'F3-A2-14-A9-1D-F8:input',
        name: 'AirPods Microphone',
        uid: 'F3-A2-14-A9-1D-F8:input',
        transport: 'blue',
      ),
      'F3-A2-14-A9-1D-F8',
    );
    expect(
      macosPairId(
        routeClass: RouteClass.bluetooth,
        id: 'F3-A2-14-A9-1D-F8:output',
        name: 'AirPods',
        uid: 'F3-A2-14-A9-1D-F8:output',
        transport: 'blue',
      ),
      'F3-A2-14-A9-1D-F8',
    );
  });

  test('Bluetooth and USB headsets keep their RouteClass', () {
    expect(
      macosRouteClass(name: 'AirPods', transport: 'blue'),
      RouteClass.bluetooth,
    );
    expect(
      macosRouteClass(name: 'AirPods', transport: 'blea'),
      RouteClass.bluetooth,
    );
    expect(
      macosPairId(
        routeClass: RouteClass.bluetooth,
        id: 'AA:BB:input',
        name: 'AirPods',
        uid: 'F3-A2-14-A9-1D-F8:input',
        transport: 'blea',
      ),
      'F3-A2-14-A9-1D-F8',
    );
    expect(
      macosRouteClass(name: 'USB Headset', transport: 'usb'),
      RouteClass.wired,
    );
  });

  test('virtual and aggregate Core Audio devices stay out of the catalog', () {
    expect(
      macosIsCatalogEndpoint(name: 'Microsoft Teams Audio', transport: 'virt'),
      isFalse,
    );
    expect(
      macosIsCatalogEndpoint(
        name: 'CADDefaultDeviceAggregate',
        transport: 'grup',
      ),
      isFalse,
    );
    expect(
      macosIsCatalogEndpoint(name: 'Device Aggregate', transport: 'fgrp'),
      isFalse,
    );
    expect(
      macosIsCatalogEndpoint(name: 'Device Aggregate', transport: 'auto'),
      isFalse,
    );
    expect(
      macosIsCatalogEndpoint(name: 'Microsoft Teams Audio', transport: ''),
      isFalse,
    );
    expect(
      macosIsCatalogEndpoint(name: 'CADDefaultDeviceAggregate', transport: ''),
      isFalse,
    );
    expect(
      macosIsCatalogEndpoint(name: 'MacBook Pro Speakers', hidden: true),
      isFalse,
    );
  });

  test('physical Core Audio devices stay in the catalog', () {
    expect(
      macosIsCatalogEndpoint(name: 'MacBook Pro Speakers', transport: 'bltn'),
      isTrue,
    );
    expect(
      macosIsCatalogEndpoint(name: 'Realtek USB2.0 Audio', transport: 'usb'),
      isTrue,
    );
    expect(macosIsCatalogEndpoint(name: 'AirPods', transport: 'blue'), isTrue);
    expect(
      macosIsCatalogEndpoint(name: 'DELL U3219Q', transport: 'dprt'),
      isTrue,
    );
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

  test('startNative arms no timer; the Observed route is pushed by the backend event', () async {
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
  });

  endpointCatalogContract(
    'FlutterAiCommunicationsMacos injected backend',
    (initial) => _MacosBackendHarness(initial).started(),
    notApplicable: {
      EndpointCatalogCase.observationForwarded: 'the injected backend has no begin/end observation; the channel path below covers it',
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
      pairId: macosBuiltInPairId,
    ),
    Endpoint(
      id: 'built-in-out',
      name: 'MacBook Pro Speakers',
      routeClass: RouteClass.speakerphone,
      isCapture: false,
      pairId: macosBuiltInPairId,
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
