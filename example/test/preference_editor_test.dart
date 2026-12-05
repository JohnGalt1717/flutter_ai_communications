import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_example/main.dart';
import 'package:flutter_ai_communications_example/preference_editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const catalog = [
    Endpoint(
      id: 'airpods-in',
      name: 'AirPods',
      routeClass: RouteClass.bluetooth,
      isCapture: true,
      pairId: 'airpods',
    ),
    Endpoint(
      id: 'airpods-out',
      name: 'AirPods',
      routeClass: RouteClass.bluetooth,
      isCapture: false,
      pairId: 'airpods',
    ),
    Endpoint(
      id: 'brio-in',
      name: 'Logitech BRIO',
      routeClass: RouteClass.wired,
      isCapture: true,
      pairId: 'logitech brio',
    ),
    Endpoint(
      id: 'usb-out',
      name: 'USB Audio',
      routeClass: RouteClass.wired,
      isCapture: false,
      pairId: 'usb audio',
    ),
  ];

  testWidgets('editor lists complete Pairs and unpaired renders', (
    tester,
  ) async {
    var draft = const EndpointPreference();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PreferenceEditor(
            catalog: catalog,
            draft: draft,
            onChanged: (next) => draft = next,
            onApply: () {},
            onReset: () {},
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('preference-editor')), findsOneWidget);
    expect(find.byKey(const Key('pref-row-airpods-out')), findsOneWidget);
    expect(find.byKey(const Key('pref-row-usb-out')), findsOneWidget);
    expect(
      find.byKey(const Key('pref-capture-usb-out-brio-in')),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('pref-bound-count'))).data,
      '0',
    );
    expect(
      tester
          .widget<Switch>(find.byKey(const Key('pref-row-enable-airpods-out')))
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<FilterChip>(
            find.byKey(const Key('pref-capture-airpods-out-airpods-in')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<FilterChip>(
            find.byKey(const Key('pref-capture-usb-out-brio-in')),
          )
          .selected,
      isFalse,
    );
  });

  testWidgets('empty draft can reorder platform-default Pairs', (tester) async {
    const twoPairs = [
      ...catalog,
      Endpoint(
        id: 'plantronics-in',
        name: 'Plantronics',
        routeClass: RouteClass.bluetooth,
        isCapture: true,
        pairId: 'plantronics',
      ),
      Endpoint(
        id: 'plantronics-out',
        name: 'Plantronics',
        routeClass: RouteClass.bluetooth,
        isCapture: false,
        pairId: 'plantronics',
      ),
    ];
    var draft = const EndpointPreference();
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            return Scaffold(
              body: PreferenceEditor(
                catalog: twoPairs,
                draft: draft,
                onChanged: (next) => setState(() => draft = next),
                onApply: () {},
                onReset: () {},
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('pref-row-down-airpods-out')));
    await tester.pump();
    expect(draft.entries.map((entry) => entry.renderId).toList(), [
      'plantronics-out',
      'airpods-out',
    ]);
  });

  testWidgets('selecting a capture chip on USB speakers creates a row', (
    tester,
  ) async {
    var draft = const EndpointPreference();
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            return Scaffold(
              body: PreferenceEditor(
                catalog: catalog,
                draft: draft,
                onChanged: (next) => setState(() => draft = next),
                onApply: () {},
                onReset: () {},
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('pref-capture-usb-out-brio-in')));
    await tester.pump();
    expect(draft.entries.any((entry) => entry.renderId == 'usb-out'), isTrue);
    expect(
      draft.entries
          .firstWhere((entry) => entry.renderId == 'usb-out')
          .captures
          .any((slot) => slot.id == 'brio-in'),
      isTrue,
    );
    expect(
      draft.entries.any((entry) => entry.renderId == 'airpods-out'),
      isTrue,
    );
  });

  testWidgets('same Brio mic can be selected on AirPods and USB rows', (
    tester,
  ) async {
    var draft = const EndpointPreference();
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            return Scaffold(
              body: PreferenceEditor(
                catalog: catalog,
                draft: draft,
                onChanged: (next) => setState(() => draft = next),
                onApply: () {},
                onReset: () {},
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('pref-capture-usb-out-brio-in')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('pref-capture-airpods-out-brio-in')));
    await tester.pump();
    expect(draft.entries, hasLength(2));
    expect(
      draft.entries.every(
        (entry) => entry.captures.any((slot) => slot.id == 'brio-in'),
      ),
      isTrue,
    );
  });

  testWidgets('harness shows preference editor keys', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterAiCommunicationsPlatform.debugReset();
    final platform = FakeCommunicationsPlatform();
    FlutterAiCommunicationsPlatform.instance = platform;
    final manager = CommunicationsManager(
      platform: platform,
      coverageSource: const AlwaysOkCoverageSource(),
    );
    addTearDown(() async {
      await manager.session?.stop();
      await platform.dispose();
      FlutterAiCommunicationsPlatform.debugReset();
    });
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ExampleApp(manager: manager));
    await tester.pump();
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const Key('preference-editor')),
      80,
    );
    expect(find.byKey(const Key('preference-editor')), findsOneWidget);
    expect(find.byKey(const Key('pref-apply')), findsOneWidget);
    expect(find.byKey(const Key('pref-use-current')), findsOneWidget);
    expect(find.byKey(const Key('pref-reset')), findsOneWidget);
  });

  group('every listed device can be ranked', () {
    // Three complete Pairs, the way a host with an injected pair sees them.
    const pairs = [
      Endpoint(
        id: 'airpods-in',
        name: 'AirPods',
        routeClass: RouteClass.bluetooth,
        isCapture: true,
        pairId: 'airpods',
      ),
      Endpoint(
        id: 'airpods-out',
        name: 'AirPods',
        routeClass: RouteClass.bluetooth,
        isCapture: false,
        pairId: 'airpods',
      ),
      Endpoint(
        id: 'usb-in',
        name: 'USB Headset',
        routeClass: RouteClass.wired,
        isCapture: true,
        pairId: 'usb',
      ),
      Endpoint(
        id: 'usb-out',
        name: 'USB Headset',
        routeClass: RouteClass.wired,
        isCapture: false,
        pairId: 'usb',
      ),
      Endpoint(
        id: 'fac-debug-injected-in',
        name: 'Injected microphone (test)',
        routeClass: RouteClass.wired,
        isCapture: true,
        pairId: 'fac-debug-injected',
      ),
      Endpoint(
        id: 'fac-debug-injected-out',
        name: 'Injected output (silent, test)',
        routeClass: RouteClass.wired,
        isCapture: false,
        pairId: 'fac-debug-injected',
      ),
    ];

    Future<ValueNotifier<EndpointPreference>> pumpEditor(
      WidgetTester tester,
      EndpointPreference start,
    ) async {
      tester.view.physicalSize = const Size(900, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final draft = ValueNotifier<EndpointPreference>(start);
      addTearDown(draft.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ValueListenableBuilder<EndpointPreference>(
                valueListenable: draft,
                builder: (context, value, _) => PreferenceEditor(
                  catalog: pairs,
                  draft: value,
                  onChanged: (next) => draft.value = next,
                  onApply: () {},
                  onReset: () {},
                ),
              ),
            ),
          ),
        ),
      );
      return draft;
    }

    List<String> ranked(ValueNotifier<EndpointPreference> draft) => [
      for (final entry in draft.value.entries) entry.renderId,
    ];

    const onlyAirpods = EndpointPreference(
      entries: [
        EndpointPreferenceEntry(
          renderId: 'airpods-out',
          captures: [EndpointPreferenceCapture(id: 'airpods-in')],
        ),
      ],
    );

    testWidgets('an unranked row is ranked by its up arrow, then moves up', (
      tester,
    ) async {
      final draft = await pumpEditor(tester, onlyAirpods);
      const injected = 'fac-debug-injected-out';
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('pref-row-up-$injected')))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byKey(const Key('pref-row-up-$injected')));
      await tester.pump();
      expect(ranked(draft), ['airpods-out', injected]);
      expect(
        draft.value.entries.last.captures.single.id,
        'fac-debug-injected-in',
      );

      await tester.tap(find.byKey(const Key('pref-row-up-$injected')));
      await tester.pump();
      expect(ranked(draft), [injected, 'airpods-out']);
    });

    testWidgets('each unranked row can be ranked in any order', (tester) async {
      final draft = await pumpEditor(tester, onlyAirpods);

      await tester.tap(find.byKey(const Key('pref-row-up-usb-out')));
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('pref-row-up-fac-debug-injected-out')),
      );
      await tester.pump();
      expect(ranked(draft), [
        'airpods-out',
        'usb-out',
        'fac-debug-injected-out',
      ]);

      // The last one climbs past both.
      for (var i = 0; i < 2; i++) {
        await tester.tap(
          find.byKey(const Key('pref-row-up-fac-debug-injected-out')),
        );
        await tester.pump();
      }
      expect(ranked(draft), [
        'fac-debug-injected-out',
        'airpods-out',
        'usb-out',
      ]);
    });

    testWidgets('a ranked row can move down past the end of a longer list', (
      tester,
    ) async {
      final draft = await pumpEditor(tester, onlyAirpods);
      await tester.tap(find.byKey(const Key('pref-row-up-usb-out')));
      await tester.pump();

      await tester.tap(find.byKey(const Key('pref-row-up-usb-out')));
      await tester.pump();
      expect(ranked(draft), ['usb-out', 'airpods-out']);

      await tester.tap(find.byKey(const Key('pref-row-down-usb-out')));
      await tester.pump();
      expect(ranked(draft), ['airpods-out', 'usb-out']);
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('pref-row-down-usb-out')))
            .onPressed,
        isNull,
        reason: 'the last ranked row has nowhere to go down',
      );
    });

    testWidgets('with no draft, the platform default order can be edited', (
      tester,
    ) async {
      final draft = await pumpEditor(tester, const EndpointPreference());

      // One tap moves it up one place, from the default order's end.
      for (var i = 0; i < 2; i++) {
        await tester.tap(
          find.byKey(const Key('pref-row-up-fac-debug-injected-out')),
        );
        await tester.pump();
      }

      expect(ranked(draft).first, 'fac-debug-injected-out');
      expect(ranked(draft).toSet(), {
        'airpods-out',
        'usb-out',
        'fac-debug-injected-out',
      });
    });

    testWidgets('a capture chip puts any capture on any row', (tester) async {
      final draft = await pumpEditor(tester, onlyAirpods);

      await tester.tap(
        find.byKey(const Key('pref-capture-airpods-out-fac-debug-injected-in')),
      );
      await tester.pump();

      expect(draft.value.entries.single.captures.map((c) => c.id), [
        'airpods-in',
        'fac-debug-injected-in',
      ]);
    });
  });
}
