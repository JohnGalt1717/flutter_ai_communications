import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';

void main() {
  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;
  late List<String> lines;
  late Logger logger;
  late StreamSubscription<LogRecord> logSub;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    platform = FakeCommunicationsPlatform();
    FlutterAiCommunicationsPlatform.instance = platform;
    lines = [];
    logger = Logger.detached('echo-test')..level = Level.ALL;
    logSub = logger.onRecord.listen((record) => lines.add(record.message));
    manager = CommunicationsManager(platform: platform, logger: logger);
  });

  tearDown(() async {
    await manager.session?.stop();
    await logSub.cancel();
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  Future<Session> ready({
    BargeInPolicy bargeInPolicy = BargeInPolicy.local,
    bool noiseCancelling = true,
  }) async {
    final result = await manager.start(
      preference: SessionPreference(noiseCancelling: noiseCancelling),
      bargeInPolicy: bargeInPolicy,
    );
    return (result as StartReady).session;
  }

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  group('open Echo path', () {
    setUp(() => platform.nativeEchoPath = EchoPath.open);

    test('capture is silence while the Session renders', () async {
      final session = await ready(bargeInPolicy: BargeInPolicy.remoteVad);
      final frames = <Uint8List>[];
      final sub = session.capture.listen(frames.add);

      await session.play(Uint8List(48000));
      platform.feedCapture(_voice());
      await settle();

      expect(frames, hasLength(1));
      expect(frames.single.every((b) => b == 0), isTrue);
      await sub.cancel();
    });

    test('capture is silence in the tail after the queue drains', () async {
      final session = await ready(bargeInPolicy: BargeInPolicy.remoteVad);
      final frames = <Uint8List>[];
      final sub = session.capture.listen(frames.add);

      // Two samples: the queue is empty again by the next capture frame.
      await session.play(Uint8List(4));
      platform.feedCapture(_voice());
      await settle();

      expect(session.diagnostics.playbackQueued, 0);
      expect(frames.single.every((b) => b == 0), isTrue);
      await sub.cancel();
    });

    test('voice passes when nothing has rendered', () async {
      final session = await ready(bargeInPolicy: BargeInPolicy.remoteVad);
      final frames = <Uint8List>[];
      final sub = session.capture.listen(frames.add);

      final voice = _voice();
      platform.feedCapture(voice);
      await settle();

      expect(frames.single, voice);
      await sub.cancel();
    });

    test('local Barge-in is not detected', () async {
      final session = await ready();
      await session.play(Uint8List(48000));
      platform.feedCapture(_voice(hz: 80, amplitude: 800));
      await settle();
      platform.feedCapture(_voice());
      await settle();

      expect(platform.flushPlaybackCalls, 0);
      expect(session.diagnostics.playbackFlushed, 0);
      expect(platform.played, isNotEmpty);
    });

    test('the Baseline is the open-air step', () async {
      final session = await ready(bargeInPolicy: BargeInPolicy.remoteVad);
      expect(session.diagnostics.echoPath, EchoPath.open);
      expect(session.diagnostics.baselineStep, BaselinePolicy.openEchoStep);
    });

    test('Noise cancelling off leaves the Session ungated', () async {
      final session = await ready(
        bargeInPolicy: BargeInPolicy.remoteVad,
        noiseCancelling: false,
      );
      final frames = <Uint8List>[];
      final sub = session.capture.listen(frames.add);

      await session.play(Uint8List(48000));
      final voice = _voice();
      platform.feedCapture(voice);
      await settle();

      expect(frames.single, voice);
      expect(
        session.diagnostics.baselineStep,
        isNot(BaselinePolicy.openEchoStep),
      );
      await sub.cancel();
    });

    test('logs the effective echo config at start', () async {
      await ready();
      final echo = lines
          .where((line) => line.startsWith(PipelineLog.echo))
          .map(PipelineLog.parse)
          .toList();
      expect(echo, isNotEmpty);
      expect(echo.first['path'], 'open');
      expect(echo.first['gate'], 'render');
      expect(echo.first['tailMs'], '500');
      expect(echo.first['bargeIn'], 'disabled');
      expect(echo.first['captureId'], isNotNull);
      expect(echo.first['renderId'], isNotNull);
    });

    test(
      'an Endpoint apply that cancels the echo ungates the Session',
      () async {
        final session = await ready();
        expect(session.diagnostics.echoPath, EchoPath.open);

        platform.nativeEchoPath = EchoPath.cancelled;
        await session.select(captureId: 'speaker-in');
        await settle();
        expect(session.diagnostics.echoPath, EchoPath.cancelled);

        final frames = <Uint8List>[];
        final sub = session.capture.listen(frames.add);
        await session.play(Uint8List(48000));
        platform.feedCapture(_voice(hz: 80, amplitude: 800));
        await settle();
        platform.feedCapture(_voice());
        await settle();

        expect(platform.flushPlaybackCalls, 1);
        await sub.cancel();
      },
    );
  });

  group('cancelled Echo path', () {
    setUp(() => platform.nativeEchoPath = EchoPath.cancelled);

    test('voice during playback is local Barge-in', () async {
      final session = await ready();
      await session.play(Uint8List(48000));
      platform.feedCapture(_voice(hz: 80, amplitude: 800));
      await settle();
      platform.feedCapture(_voice());
      await settle();

      expect(platform.flushPlaybackCalls, 1);
      expect(
        session.diagnostics.baselineStep,
        isNot(BaselinePolicy.openEchoStep),
      );
    });

    test('logs gate none and local Barge-in', () async {
      await ready();
      final echo = lines
          .where((line) => line.startsWith(PipelineLog.echo))
          .map(PipelineLog.parse)
          .first;
      expect(echo['path'], 'cancelled');
      expect(echo['gate'], 'none');
      expect(echo['bargeIn'], 'local');
    });
  });

  group('observed Endpoint capabilities', () {
    List<Endpoint> airPods({required bool processing}) => [
      Endpoint(
        id: 'airpods-in',
        name: 'Generic BT Audio',
        routeClass: RouteClass.bluetooth,
        isCapture: true,
        pairId: 'airpods',
        capabilities: EndpointCapabilities(aec: processing, ns: processing),
      ),
      Endpoint(
        id: 'airpods-out',
        name: 'Generic BT Audio',
        routeClass: RouteClass.bluetooth,
        isCapture: false,
        pairId: 'airpods',
        capabilities: EndpointCapabilities(aec: processing, ns: processing),
      ),
    ];

    setUp(() => platform.catalog = airPods(processing: false));

    int enumerations() => platform.catalogObservationLog
        .where((entry) => entry == 'enumerateEndpoints')
        .length;

    test('the post-start catalog reaches the Session classification', () async {
      platform
        ..observesCapabilitiesAfterStart = true
        ..catalogAfterStart = airPods(processing: true);
      final session = await ready();
      final profile = session.diagnostics.acousticProfile!;
      expect(profile.family, AcousticFamily.communicationsHeadset);
      expect(profile.provenance, ProfileProvenance.nativeCapabilities);
      expect(enumerations(), 2);
    });

    test('a platform that does not observe capabilities after start '
        'is not enumerated again', () async {
      platform.catalogAfterStart = airPods(processing: true);
      await ready();
      expect(enumerations(), 1);
    });

    test('a catalog push that adds aec and ns re-classifies', () async {
      final session = await ready();
      expect(
        session.diagnostics.acousticProfile!.provenance,
        isNot(ProfileProvenance.nativeCapabilities),
      );

      platform.publishCatalog(airPods(processing: true));
      await settle();

      final profile = session.diagnostics.acousticProfile!;
      expect(profile.family, AcousticFamily.communicationsHeadset);
      expect(profile.provenance, ProfileProvenance.nativeCapabilities);
    });

    test('a capability change on the bound capture re-classifies', () async {
      final session = await ready();
      expect(
        session.diagnostics.acousticProfile!.provenance,
        isNot(ProfileProvenance.nativeCapabilities),
      );

      platform.publishCapabilitiesChanged(
        'airpods-in',
        const EndpointCapabilities(aec: true, ns: true),
      );
      await settle();

      final profile = session.diagnostics.acousticProfile!;
      expect(profile.family, AcousticFamily.communicationsHeadset);
      expect(profile.provenance, ProfileProvenance.nativeCapabilities);
    });

    test('a mic without VoiceProcessingIO stays unverified', () async {
      platform.nativeEchoPath = EchoPath.open;
      platform.catalogAfterStart = airPods(processing: false);
      final session = await ready();
      platform.publishCatalog(airPods(processing: false));
      await settle();

      expect(
        session.diagnostics.acousticProfile!.provenance,
        isNot(ProfileProvenance.nativeCapabilities),
      );
      expect(session.diagnostics.baselineStep, BaselinePolicy.openEchoStep);
    });
  });

  group('unreported Echo path', () {
    test('behaves as before: no gate, local Barge-in', () async {
      final session = await ready();
      expect(session.diagnostics.echoPath, EchoPath.unreported);
      await session.play(Uint8List(48000));
      platform.feedCapture(_voice(hz: 80, amplitude: 800));
      await settle();
      platform.feedCapture(_voice());
      await settle();

      expect(platform.flushPlaybackCalls, 1);
    });

    test(
      'capture is the input voice, unchanged, while the Session renders',
      () async {
        final session = await ready(bargeInPolicy: BargeInPolicy.remoteVad);
        expect(session.diagnostics.echoPath, EchoPath.unreported);
        final frames = <Uint8List>[];
        final sub = session.capture.listen(frames.add);

        await session.play(Uint8List(48000));
        final voice = _voice();
        platform.feedCapture(voice);
        await settle();

        expect(frames, hasLength(1));
        expect(frames.single, voice);
        await sub.cancel();
      },
    );
  });
}

Uint8List _voice({double hz = 700, int amplitude = 14000}) {
  const sampleRate = 24000;
  final count = (sampleRate * 0.05).round();
  final out = Uint8List(count * 2);
  final data = ByteData.sublistView(out);
  for (var i = 0; i < count; i++) {
    final sample = (math.sin(2 * math.pi * hz * i / sampleRate) * amplitude)
        .round()
        .clamp(-32767, 32767);
    data.setInt16(i * 2, sample, Endian.little);
  }
  return out;
}
