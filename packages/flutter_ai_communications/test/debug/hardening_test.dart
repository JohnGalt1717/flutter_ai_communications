import 'dart:convert';

import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications/src/debug/debug_endpoint_platform.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pcm_fixtures.dart';

/// Regressions from the security review of the Debug harness (ADR-0035).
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

  FacDebugHandle install({FacDebugOptions options = const FacDebugOptions()}) =>
      FacDebugHarness.installWith(
        manager,
        debugMode: true,
        register: (name, handler) => registered[name] = handler,
        options: options,
      )!;

  Future<Map<String, Object?>> call(
    String name,
    Map<String, String> params,
  ) async {
    final response = await registered[name]!(name, params);
    return jsonDecode(response.result!) as Map<String, Object?>;
  }

  group('B2: virtual-only cannot be undone into a real device mid-start', () {
    test(
      'clearing it after the start began never reaches a real device',
      () async {
        final handle = install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );

        final started = manager
            .start(); // Runs to the first await, the permission.
        handle.setOverride(null);
        final result = await started;

        expect(platform.startNativeCalls, 0);
        expect(platform.permissionRequests, 0);
        expect(platform.selectEndpointsCalls, 0);
        // The override the start began with is the one it keeps.
        expect(result, isA<StartReady>());
        expect(
          (result as StartReady).session.diagnostics.desired.captureId,
          FacDebugEndpoints.captureId,
        );
      },
    );

    test(
      'the adapter refuses a real start after a skipped permission',
      () async {
        final decorator = DebugEndpointPlatform(
          platform,
          source: InjectedCaptureSource(),
          tap: PlaybackTap(),
          initialOverride: const FacEndpointOverride.virtualOnly(),
        );

        expect(
          await decorator.requestMicrophonePermission(),
          MicrophonePermission.granted,
        );
        expect(platform.permissionRequests, 0);
        decorator.setOverride(null);

        final native = await decorator.startNative(
          captureId: 'speaker-in',
          renderId: 'speaker-out',
        );

        expect(native, NativeGraphStart.unavailable);
        expect(platform.startNativeCalls, 0);

        // The skip is spent when that start ends; the next one asks the OS.
        await decorator.endCatalogObservation();
        expect(
          await decorator.requestMicrophonePermission(),
          MicrophonePermission.granted,
        );
        expect(platform.permissionRequests, 1);
        expect(
          await decorator.startNative(
            captureId: 'speaker-in',
            renderId: 'speaker-out',
          ),
          NativeGraphStart.started,
        );
        expect(platform.startNativeCalls, 1);
      },
    );

    test('the adapter cannot be swapped while a start is in flight', () async {
      install();

      final started = manager.start();
      expect(manager.decoratePlatform(null), isFalse);
      final result = await started;
      expect(result, isA<StartReady>());
    });
  });

  group('M1: after uninstall nothing answers for the detached harness', () {
    test('info and override answer notInstalled and change nothing', () async {
      final handle = install();
      expect(FacDebugHarness.uninstall(), isTrue);

      expect(await call(FacDebugHarness.infoExtension, {}), {
        'ok': false,
        'code': 'notInstalled',
      });
      expect(
        await call(FacDebugHarness.overrideExtension, {'virtualOnly': 'true'}),
        {'ok': false, 'code': 'notInstalled'},
      );
      expect(
        await call(FacDebugHarness.injectExtension, {
          'data': base64.encode(tonePcm()),
        }),
        {'ok': false, 'code': 'notInstalled'},
      );
      expect(await call(FacDebugHarness.playbackExtension, {}), {
        'ok': false,
        'code': 'notInstalled',
      });
      expect(handle.override, isNull);
      expect(
        await manager.endpoints(),
        isNot(
          contains(
            isA<Endpoint>().having(
              (e) => FacDebugEndpoints.isVirtual(e.id),
              'injected',
              isTrue,
            ),
          ),
        ),
      );
    });

    test('the real VM registration survives uninstall and install again', () {
      FacDebugHarness.install(manager);
      expect(FacDebugHarness.uninstall(), isTrue);
      FacDebugHarness.install(manager);

      expect(FacDebugHarness.current, isNotNull);
    });
  });

  group('L3: virtual-only keeps the camera and the screen shut', () {
    test(
      'no catalog, no permission, no graph, and values not exceptions',
      () async {
        install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );

        expect(await manager.cameras(), isEmpty);
        expect(await manager.screenSources(), isEmpty);
        expect(await manager.cameraCatalog.first, isEmpty);

        final result = await manager.start(
          cameraSend: true,
          purpose: 'meeting',
        );
        final session = (result as StartReady).session;
        expect(session.isSendingVideo, isFalse);
        expect(platform.startCameraCalls, 0);

        expect(await manager.startCameraPreview(), isNot(isA<PreviewReady>()));
        // The picker may open, with no previews and no permission: nothing real.
        final pick = await session.beginScreenPick();
        expect(pick, isA<ScreenPickReady>());
        expect((pick as ScreenPickReady).previewsGranted, isFalse);
        expect(
          await session.startScreenShare('display-0'),
          isNot(isA<ScreenShareReady>()),
        );
        expect(platform.startCameraCalls, 0);
        expect(platform.startScreenShareCalls, 0);
      },
    );

    test(
      'without virtual-only the camera and the screen are the real ones',
      () async {
        install();

        expect(await manager.cameras(), isNotEmpty);
        expect(await manager.screenSources(), isNotEmpty);
      },
    );
  });

  group('L4: the Playback tap records virtual Sessions by default', () {
    Future<Session> realSession() async =>
        (await manager.start() as StartReady).session;

    test('a real Session is not recorded, and still plays', () async {
      final handle = install();
      final session = await realSession();
      final reply = tonePcm(milliseconds: 20);

      await session.play(reply);

      expect(platform.played, [reply]);
      expect(handle.playback.endOffset, 0);
    });

    test('tapRealSessions records it beside the real render', () async {
      final handle = install(
        options: const FacDebugOptions(tapRealSessions: true),
      );
      final session = await realSession();
      final reply = tonePcm(milliseconds: 20);

      await session.play(reply);

      expect(platform.played, [reply]);
      expect(handle.playback.read().bytes, reply);
    });

    test('a virtual Session is always recorded', () async {
      final handle = install();
      final result = await manager.start(
        preference: const SessionPreference(
          captureId: FacDebugEndpoints.captureId,
          renderId: FacDebugEndpoints.renderId,
        ),
      );
      final reply = tonePcm(milliseconds: 20);

      await (result as StartReady).session.play(reply);

      expect(handle.playback.read().bytes, reply);
      expect(platform.played, isEmpty);
    });
  });

  group('L5: options are clamped, never trusted', () {
    test('zero and tiny values become the floor', () async {
      final handle = install(
        options: const FacDebugOptions(
          frameDuration: Duration.zero,
          maxQueued: Duration.zero,
          playbackCapacity: 0,
          maxCallsPerSecond: 20,
        ),
      );
      handle.source.frames(AudioFormat.pcm16le24k).listen((_) {});

      expect(handle.source.frameDuration, const Duration(milliseconds: 5));
      expect(handle.source.maxQueued, const Duration(seconds: 1));
      expect((await call(FacDebugHarness.infoExtension, {}))['frameMs'], 5);
      expect(handle.inject(tonePcm()).accepted, isTrue);
    });

    test('huge values become the ceiling', () {
      const options = FacDebugOptions(
        frameDuration: Duration(hours: 1),
        maxQueued: Duration(hours: 1),
      );
      final source = InjectedCaptureSource(
        frameDuration: options.frameDuration,
        maxQueued: options.maxQueued,
      );

      expect(options.effectiveFrameDuration, const Duration(milliseconds: 100));
      expect(options.effectiveMaxQueued, const Duration(seconds: 120));
      expect(source.frameDuration, const Duration(milliseconds: 100));
      expect(source.maxQueued, const Duration(seconds: 120));
    });

    test('a negative duration is the floor too', () {
      final source = InjectedCaptureSource(
        frameDuration: const Duration(milliseconds: -50),
        maxQueued: const Duration(seconds: -1),
      );

      expect(source.frameDuration, const Duration(milliseconds: 5));
      expect(source.maxQueued, const Duration(seconds: 1));
    });
  });
}
