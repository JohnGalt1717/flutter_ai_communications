import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_ai_communications_linux/flutter_ai_communications_linux.dart';
import 'package:flutter_ai_communications_linux/src/camera_backend.dart';
import 'package:flutter_ai_communications_linux/src/camera_channel.dart';
import 'package:flutter_ai_communications_linux/src/linux_camera_facing.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const usb = CameraEndpoint(
    id: '/dev/video0',
    name: 'Logitech BRIO',
    facing: CameraFacing.external,
    modes: [VideoFormat(width: 1920, height: 1080, frameRate: 30)],
  );
  const integrated = CameraEndpoint(
    id: '/dev/video2',
    name: 'Integrated Camera',
    facing: CameraFacing.user,
    modes: [VideoFormat.defaultFormat],
  );

  FlutterAiCommunicationsLinux adapterFor(_RecordingCamera camera) {
    final adapter = FlutterAiCommunicationsLinux(camera: camera);
    addTearDown(adapter.stopCameraNative);
    return adapter;
  }

  test('Linux catalog maps native V4L2 modes from the channel', () async {
    const methods = MethodChannel('flutter_ai_communications/methods');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'enumerateCameras') {
        return [
          {
            'id': '/dev/video0',
            'name': 'LifeCam Studio',
            'facing': 'external',
            'modes': [
              {'width': 640, 'height': 480, 'frameRate': 30},
              {'width': 1280, 'height': 720, 'frameRate': 30},
              {'width': 1920, 'height': 1080, 'frameRate': 30},
            ],
          },
        ];
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(methods, null);
    });
    final backend = MethodChannelCameraBackend(methods: methods);
    final catalog = await backend.enumerate();
    expect(catalog, hasLength(1));
    expect(catalog.single.modes, [
      const VideoFormat(width: 640, height: 480, frameRate: 30),
      const VideoFormat(width: 1280, height: 720, frameRate: 30),
      const VideoFormat(width: 1920, height: 1080, frameRate: 30),
    ]);
  });

  test('external cameras appear in the catalog', () async {
    final camera = _RecordingCamera()..cameras = [usb, integrated];
    final catalog = await adapterFor(camera).enumerateCameras();
    expect(
      catalog.map((endpoint) => endpoint.facing),
      contains(CameraFacing.external),
    );
    expect(catalog.map((endpoint) => endpoint.id), contains('/dev/video0'));
  });

  test('USB bus_info is an external Camera Endpoint', () {
    expect(
      linuxCameraFacing(name: 'HD Webcam', busInfo: 'usb-0000:00:14.0-1'),
      CameraFacing.external,
    );
  });

  test('integrated name wins over USB bus_info', () {
    expect(
      linuxCameraFacing(
        name: 'Integrated Camera',
        busInfo: 'usb-0000:00:14.0-7',
      ),
      CameraFacing.user,
    );
  });

  test(
    'permission denial is a typed result without starting capture',
    () async {
      final camera = _RecordingCamera()
        ..cameras = [usb]
        ..permission = CameraPermission.denied;
      final adapter = adapterFor(camera);
      expect(await adapter.requestCameraPermission(), CameraPermission.denied);
      expect(camera.startCalls, 0);
    },
  );

  test(
    'start yields a Video surface and nearest Native Video Format',
    () async {
      final camera = _RecordingCamera()..cameras = [usb, integrated];
      final adapter = adapterFor(camera);
      expect(
        await adapter.startCameraNative(
          cameraId: '/dev/video0',
          videoFormat: VideoFormat.defaultFormat,
        ),
        NativeGraphStart.started,
      );
      expect(adapter.lastVideoSurface?.handle, 1);
      expect(adapter.lastVideoSurface?.kind, VideoSurfaceKind.texture);
      expect(
        adapter.lastNativeVideoFormat,
        const VideoFormat(width: 1920, height: 1080, frameRate: 30),
      );
    },
  );

  test('missing camera is unavailable, not a failed Session graph', () async {
    final camera = _RecordingCamera();
    final adapter = adapterFor(camera);
    expect(
      await adapter.startCameraNative(cameraId: '/dev/video9'),
      NativeGraphStart.unavailable,
    );
    expect(adapter.lastVideoSurface, isNull);
  });

  test('native V4L2 miss is unavailable without a Video surface', () async {
    const methods = MethodChannel('flutter_ai_communications/methods');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'startCameraNative') {
        return {'status': 'unavailable'};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(methods, null);
    });
    final backend = MethodChannelCameraBackend(methods: methods);
    expect(
      await backend.start(cameraId: '/dev/video0'),
      NativeGraphStart.unavailable,
    );
    expect(backend.lastSurface, isNull);
  });

  test(
    'cameraCatalog is the enumerate snapshot without an EventChannel',
    () async {
      const methods = MethodChannel('flutter_ai_communications/methods');
      const events = EventChannel('flutter_ai_communications/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var eventListens = 0;
      messenger.setMockMethodCallHandler(methods, (call) async {
        if (call.method == 'enumerateCameras') {
          return [
            {
              'id': '/dev/video0',
              'name': 'USB Camera',
              'facing': 'external',
              'modes': [
                {'width': 1280, 'height': 720, 'frameRate': 30},
              ],
            },
          ];
        }
        return null;
      });
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            eventListens += 1;
          },
        ),
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(methods, null);
        messenger.setMockStreamHandler(events, null);
      });
      final backend = MethodChannelCameraBackend(methods: methods);
      final seen = <List<String>>[];
      final errors = <Object>[];
      final sub = backend.catalog.listen(
        (cameras) => seen.add(cameras.map((camera) => camera.id).toList()),
        onError: errors.add,
      );
      await Future<void>.delayed(Duration.zero);
      expect(errors, isEmpty);
      expect(seen, [
        ['/dev/video0'],
      ]);
      expect(eventListens, 0);
      await sub.cancel();
    },
  );

  test('V4L2 stream modify on /dev/video0 does not refresh catalog', () {
    expect(
      linuxVideoNodeCatalogChange(
        path: '/dev/video0',
        type: FileSystemEvent.modify,
      ),
      isFalse,
    );
    expect(
      linuxVideoNodeCatalogChange(
        path: '/dev/video0',
        type: FileSystemEvent.create,
      ),
      isTrue,
    );
    expect(
      linuxVideoNodeCatalogChange(
        path: '/dev/video1',
        type: FileSystemEvent.delete,
      ),
      isTrue,
    );
    expect(
      linuxVideoNodeCatalogChange(
        path: '/dev/null',
        type: FileSystemEvent.create,
      ),
      isFalse,
    );
  });

  test('native status failed is NativeGraphStart.failed', () async {
    const methods = MethodChannel('flutter_ai_communications/methods');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'startCameraNative') {
        return {'status': 'failed'};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(methods, null));
    final backend = MethodChannelCameraBackend(methods: methods);
    expect(
      await backend.start(cameraId: '/dev/video0'),
      NativeGraphStart.failed,
    );
    expect(backend.lastSurface, isNull);
  });

  test('Mute-video keeps the surface; Camera-off stops hardware', () async {
    final camera = _RecordingCamera()..cameras = [usb];
    final adapter = adapterFor(camera);
    await adapter.startCameraNative(cameraId: '/dev/video0');
    await adapter.setMuteVideoNative(true);
    expect(camera.muted, isTrue);
    expect(adapter.lastVideoSurface, isNotNull);
    await adapter.setCameraEnabledNative(false);
    expect(camera.enabled, isFalse);
    expect(adapter.lastVideoSurface, isNotNull);
  });

  test('selectCamera is ephemeral and uses the requested id', () async {
    final camera = _RecordingCamera()..cameras = [usb, integrated];
    final adapter = adapterFor(camera);
    await adapter.startCameraNative(cameraId: '/dev/video2');
    await adapter.selectCameraNative('/dev/video0');
    expect(camera.selectedId, '/dev/video0');
  });

  test('blur is selectable mid-preview without restarting capture', () async {
    final camera = _RecordingCamera()..cameras = [usb];
    final adapter = adapterFor(camera);
    await adapter.startCameraNative(cameraId: '/dev/video0');
    expect(
      await adapter.setVideoProcessorNative(
        const BlurVideoProcessor(intensity: 50),
      ),
      NativeProcessorResult.ready,
    );
    expect(camera.startCalls, 1);
    expect(camera.appliedProcessor, const BlurVideoProcessor(intensity: 50));
    expect(adapter.lastVideoSurface, isNotNull);
  });

  test('invalid still keeps the previous processor', () async {
    final camera = _RecordingCamera()..cameras = [usb];
    final adapter = adapterFor(camera);
    await adapter.startCameraNative(cameraId: '/dev/video0');
    await adapter.setVideoProcessorNative(
      const BlurVideoProcessor(intensity: 50),
    );
    expect(
      await adapter.setVideoProcessorNative(const ReplaceVideoProcessor()),
      NativeProcessorResult.invalid,
    );
    expect(camera.appliedProcessor, const BlurVideoProcessor(intensity: 50));
  });

  test(
    'unavailable segmentation is a typed result, not a start failure',
    () async {
      final camera = _RecordingCamera()
        ..cameras = [usb]
        ..processorResult = NativeProcessorResult.unavailable;
      final adapter = adapterFor(camera);
      await adapter.startCameraNative(cameraId: '/dev/video0');
      expect(
        await adapter.setVideoProcessorNative(
          const BlurVideoProcessor(intensity: 100),
        ),
        NativeProcessorResult.unavailable,
      );
      expect(camera.appliedProcessor, isNull);
      expect(adapter.lastVideoSurface, isNotNull);
    },
  );

  test(
    'setVideoProcessorNative maps channel ready invalid and unavailable',
    () async {
      const methods = MethodChannel('flutter_ai_communications/methods');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(methods, (call) async {
        if (call.method == 'setVideoProcessorNative') {
          expect(call.arguments, {'kind': 'blur', 'intensity': 50});
          return 'ready';
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(methods, null));
      final backend = MethodChannelCameraBackend(methods: methods);
      expect(
        await backend.setVideoProcessor(
          const BlurVideoProcessor(intensity: 50),
        ),
        NativeProcessorResult.ready,
      );
    },
  );

  test(
    'runtime processor unavailable EventChannel maps to the camera stream',
    () async {
      const methods = MethodChannel('flutter_ai_communications/methods');
      const events = EventChannel('flutter_ai_communications/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      late MockStreamHandlerEventSink sink;
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            sink = events;
          },
        ),
      );
      addTearDown(() => messenger.setMockStreamHandler(events, null));
      final backend = MethodChannelCameraBackend(
        methods: methods,
        events: events,
      );
      final seen = <Object?>[];
      final sub = backend.processorUnavailable.listen(seen.add);
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);
      sink.success({'type': 'processor', 'payload': 'unavailable'});
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1));
    },
  );

  test(
    'runtime processor unavailable from the camera backend reaches the adapter',
    () async {
      final camera = _RecordingCamera()..cameras = [usb];
      final adapter = adapterFor(camera);
      final seen = <Object?>[];
      final sub = adapter.processorUnavailable.listen(seen.add);
      addTearDown(sub.cancel);
      camera.emitProcessorUnavailable();
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1));
    },
  );

  test('apply-time unavailable does not emit processorUnavailable', () async {
    final camera = _RecordingCamera()
      ..cameras = [usb]
      ..processorResult = NativeProcessorResult.unavailable;
    final adapter = adapterFor(camera);
    final seen = <Object?>[];
    final sub = adapter.processorUnavailable.listen(seen.add);
    addTearDown(sub.cancel);
    await adapter.startCameraNative(cameraId: '/dev/video0');
    expect(
      await adapter.setVideoProcessorNative(
        const BlurVideoProcessor(intensity: 100),
      ),
      NativeProcessorResult.unavailable,
    );
    await Future<void>.delayed(Duration.zero);
    expect(seen, isEmpty);
  });
}

final class _RecordingCamera implements CameraBackend {
  List<CameraEndpoint> cameras = const [];
  CameraPermission permission = CameraPermission.granted;
  NativeProcessorResult processorResult = NativeProcessorResult.ready;
  var startCalls = 0;
  var enabled = true;
  var muted = false;
  String? selectedId;
  VideoProcessor? appliedProcessor;
  @override
  VideoSurface? lastSurface;
  @override
  VideoFormat? lastFormat;
  @override
  int frameCount = 0;
  @override
  int liveFrames = 0;

  @override
  Future<List<CameraEndpoint>> enumerate() async => cameras;

  @override
  Stream<List<CameraEndpoint>> get catalog async* {
    yield await enumerate();
  }

  @override
  Future<CameraPermission> requestPermission() async => permission;

  @override
  Future<NativeGraphStart> start({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
    startCalls++;
    final resolved =
        cameras.where((camera) => camera.id == cameraId).firstOrNull ??
        cameras.firstOrNull;
    if (resolved == null) {
      lastSurface = null;
      lastFormat = null;
      return NativeGraphStart.unavailable;
    }
    selectedId = resolved.id;
    this.enabled = enabled;
    this.muted = muted;
    const negotiator = VideoFormatNegotiator();
    lastFormat = negotiator.nearest(
      videoFormat ?? VideoFormat.defaultFormat,
      resolved.modes.isEmpty
          ? const [VideoFormat.defaultFormat]
          : resolved.modes,
    );
    lastSurface = const VideoSurface(handle: 1);
    return NativeGraphStart.started;
  }

  @override
  Future<void> stop() async {
    lastSurface = null;
    lastFormat = null;
  }

  @override
  Future<void> select(String cameraId) async {
    selectedId = cameraId;
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    this.enabled = enabled;
  }

  @override
  Future<void> setMuted(bool muted) async {
    this.muted = muted;
  }

  final _processorUnavailableOut = StreamController<void>.broadcast();

  void emitProcessorUnavailable() => _processorUnavailableOut.add(null);

  @override
  Stream<void> get processorUnavailable => _processorUnavailableOut.stream;

  @override
  Future<NativeProcessorResult> setVideoProcessor(
    VideoProcessor processor,
  ) async {
    if (processor is ReplaceVideoProcessor &&
        (processor.bytes == null || processor.bytes!.isEmpty) &&
        (processor.asset == null || processor.asset!.isEmpty)) {
      return NativeProcessorResult.invalid;
    }
    if (processor is BlurVideoProcessor && !processor.isValid) {
      return NativeProcessorResult.invalid;
    }
    if (processorResult != NativeProcessorResult.ready) {
      return processorResult;
    }
    appliedProcessor = processor;
    return NativeProcessorResult.ready;
  }

  @override
  Future<void> pollStats() async {}

  @override
  Future<StillFrame?> captureStill() async => null;

  @override
  Future<NativeGraphStart> startInjected({
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async => NativeGraphStart.unavailable;

  @override
  Future<bool> pushInjectedFrame(Uint8List rgba, int width, int height) async =>
      false;
}
