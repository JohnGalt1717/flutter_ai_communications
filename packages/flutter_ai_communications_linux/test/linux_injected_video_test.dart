import 'package:flutter/services.dart';
import 'package:flutter_ai_communications_linux/flutter_ai_communications_linux.dart';
import 'package:flutter_ai_communications_linux/src/camera_channel.dart';
import 'package:flutter_ai_communications_linux/src/screen_channel.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

/// The injected video seam of the Linux adapter (ADR-0035): a debug build of
/// the native graph only. The native side is a mocked channel here; nothing
/// opens a camera or captures a display.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('flutter_ai_communications/methods');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late Object? Function(MethodCall call) answer;

  setUp(() {
    calls = [];
    answer = (call) => null;
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return answer(call);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(methods, null));

  const format = VideoFormat(width: 4, height: 2, frameRate: 10);

  test('a debug build offers both injected paths', () {
    final adapter = FlutterAiCommunicationsLinux(
      camera: MethodChannelCameraBackend(),
      screen: MethodChannelScreenBackend(),
    );

    expect(adapter.injectedVideoKinds, {
      InjectedVideoKind.camera,
      InjectedVideoKind.screen,
    });
  });

  test(
    'the camera path starts through its own native call, no device call',
    () async {
      answer = (call) => {
        'status': 'started',
        'textureId': 7,
        'width': 4,
        'height': 2,
        'frameRate': 10,
      };
      final adapter = FlutterAiCommunicationsLinux(
        camera: MethodChannelCameraBackend(),
        screen: MethodChannelScreenBackend(),
      );

      final started = await adapter.startInjectedVideoNative(
        InjectedVideoKind.camera,
        format: format,
        muted: true,
      );

      expect(started, NativeGraphStart.started);
      expect(calls.map((c) => c.method), ['startInjectedCameraNative']);
      expect(calls.single.arguments, {
        'width': 4,
        'height': 2,
        'frameRate': 10,
        'enabled': true,
        'muted': true,
      });
      expect(
        adapter.lastVideoSurface,
        const VideoSurface(handle: 7, width: 4, height: 2),
      );
      expect(adapter.lastNativeVideoFormat, format);
    },
  );

  test(
    'the screen path starts through its own native call, no permission',
    () async {
      answer = (call) => {
        'status': 'started',
        'textureId': 9,
        'width': 4,
        'height': 2,
        'frameRate': 10,
      };
      final adapter = FlutterAiCommunicationsLinux(
        camera: MethodChannelCameraBackend(),
        screen: MethodChannelScreenBackend(),
      );

      final started = await adapter.startInjectedVideoNative(
        InjectedVideoKind.screen,
        format: format,
      );

      expect(started, NativeGraphStart.started);
      expect(calls.map((c) => c.method), ['startInjectedScreenNative']);
      expect(adapter.lastScreenSurface?.handle, 9);
      expect(adapter.lastScreenNativeFormat, format);
    },
  );

  test(
    'a native graph without the path is unavailable, with a value',
    () async {
      answer = (call) => throw MissingPluginException();
      final adapter = FlutterAiCommunicationsLinux(
        camera: MethodChannelCameraBackend(),
        screen: MethodChannelScreenBackend(),
      );

      for (final kind in InjectedVideoKind.values) {
        expect(
          await adapter.startInjectedVideoNative(kind, format: format),
          NativeGraphStart.unavailable,
        );
        expect(
          await adapter.pushInjectedVideoFrameNative(
            kind,
            rgba: Uint8List(32),
            width: 4,
            height: 2,
          ),
          isFalse,
        );
      }
      expect(adapter.lastVideoSurface, isNull);
      expect(adapter.lastScreenSurface, isNull);
    },
  );

  test('a refused native start is unavailable', () async {
    answer = (call) => {'status': 'unavailable'};
    final adapter = FlutterAiCommunicationsLinux(
      camera: MethodChannelCameraBackend(),
      screen: MethodChannelScreenBackend(),
    );

    expect(
      await adapter.startInjectedVideoNative(
        InjectedVideoKind.camera,
        format: format,
      ),
      NativeGraphStart.unavailable,
    );
    expect(
      await adapter.startInjectedVideoNative(
        InjectedVideoKind.screen,
        format: format,
      ),
      NativeGraphStart.unavailable,
    );
  });

  test('a frame goes through one native call that names its path', () async {
    answer = (call) => true;
    final adapter = FlutterAiCommunicationsLinux(
      camera: MethodChannelCameraBackend(),
      screen: MethodChannelScreenBackend(),
    );
    final rgba = Uint8List(4 * 2 * 4);

    final camera = await adapter.pushInjectedVideoFrameNative(
      InjectedVideoKind.camera,
      rgba: rgba,
      width: 4,
      height: 2,
    );
    final screen = await adapter.pushInjectedVideoFrameNative(
      InjectedVideoKind.screen,
      rgba: rgba,
      width: 4,
      height: 2,
    );

    expect(camera, isTrue);
    expect(screen, isTrue);
    expect(calls.map((c) => c.method), [
      'pushInjectedFrameNative',
      'pushInjectedFrameNative',
    ]);
    expect(calls.map((c) => (c.arguments as Map)['kind']), [
      'camera',
      'screen',
    ]);
  });

  test('the injected path never calls a device method', () async {
    answer = (call) => call.method == 'pushInjectedFrameNative'
        ? true
        : {'status': 'started', 'textureId': 1, 'width': 4, 'height': 2};
    final adapter = FlutterAiCommunicationsLinux(
      camera: MethodChannelCameraBackend(),
      screen: MethodChannelScreenBackend(),
    );

    await adapter.startInjectedVideoNative(
      InjectedVideoKind.camera,
      format: format,
    );
    await adapter.startInjectedVideoNative(
      InjectedVideoKind.screen,
      format: format,
    );
    await adapter.pushInjectedVideoFrameNative(
      InjectedVideoKind.camera,
      rgba: Uint8List(32),
      width: 4,
      height: 2,
    );

    const device = {
      'enumerateCameras',
      'requestCameraPermission',
      'startCameraNative',
      'enumerateScreenSources',
      'requestScreenPermission',
      'beginScreenPickNative',
      'startScreenShareNative',
      'indicateScreenSourceNative',
    };
    expect(calls.where((c) => device.contains(c.method)), isEmpty);
  });
}
