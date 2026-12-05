import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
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

  Future<void> pumpMeeting(WidgetTester tester) async {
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
  }

  testWidgets('Share opens a picker then the same control stops share', (
    tester,
  ) async {
    await pumpMeeting(tester);

    expect(find.byKey(const Key('screen-share')), findsOneWidget);
    expect(find.byKey(const Key('screen-stop')), findsNothing);

    await tester.tap(find.byKey(const Key('screen-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('share-picker')), findsOneWidget);
    expect(find.byKey(const Key('screen-source-display-0')), findsOneWidget);
    expect(
      find.byKey(const Key('screen-source-window-notepad')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('screen-source-window-notepad')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(manager.session?.isScreenSending, isTrue);
    expect(find.byKey(const Key('share-picker')), findsNothing);
    expect(find.byKey(const Key('screen-share')), findsNothing);
    expect(find.byKey(const Key('screen-stop')), findsOneWidget);

    await tester.tap(find.byKey(const Key('screen-stop')));
    await tester.pump();
    expect(manager.session?.isScreenSending, isFalse);
    expect(find.byKey(const Key('screen-share')), findsOneWidget);
  });

  testWidgets('Share cancel ends the screen pick', (tester) async {
    await pumpMeeting(tester);
    await tester.tap(find.byKey(const Key('screen-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('share-picker')), findsOneWidget);
    expect(platform.screenPickOpen, isTrue);

    await tester.tap(find.byKey(const Key('share-cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('share-picker')), findsNothing);
    expect(platform.screenPickOpen, isFalse);
    expect(manager.session?.isScreenSending, isFalse);
  });

  testWidgets('Share cancel waits for beginScreenPick before ending pick', (
    tester,
  ) async {
    platform.beginScreenPickDelay = const Duration(milliseconds: 40);
    await pumpMeeting(tester);
    await tester.tap(find.byKey(const Key('screen-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('share-picker')), findsOneWidget);

    await tester.tap(find.byKey(const Key('share-cancel')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('share-picker')), findsNothing);
    expect(platform.screenPickOpen, isFalse);
  });

  testWidgets('camera-pick selects a Camera Endpoint on the live Session', (
    tester,
  ) async {
    await pumpMeeting(tester);
    expect(manager.session?.selectedCameraId, 'front');

    await tester.tap(find.byKey(const Key('camera-pick')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('camera-back')), findsOneWidget);
    await tester.tap(find.byKey(const Key('camera-back')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(manager.session?.selectedCameraId, 'back');
  });

  testWidgets('processor-pick applies blur on the live Session', (
    tester,
  ) async {
    await pumpMeeting(tester);

    await tester.tap(find.byKey(const Key('camera-pick')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('processor-pick')), findsOneWidget);
    await tester.tap(find.byKey(const Key('processor-blur-50')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      manager.session?.videoProcessor,
      const BlurVideoProcessor(intensity: 50),
    );
  });

  testWidgets('audio picker dismisses when tapping outside', (tester) async {
    await pumpMeeting(tester);
    await tester.tap(find.byKey(const Key('audio-pick')));
    await tester.pump();
    expect(find.byKey(const Key('audio-panel')), findsOneWidget);

    await tester.tap(find.byKey(const Key('flyout-dismiss')));
    await tester.pump();
    expect(find.byKey(const Key('audio-panel')), findsNothing);
  });

  testWidgets('camera-none turns the live Session Camera-off', (tester) async {
    await pumpMeeting(tester);
    expect(manager.session?.isCameraEnabled, isTrue);

    await tester.tap(find.byKey(const Key('camera-pick')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('camera-none')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    expect(manager.session?.isCameraEnabled, isFalse);
  });

  testWidgets('audio-pick speaker row auto-selects the hardware Pair capture', (
    tester,
  ) async {
    await pumpMeeting(tester);

    await tester.tap(find.byKey(const Key('audio-pick')));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const Key('endpoint-handset-out')),
      80,
      scrollable: find.descendant(
        of: find.byKey(const Key('audio-panel-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.byKey(const Key('endpoint-handset-out')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    expect(manager.session?.selectedCaptureId, 'handset-in');
    expect(manager.session?.selectedRenderId, 'handset-out');
  });

  testWidgets('Share picker shows screens as tiles and apps as a list', (
    tester,
  ) async {
    await pumpMeeting(tester);
    await tester.tap(find.byKey(const Key('screen-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Screens'), findsOneWidget);
    expect(find.text('Apps'), findsOneWidget);
    expect(find.text('Display 1'), findsOneWidget);
    expect(
      tester.widget(find.byKey(const Key('screen-source-display-0'))),
      isA<InkWell>(),
    );
    expect(
      tester.widget(find.byKey(const Key('screen-source-window-notepad'))),
      isA<ListTile>(),
    );
  });
}
