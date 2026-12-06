import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications/src/debug/debug_endpoint_platform.dart';
import 'package:flutter_ai_communications/src/debug/video_frames.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

import 'manual_clock.dart';

final class _Sink implements VideoSink {
  final snapshots = <VideoPathSnapshot>[];

  @override
  void onVideoPath(VideoPathSnapshot snapshot) => snapshots.add(snapshot);
}

final class _ScreenSink implements ScreenVideoSink {
  final snapshots = <VideoPathSnapshot>[];

  @override
  void onScreenVideoPath(VideoPathSnapshot snapshot) => snapshots.add(snapshot);
}

Uint8List fixture(String name) =>
    File('test/debug/fixtures/$name').readAsBytesSync();

/// Pixel [x], [y] of an RGBA frame as `[r, g, b, a]`.
List<int> pixel(InjectedFrame frame, int x, int y) {
  final at = (y * frame.width + x) * 4;
  return frame.rgba.sublist(at, at + 4);
}

void main() {
  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;
  late Map<String, FacExtensionHandler> registered;
  late ManualClock clock;
  late Duration wall;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    platform = FakeCommunicationsPlatform()
      ..injectedKinds = {InjectedVideoKind.camera, InjectedVideoKind.screen};
    FlutterAiCommunicationsPlatform.instance = platform;
    manager = CommunicationsManager(platform: platform);
    registered = {};
    clock = ManualClock();
    wall = Duration.zero;
  });

  tearDown(() async {
    await manager.cameraPreview?.stop();
    await manager.session?.stop();
    FacDebugHarness.uninstall();
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  FacDebugHandle install({
    FacDebugOptions options = const FacDebugOptions(),
    bool debugMode = true,
  }) {
    final handle = FacDebugHarness.installWith(
      manager,
      debugMode: debugMode,
      register: (name, handler) => registered[name] = handler,
      options: options,
      cameraSource: InjectedVideoSource(
        kind: InjectedVideoKind.camera,
        periodic: clock.periodic,
      ),
      screenSource: InjectedVideoSource(
        kind: InjectedVideoKind.screen,
        periodic: clock.periodic,
      ),
      // Each call a second apart, so the shared rate limit never trips.
      clock: () => wall += const Duration(seconds: 1),
    );
    return handle!;
  }

  Future<Map<String, Object?>> call(
    String name,
    Map<String, String> params,
  ) async {
    final response = await registered[name]!(name, params);
    return jsonDecode(response.result!) as Map<String, Object?>;
  }

  /// One frame clock tick of the running sources, and the pushes it started.
  Future<void> tick() async {
    clock.tick();
    await pumpEventQueue();
  }

  const virtualOnly = FacDebugOptions(
    override: FacEndpointOverride.virtualOnly(),
  );

  group('the injected devices are in the normal catalogs', () {
    test('listed after the real ones, named by the host', () async {
      install(
        options: const FacDebugOptions(
          cameraName: 'Injected camera',
          screenName: 'Injected screen',
        ),
      );

      final cameras = await manager.cameras();
      final screens = await manager.screenSources();

      expect(cameras.map((c) => c.id), [
        ...FakeCommunicationsPlatform.defaultCameras.map((c) => c.id),
        FacDebugEndpoints.cameraId,
      ]);
      expect(cameras.last.name, 'Injected camera');
      expect(screens.last.id, FacDebugEndpoints.screenId);
      expect(screens.last.name, 'Injected screen');
      expect(screens.last.kind, ScreenSourceKind.display);
      expect(screens.last.canPreview, isFalse);
    });

    test('unnamed ones show their id: the library holds no text', () async {
      install();

      expect((await manager.cameras()).last.name, FacDebugEndpoints.cameraId);
      expect(
        (await manager.screenSources()).last.name,
        FacDebugEndpoints.screenId,
      );
    });

    test('under virtual-only they are all there is', () async {
      install(options: virtualOnly);

      expect((await manager.cameras()).map((c) => c.id), [
        FacDebugEndpoints.cameraId,
      ]);
      expect((await manager.screenSources()).map((s) => s.id), [
        FacDebugEndpoints.screenId,
      ]);
      expect((await manager.cameraCatalog.first).map((c) => c.id), [
        FacDebugEndpoints.cameraId,
      ]);
      expect(platform.deviceCalls, isEmpty);
    });

    test('an adapter with no injected path lists none', () async {
      platform.injectedKinds = {};
      install(options: virtualOnly);

      expect(await manager.cameras(), isEmpty);
      expect(await manager.screenSources(), isEmpty);
      expect(platform.deviceCalls, isEmpty);
    });

    test('the saved Camera preference reaches the injected camera', () async {
      install(options: virtualOnly);
      manager.bindCameraPreference(
        CameraPreference(
          entries: [CameraPreferenceEntry(id: FacDebugEndpoints.cameraId)],
        ),
      );

      final started = await manager.start(cameraSend: true);

      expect(started, isA<StartReady>());
      expect(
        (started as StartReady).session.selectedCameraId,
        FacDebugEndpoints.cameraId,
      );
      expect(platform.injectedCameraRunning, isTrue);
    });
  });

  group('a Session on the injected camera opens no real camera', () {
    test('virtual-only: no camera call reaches the real adapter', () async {
      install(options: virtualOnly);

      final started = await manager.start(cameraSend: true);

      expect(started, isA<StartReady>());
      final session = (started as StartReady).session;
      expect(session.isSendingVideo, isTrue);
      expect(session.videoSurface, isNotNull);
      expect(session.selectedCameraId, FacDebugEndpoints.cameraId);
      expect(platform.startCameraCalls, 0);
      expect(platform.cameraPermissionRequests, 0);
      expect(platform.startInjectedVideoCalls[InjectedVideoKind.camera], 1);
      // Not one call that could open a camera, counted on the real adapter.
      expect(platform.deviceCalls, isEmpty);
    });

    test('mixed mode: naming it by id still starts no real camera', () async {
      install();

      final started = await manager.start(
        cameraSend: true,
        cameraId: FacDebugEndpoints.cameraId,
      );

      expect(started, isA<StartReady>());
      expect(platform.startCameraCalls, 0);
      expect(platform.injectedCameraRunning, isTrue);
      expect(platform.deviceCalls, isNot(contains('startCameraNative')));
      expect(platform.deviceCalls, isNot(contains('selectCameraNative')));
    });

    test('frames flow to the native path at the path rate and size', () async {
      final handle = install(options: virtualOnly);
      await manager.start(cameraSend: true);
      final frames = platform.injectedFrames[InjectedVideoKind.camera]!;

      // The first frame goes at once; a tick is one more.
      await pumpEventQueue();
      expect(frames, hasLength(1));
      await tick();
      await tick();

      expect(frames, hasLength(3));
      expect(handle.cameraSource.framesPushed, 3);
      expect(frames.last.width, 640);
      expect(frames.last.height, 360);
      // Before anything is injected the frame is the live test pattern, and it
      // carries a frame counter that counts pushes from zero.
      expect(frames.last.rgba.any((byte) => byte > 8), isTrue);
      expect(
        [
          for (final f in frames)
            facReadPatternCounter(f.rgba, f.width, f.height),
        ],
        [0, 1, 2],
      );
    });

    test('an injected PNG is what the path carries, scaled', () async {
      install(options: virtualOnly);
      await manager.start(cameraSend: true);

      final result = await call(FacDebugHarness.injectCameraExtension, {
        'kind': 'png',
        'data': base64.encode(fixture('frame_4x2.png')),
      });
      await tick();
      final frame = platform.injectedFrames[InjectedVideoKind.camera]!.last;

      expect(result, containsPair('ok', true));
      expect(result, containsPair('width', 4));
      expect(result, containsPair('height', 2));
      expect(result, containsPair('live', true));
      expect(pixel(frame, 0, 0), [255, 0, 0, 255]);
      expect(pixel(frame, 100, 300), [255, 0, 0, 255]);
      expect(pixel(frame, 639, 0), [0, 0, 255, 255]);
      expect(pixel(frame, 400, 359), [0, 0, 255, 255]);
    });

    test('raw RGBA is the same, and clear goes back to the pattern', () async {
      install(options: virtualOnly);
      await manager.start(cameraSend: true);

      await call(FacDebugHarness.injectCameraExtension, {
        'kind': 'rgba',
        'width': '2',
        'height': '2',
        'data': base64.encode(fixture('frame_2x2.rgba')),
      });
      await tick();
      final frames = platform.injectedFrames[InjectedVideoKind.camera]!;
      expect(pixel(frames.last, 0, 0), [255, 0, 0, 255]);
      expect(pixel(frames.last, 639, 0), [0, 255, 0, 255]);
      expect(pixel(frames.last, 0, 359), [0, 0, 255, 255]);
      expect(pixel(frames.last, 639, 359), [255, 255, 255, 255]);

      final cleared = await call(FacDebugHarness.injectCameraExtension, {
        'clear': 'true',
      });
      await tick();
      expect(cleared, containsPair('ok', true));
      expect(pixel(frames.last, 0, 0), isNot([255, 0, 0, 255]));
    });

    test('a file inside the configured directory', () async {
      final directory = Directory.systemTemp.createTempSync('fac-video');
      addTearDown(() => directory.deleteSync(recursive: true));
      File(
        '${directory.path}/red_blue.png',
      ).writeAsBytesSync(fixture('frame_4x2.png'));
      install(
        options: FacDebugOptions(
          injectDirectory: directory.path,
          override: const FacEndpointOverride.virtualOnly(),
        ),
      );
      await manager.start(cameraSend: true);

      final result = await call(FacDebugHarness.injectCameraExtension, {
        'file': 'red_blue.png',
      });
      await tick();

      expect(result, containsPair('ok', true));
      expect(
        pixel(platform.injectedFrames[InjectedVideoKind.camera]!.last, 0, 0),
        [255, 0, 0, 255],
      );
    });

    test(
      'a raw RGBA file takes its size from the call, a PNG file refuses one',
      () async {
        final directory = Directory.systemTemp.createTempSync('fac-video');
        addTearDown(() => directory.deleteSync(recursive: true));
        File(
          '${directory.path}/quad.rgba',
        ).writeAsBytesSync(fixture('frame_2x2.rgba'));
        File(
          '${directory.path}/red_blue.png',
        ).writeAsBytesSync(fixture('frame_4x2.png'));
        install(
          options: FacDebugOptions(
            injectDirectory: directory.path,
            override: const FacEndpointOverride.virtualOnly(),
          ),
        );
        await manager.start(cameraSend: true);

        expect(
          await call(FacDebugHarness.injectCameraExtension, {
            'file': 'quad.rgba',
            'width': '2',
            'height': '2',
          }),
          containsPair('ok', true),
        );
        await tick();
        expect(
          pixel(
            platform.injectedFrames[InjectedVideoKind.camera]!.last,
            639,
            0,
          ),
          [0, 255, 0, 255],
        );
        expect(
          await call(FacDebugHarness.injectCameraExtension, {
            'file': 'quad.rgba',
          }),
          containsPair('code', 'badParams'),
        );
        expect(
          await call(FacDebugHarness.injectCameraExtension, {
            'file': 'red_blue.png',
            'width': '4',
            'height': '2',
          }),
          containsPair('code', 'badParams'),
        );
      },
    );

    test(
      'the Video sink and the Video processor see the injected path',
      () async {
        install(options: virtualOnly);
        final started = await manager.start(cameraSend: true);
        final session = (started as StartReady).session;
        final sink = _Sink();

        session.attachVideoSink(sink);
        await pumpEventQueue();
        final processor = await session.setVideoProcessor(
          const BlurVideoProcessor(intensity: 50),
        );
        final still = await session.captureStill();

        expect(platform.attachedProductionVideoPathTokens, hasLength(1));
        expect(sink.snapshots.last.surface, isNotNull);
        expect(sink.snapshots.last.cameraOff, isFalse);
        expect(processor, isA<ProcessorReady>());
        expect(still, isA<StillReady>());
        expect(platform.deviceCalls, isEmpty);
      },
    );

    test('Camera-off and back on never opens a device', () async {
      install(options: virtualOnly);
      final started = await manager.start(cameraSend: true);
      final session = (started as StartReady).session;

      await session.setCameraEnabled(false);
      expect(platform.cameraRunning, isFalse);
      final before = platform.injectedFrames[InjectedVideoKind.camera]!.length;
      await tick();
      expect(
        platform.injectedFrames[InjectedVideoKind.camera],
        hasLength(before),
        reason: 'no frame while the camera is off',
      );
      await session.setCameraEnabled(true);
      await tick();

      expect(platform.cameraRunning, isTrue);
      expect(
        platform.injectedFrames[InjectedVideoKind.camera]!.length,
        greaterThan(before),
      );
      expect(platform.deviceCalls, isEmpty);
    });

    test('a real camera pick is refused, whatever the Session did', () async {
      final handle = install(options: virtualOnly);
      final started = await manager.start(cameraSend: true);
      final session = (started as StartReady).session;
      // Clearing virtual-only mid-Session cannot unlatch it.
      handle.setOverride(null);

      await session.selectCamera('back');
      await session.setCameraEnabled(false);
      await session.setCameraEnabled(true);

      expect(platform.selectedCameraId, isNot('back'));
      expect(platform.startCameraCalls, 0);
      expect(platform.deviceCalls, isEmpty);
      expect(platform.injectedCameraRunning, isTrue);
    });

    test('stopping the Session stops the clock and the path', () async {
      final handle = install(options: virtualOnly);
      final started = await manager.start(cameraSend: true);
      final session = (started as StartReady).session;
      await pumpEventQueue();
      expect(handle.cameraSource.isActive, isTrue);

      await session.stop();
      final frames = platform.injectedFrames[InjectedVideoKind.camera]!.length;
      await tick();

      expect(handle.cameraSource.isActive, isFalse);
      expect(platform.injectedCameraRunning, isFalse);
      expect(
        platform.injectedFrames[InjectedVideoKind.camera],
        hasLength(frames),
      );
    });

    test('Camera preview works on it', () async {
      final handle = install(options: virtualOnly);

      final preview = await manager.startCameraPreview();

      expect(preview, isA<PreviewReady>());
      expect((preview as PreviewReady).preview.surface, isNotNull);
      expect(preview.preview.selectedCameraId, FacDebugEndpoints.cameraId);
      await tick();
      expect(platform.injectedFrames[InjectedVideoKind.camera], isNotEmpty);
      expect(platform.deviceCalls, isEmpty);
      await preview.preview.stop();
      expect(handle.cameraSource.isActive, isFalse);
    });

    test(
      'an adapter with no injected path fails closed with a value',
      () async {
        platform.injectedKinds = {};
        install(options: virtualOnly);

        final started = await manager.start(cameraSend: true);

        expect(started, isA<StartReady>());
        expect((started as StartReady).session.isSendingVideo, isFalse);
        expect(await manager.startCameraPreview(), isA<PreviewFailed>());
        expect(platform.deviceCalls, isEmpty);
        expect(platform.startCameraCalls, 0);
      },
    );
  });

  group('screen share on the injected screen captures no display', () {
    test('virtual-only: no OS permission, no picker, no capture', () async {
      install(options: virtualOnly);
      final started = await manager.start();
      final session = (started as StartReady).session;

      final pick = await session.beginScreenPick();
      final share = await session.startScreenShare(FacDebugEndpoints.screenId);
      final still = await session.captureScreenStill();
      await session.endScreenPick();

      expect(pick, isA<ScreenPickReady>());
      expect(share, isA<ScreenShareReady>());
      expect(session.isScreenSending, isTrue);
      expect(session.screenSurface, isNotNull);
      expect(still, isA<StillReady>());
      expect(platform.deviceCalls, isEmpty);
      expect(platform.screenPermissionRequests, 0);
      expect(platform.startScreenShareCalls, 0);
      expect(platform.indicatedScreenSourceId, isNull);
      expect(platform.startInjectedVideoCalls[InjectedVideoKind.screen], 1);
    });

    test('a real source is refused, not captured', () async {
      install(options: virtualOnly);
      final started = await manager.start();
      final session = (started as StartReady).session;

      final share = await session.startScreenShare('display-0');
      await session.indicateScreenSource('display-0');

      expect(share, isNot(isA<ScreenShareReady>()));
      expect(platform.deviceCalls, isEmpty);
      expect(platform.indicatedScreenSourceId, isNull);
    });

    test('the injected screen has no thumb and no Share frame', () async {
      install();
      final started = await manager.start();
      final session = (started as StartReady).session;

      await session.indicateScreenSource(FacDebugEndpoints.screenId);

      expect(session.screenPreview(FacDebugEndpoints.screenId), isNull);
      expect(platform.indicatedScreenSourceId, isNull);
      expect(
        platform.deviceCalls,
        isNot(contains('indicateScreenSourceNative')),
      );
      expect(platform.deviceCalls, isNot(contains('screenPreviewNative')));
    });

    test('mixed mode: choosing it asks the OS for nothing', () async {
      install();
      final started = await manager.start();
      final session = (started as StartReady).session;

      final share = await session.startScreenShare(FacDebugEndpoints.screenId);

      expect(share, isA<ScreenShareReady>());
      expect(platform.screenPermissionRequests, 0);
      expect(platform.startScreenShareCalls, 0);
      expect(platform.deviceCalls, isNot(contains('startScreenShareNative')));
      expect(platform.deviceCalls, isNot(contains('requestScreenPermission')));
    });

    test('Include-sound never opens a real system-audio capture', () async {
      install();
      final started = await manager.start();
      final session = (started as StartReady).session;

      await session.startScreenShare(
        FacDebugEndpoints.screenId,
        includeSystemAudio: true,
      );

      expect(session.includeSystemAudio, isFalse);
      expect(platform.includeSystemAudio, isFalse);
      expect(
        platform.deviceCalls,
        isNot(contains('setIncludeSystemAudioNative')),
      );
    });

    test('frames reach the screen path, and a sink sees the path', () async {
      install(options: virtualOnly);
      final started = await manager.start();
      final session = (started as StartReady).session;
      final sink = _ScreenSink();

      await session.startScreenShare(FacDebugEndpoints.screenId);
      session.attachScreenVideoSink(sink);
      await call(FacDebugHarness.injectScreenExtension, {
        'kind': 'rgba',
        'width': '2',
        'height': '2',
        'data': base64.encode(fixture('frame_2x2.rgba')),
      });
      await tick();
      final frames = platform.injectedFrames[InjectedVideoKind.screen]!;

      expect(frames.last.width, 960);
      expect(frames.last.height, 540);
      expect(pixel(frames.last, 0, 0), [255, 0, 0, 255]);
      expect(pixel(frames.last, 959, 539), [255, 255, 255, 255]);
      expect(platform.attachedScreenProductionVideoPathTokens, hasLength(1));
      expect(sink.snapshots.last.surface, isNotNull);
      expect(sink.snapshots.last.cameraOff, isFalse);
    });

    test('stopping the share stops the clock', () async {
      final handle = install(options: virtualOnly);
      final started = await manager.start();
      final session = (started as StartReady).session;
      await session.startScreenShare(FacDebugEndpoints.screenId);
      await pumpEventQueue();
      expect(handle.screenSource.isActive, isTrue);

      await session.stopScreenShare();

      expect(handle.screenSource.isActive, isFalse);
      expect(platform.injectedScreenRunning, isFalse);
    });

    test('mixed mode: a real source is still the real one', () async {
      final handle = install();
      final started = await manager.start();
      final session = (started as StartReady).session;
      await session.startScreenShare(FacDebugEndpoints.screenId);

      final share = await session.startScreenShare('display-0');

      expect(share, isA<ScreenShareReady>());
      expect(platform.startScreenShareCalls, 1);
      expect(platform.injectedScreenRunning, isFalse);
      expect(handle.screenSource.isActive, isFalse);
    });

    test(
      'an adapter with no injected path fails closed with a value',
      () async {
        platform.injectedKinds = {};
        install(options: virtualOnly);
        final started = await manager.start();
        final session = (started as StartReady).session;

        final pick = await session.beginScreenPick();
        final share = await session.startScreenShare(
          FacDebugEndpoints.screenId,
        );

        expect((pick as ScreenPickReady).previewsGranted, isFalse);
        expect(share, isNot(isA<ScreenShareReady>()));
        expect(platform.deviceCalls, isEmpty);
      },
    );
  });

  group('selecting the injected screen or camera by the override', () {
    test(
      'the screen: pick, preview, share and still capture no display',
      () async {
        install(
          options: const FacDebugOptions(
            override: FacEndpointOverride(injectedScreen: true),
          ),
        );
        final started = await manager.start();
        final session = (started as StartReady).session;

        expect((await manager.screenSources()).map((s) => s.id), [
          FacDebugEndpoints.screenId,
        ]);
        final pick = await session.beginScreenPick();
        final preview = session.screenPreview(FacDebugEndpoints.screenId);
        final real = await session.startScreenShare('display-0');
        final share = await session.startScreenShare(
          FacDebugEndpoints.screenId,
        );
        final still = await session.captureScreenStill();

        expect(pick, isA<ScreenPickReady>());
        expect(preview, isNull);
        expect(real, isNot(isA<ScreenShareReady>()));
        expect(share, isA<ScreenShareReady>());
        expect(still, isA<StillReady>());
        // Only the camera catalog names: the camera is not narrowed here.
        expect(
          platform.deviceCalls.where((c) => c != 'cameraCatalog'),
          isEmpty,
        );
        expect(platform.screenPermissionRequests, 0);
        // The microphone is the real one: the override narrowed the screen only.
        expect(platform.startNativeCalls, 1);
        // The camera is still the real catalog.
        expect((await manager.cameras()).map((c) => c.id), contains('front'));
      },
    );

    test(
      'the camera: catalog, preview and Session open no real camera',
      () async {
        install(
          options: const FacDebugOptions(
            override: FacEndpointOverride(injectedCamera: true),
          ),
        );

        final preview = await manager.startCameraPreview(cameraId: 'front');
        expect(
          preview,
          isA<PreviewFailed>(),
          reason: 'a real camera is refused',
        );
        final started = await manager.start(cameraSend: true);
        final session = (started as StartReady).session;
        expect(session.selectedCameraId, FacDebugEndpoints.cameraId);
        await session.selectCamera('back');

        expect((await manager.cameras()).map((c) => c.id), [
          FacDebugEndpoints.cameraId,
        ]);
        expect(platform.selectedCameraId, isNot('back'));
        expect(platform.injectedCameraRunning, isTrue);
        expect(
          platform.deviceCalls.where((c) => c != 'screenSourceCatalog'),
          isEmpty,
        );
        expect(platform.startCameraCalls, 0);
        expect(platform.startNativeCalls, 1);
        // The screen is still the real catalog.
        expect(
          (await manager.screenSources()).map((s) => s.id),
          contains('display-0'),
        );
      },
    );

    test(
      'ext.fac.override sets and reports them, and clear opens real again',
      () async {
        install();

        final set = await call(FacDebugHarness.overrideExtension, {
          'injectedScreen': 'true',
          'injectedCamera': 'true',
        });
        final info = await call(FacDebugHarness.infoExtension, {});
        expect(set, containsPair('ok', true));
        expect(info['override'], containsPair('injectedScreen', true));
        expect(info['override'], containsPair('injectedCamera', true));
        expect((await manager.screenSources()).map((s) => s.id), [
          FacDebugEndpoints.screenId,
        ]);
        expect(
          await call(FacDebugHarness.overrideExtension, {
            'injectedScreen': 'yes',
          }),
          containsPair('code', 'badParams'),
        );

        await call(FacDebugHarness.overrideExtension, {'clear': 'true'});

        expect(
          (await manager.screenSources()).map((s) => s.id),
          contains('display-0'),
        );
      },
    );
  });

  group('choosing the injected camera asks the OS for nothing', () {
    test('by saved preference, with the real catalog present', () async {
      install();
      manager.bindCameraPreference(
        const CameraPreference(
          entries: [CameraPreferenceEntry(id: FacDebugEndpoints.cameraId)],
        ),
      );

      final started = await manager.start(cameraSend: true);

      expect(
        (started as StartReady).session.selectedCameraId,
        FacDebugEndpoints.cameraId,
      );
      expect(platform.cameraPermissionRequests, 0);
      expect(platform.deviceCalls, isNot(contains('requestCameraPermission')));
      expect(platform.startCameraCalls, 0);
    });

    test('by id, for a Session, a Camera preview and a later enable', () async {
      install();

      final started = await manager.start(
        cameraSend: true,
        cameraId: FacDebugEndpoints.cameraId,
        cameraEnabled: false,
      );
      final session = (started as StartReady).session;
      await session.enableVideo(cameraId: FacDebugEndpoints.cameraId);
      await session.stop();
      final preview = await manager.startCameraPreview(
        cameraId: FacDebugEndpoints.cameraId,
      );

      expect(preview, isA<PreviewReady>());
      expect(platform.cameraPermissionRequests, 0);
      expect(platform.startCameraCalls, 0);
    });

    test(
      'a real camera still asks, and a preference for a real one too',
      () async {
        install();
        manager.bindCameraPreference(
          const CameraPreference(
            entries: [
              CameraPreferenceEntry(id: 'back'),
              CameraPreferenceEntry(id: FacDebugEndpoints.cameraId),
            ],
          ),
        );

        await manager.start(cameraSend: true);

        expect(platform.cameraPermissionRequests, 1);
        expect(platform.startCameraCalls, 1);
      },
    );

    test(
      'by saved preference when it is not the first enabled entry (#195)',
      () async {
        install();
        manager.bindCameraPreference(
          const CameraPreference(
            entries: [
              CameraPreferenceEntry(id: 'unplugged-cam'),
              CameraPreferenceEntry(id: FacDebugEndpoints.cameraId),
            ],
          ),
        );

        final started = await manager.start(cameraSend: true);

        expect(
          (started as StartReady).session.selectedCameraId,
          FacDebugEndpoints.cameraId,
        );
        expect(platform.cameraPermissionRequests, 0);
        expect(
          platform.deviceCalls,
          isNot(contains('requestCameraPermission')),
        );
        expect(platform.startCameraCalls, 0);
      },
    );

    test('a listed real camera ahead of the injected one still asks', () async {
      install();
      manager.bindCameraPreference(
        const CameraPreference(
          entries: [
            CameraPreferenceEntry(id: 'unplugged-cam'),
            CameraPreferenceEntry(id: 'back'),
            CameraPreferenceEntry(id: FacDebugEndpoints.cameraId),
          ],
        ),
      );

      await manager.start(cameraSend: true);

      expect(platform.cameraPermissionRequests, 1);
      expect(platform.startCameraCalls, 1);
    });

    test('a disabled injected entry is not the choice', () async {
      install();
      manager.bindCameraPreference(
        const CameraPreference(
          entries: [
            CameraPreferenceEntry(
              id: FacDebugEndpoints.cameraId,
              enabled: false,
            ),
            CameraPreferenceEntry(id: 'back'),
          ],
        ),
      );

      await manager.start(cameraSend: true);

      expect(platform.cameraPermissionRequests, 1);
    });

    test(
      'an adapter with no injected path: named, it is denied, not asked',
      () async {
        platform.injectedKinds = {};
        install();

        final started = await manager.start(
          cameraSend: true,
          cameraId: FacDebugEndpoints.cameraId,
        );

        expect((started as StartReady).session.isSendingVideo, isFalse);
        expect(platform.cameraPermissionRequests, 0);
      },
    );
  });

  group('the camera and screen catalogs follow the override', () {
    Future<List<List<String>>> collect(
      Stream<List<String>> stream,
      Future<void> Function() act,
    ) async {
      final seen = <List<String>>[];
      final sub = stream.listen(seen.add);
      await pumpEventQueue();
      await act();
      await pumpEventQueue();
      await sub.cancel();
      return seen;
    }

    Stream<List<String>> cameras() =>
        manager.cameraCatalog.map((c) => [for (final e in c) e.id]);
    test('subscribed before: narrowing and clearing re-list', () async {
      final handle = install();
      final real = [
        ...FakeCommunicationsPlatform.defaultCameras.map((c) => c.id),
        FacDebugEndpoints.cameraId,
      ];

      final seen = await collect(cameras(), () async {
        handle.setOverride(const FacEndpointOverride(injectedCamera: true));
        await pumpEventQueue();
        handle.setOverride(null);
      });

      expect(seen.first, real);
      expect(seen, contains(equals([FacDebugEndpoints.cameraId])));
      expect(seen.last, real);
    });

    test('subscribed after: the state at subscribe time', () async {
      final handle = install(options: virtualOnly);

      expect(await cameras().first, [FacDebugEndpoints.cameraId]);
      handle.setOverride(null);
      expect((await cameras().first).length, greaterThan(1));
    });

    test(
      'virtual-only set after subscribe stops listening to the adapter',
      () async {
        final handle = install();
        final seen = await collect(cameras(), () async {
          handle.setOverride(const FacEndpointOverride.virtualOnly());
          await pumpEventQueue();
          platform.publishCameras(const [
            CameraEndpoint(id: 'leak', name: 'Leak'),
          ]);
        });

        expect(
          seen.expand((c) => c),
          isNot(contains('leak')),
          reason: 'a real camera appearing after virtual-only is not listed',
        );
        expect(seen.last, [FacDebugEndpoints.cameraId]);
      },
    );

    test('the screen catalog rebinds the same way', () async {
      final handle = install();
      final started = await manager.start();
      final session = (started as StartReady).session;
      final seen = <List<String>>[];
      final sub = session.screenSourceCatalog
          .map((c) => [for (final e in c) e.id])
          .listen(seen.add);
      await pumpEventQueue();

      handle.setOverride(const FacEndpointOverride(injectedScreen: true));
      await pumpEventQueue();
      handle.setOverride(null);
      await pumpEventQueue();
      await sub.cancel();

      expect(seen.first, contains('display-0'));
      expect(seen, contains(equals([FacDebugEndpoints.screenId])));
      expect(seen.last, contains('display-0'));
    });
  });

  group('a real Session is unaffected', () {
    test('real camera and real screen reach the real adapter', () async {
      final handle = install();

      final started = await manager.start(cameraSend: true, cameraId: 'front');
      final session = (started as StartReady).session;
      final share = await session.startScreenShare('display-0');

      expect(platform.startCameraCalls, 1);
      expect(platform.cameraPermissionRequests, 1);
      expect(share, isA<ScreenShareReady>());
      expect(platform.startScreenShareCalls, 1);
      expect(platform.screenPermissionRequests, 1);
      expect(platform.startInjectedVideoCalls[InjectedVideoKind.camera], 0);
      expect(platform.startInjectedVideoCalls[InjectedVideoKind.screen], 0);
      expect(handle.cameraSource.isActive, isFalse);
      expect(handle.screenSource.isActive, isFalse);
    });

    test('a device camera replaces an injected one', () async {
      final handle = install();
      final started = await manager.start(
        cameraSend: true,
        cameraId: FacDebugEndpoints.cameraId,
      );
      final session = (started as StartReady).session;
      expect(handle.cameraSource.isActive, isTrue);

      await session.selectCamera('back');

      expect(handle.cameraSource.isActive, isFalse);
      expect(platform.selectedCameraId, 'back');
    });
  });

  group('ext.fac.injectCamera and ext.fac.injectScreen refuse', () {
    setUp(() => install());

    Future<Map<String, Object?>> camera(Map<String, String> p) =>
        call(FacDebugHarness.injectCameraExtension, p);

    test('unknown, missing and conflicting parameters', () async {
      expect(await camera({'bogus': '1'}), containsPair('code', 'badParams'));
      expect(await camera({}), containsPair('code', 'badParams'));
      expect(
        await camera({'file': 'a.png', 'data': 'AAAA'}),
        containsPair('code', 'badParams'),
      );
      expect(
        await camera({'file': 'a.png', 'kind': 'png'}),
        containsPair('code', 'badParams'),
      );
      expect(
        await camera({'data': 'AAAA', 'kind': 'jpeg'}),
        containsPair('code', 'badParams'),
      );
      expect(
        await camera({'clear': 'true', 'data': 'AAAA'}),
        containsPair('code', 'badParams'),
      );
      expect(await camera({'clear': 'yes'}), containsPair('code', 'badParams'));
    });

    test('bad base64, oversize, a PNG that is not one', () async {
      expect(await camera({'data': '***'}), containsPair('code', 'badBase64'));
      expect(
        await camera({
          'data': base64.encode(
            Uint8List(FacDebugOptions.hardMaxInlineBytes + 1),
          ),
        }),
        containsPair('code', 'tooLarge'),
      );
      expect(
        await camera({'data': base64.encode(Uint8List(64)), 'kind': 'png'}),
        containsPair('code', 'notPng'),
      );
    });

    test(
      'a PNG that declares a huge raster is refused before decoding',
      () async {
        final result = await camera({
          'data': base64.encode(fixture('bomb_60000x60000.png')),
        });

        expect(result, containsPair('ok', false));
        expect(result, containsPair('code', 'dimensionsTooLarge'));
      },
    );

    test('raw RGBA of the wrong size or past the limits', () async {
      final data = base64.encode(fixture('frame_2x2.rgba'));
      expect(
        await camera({'kind': 'rgba', 'data': data}),
        containsPair('code', 'badParams'),
      );
      expect(
        await camera({
          'kind': 'rgba',
          'data': data,
          'width': '3',
          'height': '2',
        }),
        containsPair('code', 'malformed'),
      );
      expect(
        await camera({
          'kind': 'rgba',
          'data': data,
          'width': '1921',
          'height': '1',
        }),
        containsPair('code', 'dimensionsTooLarge'),
      );
      expect(
        await camera({
          'kind': 'rgba',
          'data': data,
          'width': '0',
          'height': '2',
        }),
        containsPair('code', 'badParams'),
      );
      expect(
        await camera({
          'kind': 'png',
          'data': base64.encode(fixture('frame_4x2.png')),
          'width': '4',
        }),
        containsPair('code', 'badParams'),
      );
    });

    test('a file with file injection off, or with the wrong name', () async {
      expect(
        await camera({'file': 'a.png'}),
        containsPair('code', 'fileInjectionOff'),
      );
      FacDebugHarness.uninstall();
      final directory = Directory.systemTemp.createTempSync('fac-video');
      addTearDown(() => directory.deleteSync(recursive: true));
      install(options: FacDebugOptions(injectDirectory: directory.path));
      expect(await camera({'file': 'a.jpg'}), containsPair('code', 'badName'));
      expect(
        await camera({'file': '../a.png'}),
        containsPair('code', 'badName'),
      );
      expect(
        await camera({'file': 'missing.png'}),
        containsPair('code', 'notFound'),
      );
      File(
        '${directory.path}/real.png',
      ).writeAsBytesSync(fixture('frame_4x2.png'));
      Link(
        '${directory.path}/link.png',
      ).createSync('${directory.path}/real.png');
      expect(
        await camera({'file': 'link.png'}),
        containsPair('code', 'notFound'),
      );
    });

    test('an adapter with no injected path', () async {
      platform.injectedKinds = {InjectedVideoKind.screen};

      expect(
        await camera({'clear': 'true'}),
        containsPair('code', 'unsupported'),
      );
      expect(
        await call(FacDebugHarness.injectScreenExtension, {'clear': 'true'}),
        containsPair('ok', true),
      );
    });

    test('more than the rate limit allows', () async {
      FacDebugHarness.uninstall();
      // The clock does not move, so every call lands in one second.
      final frozen = FacDebugHarness.installWith(
        manager,
        debugMode: true,
        register: (name, handler) => registered[name] = handler,
        options: const FacDebugOptions(maxCallsPerSecond: 3),
        clock: () => Duration.zero,
      );
      expect(frozen, isNotNull);

      final codes = [
        for (var i = 0; i < 5; i++) (await camera({'clear': 'true'}))['code'],
      ];

      expect(codes, [null, null, null, 'rateLimited', 'rateLimited']);
    });

    test('after uninstall', () async {
      FacDebugHarness.uninstall();

      expect(
        await camera({'clear': 'true'}),
        containsPair('code', 'notInstalled'),
      );
    });
  });

  group('nothing registers outside a debug build', () {
    test('a non-debug build has no video source, no extension', () async {
      final handle = FacDebugHarness.installWith(
        manager,
        debugMode: false,
        register: (name, handler) => registered[name] = handler,
      );

      expect(handle, isNull);
      expect(registered, isEmpty);
      expect(
        (await manager.cameras()).map((c) => c.id),
        isNot(contains(FacDebugEndpoints.cameraId)),
      );
      expect(
        (await manager.screenSources()).map((s) => s.id),
        isNot(contains(FacDebugEndpoints.screenId)),
      );
    });

    test('a host that narrowed the harness off lists none', () async {
      final handle = FacDebugHarness.installWith(
        manager,
        debugMode: true,
        register: (name, handler) => registered[name] = handler,
        options: const FacDebugOptions(enabled: false),
      );

      expect(handle, isNull);
      expect(registered, isEmpty);
      expect(
        (await manager.cameras()).map((c) => c.id),
        isNot(contains(FacDebugEndpoints.cameraId)),
      );
    });

    test('the decorator never hands the seam to a caller', () async {
      final decorator = DebugEndpointPlatform(
        platform,
        source: InjectedCaptureSource(),
        tap: PlaybackTap(capacity: 1024),
      );

      expect(
        await decorator.startInjectedVideoNative(
          InjectedVideoKind.camera,
          format: VideoFormat.defaultFormat,
        ),
        NativeGraphStart.unavailable,
      );
      expect(
        await decorator.pushInjectedVideoFrameNative(
          InjectedVideoKind.camera,
          rgba: Uint8List(4),
          width: 1,
          height: 1,
        ),
        isFalse,
      );
      expect(platform.startInjectedVideoCalls[InjectedVideoKind.camera], 0);
      await decorator.dispose();
    });
  });

  group('ext.fac.info', () {
    test('reports the injected devices and the limits', () async {
      install(options: virtualOnly);
      await manager.start(cameraSend: true);
      await pumpEventQueue();

      final info = await call(FacDebugHarness.infoExtension, {});

      expect(info['virtualCameraId'], FacDebugEndpoints.cameraId);
      expect(info['virtualScreenId'], FacDebugEndpoints.screenId);
      expect(info['cameraPath'], '640x360@10');
      expect(info['screenPath'], isNull);
      expect(info['cameraFramesPushed'], greaterThan(0));
      expect(info['cameraFrameHeld'], isFalse);
      expect(info['maxFrameWidth'], 1920);
      expect(info['maxFrameHeight'], 1080);
    });
  });

  group('InjectedVideoSource', () {
    late InjectedVideoSource source;
    late List<InjectedFrame> pushed;
    late bool accept;

    setUp(() {
      source = InjectedVideoSource(
        kind: InjectedVideoKind.camera,
        periodic: clock.periodic,
      );
      pushed = [];
      accept = true;
    });

    Future<bool> push(Uint8List rgba, int width, int height) async {
      pushed.add(InjectedFrame(rgba, width, height));
      return accept;
    }

    test('holds a frame only when it is whole and within the limits', () {
      final good = Uint8List(2 * 2 * 4);

      expect(source.setRgba(good, width: 2, height: 2).accepted, isTrue);
      expect(
        source.setRgba(good, width: 3, height: 2).outcome,
        FacVideoInjectOutcome.malformed,
      );
      expect(
        source.setRgba(Uint8List(0), width: 0, height: 0).outcome,
        FacVideoInjectOutcome.malformed,
      );
      expect(
        source.setRgba(Uint8List(1921 * 4), width: 1921, height: 1).outcome,
        FacVideoInjectOutcome.tooLarge,
      );
      expect(source.heldSize, (width: 2, height: 2));
    });

    test(
      'the frame is copied: changing the caller bytes changes nothing',
      () async {
        final bytes = Uint8List.fromList(fixture('frame_2x2.rgba'));
        source.setRgba(bytes, width: 2, height: 2);
        bytes.fillRange(0, bytes.length, 0);

        source.start(
          const VideoFormat(width: 2, height: 2, frameRate: 5),
          push,
        );
        await pumpEventQueue();

        expect(pushed.single.rgba.sublist(0, 4), [255, 0, 0, 255]);
      },
    );

    test('the clock only runs between start and stop', () async {
      source.start(const VideoFormat(width: 4, height: 4, frameRate: 5), push);
      await pumpEventQueue();
      expect(source.isActive, isTrue);
      expect(source.path, const VideoFormat(width: 4, height: 4, frameRate: 5));
      await tick();
      expect(pushed, hasLength(2));

      source.stop();
      await tick();

      expect(source.isActive, isFalse);
      expect(source.path, isNull);
      expect(pushed, hasLength(2));
    });

    test('a refused push is counted, not retried', () async {
      accept = false;
      source.start(const VideoFormat(width: 4, height: 4), push);
      await pumpEventQueue();

      expect(source.framesPushed, 0);
      expect(source.framesDropped, 1);
    });

    test('a push still in flight drops the tick', () async {
      final gate = Future<bool>.delayed(
        const Duration(milliseconds: 50),
        () => true,
      );
      source.start(
        const VideoFormat(width: 4, height: 4),
        (rgba, width, height) => gate,
      );
      await tick();
      await tick();

      expect(source.framesDropped, 2);
      await gate;
      await pumpEventQueue();
      expect(source.framesPushed, 1);
    });

    test('a throwing push is a drop, not a crash', () async {
      source.start(
        const VideoFormat(width: 4, height: 4),
        (rgba, width, height) async => throw StateError('native gone'),
      );
      await pumpEventQueue();

      expect(source.framesDropped, 1);
    });

    test('the pattern counter wraps at 16 bits and a tiny path has none', () {
      final high = facTestPatternRgba(64, 8, counter: 0xA5C3);

      expect(facReadPatternCounter(high, 64, 8), 0xA5C3);
      expect(facReadPatternCounter(facTestPatternRgba(64, 8), 64, 8), 0);
      expect(facReadPatternCounter(facTestPatternRgba(8, 8), 8, 8), isNull);
    });

    test('scaling is nearest neighbour and keeps same-size bytes', () {
      final rgba = fixture('frame_2x2.rgba');

      expect(facScaleRgba(rgba, 2, 2, 2, 2), same(rgba));
      final up = facScaleRgba(rgba, 2, 2, 4, 4);
      expect(up.sublist(0, 4), [255, 0, 0, 255]);
      expect(up.sublist(4, 8), [255, 0, 0, 255]);
      expect(up.sublist(8, 12), [0, 255, 0, 255]);
      expect(up.sublist((3 * 4 + 3) * 4, (3 * 4 + 3) * 4 + 4), [
        255,
        255,
        255,
        255,
      ]);
    });

    test('a PNG header is read before any decoder runs', () {
      expect(facPngSize(fixture('frame_4x2.png')), (width: 4, height: 2));
      expect(facPngSize(fixture('bomb_60000x60000.png')), (
        width: 60000,
        height: 60000,
      ));
      expect(facPngSize(Uint8List(10)), isNull);
      expect(facPngSize(fixture('frame_2x2.rgba')), isNull);
    });
  });
}
