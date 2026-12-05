import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the default capture source is the adapter native capture', () async {
    final platform = _Platform();
    final source = platform.captureSource;

    expect(source, isA<OsCaptureSource>());
    expect(source.framesAreNative, isTrue);

    final frames = <Uint8List>[];
    final sub = source.frames(AudioFormat.pcm16le24k).listen(frames.add);
    platform.controller.add(Uint8List.fromList([1, 2, 3, 4]));
    await Future<void>.delayed(Duration.zero);

    expect(frames.single, [1, 2, 3, 4]);
    await sub.cancel();
  });

  test('an adapter can override the capture source', () {
    final source = _Source();
    final platform = _Platform(source: source);

    expect(platform.captureSource, same(source));
    expect(platform.endpointOverride, isNull);
  });
}

final class _Source implements CaptureSource {
  @override
  bool get framesAreNative => false;

  @override
  Stream<Uint8List> frames(AudioFormat edge) => const Stream.empty();
}

final class _Platform extends FlutterAiCommunicationsPlatform {
  _Platform({this.source});

  final CaptureSource? source;
  final controller = StreamController<Uint8List>.broadcast();

  @override
  String get platformName => 'capture-source-test';

  @override
  CaptureSource get captureSource => source ?? super.captureSource;

  @override
  Stream<Uint8List> get nativeCapture => controller.stream;
}
