import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_ai_communications_linux/flutter_ai_communications_linux.dart';
import 'package:flutter_ai_communications_linux/src/audio_backend.dart';
import 'package:flutter_ai_communications_linux/src/linux_bluetooth_identity.dart';
import 'package:flutter_ai_communications_linux/src/pulse_ffi.dart';
import 'package:flutter_ai_communications_linux/src/route_class.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Linux adapter registers and names itself linux', () {
    FlutterAiCommunicationsPlatform.debugReset();
    FlutterAiCommunicationsLinux.registerWith();
    expect(
      FlutterAiCommunicationsPlatform.instance,
      isA<FlutterAiCommunicationsLinux>(),
    );
    expect(FlutterAiCommunicationsPlatform.instance.platformName, 'linux');
    FlutterAiCommunicationsPlatform.debugReset();
  });

  test('Linux Isolation is unavailable', () {
    final adapter = FlutterAiCommunicationsLinux();
    expect(adapter.lastIsolation.state, IsolationState.unavailable);
  });

  test('built-in analog devices pair as speakerphone', () {
    expect(
      linuxRouteClass(name: 'Built-in Audio Analog Stereo', bus: 'pci'),
      RouteClass.speakerphone,
    );
    expect(
      linuxPairId(
        routeClass: RouteClass.speakerphone,
        id: 'alsa_output.pci',
        name: 'Built-in Audio',
        card: 12,
      ),
      'card-12',
    );
  });

  test('speakerphone Pair identity follows Pulse card', () {
    expect(
      linuxPairId(
        routeClass: RouteClass.speakerphone,
        id: 'alsa_output.pci-0000_0b_00.3.iec958-stereo',
        name: 'Starship/Matisse HD Audio Controller Digital Stereo (IEC958)',
        card: 12,
      ),
      'card-12',
    );
    expect(
      linuxPairId(
        routeClass: RouteClass.speakerphone,
        id: 'alsa_output.pci-0000_0a_00.1.hdmi-stereo',
        name: 'TU104 HD Audio Controller Digital Stereo',
        card: 13,
      ),
      'card-13',
    );
  });

  test('HDMI GPU render is not paired with motherboard analog capture', () {
    final hdmi = linuxEndpointFromPulse(
      id: 'alsa_output.pci-0000_0a_00.1.hdmi-stereo',
      name: 'TU104 HD Audio Controller Digital Stereo',
      isCapture: false,
      bus: 'pci',
      card: 13,
    );
    final analogIn = linuxEndpointFromPulse(
      id: 'alsa_input.pci-0000_0b_00.3.analog-stereo',
      name: 'Starship/Matisse HD Audio Controller Analog Stereo',
      isCapture: true,
      bus: 'pci',
      card: 12,
    );
    final analogOut = linuxEndpointFromPulse(
      id: 'alsa_output.pci-0000_0b_00.3.analog-stereo',
      name: 'Starship/Matisse HD Audio Controller Analog Stereo',
      isCapture: false,
      bus: 'pci',
      card: 12,
    );
    expect(hdmi.routeClass, RouteClass.speakerphone);
    expect(analogIn.routeClass, RouteClass.speakerphone);
    expect(hdmi.pairId, 'card-13');
    expect(analogIn.pairId, 'card-12');
    expect(hdmi.pairId, isNot(analogIn.pairId));
    final groups = EndpointCatalogGroups.of([hdmi, analogIn, analogOut]);
    expect(groups.completePairs.map((pair) => pair.id), ['card-12']);
    expect(groups.unpairedRenders.map((endpoint) => endpoint.id), [hdmi.id]);
    expect(groups.unpairedCaptures, isEmpty);
  });

  test('missing card uses endpoint id', () {
    expect(
      linuxPairId(
        routeClass: RouteClass.wired,
        id: 'alsa_input.usb-Generic',
        name: 'USB Audio',
      ),
      'alsa_input.usb-Generic',
    );
    expect(
      linuxPairId(
        routeClass: RouteClass.bluetooth,
        id: 'bluez_sink.aa_bb',
        name: 'WH-1000XM5',
        card: 7,
      ),
      'card-7',
    );
  });

  test('Bluetooth and USB headsets keep their RouteClass', () {
    expect(
      linuxRouteClass(name: 'WH-1000XM5', bus: 'bluetooth'),
      RouteClass.bluetooth,
    );
    expect(
      linuxRouteClass(name: 'USB Headset', bus: 'usb', formFactor: 'headset'),
      RouteClass.wired,
    );
  });

  test('Pulse car form_factor is a car RouteClass', () {
    expect(
      linuxRouteClass(name: 'bluez_sink', bus: 'bluetooth', formFactor: 'car'),
      RouteClass.car,
    );
    expect(linuxEndpointFormFactor('car'), EndpointFormFactor.car);
    expect(linuxEndpointFormFactor('headset'), EndpointFormFactor.headset);
  });

  test('start and select report Observed from bound native devices', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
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
    expect(adapter.lastNativeFormats.capture, AudioFormat.pcm16le24k);
    expect(adapter.lastNativeFormats.playback, AudioFormat.pcm16le24k);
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
    expect(adapter.lastNativeFormats.capture, AudioFormat.pcm16le24k);
    expect(adapter.lastNativeFormats.playback, AudioFormat.pcm16le24k);
    expect(seen.last.captureId, 'built-in-in');
    expect(seen.last.renderId, 'built-in-out');
  });

  test('requested 16 kHz still reports Native Format pcm16le24k', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
    addTearDown(adapter.stopNative);
    expect(
      await adapter.startNative(
        captureId: 'usb-in',
        renderId: 'usb-out',
        captureFormat: const AudioFormat.pcm16le(sampleRate: 16000),
        playbackFormat: const AudioFormat.pcm16le(sampleRate: 16000),
      ),
      NativeGraphStart.started,
    );
    expect(adapter.lastNativeFormats.capture, AudioFormat.pcm16le24k);
    expect(adapter.lastNativeFormats.playback, AudioFormat.pcm16le24k);
  });

  test(
    'failed start emits CoverageHint.dead and clears Native Formats',
    () async {
      final backend = _RecordingBackend()..failStart = true;
      final adapter = FlutterAiCommunicationsLinux(backend: backend);
      addTearDown(adapter.stopNative);
      final seen = <CoverageHint>[];
      final sub = adapter.pathCoverage.listen(seen.add);
      addTearDown(sub.cancel);
      expect(
        await adapter.startNative(captureId: 'usb-in', renderId: 'usb-out'),
        NativeGraphStart.failed,
      );
      await Future<void>.delayed(Duration.zero);
      expect(adapter.lastNativeFormats.capture, isNull);
      expect(adapter.lastNativeFormats.playback, isNull);
      expect(seen, isNotEmpty);
      expect(seen.last.alive, isFalse);
    },
  );

  test('noiseCancelling off does not fail start', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
    addTearDown(adapter.stopNative);
    expect(
      await adapter.startNative(
        captureId: 'usb-in',
        renderId: 'usb-out',
        noiseCancelling: false,
      ),
      NativeGraphStart.started,
    );
    expect(adapter.lastNativeFormats.capture, AudioFormat.pcm16le24k);
    expect(backend.lastNoiseCancelling, isFalse);
  });

  test('noiseCancelling on is forwarded to the audio backend', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
    addTearDown(adapter.stopNative);
    expect(
      await adapter.startNative(
        captureId: 'usb-in',
        renderId: 'usb-out',
        noiseCancelling: true,
      ),
      NativeGraphStart.started,
    );
    expect(backend.lastNoiseCancelling, isTrue);
  });

  test('capture-only start does not bind render', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
    addTearDown(adapter.stopNative);

    final started = await adapter.startNative(captureId: 'usb-in');
    expect(started, NativeGraphStart.started);
    expect(adapter.lastObservedRoute.captureId, 'usb-in');
    expect(adapter.lastObservedRoute.renderId, isNull);
    expect(adapter.lastNativeFormats.capture, AudioFormat.pcm16le24k);
    expect(adapter.lastNativeFormats.playback, isNull);
  });

  test('playback-only start does not bind capture', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
    addTearDown(adapter.stopNative);

    final started = await adapter.startNative(renderId: 'usb-out');
    expect(started, NativeGraphStart.started);
    expect(adapter.lastObservedRoute.captureId, isNull);
    expect(adapter.lastObservedRoute.renderId, 'usb-out');
    expect(adapter.lastNativeFormats.capture, isNull);
    expect(adapter.lastNativeFormats.playback, AudioFormat.pcm16le24k);
  });

  test('WSLg RDP devices pair as speakerphone', () {
    expect(
      linuxRouteClass(name: 'RDP Source', bus: ''),
      RouteClass.speakerphone,
    );
    expect(linuxRouteClass(name: 'RDP Sink', bus: ''), RouteClass.speakerphone);
  });

  test('Pulse operation states match PulseAudio enum', () {
    expect(paOperationRunning, 0);
    expect(paOperationDone, 1);
    expect(paOperationCancelled, 2);
  });

  test('Pulse named device ABI matches Pulse 16 LP64 source/sink info', () {
    expect(sizeOf<Pointer<Void>>(), 8);
    expect(sizeOf<PaSampleSpec>(), 12);
    expect(sizeOf<PaChannelMap>(), 132);
    expect(sizeOf<PaCvolume>(), 132);
    final info = calloc<PaNamedDevice>();
    addTearDown(() => calloc.free(info));
    final sentinel = Pointer<PaProplist>.fromAddress(0x1000);
    info.ref.proplist = sentinel;
    info.ref.card = 12;
    expect(
      Pointer<Pointer<PaProplist>>.fromAddress(info.address + 344).value,
      sentinel,
    );
    expect(Pointer<Uint32>.fromAddress(info.address + 372).value, 12);
    expect(pulseProplist(info), sentinel);
    expect(pulseCard(info), 12);
    info.ref.proplist = Pointer<PaProplist>.fromAddress(1);
    expect(pulseProplist(info), nullptr);
    expect(pulseProplist(nullptr), nullptr);
    expect(pulseCard(nullptr), 0xffffffff);
  });

  test('Pulse form_factor and bus fill RouteClass and form factor', () {
    final tesla = linuxEndpointFromPulse(
      id: 'bluez_sink.aa_bb_cc_dd_ee_ff.a2dp_sink',
      name: 'bluez_sink',
      isCapture: false,
      bus: 'bluetooth',
      formFactor: 'car',
      card: 12,
    );
    expect(tesla.routeClass, RouteClass.car);
    expect(tesla.capabilities.formFactor, EndpointFormFactor.car);
    expect(tesla.capabilities.carConnected, isTrue);
    expect(tesla.pairId, 'card-12');
    expect(tesla.osDefault, isFalse);
  });

  test('linuxEndpointFromPulse marks Pulse OS default', () {
    final sink = linuxEndpointFromPulse(
      id: 'alsa_output.usb-Plantronics.mono-fallback',
      name: 'Plantronics Savi 8200 Office Series Mono',
      isCapture: false,
      bus: 'usb',
      osDefault: true,
    );
    expect(sink.osDefault, isTrue);
    final other = linuxEndpointFromPulse(
      id: 'alsa_output.pci-hdmi',
      name: 'HDMI',
      isCapture: false,
      bus: 'pci',
    );
    expect(other.osDefault, isFalse);
  });

  test(
    'permission probe uses the backend and does not start a Session',
    () async {
      final backend = _RecordingBackend();
      final adapter = FlutterAiCommunicationsLinux(backend: backend);
      addTearDown(adapter.stopNative);
      expect(
        await adapter.requestMicrophonePermission(),
        MicrophonePermission.granted,
      );
      expect(backend.started, isFalse);
    },
  );

  test('failed BlueZ identity leaves Pulse names', () async {
    final source = BlueZBluetoothIdentitySource(
      enumerate: () async => throw StateError('no bluetoothd'),
    );
    await source.prepare();
    expect(source.current(), isEmpty);
  });

  test('Bluetooth identity enriches matching Endpoints', () async {
    final backend = _BluetoothBackend();
    final adapter = FlutterAiCommunicationsLinux(
      backend: backend,
      bluetooth: _FixedBluetoothSource(const [
        BluetoothIdentity(
          name: 'Tesla Model Y',
          classOfDevice: 0x420,
          hints: ['Tesla'],
        ),
      ]),
    );
    addTearDown(adapter.stopNative);
    final catalog = await adapter.enumerateEndpoints();
    final tesla = catalog.firstWhere((endpoint) => endpoint.id == 'bt-in');
    expect(tesla.identityHints, ['Tesla Model Y', 'Tesla']);
    expect(tesla.capabilities.formFactor, EndpointFormFactor.car);
    expect(tesla.osDefault, isTrue);
    final teslaOut = catalog.firstWhere((endpoint) => endpoint.id == 'bt-out');
    expect(teslaOut.osDefault, isTrue);
  });

  test(
    'a headset connecting after the catalog was read renames its Endpoints',
    () async {
      final bluetooth = _ChangingBluetoothSource();
      final adapter = FlutterAiCommunicationsLinux(
        backend: _BluetoothBackend(),
        bluetooth: bluetooth,
      );
      addTearDown(adapter.stopNative);
      final seen = <List<Endpoint>>[];
      final sub = adapter.endpointCatalog.listen(seen.add);
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);
      expect(
        seen.last.firstWhere((e) => e.id == 'bt-in').identityHints,
        isNot(contains('Tesla')),
      );
      bluetooth.connect(
        const BluetoothIdentity(
          name: 'Tesla Model Y',
          classOfDevice: 0x420,
          hints: ['Tesla'],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        seen.last.firstWhere((e) => e.id == 'bt-in').identityHints,
        contains('Tesla'),
      );
      expect(bluetooth.watching, isTrue);
      await sub.cancel();
      expect(bluetooth.watching, isFalse);
    },
  );

  test('car Class of Device is a car form factor', () {
    expect(linuxFormFactorFromClassOfDevice(0x420), EndpointFormFactor.car);
  });

  test('Bluetooth prepare failure leaves Pulse catalog', () async {
    final adapter = FlutterAiCommunicationsLinux(
      backend: _RecordingBackend(),
      bluetooth: _ThrowingBluetoothSource(),
    );
    addTearDown(adapter.stopNative);
    final catalog = await adapter.enumerateEndpoints();
    await Future<void>.delayed(Duration.zero);
    expect(catalog.map((endpoint) => endpoint.id), contains('usb-in'));
  });

  test(
    'BlueZ busctl snapshot maps Class of Device and manufacturer data',
    () async {
      Future<ProcessResult> run(List<String> args) async {
        if (args.contains('tree')) {
          return ProcessResult(
            0,
            0,
            '/org/bluez/hci0/dev_A1_B2_C3_D4_E5_F6\n',
            '',
          );
        }
        final values = {
          'Alias': 's "Tesla Model Y"\n',
          'Name': 's "Tesla Model Y"\n',
          'Address': 's "A1:B2:C3:D4:E5:F6"\n',
          'Class': 'u 1056\n',
          'ManufacturerData': 'a{qv} { 301 <[ay 2 0x2d 0x01]> }\n',
        };
        final value = values[args.last];
        return ProcessResult(0, value == null ? 1 : 0, value ?? '', '');
      }

      final devices = await enumerateBluezDevices(runBusctl: run);
      expect(devices, hasLength(1));
      expect(devices.single.name, 'Tesla Model Y');
      expect(devices.single.classOfDevice, 0x420);
      expect(devices.single.address, 'A1:B2:C3:D4:E5:F6');
      expect(devices.single.hints, ['Sony']);
    },
  );

  test(
    'a BLE device without Class or ManufacturerData is still listed',
    () async {
      Future<ProcessResult> run(List<String> args) async {
        if (args.contains('tree')) {
          return ProcessResult(
            0,
            0,
            '/org/bluez/hci0/dev_C2_5A_42_B6_5F_3A\n',
            '',
          );
        }
        final values = {
          'Alias': 's "CadMouse"\n',
          'Address': 's "C2:5A:42:B6:5F:3A"\n',
        };
        final value = values[args.last];
        return ProcessResult(0, value == null ? 1 : 0, value ?? '', '');
      }

      final devices = await enumerateBluezDevices(runBusctl: run);
      expect(devices.single.name, 'CadMouse');
      expect(devices.single.classOfDevice, 0);
      expect(devices.single.hints, isEmpty);
    },
  );

  test('ManufacturerData company ids map to brand hints', () {
    expect(manufacturerHintFromCompanyId(0x012D), 'Sony');
    expect(manufacturerHintFromCompanyId(0x004C), 'Apple');
    expect(manufacturerHintFromCompanyId(0x00E0), 'Google');
    expect(manufacturerHintFromCompanyId(0x1), isNull);
    expect(
      parseBluezManufacturerCompanyIds(
        'a{qv} { 301 <[ay 4 0x2d 0x01 0x01 0x00]> 76 <[ay 2 0x4c 0x00]> }',
      ),
      [301, 76],
    );
    expect(parseBusctlString('s "Tesla Model Y"'), 'Tesla Model Y');
    expect(parseBusctlUint('u 1056'), 1056);
    expect(parseBusctlUint('u 0x420'), 0x420);
  });

  test('enumerate is one snapshot: an empty catalog is not retried', () async {
    final backend = _EmptyCatalogBackend();
    // A Bluetooth refresh that never completes cannot publish a second catalog.
    final adapter = FlutterAiCommunicationsLinux(
      backend: backend,
      bluetooth: _PendingBluetoothSource(),
    );
    addTearDown(adapter.stopNative);
    final catalog = await adapter.enumerateEndpoints();
    expect(catalog, isEmpty);
    expect(backend.enumerateCalls, 1);
  });

  test('endpoint catalog emits before startNative', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
    addTearDown(adapter.stopNative);
    final seen = <List<Endpoint>>[];
    final sub = adapter.endpointCatalog.listen(seen.add);
    addTearDown(sub.cancel);
    await Future<void>.delayed(Duration.zero);
    expect(seen, isNotEmpty);
    expect(seen.first.map((endpoint) => endpoint.id), contains('usb-in'));
  });

  test('endpoint catalog updates from deviceChanges, not a timer', () async {
    final backend = _RecordingBackend();
    final adapter = FlutterAiCommunicationsLinux(backend: backend);
    addTearDown(adapter.stopNative);
    final seen = <List<Endpoint>>[];
    final sub = adapter.endpointCatalog.listen(seen.add);
    addTearDown(sub.cancel);
    await Future<void>.delayed(Duration.zero);
    final before = seen.length;
    expect(before, greaterThan(0));
    backend.deviceEvents.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(seen.length, greaterThan(before));
  });

  test(
    'startNative keeps catalog available without a prior subscriber',
    () async {
      final backend = _RecordingBackend();
      final adapter = FlutterAiCommunicationsLinux(backend: backend);
      addTearDown(adapter.stopNative);
      expect(
        await adapter.startNative(captureId: 'usb-in', renderId: 'usb-out'),
        NativeGraphStart.started,
      );
      final seen = <List<Endpoint>>[];
      final sub = adapter.endpointCatalog.listen(seen.add);
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);
      expect(seen, isNotEmpty);
      expect(seen.first.map((endpoint) => endpoint.id), contains('usb-in'));
    },
  );

  endpointCatalogContract(
    'FlutterAiCommunicationsLinux over a backend double',
    (initial) => _LinuxBackendHarness(initial).started(),
    notApplicable: {
      EndpointCatalogCase.observationForwarded:
          'PulseAudio has no begin/end observation depth; the adapter keeps the platform no-op',
    },
  );
}

final class _RecordingBackend with DeviceWatchSupport implements AudioBackend {
  PairingSnapshot bound = const PairingSnapshot();
  var started = false;
  var failStart = false;
  var lastNoiseCancelling = true;
  final deviceEvents = StreamController<void>.broadcast();

  @override
  Stream<void> get deviceChanges => deviceEvents.stream;

  List<Endpoint> catalog = const [
    Endpoint(
      id: 'usb-in',
      name: 'USB Headset',
      routeClass: RouteClass.wired,
      isCapture: true,
      pairId: 'usb',
    ),
    Endpoint(
      id: 'usb-out',
      name: 'USB Headset',
      routeClass: RouteClass.wired,
      isCapture: false,
      pairId: 'usb',
    ),
    Endpoint(
      id: 'built-in-in',
      name: 'Built-in Audio Analog Stereo',
      routeClass: RouteClass.speakerphone,
      isCapture: true,
      pairId: linuxBuiltInPairId,
    ),
    Endpoint(
      id: 'built-in-out',
      name: 'Built-in Audio Analog Stereo',
      routeClass: RouteClass.speakerphone,
      isCapture: false,
      pairId: linuxBuiltInPairId,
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
    started = true;
    lastNoiseCancelling = noiseCancelling;
    if (failStart) {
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
  NativeFormatReport get nativeFormats => NativeFormatReport(
    capture: bound.captureId == null ? null : AudioFormat.pcm16le24k,
    playback: bound.renderId == null ? null : AudioFormat.pcm16le24k,
  );

  @override
  void flush() {}

  @override
  Stream<Uint8List> get capture => const Stream.empty();

  @override
  void dispose() {}
}

final class _EmptyCatalogBackend
    with DeviceWatchSupport
    implements AudioBackend {
  final _RecordingBackend _inner = _RecordingBackend();
  var enumerateCalls = 0;

  @override
  List<Endpoint> enumerate() {
    enumerateCalls++;
    return const [];
  }

  @override
  MicrophonePermission probePermission() => _inner.probePermission();

  @override
  NativeGraphStart start({
    String? captureId,
    String? renderId,
    bool noiseCancelling = true,
  }) => _inner.start(
    captureId: captureId,
    renderId: renderId,
    noiseCancelling: noiseCancelling,
  );

  @override
  void stop() => _inner.stop();

  @override
  void pause() => _inner.pause();

  @override
  void resume() => _inner.resume();

  @override
  void play(Uint8List bytes) => _inner.play(bytes);

  @override
  void select({String? captureId, String? renderId}) =>
      _inner.select(captureId: captureId, renderId: renderId);

  @override
  PairingSnapshot get observed => _inner.observed;

  @override
  NativeFormatReport get nativeFormats => _inner.nativeFormats;

  @override
  void flush() => _inner.flush();

  @override
  Stream<Uint8List> get capture => _inner.capture;

  @override
  void dispose() => _inner.dispose();
}

final class _ThrowingBluetoothSource
    with BluetoothWatchSupport
    implements BluetoothIdentitySource {
  @override
  List<BluetoothIdentity> current() => const [];

  @override
  Future<void> prepare() async => throw StateError('bluetooth unavailable');
}

final class _PendingBluetoothSource
    with BluetoothWatchSupport
    implements BluetoothIdentitySource {
  @override
  List<BluetoothIdentity> current() => const [];

  @override
  Future<void> prepare() => Completer<void>().future;
}

final class _ChangingBluetoothSource
    with BluetoothWatchSupport
    implements BluetoothIdentitySource {
  final _controller = StreamController<void>.broadcast();
  List<BluetoothIdentity> _devices = const [];
  var watching = false;

  void connect(BluetoothIdentity identity) {
    _devices = [identity];
    _controller.add(null);
  }

  @override
  List<BluetoothIdentity> current() => _devices;

  @override
  Future<void> prepare() async {}

  @override
  Stream<void> get changes => _controller.stream;

  @override
  void startWatch() => watching = true;

  @override
  void stopWatch() => watching = false;
}

final class _FixedBluetoothSource
    with BluetoothWatchSupport
    implements BluetoothIdentitySource {
  _FixedBluetoothSource(this._devices);

  final List<BluetoothIdentity> _devices;

  @override
  List<BluetoothIdentity> current() => _devices;

  @override
  Future<void> prepare() async {}
}

final class _BluetoothBackend with DeviceWatchSupport implements AudioBackend {
  final _RecordingBackend _inner = _RecordingBackend();

  @override
  List<Endpoint> enumerate() => [
    ..._inner.enumerate(),
    const Endpoint(
      id: 'bt-in',
      name: 'Headphones (Tesla Model Y)',
      routeClass: RouteClass.bluetooth,
      isCapture: true,
      pairId: 'bt',
      osDefault: true,
    ),
    const Endpoint(
      id: 'bt-out',
      name: 'Headphones (Tesla Model Y)',
      routeClass: RouteClass.bluetooth,
      isCapture: false,
      pairId: 'bt',
      osDefault: true,
    ),
  ];

  @override
  MicrophonePermission probePermission() => _inner.probePermission();

  @override
  NativeGraphStart start({
    String? captureId,
    String? renderId,
    bool noiseCancelling = true,
  }) => _inner.start(
    captureId: captureId,
    renderId: renderId,
    noiseCancelling: noiseCancelling,
  );

  @override
  void stop() => _inner.stop();

  @override
  void pause() => _inner.pause();

  @override
  void resume() => _inner.resume();

  @override
  void play(Uint8List bytes) => _inner.play(bytes);

  @override
  void select({String? captureId, String? renderId}) =>
      _inner.select(captureId: captureId, renderId: renderId);

  @override
  PairingSnapshot get observed => _inner.observed;

  @override
  NativeFormatReport get nativeFormats => _inner.nativeFormats;

  @override
  void flush() => _inner.flush();

  @override
  Stream<Uint8List> get capture => _inner.capture;

  @override
  void dispose() => _inner.dispose();
}

/// Drives the Linux adapter through its backend double's device events, with
/// the graph started first as a live Session has it.
final class _LinuxBackendHarness extends EndpointCatalogHarness {
  _LinuxBackendHarness(List<Endpoint> initial)
    : this._(initial, _RecordingBackend()..catalog = List.of(initial));

  _LinuxBackendHarness._(super.initial, this.backend)
    : platform = FlutterAiCommunicationsLinux(backend: backend);

  final _RecordingBackend backend;

  @override
  final FlutterAiCommunicationsLinux platform;

  Future<_LinuxBackendHarness> started() async {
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
