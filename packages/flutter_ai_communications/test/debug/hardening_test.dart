import 'dart:convert';

import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications/src/debug/debug_endpoint_platform.dart';
import 'package:flutter_ai_communications/src/debug/forwarding_platform.dart';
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

        // And the Session it made stays closed to the camera and the screen.
        final s = result.session;
        await s.enableVideo();
        final screen = await s.startScreenShare('display-0');
        expect(platform.startCameraCalls, 0);
        expect(platform.cameraPermissionRequests, 0);
        expect(platform.startScreenShareCalls, 0);
        expect(screen, isNot(isA<ScreenShareReady>()));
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

  group('virtual-only: every member that could open a device does nothing', () {
    DebugEndpointPlatform decorator({FacEndpointOverride? override}) =>
        DebugEndpointPlatform(
          platform,
          source: InjectedCaptureSource(),
          tap: PlaybackTap(),
          initialOverride: override,
        );

    Future<void> touchEverything(DebugEndpointPlatform d) async {
      await d.setCameraEnabledNative(true);
      await d.selectCameraNative('back');
      await d.pollCameraNative();
      await d.setScreenMotionNative(true);
      await d.setScreenCursorNative(false);
      await d.indicateScreenSourceNative('display-0');
      await d.openIsolationSettings();
      await d.flushPlayback();
      await d.selectEndpoints(captureId: 'speaker-in', renderId: 'speaker-out');
    }

    test(
      'the control: without virtual-only each call reaches the adapter',
      () async {
        final d = decorator();

        await touchEverything(d);

        expect(platform.cameraEnabled, isTrue);
        expect(platform.selectedCameraId, 'back');
        await d.setMuteVideoNative(true);
        expect(platform.muteVideo, isTrue);
        expect(platform.screenMotion, isTrue);
        expect(platform.indicatedScreenSourceId, 'display-0');
        expect(platform.openIsolationSettingsCalls, 1);
        expect(platform.flushPlaybackCalls, 1);
        expect(await d.setIncludeSystemAudioNative(true), isNotNull);
      },
    );

    test('with virtual-only none of them does', () async {
      final d = decorator(override: const FacEndpointOverride.virtualOnly());
      final cameraBefore = platform.selectedCameraId;
      final enabledBefore = platform.cameraEnabled;

      await touchEverything(d);

      expect(platform.cameraEnabled, enabledBefore);
      expect(platform.cameraRunning, isFalse);
      expect(platform.selectedCameraId, cameraBefore);
      // Closing reaches the adapter; opening does not.
      await d.setMuteVideoNative(true);
      expect(platform.muteVideo, isTrue);
      await d.setMuteVideoNative(false);
      expect(platform.muteVideo, isTrue);
      await d.setCameraEnabledNative(false);
      expect(platform.cameraEnabled, isFalse);
      expect(platform.screenMotion, isFalse);
      expect(platform.indicatedScreenSourceId, isNull);
      expect(platform.openIsolationSettingsCalls, 0);
      expect(platform.flushPlaybackCalls, 1, reason: 'flush closes');
      expect(platform.selectEndpointsCalls, 0);
      expect(await d.setIncludeSystemAudioNative(true), isFalse);
      expect(platform.includeSystemAudio, isFalse);
      expect(await d.captureStillNative(), isNull);
      expect(await d.captureScreenStillNative(), isNull);
      expect(platform.captureStillCalls, 0);
      expect(platform.captureScreenStillCalls, 0);
      expect(d.screenPreviewNative('display-0'), isNull);
      expect(
        await d.setVideoProcessorNative(const NoneVideoProcessor()),
        NativeProcessorResult.unavailable,
      );
      expect(await d.nativeCapture.isEmpty, isTrue);
      expect(
        await d.resetNative(captureId: 'speaker-in'),
        NativeGraphStart.unavailable,
      );
      expect(platform.resetNativeCalls, 0);
    });

    test(
      'a real graph can still be flushed and stopped, but not opened further, '
      'once virtual-only is on',
      () async {
        final d = decorator();
        expect(
          await d.startNative(renderId: 'speaker-out'),
          NativeGraphStart.started,
        );
        await d.play(tonePcm(milliseconds: 20));
        expect(platform.played, hasLength(1));

        d.setOverride(const FacEndpointOverride.virtualOnly());
        await d.play(tonePcm(milliseconds: 20)); // Opening: closed.
        expect(platform.played, hasLength(1));
        await d.flushPlayback(); // Closing: always reaches the adapter.
        expect(platform.flushPlaybackCalls, 1);
        await d.stopNative();
        expect(platform.nativeRunning, isFalse);

        // And the next real start is refused.
        expect(
          await d.startNative(renderId: 'speaker-out'),
          NativeGraphStart.unavailable,
        );
      },
    );

    test('the in-call camera toggle and pick cannot open a camera', () async {
      install(
        options: const FacDebugOptions(
          override: FacEndpointOverride.virtualOnly(),
        ),
      );

      final withSend =
          (await manager.start(
                cameraSend: true,
                cameraEnabled: false,
                purpose: 'meeting',
              ))
              as StartReady;
      await withSend.session.setCameraEnabled(true);
      await withSend.session.selectCamera('back');
      expect(platform.cameraRunning, isFalse);
      expect(platform.selectedCameraId, isNot('back'));
      expect(platform.permissionRequests, 0);
      await withSend.session.stop();

      final without = (await manager.start(purpose: 'meeting')) as StartReady;
      await without.session.setCameraEnabled(true);
      await without.session.selectCamera('front');
      expect(platform.cameraRunning, isFalse);
      expect(platform.startCameraCalls, 0);
    });
  });

  group('one permission belongs to one start', () {
    test(
      'a public end-observation call does not turn a skip into a grant',
      () async {
        final d = DebugEndpointPlatform(
          platform,
          source: InjectedCaptureSource(),
          tap: PlaybackTap(),
          initialOverride: const FacEndpointOverride.virtualOnly(),
        );

        await d.beginCatalogObservation();
        await d.requestMicrophonePermission(); // Skipped: virtual-only.
        d.setOverride(null);
        await d.endCatalogObservation();
        await d.endCatalogObservation(); // A host's own stray call.

        expect(
          await d.startNative(captureId: 'speaker-in', renderId: 'speaker-out'),
          NativeGraphStart.unavailable,
        );
        expect(platform.startNativeCalls, 0);
        expect(platform.permissionRequests, 0);
      },
    );

    test('a granted permission is spent by the one start it was for', () async {
      final d = DebugEndpointPlatform(
        platform,
        source: InjectedCaptureSource(),
        tap: PlaybackTap(),
      );

      await d.requestMicrophonePermission();
      expect(platform.permissionRequests, 1);
      expect(
        await d.startNative(captureId: 'speaker-in', renderId: 'speaker-out'),
        NativeGraphStart.started,
      );
      await d.stopNative();

      // No new ask: no real capture start.
      expect(
        await d.startNative(captureId: 'speaker-in', renderId: 'speaker-out'),
        NativeGraphStart.unavailable,
      );
      expect(platform.startNativeCalls, 1);
    });

    test('a denied permission is not a grant', () async {
      platform.permission = MicrophonePermission.denied;
      final d = DebugEndpointPlatform(
        platform,
        source: InjectedCaptureSource(),
        tap: PlaybackTap(),
      );

      await d.requestMicrophonePermission();

      expect(
        await d.startNative(captureId: 'speaker-in', renderId: 'speaker-out'),
        NativeGraphStart.unavailable,
      );
      expect(platform.startNativeCalls, 0);
    });

    test('a playback-only real start needs no microphone permission', () async {
      final d = DebugEndpointPlatform(
        platform,
        source: InjectedCaptureSource(),
        tap: PlaybackTap(),
      );

      expect(
        await d.startNative(renderId: 'speaker-out'),
        NativeGraphStart.started,
      );
    });

    test(
      'observation pairs follow the adapter that was told, not the override',
      () async {
        final d = DebugEndpointPlatform(
          platform,
          source: InjectedCaptureSource(),
          tap: PlaybackTap(),
        );

        await d.beginCatalogObservation(); // Real: forwarded.
        d.setOverride(const FacEndpointOverride.virtualOnly());
        await d.endCatalogObservation(); // Must still reach the same adapter.
        expect(platform.beginCatalogObservationCalls, 1);
        expect(platform.endCatalogObservationCalls, 1);

        await d.beginCatalogObservation(); // Virtual-only: not forwarded.
        d.setOverride(null);
        await d.endCatalogObservation(); // So its end is not either.
        expect(platform.beginCatalogObservationCalls, 1);
        expect(platform.endCatalogObservationCalls, 1);
      },
    );
  });

  group('one live Session per manager', () {
    test(
      'a start that begins while another is starting is already active',
      () async {
        final first = manager.start(purpose: 'lobby');
        final second = manager.start(purpose: 'meeting');

        final result = await second;
        expect(result, isA<StartAlreadyActive>());
        expect((result as StartAlreadyActive).purpose, 'lobby');
        expect(await first, isA<StartReady>());
        expect(platform.startNativeCalls, 1);
        expect(
          await manager.start(),
          isA<StartAlreadyActive>(),
          reason: 'and the live Session answers the same way',
        );
      },
    );
  });

  group('limits', () {
    test('calls per second are held between 1 and the ceiling', () {
      expect(
        const FacDebugOptions(maxCallsPerSecond: 0).effectiveMaxCallsPerSecond,
        1,
      );
      expect(
        const FacDebugOptions(maxCallsPerSecond: -5).effectiveMaxCallsPerSecond,
        1,
      );
      expect(
        const FacDebugOptions(
          maxCallsPerSecond: 1 << 30,
        ).effectiveMaxCallsPerSecond,
        FacDebugOptions.hardMaxCallsPerSecond,
      );
    });
  });

  group('a Session keeps the decision it started with', () {
    test(
      'a real Session can still turn everything OFF after virtual-only is on',
      () async {
        final handle = install();
        final session =
            (await manager.start(cameraSend: true, purpose: 'meeting'))
                as StartReady;
        final s = session.session;
        expect(platform.cameraRunning, isTrue);
        final screen = await s.startScreenShare(
          'display-0',
          includeSystemAudio: true,
        );
        expect(screen, isA<ScreenShareReady>());
        expect(platform.includeSystemAudio, isTrue);

        handle.setOverride(const FacEndpointOverride.virtualOnly());
        await s.muteVideo();
        await s.setCameraEnabled(false);
        await s.setIncludeSystemAudio(false);
        await s.stopScreenShare();

        expect(s.isCameraEnabled, isFalse);
        expect(platform.cameraRunning, isFalse, reason: 'the camera is closed');
        expect(platform.muteVideo, isTrue);
        expect(platform.includeSystemAudio, isFalse);
        expect(platform.indicatedScreenSourceId, isNull);
        await s.stop();
        expect(platform.cameraRunning, isFalse);
      },
    );

    test(
      'a virtual-only Session stays virtual after the override is cleared',
      () async {
        final handle = install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );
        final started =
            (await manager.start(cameraSend: true, purpose: 'meeting'))
                as StartReady;
        final s = started.session;

        handle.setOverride(null);
        await s.setCameraEnabled(true);
        await s.selectCamera('back');
        final screen = await s.startScreenShare('display-0');
        await s.setIncludeSystemAudio(true);

        expect(platform.cameraRunning, isFalse);
        expect(platform.startCameraCalls, 0);
        expect(platform.startScreenShareCalls, 0);
        expect(screen, isNot(isA<ScreenShareReady>()));
        expect(platform.includeSystemAudio, isFalse);
        expect(platform.startNativeCalls, 0);
        expect(platform.permissionRequests, 0);

        // Only the next Session sees the cleared override.
        await s.stop();
        final next =
            (await manager.start(cameraSend: true, purpose: 'meeting'))
                as StartReady;
        expect(platform.startNativeCalls, 1);
        expect(platform.cameraRunning, isTrue);
        await next.session.stop();
      },
    );

    test('a video-only Session keeps its decision too', () async {
      final handle = install();
      final started =
          (await manager.start(
                direction: SessionDirection.none,
                cameraSend: true,
                purpose: 'meeting',
              ))
              as StartReady;
      final s = started.session;
      expect(platform.cameraRunning, isTrue);

      handle.setOverride(const FacEndpointOverride.virtualOnly());
      await s.setCameraEnabled(false);

      expect(platform.cameraRunning, isFalse);
      await s.stop();
    });

    test(
      'a video-only virtual-only Session cannot be reopened by clearing',
      () async {
        final handle = install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );
        final started =
            (await manager.start(
                  direction: SessionDirection.none,
                  cameraSend: true,
                  cameraEnabled: false,
                  purpose: 'meeting',
                ))
                as StartReady;
        final s = started.session;
        // A refused camera start is the Session's decision.
        handle.setOverride(null);

        await s.setCameraEnabled(true);

        expect(platform.cameraRunning, isFalse);
        await s.stop();
      },
    );
  });

  group(
    'opening is closed while virtual-only is on; nothing stale opens a device',
    () {
      test(
        'P1: a failed real camera start leaves no open decision behind',
        () async {
          final d = DebugEndpointPlatform(
            platform,
            source: InjectedCaptureSource(),
            tap: PlaybackTap(),
          );
          platform.cameras = const [];
          expect(
            await d.startCameraNative(cameraId: 'front'),
            NativeGraphStart.unavailable,
          );
          expect(platform.startCameraCalls, 1);

          d.setOverride(const FacEndpointOverride.virtualOnly());
          final requests = platform.cameraPermissionRequests;

          expect(await d.requestCameraPermission(), CameraPermission.denied);
          expect(
            await d.startCameraNative(cameraId: 'front'),
            NativeGraphStart.unavailable,
          );
          expect(platform.cameraPermissionRequests, requests);
          expect(platform.startCameraCalls, 1);
        },
      );

      test(
        'P1 through the manager: a Camera preview after virtual-only opens nothing',
        () async {
          final handle = install();
          final preview = await manager.startCameraPreview(cameraId: 'front');
          expect(preview, isA<PreviewReady>());
          await (preview as PreviewReady).preview.stop();
          final calls = platform.startCameraCalls;
          final requests = platform.cameraPermissionRequests;

          handle.setOverride(const FacEndpointOverride.virtualOnly());

          expect(
            await manager.startCameraPreview(),
            isNot(isA<PreviewReady>()),
          );
          expect(platform.startCameraCalls, calls);
          expect(platform.cameraPermissionRequests, requests);
        },
      );

      test(
        'P2b: a live real preview does not open a video-only Session',
        () async {
          final handle = install();
          final preview = await manager.startCameraPreview(cameraId: 'front');
          expect(preview, isA<PreviewReady>());
          final calls = platform.startCameraCalls;
          final requests = platform.cameraPermissionRequests;

          handle.setOverride(const FacEndpointOverride.virtualOnly());
          final started = await manager.start(
            direction: SessionDirection.none,
            cameraSend: true,
            purpose: 'meeting',
          );

          expect(started, isA<StartReady>());
          expect(platform.startCameraCalls, calls);
          expect(platform.cameraPermissionRequests, requests);
          expect(platform.startScreenShareCalls, 0);
          await (started as StartReady).session.stop();
          await (preview as PreviewReady).preview.stop();
        },
      );

      test(
        'P3: with a real Session running, nothing new opens once virtual-only is on',
        () async {
          final handle = install();
          final started =
              (await manager.start(purpose: 'meeting')) as StartReady;
          final s = started.session;
          platform.systemAudioAvailable = true;
          final requests = platform.cameraPermissionRequests;

          handle.setOverride(const FacEndpointOverride.virtualOnly());

          expect(
            await manager.startCameraPreview(),
            isNot(isA<PreviewReady>()),
          );
          expect(
            await s.startScreenShare('display-0', includeSystemAudio: true),
            isNot(isA<ScreenShareReady>()),
          );
          await s.setIncludeSystemAudio(true);
          await s.setCameraEnabled(true);
          await s.selectCamera('back');

          expect(platform.startCameraCalls, 0);
          expect(platform.cameraPermissionRequests, requests);
          expect(platform.startScreenShareCalls, 0);
          expect(platform.includeSystemAudio, isFalse);
          expect(platform.cameraRunning, isFalse);
          await s.stop();
        },
      );

      test(
        'P5: a real Session stopped under virtual-only leaves nothing open for the next',
        () async {
          final handle = install();
          final started =
              (await manager.start(purpose: 'meeting')) as StartReady;
          handle.setOverride(const FacEndpointOverride.virtualOnly());
          await started.session.stop();

          final next = await manager.start(
            direction: SessionDirection.none,
            cameraSend: true,
            purpose: 'meeting',
          );

          expect(next, isA<StartReady>());
          expect(platform.startCameraCalls, 0);
          expect(platform.cameraPermissionRequests, 0);
          await (next as StartReady).session.stop();
        },
      );
    },
  );

  group('a Session takes a surface only from a camera graph it started', () {
    test(
      'without the harness: a running preview is not sent by a Session without camera send',
      () async {
        final preview = await manager.startCameraPreview(cameraId: 'front');
        expect(preview, isA<PreviewReady>());
        final started =
            (await manager.start(
                  direction: SessionDirection.none,
                  purpose: 'meeting',
                ))
                as StartReady;
        final sink = _RecordingSink();

        started.session.attachVideoSink(sink);

        expect(started.session.videoSurface, isNull);
        expect(sink.snapshots.single.cameraOff, isTrue);
        expect(sink.snapshots.single.surface, isNull);
        await started.session.stop();
        await (preview as PreviewReady).preview.stop();
      },
    );

    test(
      'without the harness: enabling the camera does not adopt the preview',
      () async {
        final preview = await manager.startCameraPreview(cameraId: 'front');
        expect(preview, isA<PreviewReady>());
        platform.cameraPermission = CameraPermission.denied;
        final started =
            (await manager.start(
                  direction: SessionDirection.none,
                  cameraSend: true,
                  purpose: 'meeting',
                ))
                as StartReady;
        final s = started.session;
        expect(s.videoUnavailableReason, 'denied');
        final sink = _RecordingSink();
        s.attachVideoSink(sink);

        await s.setCameraEnabled(true);

        expect(s.isSendingVideo, isFalse);
        expect(s.videoSurface, isNull);
        expect(sink.snapshots.last.surface, isNull);
        expect(sink.snapshots.last.cameraOff, isTrue);
        await s.stop();
        await (preview as PreviewReady).preview.stop();
      },
    );

    test(
      'with the harness: route a, virtual-only never sends a real preview',
      () async {
        final handle = install();
        final preview = await manager.startCameraPreview(cameraId: 'front');
        expect(preview, isA<PreviewReady>());
        handle.setOverride(const FacEndpointOverride.virtualOnly());
        final started =
            (await manager.start(
                  direction: SessionDirection.none,
                  purpose: 'meeting',
                ))
                as StartReady;
        final sink = _RecordingSink();

        started.session.attachVideoSink(sink);

        expect(sink.snapshots.single.cameraOff, isTrue);
        expect(sink.snapshots.single.surface, isNull);
        expect(
          platform.attachedProductionVideoPathTokens,
          isEmpty,
          reason: 'the attach never reached the real adapter',
        );
        await started.session.stop();
        await (preview as PreviewReady).preview.stop();
      },
    );

    test(
      'with the harness: route b, camera on under virtual-only sends nothing',
      () async {
        final handle = install();
        final preview = await manager.startCameraPreview(cameraId: 'front');
        expect(preview, isA<PreviewReady>());
        handle.setOverride(const FacEndpointOverride.virtualOnly());
        final started =
            (await manager.start(
                  direction: SessionDirection.none,
                  cameraSend: true,
                  cameraEnabled: false,
                  purpose: 'meeting',
                ))
                as StartReady;
        final s = started.session;
        final sink = _RecordingSink();
        s.attachVideoSink(sink);

        await s.setCameraEnabled(true);

        expect(s.isSendingVideo, isFalse);
        expect(s.videoSurface, isNull);
        expect(sink.snapshots.every((snap) => snap.surface == null), isTrue);
        expect(platform.attachedProductionVideoPathTokens, isEmpty);
        await s.stop();
        await (preview as PreviewReady).preview.stop();
      },
    );

    test(
      'while closed no surface is published and no attach reaches the adapter',
      () async {
        final preview = await manager.startCameraPreview(cameraId: 'front');
        expect(preview, isA<PreviewReady>());
        final d = DebugEndpointPlatform(
          platform,
          source: InjectedCaptureSource(),
          tap: PlaybackTap(),
        );
        expect(d.lastVideoSurface, isNotNull);

        d.setOverride(const FacEndpointOverride.virtualOnly());

        expect(d.lastVideoSurface, isNull);
        expect(d.lastScreenSurface, isNull);
        await d.attachProductionVideoPathNative(token: 't');
        await d.attachScreenProductionVideoPathNative(token: 't');
        expect(platform.attachedProductionVideoPathTokens, isEmpty);
        await (preview as PreviewReady).preview.stop();
      },
    );

    test(
      'a real graph can still be detached after virtual-only is on',
      () async {
        final d = DebugEndpointPlatform(
          platform,
          source: InjectedCaptureSource(),
          tap: PlaybackTap(),
        );
        await d.attachProductionVideoPathNative(token: 'real');
        expect(platform.attachedProductionVideoPathTokens, ['real']);

        d.setOverride(const FacEndpointOverride.virtualOnly());
        await d.detachProductionVideoPathNative(token: 'real');

        expect(platform.detachedProductionVideoPathTokens, ['real']);
      },
    );
  });

  group('the closed latch belongs to the Session, not to a preview', () {
    test(
      'an older preview stopping does not reopen a video-only Session that started closed',
      () async {
        final handle = install();
        final preview = await manager.startCameraPreview(cameraId: 'front');
        expect(preview, isA<PreviewReady>());
        handle.setOverride(const FacEndpointOverride.virtualOnly());
        final started =
            (await manager.start(
                  direction: SessionDirection.none,
                  cameraSend: true,
                  cameraEnabled: false,
                  purpose: 'meeting',
                ))
                as StartReady;
        final s = started.session;
        final calls = platform.startCameraCalls;

        handle.setOverride(null);
        await (preview as PreviewReady).preview.stop();
        await s.setCameraEnabled(true);
        await s.selectCamera('back');

        expect(platform.cameraRunning, isFalse);
        expect(platform.startCameraCalls, calls);
        await s.stop();
      },
    );
  });

  group('a virtual start keeps the latch it began with', () {
    test(
      'A: clearing between begin and the native start, no camera send',
      () async {
        final handle = install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );

        final pending = manager.start(purpose: 'meeting');
        handle.setOverride(null);
        final s = ((await pending) as StartReady).session;
        await s.enableVideo();
        final screen = await s.startScreenShare('display-0');

        expect(platform.startCameraCalls, 0);
        expect(platform.cameraPermissionRequests, 0);
        expect(platform.startScreenShareCalls, 0);
        expect(screen, isNot(isA<ScreenShareReady>()));
        await s.stop();
      },
    );

    test(
      'B: the same with camera send opens no camera inside start()',
      () async {
        final handle = install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );

        final pending = manager.start(cameraSend: true, purpose: 'meeting');
        handle.setOverride(null);
        final s = ((await pending) as StartReady).session;

        expect(platform.startCameraCalls, 0);
        expect(platform.cameraPermissionRequests, 0);
        expect(s.videoSurface, isNull);
        expect(s.isSendingVideo, isFalse);
        await s.enableVideo();
        expect(platform.startCameraCalls, 0);
        await s.stop();
      },
    );
  });

  group('a Session ends its latch even when a stop step throws', () {
    test('stopNative still runs when stopCameraNative throws', () async {
      final throwing = _StopCameraThrows(platform);
      manager = CommunicationsManager(platform: throwing);
      final handle = install(
        options: const FacDebugOptions(
          override: FacEndpointOverride.virtualOnly(),
        ),
      );
      final s =
          ((await manager.start(purpose: 'meeting')) as StartReady).session;
      expect(handle.isVirtualSession, isTrue);

      await s.stop();

      expect(handle.isVirtualSession, isFalse);
    });

    test('and a real graph is stopped', () async {
      manager = CommunicationsManager(platform: _StopCameraThrows(platform));
      final s =
          ((await manager.start(purpose: 'meeting')) as StartReady).session;
      expect(platform.nativeRunning, isTrue);

      await s.stop();

      expect(platform.nativeRunning, isFalse);
    });
  });

  group('the end hook follows the Session, not the start result', () {
    test(
      'a throw after the Session is attached still reports it attached',
      () async {
        final recorder = _ProcessorThrows(platform);
        final other = CommunicationsManager(platform: recorder);

        await expectLater(
          other.start(
            cameraSend: true,
            videoProcessor: const BlurVideoProcessor(intensity: 50),
            purpose: 'meeting',
          ),
          throwsA(isA<StateError>()),
        );

        expect(other.session, isNotNull, reason: 'the Session is live');
        expect(recorder.ended, [true]);
        await other.session!.stop();
      },
    );

    test('a start that attaches nothing reports it', () async {
      final recorder = _ProcessorThrows(platform);
      final other = CommunicationsManager(platform: recorder);
      platform.permission = MicrophonePermission.denied;

      expect(await other.start(), isA<StartDenied>());

      expect(recorder.ended, [false]);
    });
  });

  group('a Session latches closed at its start, whatever its direction', () {
    test(
      'a direction-none Session with no ask cannot open a camera or screen after the override is cleared',
      () async {
        final handle = install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );
        final started =
            (await manager.start(
                  direction: SessionDirection.none,
                  purpose: 'meeting',
                ))
                as StartReady;
        final s = started.session;

        handle.setOverride(null);
        await s.enableVideo();
        final screen = await s.startScreenShare('display-0');
        await s.setCameraEnabled(true);

        expect(platform.cameraRunning, isFalse);
        expect(platform.startCameraCalls, 0);
        expect(platform.startScreenShareCalls, 0);
        expect(screen, isNot(isA<ScreenShareReady>()));
        expect(platform.cameraPermissionRequests, 0);

        // The next Session is the one the cleared override moves.
        await s.stop();
        final next =
            (await manager.start(
                  direction: SessionDirection.none,
                  purpose: 'meeting',
                ))
                as StartReady;
        await next.session.enableVideo();
        expect(platform.cameraRunning, isTrue);
        await next.session.stop();
      },
    );

    test(
      'a screen-only and a video-only start are latched the same way',
      () async {
        final handle = install(
          options: const FacDebugOptions(
            override: FacEndpointOverride.virtualOnly(),
          ),
        );
        final screenOnly =
            (await manager.start(
                  direction: SessionDirection.none,
                  purpose: 'screen',
                ))
                as StartReady;
        handle.setOverride(null);
        final shared = await screenOnly.session.startScreenShare('display-0');
        expect(shared, isNot(isA<ScreenShareReady>()));
        expect(platform.startScreenShareCalls, 0);
        await screenOnly.session.stop();

        handle.setOverride(const FacEndpointOverride.virtualOnly());
        final videoOnly =
            (await manager.start(
                  direction: SessionDirection.none,
                  cameraSend: true,
                  purpose: 'video',
                ))
                as StartReady;
        handle.setOverride(null);
        await videoOnly.session.setCameraEnabled(true);
        await videoOnly.session.enableVideo();
        expect(platform.cameraRunning, isFalse);
        expect(platform.startCameraCalls, 0);
        await videoOnly.session.stop();
      },
    );

    test('a start that attaches no Session leaves no latch behind', () async {
      final handle = install(
        options: const FacDebugOptions(
          override: FacEndpointOverride(
            capture: 'no such device',
            virtualOnly: true,
          ),
        ),
      );

      expect(await manager.start(), isA<StartUnavailable>());
      handle.setOverride(null);

      // No Session came of it: nothing owns a latch, so opening follows the
      // live override again.
      final preview = await manager.startCameraPreview();
      expect(preview, isA<PreviewReady>());
      await (preview as PreviewReady).preview.stop();
    });

    test(
      'a real Session that began real is not closed by anyone else',
      () async {
        final handle = install();
        final started = (await manager.start(purpose: 'meeting')) as StartReady;
        handle.setOverride(const FacEndpointOverride.virtualOnly());
        handle.setOverride(null);

        await started.session.enableVideo();

        expect(platform.cameraRunning, isTrue);
        await started.session.stop();
      },
    );
  });

  group('a Camera preview refused under virtual-only leaves no latch', () {
    test('clearing the override lets the next preview open', () async {
      final handle = install(
        options: const FacDebugOptions(
          override: FacEndpointOverride.virtualOnly(),
        ),
      );

      expect(await manager.startCameraPreview(), isNot(isA<PreviewReady>()));
      expect(platform.startCameraCalls, 0);

      handle.setOverride(null);
      final preview = await manager.startCameraPreview();

      expect(preview, isA<PreviewReady>());
      await (preview as PreviewReady).preview.stop();
    });

    test('but a live Session that started closed keeps its latch', () async {
      final handle = install(
        options: const FacDebugOptions(
          override: FacEndpointOverride.virtualOnly(),
        ),
      );
      final started =
          (await manager.start(
                direction: SessionDirection.none,
                purpose: 'meeting',
              ))
              as StartReady;

      handle.setOverride(null);
      expect(await manager.startCameraPreview(), isNot(isA<PreviewReady>()));

      await started.session.stop();
    });
  });

  test('a latched Session never takes the real start branch', () async {
    final d = DebugEndpointPlatform(
      platform,
      source: InjectedCaptureSource(),
      tap: PlaybackTap(),
      initialOverride: const FacEndpointOverride.virtualOnly(),
    );
    d.beginSessionStart(); // Latches closed: virtual-only is on.
    d.setOverride(null); // A Session is live, so the latch stays.
    // The OS is asked for real now, so the permission token is a real grant.
    await d.requestMicrophonePermission();
    expect(platform.permissionRequests, 1);

    final native = await d.startNative(
      captureId: 'speaker-in',
      renderId: 'speaker-out',
    );

    expect(native, NativeGraphStart.unavailable);
    expect(platform.startNativeCalls, 0);
    d.endSessionStart(attached: false);
  });

  test(
    'a failed catalog re-read after the native start does not strand the graph',
    () async {
      final rereading = _RereadFails(platform);
      final other = CommunicationsManager(platform: rereading);

      final result = await other.start();

      expect(result, isA<StartReady>());
      expect(platform.startNativeCalls, 1);
      expect(platform.nativeRunning, isTrue);
      await (result as StartReady).session.stop();
      expect(platform.nativeRunning, isFalse);
    },
  );
}

/// An adapter that observes capabilities after the start, and whose second
/// catalog read fails.
final class _RereadFails extends ForwardingPlatform {
  _RereadFails(super.inner);

  var _reads = 0;

  @override
  bool get observesCapabilitiesAfterStart => true;

  @override
  Future<List<Endpoint>> enumerateEndpoints() async {
    if (++_reads > 1) {
      throw StateError('the OS would not enumerate');
    }
    return inner.enumerateEndpoints();
  }
}

final class _RecordingSink implements VideoSink {
  final snapshots = <VideoPathSnapshot>[];

  @override
  void onVideoPath(VideoPathSnapshot snapshot) => snapshots.add(snapshot);
}

/// An adapter whose camera stop throws, for the teardown order.
final class _StopCameraThrows extends ForwardingPlatform {
  _StopCameraThrows(super.inner);

  @override
  Future<void> stopCameraNative() async {
    throw StateError('the camera would not stop');
  }
}

/// An adapter that records how each start ended and whose Video processor
/// apply throws, so a start fails after its Session is attached.
final class _ProcessorThrows extends ForwardingPlatform {
  _ProcessorThrows(super.inner);

  final ended = <bool>[];

  @override
  void endSessionStart({required bool attached}) {
    ended.add(attached);
    super.endSessionStart(attached: attached);
  }

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) async {
    throw StateError('the processor would not apply');
  }
}
