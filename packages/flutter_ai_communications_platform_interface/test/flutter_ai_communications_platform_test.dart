import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(FlutterAiCommunicationsPlatform.debugReset);
  tearDown(FlutterAiCommunicationsPlatform.debugReset);

  test('instance throws until a platform adapter registers', () {
    expect(
      () => FlutterAiCommunicationsPlatform.instance,
      throwsA(isA<StateError>()),
    );
  });

  test('a registered adapter is the instance', () {
    FlutterAiCommunicationsPlatform.instance = _FakePlatform();
    expect(FlutterAiCommunicationsPlatform.instance.platformName, 'fake');
  });

  group('the injected video seam (ADR-0035) is inert by default', () {
    test(
      'an adapter offers no injected path, starts none, takes no frame',
      () async {
        final platform = _FakePlatform();

        expect(platform.injectedVideoKinds, isEmpty);
        for (final kind in InjectedVideoKind.values) {
          expect(
            await platform.startInjectedVideoNative(
              kind,
              format: VideoFormat.defaultFormat,
            ),
            NativeGraphStart.unavailable,
          );
          expect(
            await platform.pushInjectedVideoFrameNative(
              kind,
              rgba: Uint8List(4),
              width: 1,
              height: 1,
            ),
            isFalse,
          );
        }
      },
    );

    test('a screen start asks the same permission as before', () async {
      final platform = _FakePlatform();

      expect(
        await platform.requestScreenPermissionFor('display-0'),
        ScreenPermission.denied,
      );
    });
  });
}

final class _FakePlatform extends FlutterAiCommunicationsPlatform {
  @override
  String get platformName => 'fake';
}
