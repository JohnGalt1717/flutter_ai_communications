import 'dart:async';

import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications/src/debug/debug_endpoint_platform.dart';
import 'package:flutter_ai_communications/src/debug/forwarding_platform.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

import 'manual_clock.dart';

/// An adapter in front of the fake whose starts answer when the test says, so
/// two starts can be in flight at once and finish in either order.
final class _Gated extends ForwardingPlatform {
  _Gated(super.inner);

  final injected = <InjectedVideoKind, Completer<void>>{};
  Completer<void>? cameraGate;
  Completer<void>? screenGate;
  Completer<void>? selectGate;

  /// A device start or select throws this once its gate opens.
  Object? deviceError;

  @override
  Future<void> selectCameraNative(String cameraId) async {
    await selectGate?.future;
    if (deviceError != null && selectGate != null) {
      throw deviceError!;
    }
    return inner.selectCameraNative(cameraId);
  }

  @override
  Future<NativeGraphStart> startInjectedVideoNative(
    InjectedVideoKind kind, {
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async {
    await injected[kind]?.future;
    return inner.startInjectedVideoNative(
      kind,
      format: format,
      enabled: enabled,
      muted: muted,
    );
  }

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
    await cameraGate?.future;
    if (deviceError != null && cameraGate != null) {
      throw deviceError!;
    }
    return inner.startCameraNative(
      cameraId: cameraId,
      videoFormat: videoFormat,
      enabled: enabled,
      muted: muted,
    );
  }

  @override
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) async {
    await screenGate?.future;
    if (deviceError != null && screenGate != null) {
      throw deviceError!;
    }
    return inner.startScreenShareNative(
      sourceId: sourceId,
      includeSystemAudio: includeSystemAudio,
      cursor: cursor,
      motion: motion,
    );
  }
}

/// A start that answers after another one began must not leave the injected
/// flag up: with it up, a closed Session's calls reach the adapter's graph,
/// which may be a real one by then.
void main() {
  late FakeCommunicationsPlatform fake;
  late _Gated gated;
  late DebugEndpointPlatform decorator;
  late ManualClock clock;

  setUp(() {
    fake = FakeCommunicationsPlatform()
      ..injectedKinds = {InjectedVideoKind.camera, InjectedVideoKind.screen};
    gated = _Gated(fake);
    clock = ManualClock();
    decorator = DebugEndpointPlatform(
      gated,
      source: InjectedCaptureSource(),
      tap: PlaybackTap(capacity: 1024),
      cameraSource: InjectedVideoSource(
        kind: InjectedVideoKind.camera,
        periodic: clock.periodic,
      ),
      screenSource: InjectedVideoSource(
        kind: InjectedVideoKind.screen,
        periodic: clock.periodic,
      ),
    );
  });

  tearDown(() async {
    await decorator.dispose();
    await fake.dispose();
  });

  /// Everything a closed Session may not do on a real camera.
  Future<void> expectCameraShut() async {
    fake.deviceCalls.clear();
    fake.attachedProductionVideoPathTokens.clear();
    decorator.setOverride(const FacEndpointOverride.virtualOnly());

    await decorator.attachProductionVideoPathNative(token: 't');
    await decorator.setCameraEnabledNative(true);
    await decorator.setMuteVideoNative(false);

    expect(fake.attachedProductionVideoPathTokens, isEmpty);
    expect(decorator.lastVideoSurface, isNull);
    expect(await decorator.captureStillNative(), isNull);
    expect(
      await decorator.setVideoProcessorNative(const BlurVideoProcessor()),
      NativeProcessorResult.unavailable,
    );
    expect(fake.deviceCalls, isEmpty);
  }

  Future<void> expectScreenShut() async {
    fake.deviceCalls.clear();
    fake.attachedScreenProductionVideoPathTokens.clear();
    decorator.setOverride(const FacEndpointOverride.virtualOnly());

    await decorator.attachScreenProductionVideoPathNative(token: 't');

    expect(fake.attachedScreenProductionVideoPathTokens, isEmpty);
    expect(decorator.lastScreenSurface, isNull);
    expect(await decorator.captureScreenStillNative(), isNull);
    expect(await decorator.setIncludeSystemAudioNative(true), isFalse);
    expect(fake.deviceCalls, isEmpty);
  }

  group('camera', () {
    test(
      'an injected start answered after a device start raises no flag',
      () async {
        gated.injected[InjectedVideoKind.camera] = Completer<void>();
        final injected = decorator.startCameraNative(
          cameraId: FacDebugEndpoints.cameraId,
        );
        await pumpEventQueue();

        // The device camera opens while the injected start is still pending.
        expect(
          await decorator.startCameraNative(cameraId: 'front'),
          NativeGraphStart.started,
        );
        gated.injected[InjectedVideoKind.camera]!.complete();

        expect(await injected, NativeGraphStart.unavailable);
        expect(decorator.cameraSource.isActive, isFalse);
        await expectCameraShut();
      },
    );

    test(
      'a device start answered after an injected one fails closed',
      () async {
        gated.cameraGate = Completer<void>();
        final device = decorator.startCameraNative(cameraId: 'front');
        await pumpEventQueue();

        expect(
          await decorator.startCameraNative(
            cameraId: FacDebugEndpoints.cameraId,
          ),
          NativeGraphStart.started,
        );
        expect(decorator.cameraSource.isActive, isTrue);
        gated.cameraGate!.complete();
        await device;

        // Which graph the adapter ended on is unknown: the flag is down.
        expect(decorator.cameraSource.isActive, isFalse);
        await expectCameraShut();
      },
    );

    test('a device start that throws after an injected one still fails '
        'closed', () async {
      gated
        ..cameraGate = Completer<void>()
        ..deviceError = StateError('device start failed');
      final device = decorator.startCameraNative(cameraId: 'front');
      final thrown = expectLater(device, throwsStateError);
      await pumpEventQueue();

      expect(
        await decorator.startCameraNative(cameraId: FacDebugEndpoints.cameraId),
        NativeGraphStart.started,
      );
      expect(decorator.cameraSource.isActive, isTrue);
      gated.cameraGate!.complete();
      await thrown;

      expect(decorator.cameraSource.isActive, isFalse);
      await expectCameraShut();
    });

    test('a device pick that throws after an injected start still fails '
        'closed', () async {
      gated
        ..selectGate = Completer<void>()
        ..deviceError = StateError('device pick failed');
      final pick = decorator.selectCameraNative('front');
      final thrown = expectLater(pick, throwsStateError);
      await pumpEventQueue();

      expect(
        await decorator.startCameraNative(cameraId: FacDebugEndpoints.cameraId),
        NativeGraphStart.started,
      );
      expect(decorator.cameraSource.isActive, isTrue);
      gated.selectGate!.complete();
      await thrown;

      expect(decorator.cameraSource.isActive, isFalse);
      await expectCameraShut();
    });

    test('a stop while the injected start is in flight wins', () async {
      gated.injected[InjectedVideoKind.camera] = Completer<void>();
      final injected = decorator.startCameraNative(
        cameraId: FacDebugEndpoints.cameraId,
      );
      await pumpEventQueue();

      await decorator.stopCameraNative();
      gated.injected[InjectedVideoKind.camera]!.complete();

      expect(await injected, NativeGraphStart.unavailable);
      expect(decorator.cameraSource.isActive, isFalse);
      await expectCameraShut();
    });

    test('undisturbed, the injected start still raises the flag', () async {
      expect(
        await decorator.startCameraNative(cameraId: FacDebugEndpoints.cameraId),
        NativeGraphStart.started,
      );
      decorator.setOverride(const FacEndpointOverride.virtualOnly());
      fake.deviceCalls.clear();

      await decorator.setCameraEnabledNative(true);

      expect(decorator.lastVideoSurface, isNotNull);
      expect(fake.cameraRunning, isTrue);
      expect(fake.deviceCalls, isEmpty);
    });
  });

  group('dispose', () {
    test(
      'ends every catalog subscription and forwards no real catalog',
      () async {
        final endpoints = <List<String>>[];
        final cameras = <List<String>>[];
        final screens = <List<String>>[];
        var done = 0;
        final subscriptions = [
          decorator.endpointCatalog
              .map((c) => [for (final e in c) e.id])
              .listen(endpoints.add, onDone: () => done++),
          decorator.cameraCatalog
              .map((c) => [for (final e in c) e.id])
              .listen(cameras.add, onDone: () => done++),
          decorator.screenSourceCatalog
              .map((c) => [for (final e in c) e.id])
              .listen(screens.add, onDone: () => done++),
        ];
        await pumpEventQueue();
        final seen = endpoints.length + cameras.length + screens.length;

        await decorator.dispose();
        await pumpEventQueue();
        fake
          ..publishCameras(const [CameraEndpoint(id: 'leak', name: 'Leak')])
          ..publishCatalog(const [
            Endpoint(
              id: 'leak',
              name: 'Leak',
              routeClass: RouteClass.handset,
              isCapture: false,
            ),
          ])
          ..screenCatalogController.add(const [
            ScreenSource(
              id: 'leak',
              name: 'Leak',
              kind: ScreenSourceKind.display,
            ),
          ]);
        await pumpEventQueue();

        expect(done, 3, reason: 'every subscription completes on dispose');
        expect(endpoints.length + cameras.length + screens.length, seen);
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
      },
    );
  });

  group('screen', () {
    test(
      'an injected start answered after a device start raises no flag',
      () async {
        gated.injected[InjectedVideoKind.screen] = Completer<void>();
        final injected = decorator.startScreenShareNative(
          sourceId: FacDebugEndpoints.screenId,
        );
        await pumpEventQueue();

        expect(
          await decorator.startScreenShareNative(sourceId: 'display-0'),
          NativeGraphStart.started,
        );
        gated.injected[InjectedVideoKind.screen]!.complete();

        expect(await injected, NativeGraphStart.unavailable);
        expect(decorator.screenSource.isActive, isFalse);
        await expectScreenShut();
      },
    );

    test(
      'a device start answered after an injected one fails closed',
      () async {
        gated.screenGate = Completer<void>();
        final device = decorator.startScreenShareNative(sourceId: 'display-0');
        await pumpEventQueue();

        expect(
          await decorator.startScreenShareNative(
            sourceId: FacDebugEndpoints.screenId,
          ),
          NativeGraphStart.started,
        );
        expect(decorator.screenSource.isActive, isTrue);
        gated.screenGate!.complete();
        await device;

        expect(decorator.screenSource.isActive, isFalse);
        await expectScreenShut();
      },
    );

    test('a device start that throws after an injected one still fails '
        'closed', () async {
      gated
        ..screenGate = Completer<void>()
        ..deviceError = StateError('device start failed');
      final device = decorator.startScreenShareNative(sourceId: 'display-0');
      final thrown = expectLater(device, throwsStateError);
      await pumpEventQueue();

      expect(
        await decorator.startScreenShareNative(
          sourceId: FacDebugEndpoints.screenId,
        ),
        NativeGraphStart.started,
      );
      expect(decorator.screenSource.isActive, isTrue);
      gated.screenGate!.complete();
      await thrown;

      expect(decorator.screenSource.isActive, isFalse);
      await expectScreenShut();
    });

    test('a stop while the injected start is in flight wins', () async {
      gated.injected[InjectedVideoKind.screen] = Completer<void>();
      final injected = decorator.startScreenShareNative(
        sourceId: FacDebugEndpoints.screenId,
      );
      await pumpEventQueue();

      await decorator.stopScreenShareNative();
      gated.injected[InjectedVideoKind.screen]!.complete();

      expect(await injected, NativeGraphStart.unavailable);
      expect(decorator.screenSource.isActive, isFalse);
      await expectScreenShut();
    });
  });
}
