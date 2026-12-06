import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    platform = FakeCommunicationsPlatform();
    FlutterAiCommunicationsPlatform.instance = platform;
    manager = CommunicationsManager(platform: platform);
  });

  tearDown(() async {
    await manager.cameraPreview?.stop();
    await manager.session?.stop();
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  test('cameras() works while idle', () async {
    final cameras = await manager.cameras();
    expect(cameras.map((camera) => camera.id), ['front', 'back']);
  });

  test(
    'cameraCatalog connect and disconnect without a second cameras() call',
    () async {
      const usb = CameraEndpoint(
        id: 'usb',
        name: 'USB Camera',
        facing: CameraFacing.external,
        modes: [VideoFormat.defaultFormat],
      );
      final seen = <List<String>>[];
      final sub = manager.cameraCatalog.listen(
        (cameras) => seen.add(cameras.map((camera) => camera.id).toList()),
      );
      platform.publishCameras([
        ...FakeCommunicationsPlatform.defaultCameras,
        usb,
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(seen.last, ['front', 'back', 'usb']);
      platform.publishCameras(FakeCommunicationsPlatform.defaultCameras);
      await Future<void>.delayed(Duration.zero);
      expect(seen.last, ['front', 'back']);
      await sub.cancel();
    },
  );

  test('Session re-resolves Camera preference when a camera appears', () async {
    platform.cameras = [
      const CameraEndpoint(
        id: 'back',
        name: 'Back',
        facing: CameraFacing.environment,
        modes: [VideoFormat.defaultFormat],
      ),
    ];
    manager.bindCameraPreference(
      const CameraPreference(
        entries: [
          CameraPreferenceEntry(id: 'front'),
          CameraPreferenceEntry(id: 'back'),
        ],
      ),
    );
    final session =
        ((await manager.start(cameraSend: true)) as StartReady).session;
    expect(session.selectedCameraId, 'back');
    platform.publishCameras(FakeCommunicationsPlatform.defaultCameras);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(session.selectedCameraId, 'front');
  });

  test(
    'Explicit camera pick expires when that Camera Endpoint disappears',
    () async {
      final session =
          ((await manager.start(cameraSend: true)) as StartReady).session;
      await Future<void>.delayed(Duration.zero);
      await session.selectCamera('back');
      expect(session.selectedCameraId, 'back');
      platform.publishCameras([
        FakeCommunicationsPlatform.defaultCameras.first,
      ]);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(session.selectedCameraId, 'front');
    },
  );

  test('missing camera does not fail start', () async {
    platform.cameras = [];
    final result = await manager.start(cameraSend: true);
    expect(result, isA<StartReady>());
    final session = (result as StartReady).session;
    expect(session.videoUnavailableReason, 'none');
    expect(session.videoSurface, isNull);
    expect(session.capture, isNotNull);
  });

  test('camera denied does not fail start', () async {
    platform.cameraPermission = CameraPermission.denied;
    final result = await manager.start(cameraSend: true);
    expect(result, isA<StartReady>());
    expect((result as StartReady).session.videoUnavailableReason, 'denied');
  });

  test(
    'granted camera yields a Video surface and nearest Native Video Format',
    () async {
      final result = await manager.start(cameraSend: true);
      final session = (result as StartReady).session;
      expect(session.videoSurface?.handle, 1);
      expect(session.selectedCameraId, 'front');
      expect(session.nativeVideoFormat, VideoFormat.defaultFormat);
      expect(session.videoUnavailableReason, isNull);
    },
  );

  test('Mute-video keeps the surface; Camera-off clears it', () async {
    final session =
        ((await manager.start(cameraSend: true)) as StartReady).session;
    expect(session.isSendingVideo, isTrue);
    await session.muteVideo();
    expect(session.isVideoMuted, isTrue);
    expect(session.isSendingVideo, isTrue);
    expect(platform.muteVideo, isTrue);
    await session.setCameraEnabled(false);
    expect(session.isCameraEnabled, isFalse);
    expect(session.isSendingVideo, isFalse);
    expect(session.videoSurface, isNull);
    expect(platform.cameraEnabled, isFalse);
  });

  test(
    'selectCamera is ephemeral and does not write Camera preference',
    () async {
      manager.bindCameraPreference(
        const CameraPreference(entries: [CameraPreferenceEntry(id: 'front')]),
      );
      final session =
          ((await manager.start(cameraSend: true)) as StartReady).session;
      await session.selectCamera('back');
      expect(session.selectedCameraId, 'back');
      expect(manager.boundCameraPreference.entries.single.id, 'front');
    },
  );

  test(
    'Camera preview is blocked while the Session is sending video',
    () async {
      await manager.start(cameraSend: true);
      final preview = await manager.startCameraPreview();
      expect(preview, isA<PreviewBlocked>());
    },
  );

  test('Camera preview starts after Camera-off', () async {
    final session =
        ((await manager.start(cameraSend: true)) as StartReady).session;
    await session.setCameraEnabled(false);
    final preview = await manager.startCameraPreview();
    expect(preview, isA<PreviewReady>());
    expect((preview as PreviewReady).preview.surface.handle, 1);
  });

  test('camera format change updates Session Video surface size', () async {
    final session =
        ((await manager.start(cameraSend: true)) as StartReady).session;
    expect(session.videoSurface?.width, 1280);
    expect(session.videoSurface?.height, 720);
    final seen = <VideoSurface?>[];
    final sub = session.videoSurfaces.listen(seen.add);
    platform.emitVideoSurface(
      const VideoSurface(handle: 1, width: 720, height: 1280),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.videoSurface?.width, 720);
    expect(session.videoSurface?.height, 1280);
    expect(seen.single?.width, 720);
    expect(seen.single?.height, 1280);
    await sub.cancel();
  });

  test('enableVideo later does not replace the Capture stream', () async {
    final session = ((await manager.start()) as StartReady).session;
    final capture = session.capture;
    await session.enableVideo();
    expect(identical(session.capture, capture), isTrue);
    expect(session.videoSurface, isNotNull);
  });

  test('Session settings round-trip into a new Session after stop', () async {
    final lobby =
        ((await manager.start(purpose: 'lobby', cameraSend: true))
                as StartReady)
            .session;
    await lobby.selectCamera('back');
    lobby.mute();
    final settings = lobby.settings;
    await lobby.stop();
    final meeting =
        ((await manager.start(settings: settings, purpose: 'meeting'))
                as StartReady)
            .session;
    expect(meeting.purpose, 'meeting');
    expect(meeting.selectedCameraId, 'back');
    expect(meeting.isMuted, isTrue);
    expect(identical(meeting, lobby), isFalse);
  });

  test('bindCameraPreference does not stop a live Session', () async {
    final session = ((await manager.start()) as StartReady).session;
    manager.bindCameraPreference(
      const CameraPreference(entries: [CameraPreferenceEntry(id: 'back')]),
    );
    expect(session.isStopped, isFalse);
    expect(manager.session, session);
  });

  test(
    'setVideoProcessor blur is selectable mid-Session without restart',
    () async {
      final session =
          ((await manager.start(cameraSend: true)) as StartReady).session;
      final capture = session.capture;
      final result = await session.setVideoProcessor(
        const BlurVideoProcessor(intensity: 50),
      );
      expect(result, isA<ProcessorReady>());
      expect(session.videoProcessor, const BlurVideoProcessor(intensity: 50));
      expect(identical(session.capture, capture), isTrue);
      expect(session.isStopped, isFalse);
      expect(
        platform.appliedProcessor,
        const BlurVideoProcessor(intensity: 50),
      );
    },
  );

  test('invalid still keeps the previous processor and Session', () async {
    final session =
        ((await manager.start(
                  cameraSend: true,
                  videoProcessor: const BlurVideoProcessor(intensity: 50),
                ))
                as StartReady)
            .session;
    final result = await session.setVideoProcessor(
      const ReplaceVideoProcessor(),
    );
    expect(result, isA<ProcessorInvalid>());
    expect(session.videoProcessor, const BlurVideoProcessor(intensity: 50));
    expect(session.isStopped, isFalse);
    expect(manager.cameraPreview, isNull);
  });

  test('unavailable segmentation falls back to none with a warning', () async {
    platform.processorResult = NativeProcessorResult.unavailable;
    final session =
        ((await manager.start(cameraSend: true)) as StartReady).session;
    final result = await session.setVideoProcessor(
      const BlurVideoProcessor(intensity: 100),
    );
    expect(result, isA<ProcessorUnavailable>());
    expect(session.videoProcessor, const NoneVideoProcessor());
    expect(session.status.code, SessionStatusCode.processorUnavailable);
    expect(session.isStopped, isFalse);
  });

  test(
    'runtime processor unavailable event clears processor with warning',
    () async {
      final session =
          ((await manager.start(cameraSend: true)) as StartReady).session;
      final result = await session.setVideoProcessor(
        const BlurVideoProcessor(intensity: 50),
      );
      expect(result, isA<ProcessorReady>());
      platform.processorUnavailableController.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(session.videoProcessor, const NoneVideoProcessor());
      expect(session.status.code, SessionStatusCode.processorUnavailable);
      expect(session.isStopped, isFalse);
    },
  );

  test('Camera preview inherits the Session Video processor', () async {
    final session =
        ((await manager.start(cameraSend: true)) as StartReady).session;
    await session.setVideoProcessor(const BlurVideoProcessor(intensity: 50));
    await session.setCameraEnabled(false);
    final preview =
        ((await manager.startCameraPreview()) as PreviewReady).preview;
    expect(preview.videoProcessor, const BlurVideoProcessor(intensity: 50));
    expect(platform.appliedProcessor, const BlurVideoProcessor(intensity: 50));
  });

  test(
    'missing replace asset fails the call and keeps the previous processor',
    () async {
      final session =
          ((await manager.start(
                    cameraSend: true,
                    videoProcessor: const BlurVideoProcessor(intensity: 50),
                  ))
                  as StartReady)
              .session;
      final result = await session.setVideoProcessor(
        const ReplaceVideoProcessor(asset: 'assets/missing-still.png'),
      );
      expect(result, isA<ProcessorInvalid>());
      expect(session.videoProcessor, const BlurVideoProcessor(intensity: 50));
      expect(session.isStopped, isFalse);
    },
  );

  test(
    'Camera preview setVideoProcessor uses the same native processor',
    () async {
      final session =
          ((await manager.start(cameraSend: true)) as StartReady).session;
      await session.setCameraEnabled(false);
      final preview =
          ((await manager.startCameraPreview()) as PreviewReady).preview;
      final result = await preview.setVideoProcessor(
        const BlurVideoProcessor(intensity: 100),
      );
      expect(result, isA<ProcessorReady>());
      expect(preview.videoProcessor, const BlurVideoProcessor(intensity: 100));
      expect(
        platform.appliedProcessor,
        const BlurVideoProcessor(intensity: 100),
      );
    },
  );

  test(
    'runtime processor unavailable clears CameraPreview processor',
    () async {
      final session =
          ((await manager.start(cameraSend: true)) as StartReady).session;
      await session.setCameraEnabled(false);
      final preview =
          ((await manager.startCameraPreview()) as PreviewReady).preview;
      await preview.setVideoProcessor(const BlurVideoProcessor(intensity: 50));
      platform.processorUnavailableController.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(preview.videoProcessor, const NoneVideoProcessor());
      expect(session.videoProcessor, const NoneVideoProcessor());
    },
  );
}
