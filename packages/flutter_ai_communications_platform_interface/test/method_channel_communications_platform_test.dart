import 'package:flutter/services.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methods = MethodChannel('flutter_ai_communications/methods');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late MethodChannelCommunicationsPlatform platform;
  final calls = <MethodCall>[];

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    calls.clear();
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return switch (call.method) {
        'enumerateEndpoints' => [
          {
            'id': 'handset-in',
            'name': 'Handset',
            'routeClass': 'handset',
            'isCapture': true,
            'pairId': 'handset',
          },
          {
            'id': 'speaker-out',
            'name': 'Speakerphone',
            'routeClass': 'speakerphone',
            'isCapture': false,
            'pairId': 'speakerphone',
            'osDefault': true,
          },
          {
            'id': 'bt-in',
            'name': 'BT-Audio',
            'routeClass': 'bluetooth',
            'isCapture': true,
            'pairId': 'bt',
            'identityHints': ['Tesla Model Y'],
            'capabilities': {
              'formFactor': 'car',
              'aec': false,
              'ns': false,
              'agc': false,
              'carConnected': false,
            },
          },
          {
            'id': 'usb-in',
            'name': 'USB Mic',
            'routeClass': 'wired',
            'isCapture': 1,
            'pairId': 'usb',
            'osDefault': 1,
          },
        ],
        'requestMicrophonePermission' => 'denied',
        'startNative' => 'started',
        _ => null,
      };
    });
    platform = MethodChannelCommunicationsPlatform(platformName: 'ios');
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(methods, null);
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  test('catalog includes handset and speakerphone from native maps', () async {
    final catalog = await platform.enumerateEndpoints();
    expect(catalog.any((e) => e.routeClass == RouteClass.handset), isTrue);
    expect(catalog.any((e) => e.routeClass == RouteClass.speakerphone), isTrue);
    expect(catalog.firstWhere((e) => e.id == 'speaker-out').osDefault, isTrue);
    expect(catalog.firstWhere((e) => e.id == 'handset-in').osDefault, isFalse);
    expect(catalog.firstWhere((e) => e.id == 'usb-in').osDefault, isTrue);
    expect(catalog.firstWhere((e) => e.id == 'usb-in').isCapture, isTrue);
  });

  test(
    'catalog forwards Bluetooth identityHints and car form factor',
    () async {
      final catalog = await platform.enumerateEndpoints();
      final tesla = catalog.firstWhere((e) => e.id == 'bt-in');
      expect(tesla.identityHints, ['Tesla Model Y']);
      expect(tesla.capabilities.formFactor, EndpointFormFactor.car);
    },
  );

  test('denied permission is a value, not an exception', () async {
    expect(
      await platform.requestMicrophonePermission(),
      MicrophonePermission.denied,
    );
  });

  test(
    'startNative and selectEndpoints keep the same capture stream',
    () async {
      final capture = platform.nativeCapture;
      expect(
        await platform.startNative(captureId: 'handset-in'),
        NativeGraphStart.started,
      );
      await platform.selectEndpoints(
        captureId: 'handset-in',
        renderId: 'speaker-out',
      );
      expect(identical(platform.nativeCapture, capture), isTrue);
      expect(calls.any((c) => c.method == 'startNative'), isTrue);
      expect(calls.any((c) => c.method == 'selectEndpoints'), isTrue);
    },
  );

  test('openIsolationSettings is forwarded', () async {
    await platform.openIsolationSettings();
    expect(calls.any((c) => c.method == 'openIsolationSettings'), isTrue);
  });

  test(
    'beginCatalogObservation and endCatalogObservation are forwarded',
    () async {
      await platform.beginCatalogObservation();
      await platform.endCatalogObservation();
      expect(calls.any((c) => c.method == 'beginCatalogObservation'), isTrue);
      expect(calls.any((c) => c.method == 'endCatalogObservation'), isTrue);
    },
  );

  test('startNative forwards noiseCancelling', () async {
    await platform.startNative(noiseCancelling: false);
    final call = calls.singleWhere((c) => c.method == 'startNative');
    expect((call.arguments as Map)['noiseCancelling'], isFalse);
  });

  test(
    'startNative keeps a 24 kHz Native Format when the edge is 16 kHz',
    () async {
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call);
        if (call.method == 'startNative') {
          return {
            'status': 'started',
            'nativeCaptureFormat': {
              'encoding': 'pcm16le',
              'sampleRate': 24000.0,
              'channels': 1.0,
            },
            'nativePlaybackFormat': {
              'encoding': 'pcm16le',
              'sampleRate': 24000.0,
              'channels': 1.0,
            },
          };
        }
        return null;
      });
      const edge16k = AudioFormat.pcm16le(sampleRate: 16000);
      expect(
        await platform.startNative(
          captureFormat: edge16k,
          playbackFormat: edge16k,
        ),
        NativeGraphStart.started,
      );
      expect(platform.lastNativeFormats.capture, AudioFormat.pcm16le24k);
      expect(platform.lastNativeFormats.playback, AudioFormat.pcm16le24k);
    },
  );

  test(
    'startNative map reports Native Formats, not the requested edge',
    () async {
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call);
        if (call.method == 'startNative') {
          return {
            'status': 'started',
            'nativeCaptureFormat': {
              'encoding': 'pcm16le',
              'sampleRate': 48000,
              'channels': 1,
            },
            'nativePlaybackFormat': {
              'encoding': 'pcm16le',
              'sampleRate': 44100,
              'channels': 1,
            },
          };
        }
        return null;
      });
      expect(
        await platform.startNative(
          captureFormat: AudioFormat.pcm16le24k,
          playbackFormat: AudioFormat.pcm16le24k,
        ),
        NativeGraphStart.started,
      );
      expect(
        platform.lastNativeFormats.capture,
        const AudioFormat.pcm16le(sampleRate: 48000),
      );
      expect(
        platform.lastNativeFormats.playback,
        const AudioFormat.pcm16le(sampleRate: 44100),
      );
    },
  );

  test('startNative map reports structured Format failures', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'startNative') {
        return {
          'status': 'started',
          'captureFormat': {
            'encoding': 'pcm16le',
            'sampleRate': 48000,
            'channels': 1,
          },
          'playbackFormat': {
            'encoding': 'pcm16le',
            'sampleRate': 48000,
            'channels': 1,
          },
          'formatFailures': [
            {
              'encoding': 'pcm16le',
              'sampleRate': 24000,
              'channels': 1,
              'reason': 'unsupported',
            },
          ],
        };
      }
      return null;
    });
    expect(await platform.startNative(), NativeGraphStart.started);
    expect(platform.lastNativeFormats.failures, [
      const FormatCandidateFailure(
        format: AudioFormat.pcm16le24k,
        reason: 'unsupported',
      ),
    ]);
  });

  test('startNative map reports the Echo path the graph has', () async {
    for (final (wire, expected) in [
      ('cancelled', EchoPath.cancelled),
      ('open', EchoPath.open),
    ]) {
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call);
        return call.method == 'startNative'
            ? {'status': 'started', 'echoPath': wire}
            : null;
      });
      expect(await platform.startNative(), NativeGraphStart.started);
      expect(platform.lastNativeFormats.echoPath, expected);
    }
  });

  test('startNative map without an Echo path is unreported', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return call.method == 'startNative' ? {'status': 'started'} : null;
    });
    expect(await platform.startNative(), NativeGraphStart.started);
    expect(platform.lastNativeFormats.echoPath, EchoPath.unreported);
  });

  test('startNative map with an unknown Echo path is refused', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return call.method == 'startNative'
          ? {'status': 'started', 'echoPath': 'half'}
          : null;
    });
    await expectLater(platform.startNative(), throwsFormatException);
  });

  test('selectEndpoints map re-adopts the Echo path', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return call.method == 'selectEndpoints'
          ? {'status': 'started', 'echoPath': 'open'}
          : null;
    });
    await platform.selectEndpoints(captureId: 'brio-in', renderId: 'usb-out');
    expect(platform.lastNativeFormats.echoPath, EchoPath.open);
  });

  test('selectEndpoints map re-adopts Native Formats', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'selectEndpoints') {
        return {
          'status': 'started',
          'nativeCaptureFormat': {
            'encoding': 'pcm16le',
            'sampleRate': 16000,
            'channels': 1,
          },
          'nativePlaybackFormat': {
            'encoding': 'pcm16le',
            'sampleRate': 48000,
            'channels': 1,
          },
        };
      }
      return null;
    });
    await platform.selectEndpoints(captureId: 'usb-in', renderId: 'usb-out');
    expect(
      platform.lastNativeFormats.capture,
      const AudioFormat.pcm16le(sampleRate: 16000),
    );
    expect(
      platform.lastNativeFormats.playback,
      const AudioFormat.pcm16le(sampleRate: 48000),
    );
  });

  test('selectEndpoints failed string surfaces as route_failed', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'selectEndpoints') {
        return 'failed';
      }
      return null;
    });
    expect(
      () => platform.selectEndpoints(
        captureId: 'missing-in',
        renderId: 'missing-out',
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'route_failed'),
      ),
    );
  });

  test(
    'selectEndpoints PlatformException route_failed is not swallowed',
    () async {
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call);
        if (call.method == 'selectEndpoints') {
          throw PlatformException(
            code: 'route_failed',
            message: 'post-start bind failed',
          );
        }
        return null;
      });
      expect(
        () => platform.selectEndpoints(
          captureId: 'missing-in',
          renderId: 'missing-out',
        ),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'route_failed',
          ),
        ),
      );
    },
  );

  test('isolation payload required maps to IsolationState.required', () async {
    await platform.dispose();
    const events = EventChannel('flutter_ai_communications/events');
    late MockStreamHandlerEventSink sink;
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (args, eventSink) {
          sink = eventSink;
        },
      ),
    );
    platform = MethodChannelCommunicationsPlatform(platformName: 'ios');
    final seen = <IsolationEvent>[];
    final sub = platform.isolation.listen(seen.add);
    sink.success({'type': 'isolation', 'payload': 'required'});
    await Future<void>.delayed(Duration.zero);
    expect(seen.single.state, IsolationState.required);
    expect(platform.lastIsolation.state, IsolationState.required);
    await sub.cancel();
    messenger.setMockStreamHandler(events, null);
  });

  test('EventChannel listen waits for the first native call', () async {
    await platform.dispose();
    var listenCount = 0;
    const events = EventChannel('flutter_ai_communications/events');
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (args, eventSink) {
          listenCount++;
        },
      ),
    );
    platform = MethodChannelCommunicationsPlatform(platformName: 'android');
    expect(listenCount, 0);
    await platform.enumerateEndpoints();
    expect(listenCount, 1);
    messenger.setMockStreamHandler(events, null);
  });

  test('setVideoProcessorNative maps ready invalid and unavailable', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'setVideoProcessorNative') {
        return 'ready';
      }
      return null;
    });
    expect(
      await platform.setVideoProcessorNative(
        const BlurVideoProcessor(intensity: 50),
      ),
      NativeProcessorResult.ready,
    );
    expect(calls.last.method, 'setVideoProcessorNative');
    expect(calls.last.arguments, {'kind': 'blur', 'intensity': 50});

    messenger.setMockMethodCallHandler(methods, (call) async {
      return 'invalid';
    });
    expect(
      await platform.setVideoProcessorNative(const ReplaceVideoProcessor()),
      NativeProcessorResult.invalid,
    );

    messenger.setMockMethodCallHandler(methods, (call) async {
      return 'unavailable';
    });
    expect(
      await platform.setVideoProcessorNative(
        const BlurVideoProcessor(intensity: 100),
      ),
      NativeProcessorResult.unavailable,
    );
  });

  test('startCameraNative maps failed separately from unavailable', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'startCameraNative') {
        return {'status': 'failed'};
      }
      return null;
    });
    expect(
      await platform.startCameraNative(cameraId: 'cam'),
      NativeGraphStart.failed,
    );
    expect(platform.lastVideoSurface, isNull);

    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'startCameraNative') {
        return {'status': 'unavailable'};
      }
      return null;
    });
    expect(
      await platform.startCameraNative(cameraId: 'cam'),
      NativeGraphStart.unavailable,
    );
  });

  test('route events update last Observed Pair', () async {
    await platform.dispose();
    const events = EventChannel('flutter_ai_communications/events');
    late MockStreamHandlerEventSink sink;
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (args, eventSink) {
          sink = eventSink;
        },
      ),
    );
    platform = MethodChannelCommunicationsPlatform(platformName: 'ios');
    final seen = <OsRouteChange>[];
    final sub = platform.osRouteChanges.listen(seen.add);
    sink.success({
      'type': 'route',
      'payload': {
        'captureId': 'airpods-in',
        'renderId': 'airpods-out',
        'generation': 2,
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(seen.single.captureId, 'airpods-in');
    expect(seen.single.renderId, 'airpods-out');
    expect(seen.single.generation, 2);
    expect(platform.lastObservedRoute.captureId, 'airpods-in');
    expect(platform.lastObservedRoute.renderId, 'airpods-out');
    await sub.cancel();
    messenger.setMockStreamHandler(events, null);
  });

  test('cameraFormat updates last Video surface size', () async {
    await platform.dispose();
    const events = EventChannel('flutter_ai_communications/events');
    late MockStreamHandlerEventSink sink;
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (args, eventSink) {
          sink = eventSink;
        },
      ),
    );
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'startCameraNative') {
        return {
          'status': 'started',
          'textureId': 7,
          'width': 720,
          'height': 1280,
          'frameRate': 30,
        };
      }
      return null;
    });
    platform = MethodChannelCommunicationsPlatform(platformName: 'android');
    await platform.startCameraNative(cameraId: 'front');
    expect(platform.lastVideoSurface?.handle, 7);
    expect(platform.lastVideoSurface?.width, 720);
    expect(platform.lastVideoSurface?.height, 1280);
    final seen = <VideoSurface?>[];
    final sub = platform.videoSurfaces.listen(seen.add);
    sink.success({
      'type': 'cameraFormat',
      'payload': {'width': 1280, 'height': 720, 'quarterTurns': 0},
    });
    await Future<void>.delayed(Duration.zero);
    expect(platform.lastVideoSurface?.handle, 7);
    expect(platform.lastVideoSurface?.width, 1280);
    expect(platform.lastVideoSurface?.height, 720);
    expect(seen.single?.handle, 7);
    expect(seen.single?.width, 1280);
    expect(seen.single?.height, 720);
    await sub.cancel();
    messenger.setMockStreamHandler(events, null);
  });

  test('screenFormat updates last screen Video surface size', () async {
    await platform.dispose();
    const events = EventChannel('flutter_ai_communications/events');
    late MockStreamHandlerEventSink sink;
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (args, eventSink) {
          sink = eventSink;
        },
      ),
    );
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'startScreenShareNative') {
        return {
          'status': 'started',
          'textureId': 9,
          'width': 1280,
          'height': 720,
          'frameRate': 5,
          'kind': 'texture',
        };
      }
      return null;
    });
    platform = MethodChannelCommunicationsPlatform(platformName: 'ios');
    await platform.startScreenShareNative(sourceId: 'system-picker');
    expect(platform.lastScreenSurface?.handle, 9);
    expect(platform.lastScreenSurface?.width, 1280);
    expect(platform.lastScreenSurface?.height, 720);
    final seen = <VideoSurface?>[];
    final sub = platform.screenSurfaces.listen(seen.add);
    sink.success({
      'type': 'screenFormat',
      'payload': {'width': 886, 'height': 1920},
    });
    await Future<void>.delayed(Duration.zero);
    expect(platform.lastScreenSurface?.handle, 9);
    expect(platform.lastScreenSurface?.width, 886);
    expect(platform.lastScreenSurface?.height, 1920);
    expect(seen.single?.handle, 9);
    expect(seen.single?.width, 886);
    expect(seen.single?.height, 1920);
    await sub.cancel();
    messenger.setMockStreamHandler(events, null);
  });

  test('selectCameraNative keeps last Video surface handle', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'startCameraNative') {
        return {
          'status': 'started',
          'textureId': 7,
          'width': 720,
          'height': 1280,
          'frameRate': 30,
        };
      }
      return null;
    });
    await platform.startCameraNative(cameraId: 'front');
    await platform.selectCameraNative('back');
    expect(platform.lastVideoSurface?.handle, 7);
    expect(platform.lastVideoSurface?.width, 720);
    expect(platform.lastVideoSurface?.height, 1280);
  });

  test('enumerateScreenSources maps kinds including All-displays', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'enumerateScreenSources') {
        return [
          {
            'id': 'display-0',
            'name': 'Display 1',
            'kind': 'display',
            'width': 1920,
            'height': 1080,
            'canPreview': true,
          },
          {
            'id': 'all-displays',
            'name': 'All displays',
            'kind': 'allDisplays',
            'width': 3840,
            'height': 1080,
            'canPreview': true,
          },
          {
            'id': 'window-1',
            'name': 'Notes',
            'kind': 'window',
            'applicationName': 'TextEdit',
            'canPreview': true,
          },
          {
            'id': 'system-picker',
            'name': 'System picker',
            'kind': 'systemPicker',
            'canPreview': false,
          },
        ];
      }
      return null;
    });
    final catalog = await platform.enumerateScreenSources();
    expect(catalog.map((source) => source.kind), [
      ScreenSourceKind.display,
      ScreenSourceKind.allDisplays,
      ScreenSourceKind.window,
      ScreenSourceKind.systemPicker,
    ]);
    expect(catalog[2].name, 'TextEdit — Notes');
    expect(catalog[2].applicationName, 'TextEdit');
  });

  test(
    'cameraCatalog yields the enumerate snapshot then live updates',
    () async {
      await platform.dispose();
      const events = EventChannel('flutter_ai_communications/events');
      late MockStreamHandlerEventSink sink;
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (args, eventSink) {
            sink = eventSink;
          },
        ),
      );
      messenger.setMockMethodCallHandler(methods, (call) async {
        if (call.method == 'enumerateCameras') {
          return [
            {'id': 'front', 'name': 'Front', 'facing': 'user'},
          ];
        }
        return null;
      });
      platform = MethodChannelCommunicationsPlatform(platformName: 'android');
      final seen = <List<CameraEndpoint>>[];
      final sub = platform.cameraCatalog.listen(seen.add);
      await Future<void>.delayed(Duration.zero);
      expect(seen, isNotEmpty);
      expect(seen.first.single.id, 'front');
      sink.success({
        'type': 'cameraCatalog',
        'payload': [
          {'id': 'front', 'name': 'Front', 'facing': 'user'},
          {'id': 'usb', 'name': 'USB', 'facing': 'external'},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(seen.last.map((camera) => camera.id), ['front', 'usb']);
      await sub.cancel();
      messenger.setMockStreamHandler(events, null);
    },
  );

  test('screenSourceCatalog yields the enumerate snapshot first', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'enumerateScreenSources') {
        return [
          {
            'id': 'display-0',
            'name': 'Display 1',
            'kind': 'display',
            'canPreview': true,
          },
        ];
      }
      return null;
    });
    final seen = <List<ScreenSource>>[];
    final sub = platform.screenSourceCatalog.listen(seen.add);
    await Future<void>.delayed(Duration.zero);
    expect(seen, isNotEmpty);
    expect(seen.first.single.id, 'display-0');
    await sub.cancel();
  });

  test(
    'Production video path attach is a no-op on the method channel',
    () async {
      await platform.attachProductionVideoPathNative(token: 'video-sink-0');
      await platform.detachProductionVideoPathNative(token: 'video-sink-0');
      expect(calls, isEmpty);
    },
  );

  test('captureStillNative reads a JPEG map from the channel', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'captureStillNative') {
        return {
          'bytes': Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
          'width': 1280,
          'height': 720,
          'mime': 'image/jpeg',
        };
      }
      return null;
    });
    final still = await platform.captureStillNative();
    expect(still, isNotNull);
    expect(still!.bytes, [0xFF, 0xD8, 0xFF, 0xD9]);
    expect(still.width, 1280);
    expect(still.height, 720);
    expect(still.mime, 'image/jpeg');
  });

  test('captureScreenStillNative is null when native returns null', () async {
    messenger.setMockMethodCallHandler(methods, (call) async => null);
    expect(await platform.captureScreenStillNative(), isNull);
  });
}
