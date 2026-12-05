import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pcm_fixtures.dart';

/// The Debug harness through the public seam: a real [CommunicationsManager],
/// a real [Session], the fake adapter standing in for the OS, and the one
/// Endpoint catalog.
void main() {
  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;
  late Map<String, FacExtensionHandler> registered;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    platform = FakeCommunicationsPlatform();
    FlutterAiCommunicationsPlatform.instance = platform;
    manager = CommunicationsManager(platform: platform);
    registered = {};
  });

  tearDown(() async {
    await manager.session?.stop();
    FacDebugHarness.uninstall();
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  FacDebugHandle install({
    FacEndpointOverride? override,
    bool tapRealSessions = false,
  }) => FacDebugHarness.installWith(
    manager,
    debugMode: true,
    register: (name, handler) => registered[name] = handler,
    options: FacDebugOptions(
      frameDuration: const Duration(milliseconds: 10),
      override: override,
      tapRealSessions: tapRealSessions,
    ),
  )!;

  /// A Session on the saved preference alone: the injected pair, listed in the
  /// normal Endpoint preference like any other device.
  Future<void> bindInjectedFirst() => manager.bindPreference(
    const EndpointPreference(
      entries: [
        EndpointPreferenceEntry(
          renderId: FacDebugEndpoints.renderId,
          captures: [
            EndpointPreferenceCapture(id: FacDebugEndpoints.captureId),
          ],
        ),
      ],
    ),
  );

  Future<Session> ready({
    SessionPreference preference = const SessionPreference(
      processor: CaptureProcessor.passThrough(),
    ),
    SessionDirection direction = SessionDirection.duplex,
  }) async {
    final result = await manager.start(
      preference: preference,
      direction: direction,
      bargeInPolicy: BargeInPolicy.remoteVad,
    );
    expect(result, isA<StartReady>());
    return (result as StartReady).session;
  }

  Future<void> eventually(bool Function() condition) async {
    final watch = Stopwatch()..start();
    while (!condition()) {
      if (watch.elapsed > const Duration(seconds: 10)) {
        fail('condition not met in 10 s');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  bool silent(Uint8List frame) => frame.every((b) => b == 0);

  void expectNoRealDevice() {
    expect(platform.startNativeCalls, 0, reason: 'no native graph was started');
    expect(platform.nativeRunning, isFalse);
    expect(platform.selectEndpointsCalls, 0);
    expect(platform.selectedCaptureId, isNull);
    expect(platform.played, isEmpty, reason: 'nothing reached a real render');
  }

  group('the injected Endpoints chosen the normal way', () {
    test(
      'through the saved Endpoint preference: no real device is opened',
      () async {
        final handle = install();
        await bindInjectedFirst();

        final session = await ready();

        expect(
          session.diagnostics.desired.captureId,
          FacDebugEndpoints.captureId,
        );
        expect(
          session.diagnostics.desired.renderId,
          FacDebugEndpoints.renderId,
        );
        expect(session.diagnostics.preferenceControlled, isTrue);
        expect(handle.isVirtualSession, isTrue);
        expectNoRealDevice();
      },
    );

    test('through an Explicit selection', () async {
      final handle = install();

      final session = await ready(
        preference: const SessionPreference(
          captureId: FacDebugEndpoints.captureId,
          renderId: FacDebugEndpoints.renderId,
          processor: CaptureProcessor.passThrough(),
        ),
      );

      expect(session.diagnostics.preferenceControlled, isFalse);
      expect(handle.isVirtualSession, isTrue);
      expectNoRealDevice();
    });

    test('injected PCM is what the one Capture stream carries', () async {
      final handle = install();
      await bindInjectedFirst();
      final session = await ready();
      final first = <Uint8List>[];
      final second = <Uint8List>[];
      final a = session.capture.listen(first.add);
      final b = session.capture.listen(second.add);
      final clip = tonePcm(milliseconds: 200);

      expect(handle.inject(clip).accepted, isTrue);
      await eventually(() => first.any((f) => !silent(f)));
      await eventually(() => first.length >= 60);

      final start = first.indexWhere((f) => !silent(f));
      expect(
        Uint8List.fromList([
          for (final f in first.skip(start)) ...f,
        ]).sublist(0, clip.length),
        clip,
      );
      // Transport, visualizer and VOD subscribe to the same stream: same bytes.
      expect(second, first.sublist(first.length - second.length));
      await a.cancel();
      await b.cancel();
      expectNoRealDevice();
    });

    test('silence keeps the Session live with no OS capture', () async {
      install();
      await bindInjectedFirst();
      final session = await ready();
      final frames = <Uint8List>[];
      final sub = session.capture.listen(frames.add);

      await eventually(() => frames.length >= 10);

      expect(frames.every(silent), isTrue);
      expect(frames.every((f) => f.length == 480), isTrue);
      expect(session.diagnostics.captureFrameCount, greaterThanOrEqualTo(10));
      await sub.cancel();
    });

    test(
      'the OS capture is not read: a real microphone cannot leak in',
      () async {
        install();
        await bindInjectedFirst();
        final session = await ready();
        final frames = <Uint8List>[];
        final sub = session.capture.listen(frames.add);

        platform.feedCapture(
          tonePcm(milliseconds: 50, hz: 700, amplitude: 12000),
        );
        await eventually(() => frames.length >= 5);

        expect(frames.every(silent), isTrue);
        await sub.cancel();
      },
    );

    test(
      'Mute is still the Session: injected speech goes out as silence',
      () async {
        final handle = install();
        await bindInjectedFirst();
        final session = await ready();
        final frames = <Uint8List>[];
        final sub = session.capture.listen(frames.add);
        final clip = tonePcm(milliseconds: 200);

        session.mute();
        handle.inject(clip);
        await eventually(() => frames.length >= 40);
        expect(frames.every(silent), isTrue);

        session.unmute();
        frames.clear();
        handle.inject(clip);
        await eventually(() => frames.any((f) => !silent(f)));
        await sub.cancel();
      },
    );

    test(
      'playback goes to the silent output and the Playback tap, not a device',
      () async {
        final handle = install();
        await bindInjectedFirst();
        final session = await ready();
        final reply = tonePcm(milliseconds: 100, hz: 300);

        await session.play(reply);

        expect(handle.playback.read().bytes, reply);
        expect(handle.playback.format, AudioFormat.pcm16le24k);
        expectNoRealDevice();

        final over = await registered[FacDebugHarness.playbackExtension]!(
          FacDebugHarness.playbackExtension,
          {},
        );
        final body = jsonDecode(over.result!) as Map<String, Object?>;
        expect(base64.decode(body['data']! as String), reply);
      },
    );

    test(
      'stop ends the virtual Session and the next real one is real',
      () async {
        final handle = install();
        await bindInjectedFirst();
        await (await ready()).stop();
        expect(handle.isVirtualSession, isFalse);

        await manager.bindPreference(const EndpointPreference());
        final session = await ready();

        expect(handle.isVirtualSession, isFalse);
        expect(platform.startNativeCalls, 1);
        expect(
          session.diagnostics.desired.captureId,
          isNot(FacDebugEndpoints.captureId),
        );
      },
    );
  });

  group('a real Session with the harness installed is unchanged', () {
    test(
      'real devices, the OS capture, and the tap beside the real render',
      () async {
        final handle = install(tapRealSessions: true);
        final session = await ready();
        final frames = <Uint8List>[];
        final sub = session.capture.listen(frames.add);
        final os = tonePcm(milliseconds: 50, hz: 700, amplitude: 12000);

        platform.feedCapture(os);
        await eventually(() => frames.isNotEmpty);
        final reply = tonePcm(milliseconds: 20);
        await session.play(reply);

        expect(frames.single, os);
        expect(handle.isVirtualSession, isFalse);
        expect(platform.startNativeCalls, 1);
        expect(platform.played, [reply]);
        expect(handle.playback.read().bytes, reply);
        await sub.cancel();
      },
    );

    test('a mixed pair is refused, never run on the real half', () async {
      install();

      final result = await manager.start(
        preference: const SessionPreference(
          captureId: FacDebugEndpoints.captureId,
          renderId: 'speaker-out',
        ),
      );

      expect(result, isA<StartUnavailable>());
      expectNoRealDevice();
    });

    test(
      'a running real graph does not switch to an injected Endpoint',
      () async {
        install();
        final session = await ready();
        final selects = platform.selectEndpointsCalls;

        await session.select(captureId: FacDebugEndpoints.captureId);

        expect(platform.selectEndpointsCalls, selects);
        expect(platform.selectedCaptureId, isNot(FacDebugEndpoints.captureId));
      },
    );
  });

  group('the Endpoint override', () {
    test('picks by id before the saved ranking', () async {
      install(
        override: const FacEndpointOverride(
          capture: FacDebugEndpoints.captureId,
          render: FacDebugEndpoints.renderId,
        ),
      );
      // The saved ranking puts a real device first.
      await manager.bindPreference(
        const EndpointPreference(
          entries: [
            EndpointPreferenceEntry(
              renderId: 'speaker-out',
              captures: [EndpointPreferenceCapture(id: 'speaker-in')],
            ),
          ],
        ),
      );

      final session = await ready();

      expect(
        session.diagnostics.desired.captureId,
        FacDebugEndpoints.captureId,
      );
      expect(session.diagnostics.desired.renderId, FacDebugEndpoints.renderId);
      expectNoRealDevice();
    });

    test(
      'picks a real device by exact name, ahead of the default ranking',
      () async {
        install(
          override: const FacEndpointOverride(
            capture: 'Speakerphone',
            render: 'Speakerphone',
          ),
        );

        final session = await ready();

        // Without the override AirPods win (Bluetooth first).
        expect(session.diagnostics.desired.captureId, 'speaker-in');
        expect(session.diagnostics.desired.renderId, 'speaker-out');
        expect(platform.startNativeCalls, 1);
        expect(platform.selectedCaptureId, 'speaker-in');
      },
    );

    test('names an Endpoint by its display name', () async {
      final handle = FacDebugHarness.installWith(
        manager,
        debugMode: true,
        register: (name, handler) => registered[name] = handler,
        options: const FacDebugOptions(
          captureName: 'Injected microphone (test)',
          renderName: 'Injected output (silent, test)',
          override: FacEndpointOverride(
            capture: 'Injected microphone (test)',
            render: 'Injected output (silent, test)',
          ),
        ),
      )!;

      final session = await ready();

      expect(
        session.diagnostics.desired.captureId,
        FacDebugEndpoints.captureId,
      );
      expect(handle.isVirtualSession, isTrue);
      expectNoRealDevice();
    });

    test('an Endpoint it cannot find fails the start, no fallback', () async {
      install(override: const FacEndpointOverride(capture: 'no such device'));

      final result = await manager.start();

      expect(result, isA<StartUnavailable>());
      expectNoRealDevice();
    });

    test('is set and cleared at run time', () async {
      final handle = install();
      expect(
        (await manager.endpoints()).where(
          (e) => !FacDebugEndpoints.isVirtual(e.id),
        ),
        isNotEmpty,
      );

      handle.setOverride(const FacEndpointOverride.virtualOnly());
      final hidden = await manager.endpoints();
      expect(hidden.map((e) => e.id), [
        FacDebugEndpoints.captureId,
        FacDebugEndpoints.renderId,
      ]);

      handle.setOverride(null);
      expect((await manager.endpoints()).length, greaterThan(2));
    });

    test('a catalog subscriber is told when the override changes it', () async {
      final handle = install();
      final catalogs = <List<Endpoint>>[];
      final sub = manager.endpointCatalog.listen(catalogs.add);
      await eventually(() => catalogs.isNotEmpty);

      handle.setOverride(const FacEndpointOverride.virtualOnly());
      await eventually(() => catalogs.last.length == 2);

      expect(
        catalogs.last.every((e) => FacDebugEndpoints.isVirtual(e.id)),
        isTrue,
      );
      await sub.cancel();
    });
  });

  group('virtual-only fails closed', () {
    test(
      'lists nothing real, asks the OS for nothing, and starts virtual',
      () async {
        final handle = install(
          override: const FacEndpointOverride.virtualOnly(),
        );

        final catalog = await manager.endpoints();
        final session = await ready();

        expect(catalog.every((e) => FacDebugEndpoints.isVirtual(e.id)), isTrue);
        expect(handle.isVirtualSession, isTrue);
        expect(
          session.diagnostics.desired.captureId,
          FacDebugEndpoints.captureId,
        );
        expect(platform.permissionRequests, 0);
        expectNoRealDevice();
      },
    );

    test(
      'a real device named by the override is refused, not opened',
      () async {
        install(
          override: const FacEndpointOverride(
            capture: 'speaker-in',
            render: 'speaker-out',
            virtualOnly: true,
          ),
        );

        final result = await manager.start();

        expect(result, isA<StartUnavailable>());
        expectNoRealDevice();
      },
    );

    test('a real Explicit selection cannot reach the real adapter', () async {
      install(override: const FacEndpointOverride.virtualOnly());

      final session = await ready(
        preference: const SessionPreference(
          captureId: 'speaker-in',
          renderId: 'speaker-out',
        ),
      );

      // The override wins: the Session is on the injected Endpoints.
      expect(
        session.diagnostics.desired.captureId,
        FacDebugEndpoints.captureId,
      );
      expectNoRealDevice();
    });

    test(
      'a saved ranking of real devices cannot reach the real adapter',
      () async {
        install(override: const FacEndpointOverride.virtualOnly());
        await manager.bindPreference(
          const EndpointPreference(
            entries: [
              EndpointPreferenceEntry(
                renderId: 'airpods-out',
                captures: [EndpointPreferenceCapture(id: 'airpods-in')],
              ),
            ],
          ),
        );

        final session = await ready();

        expect(
          session.diagnostics.desired.renderId,
          FacDebugEndpoints.renderId,
        );
        expectNoRealDevice();
      },
    );

    test('with the override cleared the real catalog is back', () async {
      final handle = install(override: const FacEndpointOverride.virtualOnly());
      handle.setOverride(null);

      await ready();

      expect(platform.startNativeCalls, 1);
    });
  });
}
