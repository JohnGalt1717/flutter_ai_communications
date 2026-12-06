import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_example/host_preference_store.dart';
import 'package:flutter_ai_communications_example/main.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The example's own UI reaching the Injected Endpoints through the normal
/// paths (the Endpoint picker, the preference editor, Join), with the fake
/// adapter standing in for the OS.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const captureName = 'Injected microphone (test)';
  const renderName = 'Injected output (silent, test)';
  const cameraName = 'Injected camera (test)';
  const screenName = 'Injected screen (test)';
  final injected = FacDebugEndpoints.catalog(
    captureName: captureName,
    renderName: renderName,
  );
  final fullCatalog = [
    ...FakeCommunicationsPlatform.defaultCatalog,
    ...injected,
  ];

  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;
  late HostPreferenceStore store;
  late FacDebugHandle harness;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    Session.teardownTimeout = Duration.zero;
    platform = FakeCommunicationsPlatform()
      ..injectedKinds = {InjectedVideoKind.camera, InjectedVideoKind.screen};
    FlutterAiCommunicationsPlatform.instance = platform;
    manager = CommunicationsManager(
      platform: platform,
      coverageSource: const AlwaysOkCoverageSource(),
    );
    store = HostPreferenceStore();
    harness = FacDebugHarness.installWith(
      manager,
      debugMode: true,
      register: (name, handler) {},
      options: const FacDebugOptions(
        captureName: captureName,
        renderName: renderName,
        cameraName: cameraName,
        screenName: screenName,
      ),
    )!;
  });

  tearDown(() async {
    await manager.cameraPreview?.stop();
    await manager.session?.stop();
    FacDebugHarness.uninstall();
    Session.teardownTimeout = const Duration(seconds: 2);
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  Future<void> pumpHarness(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ExampleApp(manager: manager, preferenceStore: store),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('the picker lists the injected devices by the host names', (
    tester,
  ) async {
    await pumpHarness(tester);

    await tester.tap(find.byKey(const Key('audio-pick')));
    await tester.pump();

    expect(
      find.byKey(const Key('endpoint-${FacDebugEndpoints.captureId}')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('endpoint-${FacDebugEndpoints.renderId}')),
      findsOneWidget,
    );
    expect(find.text(captureName), findsWidgets);
    expect(find.text(renderName), findsWidgets);
  });

  testWidgets(
    'a saved preference that ranks them first starts the lobby on them',
    (tester) async {
      store.preferEndpoint(injected.first, fullCatalog);
      await pumpHarness(tester);

      expect(manager.session?.selectedCaptureId, FacDebugEndpoints.captureId);
      expect(manager.session?.selectedRenderId, FacDebugEndpoints.renderId);
      expect(manager.session?.diagnostics.preferenceControlled, isTrue);
      expect(harness.isVirtualSession, isTrue);
      expect(platform.startNativeCalls, 0, reason: 'no real device opened');
      expect(platform.nativeRunning, isFalse);

      await tester.tap(find.byKey(const Key('audio-pick')));
      await tester.pump();
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const Key('endpoint-${FacDebugEndpoints.captureId}')),
            )
            .selected,
        isTrue,
      );
    },
  );

  testWidgets(
    'the editor ranks the injected pair first; Apply and Join open no device',
    (tester) async {
      await pumpHarness(tester);
      expect(platform.startNativeCalls, 1, reason: 'the real lobby');
      expect(harness.isVirtualSession, isFalse);

      // The injected pair ends the platform default order; three arrow taps
      // take it past the other three pairs.
      final up = find.byKey(
        const Key('pref-row-up-${FacDebugEndpoints.renderId}'),
      );
      for (var i = 0; i < 3; i++) {
        await tester.ensureVisible(up);
        await tester.tap(up);
        await tester.pump();
      }
      final apply = find.byKey(const Key('pref-apply'));
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));

      expect(
        store.endpoints.entries.first.renderId,
        FacDebugEndpoints.renderId,
      );
      expect(
        manager.boundPreference.entries.first.renderId,
        FacDebugEndpoints.renderId,
      );

      final join = find.byKey(const Key('lobby-join'));
      await tester.ensureVisible(join);
      await tester.tap(join);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));

      expect(manager.session?.purpose, 'meeting');
      expect(manager.session?.selectedCaptureId, FacDebugEndpoints.captureId);
      expect(manager.session?.selectedRenderId, FacDebugEndpoints.renderId);
      expect(harness.isVirtualSession, isTrue);
      expect(
        platform.startNativeCalls,
        1,
        reason: 'only the real lobby ever asked the adapter to open a device',
      );
    },
  );

  testWidgets(
    'a lobby Endpoint pick of an injected device does not touch the real graph',
    (tester) async {
      await pumpHarness(tester);
      final selects = platform.selectEndpointsCalls;

      await tester.tap(find.byKey(const Key('audio-pick')));
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('endpoint-${FacDebugEndpoints.captureId}')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));

      expect(platform.selectEndpointsCalls, selects);
      expect(store.endpoints.isEmpty, isTrue);
    },
  );

  testWidgets('the camera menu lists the injected camera by the host name', (
    tester,
  ) async {
    await pumpHarness(tester);
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await tester.tap(find.byKey(const Key('lobby-join')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    await tester.tap(find.byKey(const Key('camera-pick')));
    await tester.pump();

    expect(
      find.byKey(const Key('camera-${FacDebugEndpoints.cameraId}')),
      findsOneWidget,
    );
    expect(find.text(cameraName), findsWidgets);
  });

  testWidgets('the Share picker lists the injected screen, and sharing it '
      'reaches no real source', (tester) async {
    // The override selects the injected screen as the only one: the example's
    // own flow (picker, then Share) then captures and asks for nothing real.
    FacDebugHarness.uninstall();
    FacDebugHarness.installWith(
      manager,
      debugMode: true,
      register: (name, handler) {},
      options: const FacDebugOptions(
        captureName: captureName,
        renderName: renderName,
        cameraName: cameraName,
        screenName: screenName,
        override: FacEndpointOverride(injectedScreen: true),
      ),
    );
    await pumpHarness(tester);
    await tester.tap(find.byKey(const Key('lobby-enter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await tester.tap(find.byKey(const Key('lobby-join')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    platform.deviceCalls.clear();

    await tester.tap(find.byKey(const Key('screen-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final source = find.byKey(
      const Key('screen-source-${FacDebugEndpoints.screenId}'),
    );
    expect(source, findsOneWidget);
    expect(find.byKey(const Key('screen-source-display-0')), findsNothing);
    expect(find.text(screenName), findsWidgets);
    await tester.tap(source);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(manager.session?.isScreenSending, isTrue);
    expect(platform.injectedScreenRunning, isTrue);
    expect(platform.startScreenShareCalls, 0);
    expect(platform.screenPermissionRequests, 0);
    expect(platform.deviceCalls.where((c) => c != 'cameraCatalog'), isEmpty);

    await tester.tap(find.byKey(const Key('screen-stop')));
    await tester.pump();
    await tester.pump();
    expect(platform.injectedScreenRunning, isFalse);
  });
}
