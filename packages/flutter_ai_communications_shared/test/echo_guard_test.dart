import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:test/test.dart';

void main() {
  group('EchoPath.fromWire', () {
    test('absent is unreported', () {
      expect(EchoPath.fromWire(null), EchoPath.unreported);
    });

    test('cancelled and open map to their paths', () {
      expect(EchoPath.fromWire('cancelled'), EchoPath.cancelled);
      expect(EchoPath.fromWire('open'), EchoPath.open);
    });

    test('any other name is a contract break', () {
      expect(() => EchoPath.fromWire('half'), throwsFormatException);
      expect(() => EchoPath.fromWire(1), throwsFormatException);
    });
  });

  group('Render gate', () {
    late DateTime now;
    late EchoGuard guard;

    setUp(() {
      now = DateTime.utc(2026, 12, 1, 12);
      guard = EchoGuard(clock: () => now)..path = EchoPath.open;
    });

    void advance(Duration by) => now = now.add(by);

    test('is idle before anything renders', () {
      expect(guard.isGating(Duration.zero), isFalse);
    });

    test('gates while the playback queue is not empty', () {
      guard.markRendering();
      expect(guard.isGating(const Duration(seconds: 3)), isTrue);
      advance(const Duration(seconds: 2));
      expect(guard.isGating(const Duration(seconds: 1)), isTrue);
    });

    test('keeps gating for the tail after the queue drains, then opens', () {
      expect(guard.isGating(const Duration(milliseconds: 100)), isTrue);
      advance(const Duration(milliseconds: 100));
      expect(guard.isGating(Duration.zero), isTrue);
      advance(EchoGuard.defaultTail - const Duration(milliseconds: 100 + 1));
      expect(guard.isGating(Duration.zero), isTrue);
      advance(const Duration(milliseconds: 1));
      expect(guard.isGating(Duration.zero), isFalse);
    });

    test('a flush stamps the tail even with an empty queue', () {
      guard.markRendering();
      advance(const Duration(milliseconds: 499));
      expect(guard.isGating(Duration.zero), isTrue);
      advance(const Duration(milliseconds: 1));
      expect(guard.isGating(Duration.zero), isFalse);
    });

    test('the tail is configurable', () {
      final short = EchoGuard(
        tail: const Duration(milliseconds: 100),
        clock: () => now,
      )..path = EchoPath.open;
      short.markRendering();
      advance(const Duration(milliseconds: 99));
      expect(short.isGating(Duration.zero), isTrue);
      advance(const Duration(milliseconds: 1));
      expect(short.isGating(Duration.zero), isFalse);
    });

    test('never gates a cancelled path', () {
      guard
        ..path = EchoPath.cancelled
        ..markRendering();
      expect(guard.isGating(const Duration(seconds: 5)), isFalse);
      expect(guard.isActive, isFalse);
    });

    test('never gates an unreported path', () {
      guard
        ..path = EchoPath.unreported
        ..markRendering();
      expect(guard.isGating(const Duration(seconds: 5)), isFalse);
      expect(guard.isActive, isFalse);
    });

    test('never gates when Noise cancelling is off', () {
      final off = EchoGuard(enabled: false, clock: () => now)
        ..path = EchoPath.open
        ..markRendering();
      expect(off.isGating(const Duration(seconds: 5)), isFalse);
      expect(off.isActive, isFalse);
    });
  });

  group('local Barge-in', () {
    test('is allowed only when the Echo path is not open', () {
      final guard = EchoGuard();
      expect(guard.allowsLocalBargeIn, isTrue);
      guard.path = EchoPath.cancelled;
      expect(guard.allowsLocalBargeIn, isTrue);
      guard.path = EchoPath.open;
      expect(guard.allowsLocalBargeIn, isFalse);
    });

    test('stays allowed on an open path when Noise cancelling is off', () {
      final guard = EchoGuard(enabled: false)..path = EchoPath.open;
      expect(guard.allowsLocalBargeIn, isTrue);
    });
  });

  group('open-air Baseline', () {
    const classifier = AcousticClassifier();
    const usbMic = Endpoint(
      id: 'brio-in',
      name: 'Logitech BRIO',
      routeClass: RouteClass.wired,
      isCapture: true,
    );
    const airPodsPro = Endpoint(
      id: 'airpods-in',
      name: 'AirPods Pro',
      routeClass: RouteClass.bluetooth,
      isCapture: true,
    );

    test('a USB mic is a headset step 4 without the open path', () {
      expect(classifier.classify(usbMic).baselineStep, 4);
    });

    test('an open path raises the Baseline to the open-air step', () {
      expect(
        classifier.classify(usbMic, openEchoPath: true).baselineStep,
        BaselinePolicy.openEchoStep,
      );
      expect(BaselinePolicy.openEchoStep, 6);
    });

    test('an open path raises hardware-NC headsets too', () {
      expect(classifier.classify(airPodsPro).baselineStep, 3);
      expect(
        classifier.classify(airPodsPro, openEchoPath: true).baselineStep,
        6,
      );
    });

    test('an open path never lowers a higher family Baseline', () {
      const handset = Endpoint(
        id: 'handset-in',
        name: 'Handset',
        routeClass: RouteClass.handset,
        isCapture: true,
      );
      expect(classifier.classify(handset).baselineStep, 8);
      expect(classifier.classify(handset, openEchoPath: true).baselineStep, 8);
    });

    test('the open-air step is a higher floor than the headset Baseline', () {
      expect(
        BaselinePolicy.rmsForStep(BaselinePolicy.openEchoStep),
        greaterThan(BaselinePolicy.rmsForStep(4)),
      );
    });
  });

  group('NativeFormatReport', () {
    test('echo path survives withEdges', () {
      const report = NativeFormatReport(echoPath: EchoPath.open);
      final adopted = report.withEdges(
        capture: AudioFormat.pcm16le24k,
        playback: AudioFormat.pcm16le24k,
      );
      expect(adopted.echoPath, EchoPath.open);
    });

    test('echo path defaults to unreported', () {
      expect(const NativeFormatReport().echoPath, EchoPath.unreported);
    });
  });
}
