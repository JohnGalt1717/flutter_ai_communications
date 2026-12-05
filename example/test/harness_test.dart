import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_example/echo/fixture_pcm.dart';
import 'package:flutter_ai_communications_example/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    Session.teardownTimeout = Duration.zero;
    platform = FakeCommunicationsPlatform();
    FlutterAiCommunicationsPlatform.instance = platform;
    manager = CommunicationsManager(
      platform: platform,
      coverageSource: const AlwaysOkCoverageSource(),
    );
  });

  tearDown(() async {
    await manager.session?.stop();
    Session.teardownTimeout = const Duration(seconds: 2);
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  test(
    'Orchestration Audio manager can start, mute, pause, and see Isolation',
    () async {
      final result = await manager.start();
      expect(result, isA<StartReady>());
      final session = (result as StartReady).session;
      expect(session.lastIsolation.state, IsolationState.required);
      session.mute();
      expect(session.isMuted, isTrue);
      await session.pause();
      expect(session.isPaused, isTrue);
    },
  );

  test('Orchestration shell keys exist on SessionPage', () {
    const enter = Key('lobby-enter');
    const join = Key('lobby-join');
    const mute = Key('mute');
    const pause = Key('pause');
    expect(const ExampleApp().manager, isNull);
    expect(enter, isNot(mute));
    expect(join, isNot(enter));
    expect(pause, isNot(enter));
    expect(const Key('prove'), isNot(enter));
    expect(const Key('pipeline-log'), isNot(enter));
    expect(const Key('desired-capture'), isNot(const Key('observed-capture')));
    expect(const Key('generation'), isNot(const Key('status')));
    expect(const Key('lobby'), isNot(const Key('meeting')));
    expect(const Key('preference-editor'), isNot(enter));
    expect(const Key('pref-apply'), isNot(const Key('pref-use-current')));
    expect(const Key('pref-reset'), isNot(enter));
    expect(
      const Key('desired-capture-override'),
      isNot(const Key('preference-controlled')),
    );
  });

  testWidgets('lobby camera self-view is not inside ListView', (tester) async {
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('self-view')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byKey(const Key('self-view')),
      ),
      findsNothing,
    );
  });

  testWidgets('live lobby camera self-view stays outside ListView', (
    tester,
  ) async {
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('self-view')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byKey(const Key('self-view')),
      ),
      findsNothing,
    );
  });

  testWidgets('lobby chrome does not overflow a short viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('self-view')), findsOneWidget);
    expect(find.byKey(const Key('lobby-enter')), findsOneWidget);
  });

  testWidgets(
    'Orchestration debug keys prove Desired/Applied/Observed and logs',
    (tester) async {
      await tester.pumpWidget(ExampleApp(manager: manager));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('lobby')), findsOneWidget);
      await tester.tap(find.byKey(const Key('lobby-enter')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();

      expect(
        (find
                    .byKey(const Key('isolation'), skipOffstage: false)
                    .evaluate()
                    .single
                    .widget
                as Text)
            .data,
        contains(IsolationState.required.name),
      );

      await tester.scrollUntilVisible(
        find.byKey(const Key('desired-capture')),
        80,
      );
      expect(find.byKey(const Key('desired-capture')), findsOneWidget);
      expect(find.byKey(const Key('applied-capture')), findsOneWidget);
      expect(find.byKey(const Key('observed-capture')), findsOneWidget);
      expect(find.byKey(const Key('generation')), findsOneWidget);
      expect(find.byKey(const Key('status-code')), findsOneWidget);
      expect(find.byKey(const Key('status-recoverability')), findsOneWidget);
      expect(find.byKey(const Key('status-usability')), findsOneWidget);
      expect(find.byKey(const Key('status-attempt')), findsOneWidget);
      expect(find.byKey(const Key('status-max-attempts')), findsOneWidget);
      expect(find.byKey(const Key('pipeline-log')), findsOneWidget);
      expect(find.byKey(const Key('capture-frames')), findsOneWidget);
      expect(find.byKey(const Key('playback-progress')), findsOneWidget);
      expect(find.byKey(const Key('native-capture-format')), findsOneWidget);
      expect(find.byKey(const Key('capture-conversion-path')), findsOneWidget);
      expect(find.byKey(const Key('acoustic-profile')), findsOneWidget);
      expect(find.byKey(const Key('capture-processor')), findsOneWidget);
      expect(find.byKey(const Key('active-floor')), findsOneWidget);
      expect(
        (find
                    .byKey(const Key('capture-conversion-path'))
                    .evaluate()
                    .single
                    .widget
                as Text)
            .data,
        ConversionPath.identity.name,
      );
      expect(
        (find.byKey(const Key('desired-capture')).evaluate().single.widget
                as Text)
            .data,
        'airpods-in',
      );
      expect(
        (find.byKey(const Key('pipeline-log')).evaluate().single.widget as Text)
            .data,
        contains(PipelineLog.startRequested),
      );
      expect(
        (find.byKey(const Key('pipeline-log')).evaluate().single.widget as Text)
            .data,
        contains(PipelineLog.isolation),
      );
      expect(
        (find.byKey(const Key('playback-progress')).evaluate().single.widget
                as Text)
            .data,
        '0/0/0/0',
      );
      expect(find.byKey(const Key('lobby-join')), findsOneWidget);
      await tester.tap(find.byKey(const Key('lobby-join')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(const Key('meeting')), findsOneWidget);
      expect(find.byKey(const Key('prove')), findsOneWidget);
      await tester.scrollUntilVisible(find.byKey(const Key('direction')), 80);
      expect(
        (find.byKey(const Key('direction')).evaluate().single.widget as Text)
            .data,
        contains('meeting'),
      );

      await manager.session?.stop();
      await tester.pump(Duration.zero);
    },
  );

  testWidgets('lobby Session exposes camera keys and self-view', (
    tester,
  ) async {
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const Key('self-view')), findsOneWidget);
    expect(find.byKey(const Key('camera-off')), findsOneWidget);
    await tester.tap(find.byKey(const Key('camera-pick')));
    await tester.pump();
    expect(find.byKey(const Key('camera-front')), findsOneWidget);
    expect(find.text('unspecified'), findsNothing);
    expect(find.text('Front'), findsWidgets);
    expect(find.byKey(const Key('camera-back')), findsOneWidget);
    expect(find.text('Back'), findsWidgets);
    expect(find.byKey(const Key('camera-none')), findsOneWidget);
    await manager.session?.stop();
    await tester.pump(Duration.zero);
  });

  testWidgets(
    'Screen send subsection starts a Session, shares, and loopbacks',
    (tester) async {
      await tester.pumpWidget(ExampleApp(manager: manager));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const Key('lobby-enter')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.tap(find.byKey(const Key('lobby-join')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(const Key('meeting')), findsOneWidget);
      expect(find.byKey(const Key('screen-share')), findsOneWidget);
      expect(find.byKey(const Key('screen-stop')), findsNothing);
      await tester.tap(find.byKey(const Key('screen-share')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('share-picker')), findsOneWidget);
      await tester.tap(find.byKey(const Key('screen-source-display-0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(manager.session?.isScreenSending, isTrue);
      expect(find.byKey(const Key('screen-share')), findsNothing);
      expect(find.byKey(const Key('screen-stop')), findsOneWidget);
      expect(find.byKey(const Key('screen-loopback')), findsOneWidget);
      await tester.tap(find.byKey(const Key('screen-stop')));
      await tester.pump();
      expect(manager.session?.isScreenSending, isFalse);
      await manager.session?.stop();
      await tester.pump(Duration.zero);
    },
  );

  testWidgets('auto lobby start rejects a second lobby-enter', (tester) async {
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    expect(manager.session, isNotNull);
    final first = manager.session;
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump();
    expect(identical(manager.session, first), isTrue);
    await manager.session?.stop();
    await tester.pump(Duration.zero);
  });

  testWidgets('meeting EchoTransport does not replay live capture', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await tester.tap(find.byKey(const Key('lobby-join')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const Key('meeting')), findsOneWidget);

    platform.played.clear();
    platform.feedCapture(FixturePcm.voiceBand24k());
    await tester.pump();
    expect(platform.played, isEmpty);
    await manager.session?.stop();
    await tester.pump(Duration.zero);
  });

  testWidgets('Join opens a loopback meeting with in-call bar', (tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await tester.tap(find.byKey(const Key('lobby-join')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    expect(find.byKey(const Key('meeting')), findsOneWidget);
    expect(find.byKey(const Key('loopback-meeting')), findsOneWidget);
    expect(find.byKey(const Key('meeting-bar')), findsOneWidget);
    expect(find.byKey(const Key('loopback-tile')), findsOneWidget);
    expect(find.byKey(const Key('self-view')), findsOneWidget);
    expect(find.byKey(const Key('webrtc-send-track')), findsOneWidget);
    expect(
      (find.byKey(const Key('webrtc-send-track')).evaluate().single.widget
              as Text)
          .data,
      'video-1',
    );

    await tester.tap(find.byKey(const Key('mute')));
    await tester.pump();
    expect(manager.session?.isMuted, isTrue);

    await tester.tap(find.byKey(const Key('camera-pick')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('mute-video')));
    await tester.pump();
    expect(manager.session?.isVideoMuted, isTrue);

    await tester.tap(find.byKey(const Key('camera-off')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(manager.session?.isCameraEnabled, isFalse);

    await tester.tap(find.byKey(const Key('screen-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('screen-source-display-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(manager.session?.isScreenSending, isTrue);
    expect(find.byKey(const Key('screen-loopback')), findsOneWidget);
    expect(find.byKey(const Key('screen-stop')), findsOneWidget);

    await tester.tap(find.byKey(const Key('screen-stop')));
    await tester.pump();
    expect(manager.session?.isScreenSending, isFalse);
    expect(find.byKey(const Key('screen-share')), findsOneWidget);

    await manager.session?.stop();
    await tester.pump(Duration.zero);
  });

  testWidgets(
    'Join start failure drops the stopped Session and enables Enter lobby',
    (tester) async {
      await tester.pumpWidget(ExampleApp(manager: manager));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const Key('lobby-enter')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(const Key('lobby-join')), findsOneWidget);

      platform.nativeStart = NativeGraphStart.failed;
      await tester.tap(find.byKey(const Key('lobby-join')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));

      expect(find.byKey(const Key('meeting')), findsNothing);
      expect(manager.session, isNull);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('lobby-enter')))
            .onPressed,
        isNotNull,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('lobby-join')))
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets('mute and speaker-handset update Desired Applied Observed keys', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    expect(manager.session?.isMuted, isFalse);
    await tester.tap(find.byKey(const Key('mute')));
    await tester.pump();
    expect(manager.session?.isMuted, isTrue);
    expect(find.byTooltip('Unmute'), findsOneWidget);

    await tester.tap(find.byKey(const Key('audio-pick')));
    await tester.pump();
    final handset = find.byKey(
      const Key('endpoint-handset-out'),
      skipOffstage: false,
    );
    await tester.tap(handset);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(manager.session?.selectedRenderId, 'handset-out');
    expect(manager.session?.selectedCaptureId, 'handset-in');
    expect(manager.session?.diagnostics.desired.renderId, 'handset-out');
    expect(manager.session?.diagnostics.applied.renderId, 'handset-out');
    expect(manager.session?.diagnostics.observed.renderId, 'handset-out');
    expect(manager.session?.diagnostics.preferenceControlled, isFalse);
    expect(
      tester
          .widget<ListTile>(
            find.byKey(const Key('endpoint-handset-out'), skipOffstage: false),
          )
          .selected,
      isTrue,
    );

    final speaker = find.byKey(
      const Key('endpoint-speaker-in'),
      skipOffstage: false,
    );
    await tester.tap(speaker);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(manager.session?.selectedCaptureId, 'speaker-in');
    expect(manager.session?.selectedRenderId, 'handset-out');
    expect(manager.session?.diagnostics.desired.captureId, 'speaker-in');
    expect(manager.session?.diagnostics.applied.captureId, 'speaker-in');
    expect(manager.session?.diagnostics.observed.captureId, 'speaker-in');
    expect(manager.session?.isMuted, isTrue);
    expect(tester.widget<ListTile>(speaker).selected, isTrue);

    await tester.tap(find.byKey(const Key('lobby-join')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const Key('meeting')), findsOneWidget);
    expect(manager.session?.isMuted, isTrue);
    expect(manager.session?.diagnostics.desired.captureId, 'speaker-in');
    expect(manager.session?.diagnostics.desired.renderId, 'handset-out');

    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('meeting-bar')),
        matching: find.byKey(const Key('mute')),
      ),
    );
    await tester.pump();
    expect(manager.session?.isMuted, isFalse);

    await manager.session?.stop();
    await tester.pump(Duration.zero);
  });

  testWidgets('Enter lobby maps microphone denial to host copy', (
    tester,
  ) async {
    platform.permission = MicrophonePermission.denied;
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(
      (find.byKey(const Key('status')).evaluate().single.widget as Text).data,
      'denied',
    );
    expect(find.byKey(const Key('permission-copy')), findsOneWidget);
    expect(find.byKey(const Key('meeting')), findsNothing);
    expect(manager.session, isNull);
  });
}
