import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';

void main() {
  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    platform = FakeCommunicationsPlatform();
    FlutterAiCommunicationsPlatform.instance = platform;
    manager = CommunicationsManager(platform: platform);
  });

  tearDown(() async {
    Session.convergenceDeadline = const Duration(seconds: 2);
    Session.maxConvergenceAttempts = 3;
    Session.teardownTimeout = const Duration(seconds: 2);
    await manager.session?.stop();
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  Future<Session> ready({
    SessionPreference preference = const SessionPreference(),
    SessionDirection direction = SessionDirection.duplex,
    String? purpose,
  }) async {
    final result = await manager.start(
      preference: preference,
      direction: direction,
      purpose: purpose,
    );
    return (result as StartReady).session;
  }

  group('Endpoint preference', () {
    test('start resolves bluetooth before speakerphone and handset', () async {
      final session = await ready();
      expect(session.diagnostics.desired.captureId, 'airpods-in');
      expect(session.diagnostics.desired.renderId, 'airpods-out');
      expect(session.diagnostics.preferenceControlled, isTrue);
      expect(platform.selectedCaptureId, 'airpods-in');
    });

    test('a live Session follows the OS default when it moves', () async {
      platform.publishCatalog([
        const Endpoint(
          id: 'usb-in',
          name: 'USB Headset',
          routeClass: RouteClass.wired,
          isCapture: true,
          pairId: 'usb',
          osDefault: true,
        ),
        const Endpoint(
          id: 'usb-out',
          name: 'USB Headset',
          routeClass: RouteClass.wired,
          isCapture: false,
          pairId: 'usb',
          osDefault: true,
        ),
        ...FakeCommunicationsPlatform.defaultCatalog.where(
          (endpoint) => endpoint.routeClass == RouteClass.speakerphone,
        ),
      ]);
      final session = await ready();
      expect(session.diagnostics.desired.captureId, 'usb-in');
      expect(session.diagnostics.desired.renderId, 'usb-out');

      platform.publishDefaultChanged(
        captureId: 'speaker-in',
        renderId: 'speaker-out',
      );
      await _eventLoopTurn();
      expect(session.diagnostics.desired.captureId, 'speaker-in');
      expect(session.diagnostics.desired.renderId, 'speaker-out');
      expect(platform.selectedRenderId, 'speaker-out');
    });

    test(
      'a failed catalog snapshot is logged and later pushes apply',
      () async {
        final records = <LogRecord>[];
        final logger = Logger.detached('catalog-failure')..level = Level.ALL;
        final logSub = logger.onRecord.listen(records.add);
        addTearDown(logSub.cancel);
        final logged = CommunicationsManager(
          platform: platform,
          logger: logger,
        );
        platform.catalogSnapshotError = StateError('no catalog');
        final session = ((await logged.start()) as StartReady).session;
        await _eventLoopTurn();

        expect(session.isStopped, isFalse);
        final warnings = records.where(
          (record) => record.level == Level.WARNING,
        );
        expect(
          warnings.single.message,
          'pipeline.catalog result=enumerateFailed',
        );
        expect(warnings.single.error, isStateError);
        expect(session.diagnostics.desired.captureId, 'airpods-in');

        platform.catalogSnapshotError = null;
        platform.publishCatalog([
          ...FakeCommunicationsPlatform.defaultCatalog.where(
            (endpoint) => endpoint.routeClass != RouteClass.bluetooth,
          ),
        ]);
        await _eventLoopTurn();
        expect(session.diagnostics.desired.captureId, 'speaker-in');
        await logged.session?.stop();
      },
    );

    test('a route change from the OS is the Observed Pair', () async {
      final session = await ready();
      platform.publishRouteChanged(
        captureId: 'handset-in',
        renderId: 'handset-out',
      );
      await _eventLoopTurn();
      expect(session.diagnostics.observed.captureId, 'handset-in');
      expect(session.diagnostics.observed.renderId, 'handset-out');
    });

    test('host order is resolved top to bottom', () async {
      final session = await ready(
        preference: const SessionPreference(
          endpoints: EndpointPreference(
            entries: [
              EndpointPreferenceEntry(
                renderId: 'handset-out',
                captures: [EndpointPreferenceCapture(id: 'handset-in')],
              ),
              EndpointPreferenceEntry(
                renderId: 'speaker-out',
                captures: [EndpointPreferenceCapture(id: 'speaker-in')],
              ),
            ],
          ),
        ),
      );
      expect(session.diagnostics.desired.captureId, 'handset-in');
      expect(
        session.preference.endpoints.entries.first.renderId,
        'handset-out',
      );
    });

    test(
      'AirPods remaining in the catalog lose when ranked below USB',
      () async {
        platform.catalog = [
          ...FakeCommunicationsPlatform.defaultCatalog,
          const Endpoint(
            id: 'usb-in',
            name: 'USB Audio',
            routeClass: RouteClass.wired,
            isCapture: true,
            pairId: 'usb',
          ),
          const Endpoint(
            id: 'usb-out',
            name: 'USB Audio',
            routeClass: RouteClass.wired,
            isCapture: false,
            pairId: 'usb',
          ),
        ];
        final session = await ready(
          preference: const SessionPreference(
            endpoints: EndpointPreference(
              entries: [
                EndpointPreferenceEntry(
                  renderId: 'usb-out',
                  captures: [EndpointPreferenceCapture(id: 'usb-in')],
                ),
                EndpointPreferenceEntry(
                  renderId: 'airpods-out',
                  captures: [EndpointPreferenceCapture(id: 'airpods-in')],
                ),
              ],
            ),
          ),
        );
        expect(session.diagnostics.desired.captureId, 'usb-in');
        expect(session.diagnostics.desired.renderId, 'usb-out');
        expect(session.diagnostics.preferenceControlled, isTrue);
        expect(platform.selectedCaptureId, 'usb-in');
        expect(platform.selectedRenderId, 'usb-out');

        platform.osRouteController.add(
          const OsRouteChange(captureId: 'airpods-in', renderId: 'airpods-out'),
        );
        await _eventLoopTurn();
        expect(session.diagnostics.desired.captureId, 'usb-in');
        expect(session.diagnostics.desired.renderId, 'usb-out');
        expect(session.diagnostics.observed.captureId, 'airpods-in');
        expect(session.diagnostics.observedMatchesDesired, isFalse);
      },
    );

    test(
      'host list uses webcam capture and USB render above AirPods',
      () async {
        platform.catalog = [
          const Endpoint(
            id: 'brio-in',
            name: 'Logitech BRIO',
            routeClass: RouteClass.wired,
            isCapture: true,
            pairId: 'logitech brio',
          ),
          const Endpoint(
            id: 'usb-out',
            name: 'USB Audio',
            routeClass: RouteClass.wired,
            isCapture: false,
            pairId: 'usb audio',
          ),
          ...FakeCommunicationsPlatform.defaultCatalog,
        ];
        final session = await ready(
          preference: const SessionPreference(
            endpoints: EndpointPreference(
              entries: [
                EndpointPreferenceEntry(
                  renderId: 'usb-out',
                  captures: [EndpointPreferenceCapture(id: 'brio-in')],
                ),
                EndpointPreferenceEntry(
                  renderId: 'airpods-out',
                  captures: [EndpointPreferenceCapture(id: 'airpods-in')],
                ),
              ],
            ),
          ),
        );
        expect(session.diagnostics.preferenceControlled, isTrue);
        expect(session.diagnostics.desired.captureId, 'brio-in');
        expect(session.diagnostics.desired.renderId, 'usb-out');
        expect(platform.selectedCaptureId, 'brio-in');
        expect(platform.selectedRenderId, 'usb-out');
      },
    );

    test(
      'capture list falls back on the live Session when Brio disappears',
      () async {
        platform.catalog = [
          const Endpoint(
            id: 'brio-in',
            name: 'Logitech BRIO',
            routeClass: RouteClass.wired,
            isCapture: true,
            pairId: 'logitech brio',
          ),
          const Endpoint(
            id: 'usb-out',
            name: 'USB Audio',
            routeClass: RouteClass.wired,
            isCapture: false,
            pairId: 'usb audio',
          ),
          ...FakeCommunicationsPlatform.defaultCatalog,
        ];
        final session = await ready(
          preference: const SessionPreference(
            endpoints: EndpointPreference(
              entries: [
                EndpointPreferenceEntry(
                  renderId: 'usb-out',
                  captures: [
                    EndpointPreferenceCapture(id: 'brio-in'),
                    EndpointPreferenceCapture(id: 'airpods-in'),
                  ],
                ),
              ],
            ),
          ),
        );
        expect(session.diagnostics.desired.captureId, 'brio-in');
        expect(session.diagnostics.desired.renderId, 'usb-out');
        platform.publishCatalog(
          platform.catalog.where((e) => e.id != 'brio-in').toList(),
        );
        await _eventLoopTurn();
        expect(session.diagnostics.desired.renderId, 'usb-out');
        expect(session.diagnostics.desired.captureId, 'airpods-in');
        expect(session.diagnostics.preferenceControlled, isTrue);
      },
    );

    test('explicit select overrides preference without rewriting it', () async {
      final session = await ready();
      await session.select(captureId: 'handset-in');
      expect(session.diagnostics.desired.captureId, 'handset-in');
      expect(session.diagnostics.preferenceControlled, isFalse);
      expect(session.preference.endpoints.isEmpty, isTrue);
      expect(session.selectedCaptureId, 'handset-in');
    });

    test('disappeared explicit selection returns to preference', () async {
      final session = await ready();
      await session.select(renderId: 'handset-out');
      platform.publishCatalog(
        platform.catalog
            .where((e) => e.routeClass != RouteClass.handset)
            .toList(),
      );
      await _eventLoopTurn();
      expect(session.diagnostics.preferenceControlled, isTrue);
      expect(session.diagnostics.desired.captureId, 'airpods-in');
    });

    test(
      'higher-priority appearance promotes only while preference-controlled',
      () async {
        platform.catalog = FakeCommunicationsPlatform.defaultCatalog
            .where((e) => e.pairId != 'airpods')
            .toList();
        final session = await ready();
        expect(session.diagnostics.desired.captureId, 'speaker-in');

        platform.publishCatalog(FakeCommunicationsPlatform.defaultCatalog);
        await _eventLoopTurn();
        expect(session.diagnostics.desired.captureId, 'airpods-in');

        await session.select(renderId: 'handset-out');
        platform.publishCatalog(
          FakeCommunicationsPlatform.defaultCatalog
              .where((e) => e.routeClass != RouteClass.handset)
              .toList(),
        );
        await _eventLoopTurn();
        platform.publishCatalog(FakeCommunicationsPlatform.defaultCatalog);
        await _eventLoopTurn();
        expect(session.diagnostics.desired.captureId, 'airpods-in');
      },
    );

    test(
      'new Session starts from preference, not prior explicit selection',
      () async {
        final first = await ready();
        await first.select(captureId: 'handset-in');
        await first.stop();
        final second = await ready();
        expect(second.diagnostics.desired.captureId, 'airpods-in');
        expect(identical(second, first), isFalse);
      },
    );

    test('select render auto-completes capture from that row list', () async {
      platform.catalog = [
        const Endpoint(
          id: 'brio-in',
          name: 'Logitech BRIO',
          routeClass: RouteClass.wired,
          isCapture: true,
          pairId: 'logitech brio',
        ),
        const Endpoint(
          id: 'usb-out',
          name: 'USB Audio',
          routeClass: RouteClass.wired,
          isCapture: false,
          pairId: 'usb audio',
        ),
        ...FakeCommunicationsPlatform.defaultCatalog,
      ];
      final session = await ready(
        preference: const SessionPreference(
          endpoints: EndpointPreference(
            entries: [
              EndpointPreferenceEntry(
                renderId: 'airpods-out',
                captures: [EndpointPreferenceCapture(id: 'airpods-in')],
              ),
              EndpointPreferenceEntry(
                renderId: 'usb-out',
                captures: [
                  EndpointPreferenceCapture(id: 'brio-in'),
                  EndpointPreferenceCapture(id: 'airpods-in'),
                ],
              ),
            ],
          ),
        ),
      );
      expect(session.diagnostics.desired.renderId, 'airpods-out');
      await session.select(renderId: 'usb-out');
      expect(session.diagnostics.preferenceControlled, isFalse);
      expect(session.diagnostics.desired.renderId, 'usb-out');
      expect(session.diagnostics.desired.captureId, 'brio-in');
      expect(session.diagnostics.desired.captureOverride, isFalse);
    });

    test(
      'explicit render stays and re-walks capture when Brio disappears and returns',
      () async {
        platform.catalog = [
          const Endpoint(
            id: 'brio-in',
            name: 'Logitech BRIO',
            routeClass: RouteClass.wired,
            isCapture: true,
            pairId: 'logitech brio',
          ),
          const Endpoint(
            id: 'usb-out',
            name: 'USB Audio',
            routeClass: RouteClass.wired,
            isCapture: false,
            pairId: 'usb audio',
          ),
          ...FakeCommunicationsPlatform.defaultCatalog,
        ];
        final session = await ready(
          preference: const SessionPreference(
            endpoints: EndpointPreference(
              entries: [
                EndpointPreferenceEntry(
                  renderId: 'airpods-out',
                  captures: [EndpointPreferenceCapture(id: 'airpods-in')],
                ),
                EndpointPreferenceEntry(
                  renderId: 'usb-out',
                  captures: [
                    EndpointPreferenceCapture(id: 'brio-in'),
                    EndpointPreferenceCapture(id: 'airpods-in'),
                  ],
                ),
              ],
            ),
          ),
        );
        await session.select(renderId: 'usb-out');
        expect(session.diagnostics.desired.captureId, 'brio-in');
        platform.publishCatalog(
          platform.catalog.where((e) => e.id != 'brio-in').toList(),
        );
        await _eventLoopTurn();
        expect(session.diagnostics.preferenceControlled, isFalse);
        expect(session.diagnostics.desired.renderId, 'usb-out');
        expect(session.diagnostics.desired.captureId, 'airpods-in');
        platform.publishCatalog([
          const Endpoint(
            id: 'brio-in',
            name: 'Logitech BRIO',
            routeClass: RouteClass.wired,
            isCapture: true,
            pairId: 'logitech brio',
          ),
          ...platform.catalog,
        ]);
        await _eventLoopTurn();
        expect(session.diagnostics.desired.captureId, 'brio-in');
        expect(session.diagnostics.desired.renderId, 'usb-out');
      },
    );

    test('lock snapshots capture so a returning Brio does not steal', () async {
      platform.catalog = [
        const Endpoint(
          id: 'brio-in',
          name: 'Logitech BRIO',
          routeClass: RouteClass.wired,
          isCapture: true,
          pairId: 'logitech brio',
        ),
        const Endpoint(
          id: 'usb-out',
          name: 'USB Audio',
          routeClass: RouteClass.wired,
          isCapture: false,
          pairId: 'usb audio',
        ),
        ...FakeCommunicationsPlatform.defaultCatalog,
      ];
      final session = await ready(
        preference: const SessionPreference(
          endpoints: EndpointPreference(
            entries: [
              EndpointPreferenceEntry(
                renderId: 'usb-out',
                captures: [
                  EndpointPreferenceCapture(id: 'brio-in'),
                  EndpointPreferenceCapture(id: 'airpods-in'),
                ],
              ),
            ],
          ),
        ),
      );
      await session.select(renderId: 'usb-out');
      platform.publishCatalog(
        platform.catalog.where((e) => e.id != 'brio-in').toList(),
      );
      await _eventLoopTurn();
      expect(session.diagnostics.desired.captureId, 'airpods-in');
      await session.select(captureId: 'airpods-in', renderId: 'usb-out');
      platform.publishCatalog([
        const Endpoint(
          id: 'brio-in',
          name: 'Logitech BRIO',
          routeClass: RouteClass.wired,
          isCapture: true,
          pairId: 'logitech brio',
        ),
        ...platform.catalog,
      ]);
      await _eventLoopTurn();
      expect(session.diagnostics.desired.captureId, 'airpods-in');
      expect(session.diagnostics.desired.renderId, 'usb-out');
      expect(session.diagnostics.desired.captureOverride, isTrue);
    });

    test('select capture keeps the current render', () async {
      final session = await ready();
      expect(session.diagnostics.desired.renderId, 'airpods-out');
      await session.select(captureId: 'handset-in');
      expect(session.diagnostics.desired.captureId, 'handset-in');
      expect(session.diagnostics.desired.renderId, 'airpods-out');
      expect(session.diagnostics.desired.captureOverride, isTrue);
    });

    test('select render clears a prior capture override', () async {
      final session = await ready();
      await session.select(captureId: 'handset-in', renderId: 'airpods-out');
      expect(session.diagnostics.desired.captureId, 'handset-in');
      await session.select(renderId: 'speaker-out');
      expect(session.diagnostics.desired.renderId, 'speaker-out');
      expect(session.diagnostics.desired.captureId, 'speaker-in');
      expect(session.diagnostics.desired.captureOverride, isFalse);
    });

    test(
      'listed captures gone skips the render row on the preference walk',
      () async {
        platform.catalog = [
          const Endpoint(
            id: 'brio-in',
            name: 'Logitech BRIO',
            routeClass: RouteClass.wired,
            isCapture: true,
            pairId: 'logitech brio',
          ),
          const Endpoint(
            id: 'usb-out',
            name: 'USB Audio',
            routeClass: RouteClass.wired,
            isCapture: false,
            pairId: 'usb audio',
          ),
          ...FakeCommunicationsPlatform.defaultCatalog,
        ];
        final session = await ready(
          preference: const SessionPreference(
            endpoints: EndpointPreference(
              entries: [
                EndpointPreferenceEntry(
                  renderId: 'usb-out',
                  captures: [EndpointPreferenceCapture(id: 'brio-in')],
                ),
                EndpointPreferenceEntry(
                  renderId: 'airpods-out',
                  captures: [EndpointPreferenceCapture(id: 'airpods-in')],
                ),
              ],
            ),
          ),
        );
        expect(session.diagnostics.desired.renderId, 'usb-out');
        platform.publishCatalog(
          platform.catalog.where((e) => e.id != 'brio-in').toList(),
        );
        await _eventLoopTurn();
        expect(session.diagnostics.preferenceControlled, isTrue);
        expect(session.diagnostics.desired.renderId, 'airpods-out');
        expect(session.diagnostics.desired.captureId, 'airpods-in');
      },
    );

    test(
      'capture-only uses a listed capture when the render is unplugged',
      () async {
        platform.catalog = [
          const Endpoint(
            id: 'brio-in',
            name: 'Logitech BRIO',
            routeClass: RouteClass.wired,
            isCapture: true,
            pairId: 'logitech brio',
          ),
          const Endpoint(
            id: 'usb-out',
            name: 'USB Audio',
            routeClass: RouteClass.wired,
            isCapture: false,
            pairId: 'usb audio',
          ),
          ...FakeCommunicationsPlatform.defaultCatalog,
        ];
        final session = await ready(
          direction: SessionDirection.captureOnly,
          preference: const SessionPreference(
            endpoints: EndpointPreference(
              entries: [
                EndpointPreferenceEntry(
                  renderId: 'usb-out',
                  captures: [EndpointPreferenceCapture(id: 'brio-in')],
                ),
              ],
            ),
          ),
        );
        expect(session.diagnostics.desired.captureId, 'brio-in');
        expect(session.diagnostics.desired.renderId, isNull);
        platform.publishCatalog(
          platform.catalog.where((e) => e.id != 'usb-out').toList(),
        );
        await _eventLoopTurn();
        expect(session.diagnostics.desired.captureId, 'brio-in');
        expect(session.diagnostics.desired.renderId, isNull);
      },
    );

    test('playback-only ignores capture lists', () async {
      platform.catalog = [
        const Endpoint(
          id: 'usb-out',
          name: 'USB Audio',
          routeClass: RouteClass.wired,
          isCapture: false,
          pairId: 'usb audio',
        ),
        ...FakeCommunicationsPlatform.defaultCatalog,
      ];
      final session = await ready(
        direction: SessionDirection.playbackOnly,
        preference: const SessionPreference(
          endpoints: EndpointPreference(
            entries: [
              EndpointPreferenceEntry(
                renderId: 'usb-out',
                captures: [EndpointPreferenceCapture(id: 'airpods-in')],
              ),
            ],
          ),
        ),
      );
      expect(session.diagnostics.desired.renderId, 'usb-out');
      expect(session.diagnostics.desired.captureId, isNull);
    });

    test(
      'unavailable retained ids are not guessed from display name',
      () async {
        final session = await ready(
          preference: const SessionPreference(
            endpoints: EndpointPreference(
              entries: [
                EndpointPreferenceEntry(
                  renderId: 'ghost-airpods',
                  captures: [EndpointPreferenceCapture(id: 'ghost-airpods-in')],
                ),
                EndpointPreferenceEntry(
                  renderId: 'speaker-out',
                  captures: [EndpointPreferenceCapture(id: 'speaker-in')],
                ),
              ],
            ),
          ),
        );
        expect(session.diagnostics.desired.captureId, 'speaker-in');
      },
    );

    test('bindPreference supplies the next start', () async {
      final first = await ready();
      await first.stop();
      await manager.bindPreference(_handsetFirst);
      final next = await ready();
      expect(next.diagnostics.desired.captureId, 'handset-in');
    });
  });

  group('live Endpoint preference', () {
    const usb = [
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
    ];
    const usbFirst = EndpointPreference(
      entries: [
        EndpointPreferenceEntry(
          renderId: 'usb-out',
          captures: [EndpointPreferenceCapture(id: 'usb-in')],
        ),
        EndpointPreferenceEntry(
          renderId: 'speaker-out',
          captures: [EndpointPreferenceCapture(id: 'speaker-in')],
        ),
      ],
    );
    const speakerOnly = EndpointPreference(
      entries: [
        EndpointPreferenceEntry(
          renderId: 'speaker-out',
          captures: [EndpointPreferenceCapture(id: 'speaker-in')],
        ),
      ],
    );

    Future<Session> speakerSession() async {
      await manager.bindPreference(speakerOnly);
      final session = await ready();
      expect(session.diagnostics.desired.captureId, 'speaker-in');
      return session;
    }

    test(
      'a new first device becomes the route of the running Session',
      () async {
        final session = await speakerSession();
        final frames = <Uint8List>[];
        final sub = session.capture.listen(frames.add);
        platform.feedCapture(_voiceFrame());
        await _eventLoopTurn();
        final statuses = <SessionStatus>[];
        final statusSub = session.statuses.listen(statuses.add);
        final starts = platform.startNativeCalls;
        final resets = platform.resetNativeCalls;
        final generation = session.diagnostics.selectionGeneration;
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        expect(session.diagnostics.desired.renderId, 'speaker-out');

        await manager.bindPreference(usbFirst);
        await _eventLoopTurn();

        expect(manager.session, same(session));
        expect(session.isStopped, isFalse);
        expect(session.isStopping, isFalse);
        expect(session.diagnostics.desired.captureId, 'usb-in');
        expect(session.diagnostics.desired.renderId, 'usb-out');
        expect(session.diagnostics.preferenceControlled, isTrue);
        expect(platform.selectedCaptureId, 'usb-in');
        expect(platform.selectedRenderId, 'usb-out');
        expect(
          session.diagnostics.selectionGeneration,
          greaterThan(generation),
        );
        expect(platform.startNativeCalls, starts);
        expect(platform.resetNativeCalls, resets);
        expect(platform.nativeRunning, isTrue);
        expect(
          statuses.where((status) => status.code == SessionStatusCode.stopped),
          isEmpty,
        );

        final before = frames.length;
        platform.feedCapture(_voiceFrame());
        await _eventLoopTurn();
        expect(frames.length, greaterThan(before));
        await sub.cancel();
        await statusSub.cancel();
      },
    );

    test('the route change is logged at Info with both ids', () async {
      final records = <LogRecord>[];
      final logger = Logger.detached('live-pref')..level = Level.ALL;
      final logSub = logger.onRecord.listen(records.add);
      final logged = CommunicationsManager(platform: platform, logger: logger);
      await logged.bindPreference(speakerOnly);
      final session = ((await logged.start()) as StartReady).session;
      platform.publishCatalog([...platform.catalog, ...usb]);
      await _eventLoopTurn();
      records.clear();

      await logged.bindPreference(usbFirst);
      await _eventLoopTurn();

      final lines = [for (final record in records) record.message];
      expect(records.map((record) => record.level), everyElement(Level.INFO));
      expect(
        lines.where(
          (line) =>
              line.startsWith('pipeline.route.desired') &&
              line.contains('captureId=usb-in') &&
              line.contains('renderId=usb-out') &&
              line.contains('cause=preference'),
        ),
        hasLength(1),
      );
      expect(
        lines.where(
          (line) =>
              line.startsWith('pipeline.route.applied') &&
              line.contains('captureId=usb-in') &&
              line.contains('renderId=usb-out'),
        ),
        hasLength(1),
      );
      await session.stop();
      await logSub.cancel();
    });

    test('an Explicit pick still wins over the new order', () async {
      final session = await speakerSession();
      platform.publishCatalog([...platform.catalog, ...usb]);
      await _eventLoopTurn();
      await session.select(captureId: 'handset-in', renderId: 'handset-out');
      expect(session.diagnostics.preferenceControlled, isFalse);

      await manager.bindPreference(usbFirst);
      await _eventLoopTurn();

      expect(manager.session, same(session));
      expect(session.diagnostics.desired.captureId, 'handset-in');
      expect(session.diagnostics.desired.renderId, 'handset-out');
      expect(session.diagnostics.preferenceControlled, isFalse);
      expect(platform.selectedRenderId, 'handset-out');
    });

    test('the same order applies nothing', () async {
      final session = await speakerSession();
      final selects = platform.selectEndpointsCalls;
      final generation = session.diagnostics.selectionGeneration;

      await manager.bindPreference(speakerOnly);
      await _eventLoopTurn();

      expect(platform.selectEndpointsCalls, selects);
      expect(session.diagnostics.selectionGeneration, generation);
      expect(session.diagnostics.desired.captureId, 'speaker-in');
      expect(manager.session, same(session));
    });

    test('a Session with its own order keeps it', () async {
      final session = await ready(
        preference: const SessionPreference(endpoints: speakerOnly),
      );
      platform.publishCatalog([...platform.catalog, ...usb]);
      await _eventLoopTurn();
      final selects = platform.selectEndpointsCalls;

      await manager.bindPreference(usbFirst);
      await _eventLoopTurn();

      expect(manager.session, same(session));
      expect(session.diagnostics.desired.captureId, 'speaker-in');
      expect(platform.selectEndpointsCalls, selects);
    });

    test(
      'a Session started from another Session settings keeps following the bound order',
      () async {
        final lobby = await speakerSession();
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        final settings = lobby.settings;
        expect(settings.preference.endpoints.isEmpty, isTrue);
        expect(settings.preference.captureId, isNull);
        expect(settings.preference.renderId, isNull);
        await lobby.stop();
        final meeting =
            ((await manager.start(settings: settings, purpose: 'meeting'))
                    as StartReady)
                .session;
        expect(meeting.diagnostics.preferenceControlled, isTrue);
        expect(meeting.diagnostics.desired.captureId, 'speaker-in');

        await manager.bindPreference(usbFirst);
        await _eventLoopTurn();

        expect(meeting.diagnostics.desired.captureId, 'usb-in');
        expect(meeting.diagnostics.desired.renderId, 'usb-out');
        expect(platform.selectedRenderId, 'usb-out');
      },
    );

    test(
      'Session settings carry an Explicit pick and the Session own order',
      () async {
        final session = await ready(
          preference: const SessionPreference(endpoints: speakerOnly),
        );
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        expect(session.settings.preference.captureId, isNull);
        expect(session.settings.preference.endpoints, speakerOnly);

        await session.select(captureId: 'usb-in', renderId: 'usb-out');

        expect(session.settings.preference.captureId, 'usb-in');
        expect(session.settings.preference.renderId, 'usb-out');
        expect(session.settings.preference.endpoints, speakerOnly);
      },
    );

    test(
      'a capture-only pick keeps the render, so a new first render does not take over',
      () async {
        final session = await speakerSession();
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        await session.select(captureId: 'handset-in');
        expect(session.diagnostics.desired.renderId, 'speaker-out');

        await manager.bindPreference(usbFirst);
        await _eventLoopTurn();

        expect(session.diagnostics.desired.captureId, 'handset-in');
        expect(session.diagnostics.desired.renderId, 'speaker-out');
        expect(session.diagnostics.preferenceControlled, isFalse);
      },
    );

    test(
      'the same order again applies nothing, with or without an Explicit pick',
      () async {
        final session = await speakerSession();
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        await manager.bindPreference(usbFirst);
        await _eventLoopTurn();
        expect(session.diagnostics.desired.captureId, 'usb-in');
        var selects = platform.selectEndpointsCalls;
        var generation = session.diagnostics.selectionGeneration;

        await manager.bindPreference(usbFirst);
        await _eventLoopTurn();

        expect(platform.selectEndpointsCalls, selects);
        expect(session.diagnostics.selectionGeneration, generation);

        await session.select(captureId: 'handset-in', renderId: 'handset-out');
        await manager.bindPreference(speakerOnly);
        await _eventLoopTurn();
        selects = platform.selectEndpointsCalls;
        generation = session.diagnostics.selectionGeneration;

        await manager.bindPreference(speakerOnly);
        await _eventLoopTurn();

        expect(platform.selectEndpointsCalls, selects);
        expect(session.diagnostics.selectionGeneration, generation);
        expect(session.diagnostics.desired.captureId, 'handset-in');
      },
    );

    test(
      'an order with nothing present reports no usable Pair, keeps the route, and takes the device when it appears',
      () async {
        final session = await speakerSession();
        final frames = <Uint8List>[];
        final sub = session.capture.listen(frames.add);
        const usbOnly = EndpointPreference(
          entries: [
            EndpointPreferenceEntry(
              renderId: 'usb-out',
              captures: [EndpointPreferenceCapture(id: 'usb-in')],
            ),
          ],
        );
        final selects = platform.selectEndpointsCalls;

        await manager.bindPreference(usbOnly);
        await _eventLoopTurn();

        expect(session.status.code, SessionStatusCode.noUsablePair);
        expect(platform.selectEndpointsCalls, selects);
        expect(platform.selectedRenderId, 'speaker-out');
        expect(session.isStopped, isFalse);
        expect(platform.nativeRunning, isTrue);
        platform.feedCapture(_voiceFrame());
        await _eventLoopTurn();
        expect(frames, isNotEmpty);

        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();

        expect(session.diagnostics.desired.captureId, 'usb-in');
        expect(platform.selectedRenderId, 'usb-out');
        expect(session.status.code, isNot(SessionStatusCode.noUsablePair));
        await sub.cancel();
      },
    );

    test(
      'a catalog change that leaves nothing present ends the same way',
      () async {
        platform.publishCatalog([...platform.catalog, ...usb]);
        await manager.bindPreference(
          const EndpointPreference(
            entries: [
              EndpointPreferenceEntry(
                renderId: 'usb-out',
                captures: [EndpointPreferenceCapture(id: 'usb-in')],
              ),
            ],
          ),
        );
        final session = await ready();
        expect(session.diagnostics.desired.captureId, 'usb-in');
        final selects = platform.selectEndpointsCalls;

        platform.publishCatalog(FakeCommunicationsPlatform.defaultCatalog);
        await _eventLoopTurn();

        expect(session.status.code, SessionStatusCode.noUsablePair);
        expect(platform.selectEndpointsCalls, selects);
        expect(session.isStopped, isFalse);
      },
    );

    test(
      'a paused Session takes the new order at resume, not on the paused graph',
      () async {
        final session = await speakerSession();
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        await session.pause();
        final selects = platform.selectEndpointsCalls;

        await manager.bindPreference(usbFirst);
        await _eventLoopTurn();

        expect(session.isPaused, isTrue);
        expect(platform.selectEndpointsCalls, selects);
        expect(session.diagnostics.desired.captureId, 'usb-in');
        expect(session.status.code, SessionStatusCode.paused);

        await session.resume();
        await _eventLoopTurn();

        expect(session.isPaused, isFalse);
        expect(platform.selectedCaptureId, 'usb-in');
        expect(platform.selectedRenderId, 'usb-out');
        expect(session.diagnostics.observedMatchesDesired, isTrue);
      },
    );

    test(
      'a failed route change is logged and does not fail the bind',
      () async {
        final records = <LogRecord>[];
        final logger = Logger.detached('live-pref-fail')..level = Level.ALL;
        final logSub = logger.onRecord.listen(records.add);
        final logged = CommunicationsManager(
          platform: platform,
          logger: logger,
        );
        await logged.bindPreference(speakerOnly);
        final session = ((await logged.start()) as StartReady).session;
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        platform.selectEndpointsError = _routeFailed();

        await logged.bindPreference(usbFirst);
        await _eventLoopTurn();

        expect(logged.boundPreference, usbFirst);
        expect(session.isStopped, isFalse);
        final failures = records.where(
          (record) =>
              record.message == 'pipeline.preference.bound result=selectFailed',
        );
        expect(failures, hasLength(1));
        expect(failures.single.level, Level.WARNING);
        expect(failures.single.error, isA<PlatformException>());
        expect(session.diagnostics.observedMatchesDesired, isFalse);
        expect(session.status.code, isNot(SessionStatusCode.stopped));
        platform.selectEndpointsError = null;
        await session.stop();
        await logSub.cancel();
      },
    );

    test('a failed route change on a live bind is retried', () async {
      Session.convergenceDeadline = const Duration(milliseconds: 300);
      final session = await speakerSession();
      platform.publishCatalog([...platform.catalog, ...usb]);
      await _eventLoopTurn();
      platform.selectEndpointsError = _routeFailed();

      await manager.bindPreference(usbFirst);
      await _eventLoopTurn();
      expect(session.diagnostics.observedMatchesDesired, isFalse);
      platform.selectEndpointsError = null;

      await _waitUntil(
        () => session.diagnostics.observedMatchesDesired,
        description: 'the failed bind is retried by convergence',
      );
      expect(platform.selectedCaptureId, 'usb-in');
      expect(platform.selectedRenderId, 'usb-out');
      expect(session.status.code, isNot(SessionStatusCode.routeMismatch));
    });

    test(
      'a failed route change at resume is logged, published, and retried',
      () async {
        Session.convergenceDeadline = const Duration(milliseconds: 300);
        final records = <LogRecord>[];
        final logger = Logger.detached('live-pref-resume')..level = Level.ALL;
        final logSub = logger.onRecord.listen(records.add);
        final logged = CommunicationsManager(
          platform: platform,
          logger: logger,
        );
        await logged.bindPreference(speakerOnly);
        final session = ((await logged.start()) as StartReady).session;
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        await session.pause();
        await logged.bindPreference(usbFirst);
        await _eventLoopTurn();
        expect(session.status.code, SessionStatusCode.paused);
        platform.selectEndpointsError = _routeFailed();

        await session.resume();
        await _eventLoopTurn();

        final failures = records.where(
          (record) =>
              record.message ==
              'pipeline.route.applied result=selectFailed attempt=1',
        );
        expect(failures, hasLength(1));
        expect(failures.single.level, Level.WARNING);
        expect(failures.single.error, isA<PlatformException>());
        expect(session.isPaused, isFalse);
        expect(session.status.code, isNot(SessionStatusCode.paused));
        expect(session.diagnostics.observedMatchesDesired, isFalse);
        platform.selectEndpointsError = null;
        await _waitUntil(
          () => session.diagnostics.observedMatchesDesired,
          description: 'the failed resume apply is retried by convergence',
        );
        expect(platform.selectedCaptureId, 'usb-in');
        await session.stop();
        await logSub.cancel();
      },
    );

    test(
      'a failed route change on a catalog push is logged, published, retried',
      () async {
        Session.convergenceDeadline = const Duration(milliseconds: 1500);
        final records = <LogRecord>[];
        final logger = Logger.detached('live-catalog-fail')..level = Level.ALL;
        final logSub = logger.onRecord.listen(records.add);
        final logged = CommunicationsManager(
          platform: platform,
          logger: logger,
        );
        await logged.bindPreference(usbFirst);
        final session = ((await logged.start()) as StartReady).session;
        expect(session.diagnostics.desired.captureId, 'speaker-in');
        final statuses = <SessionStatus>[];
        final statusSub = session.statuses.listen(statuses.add);
        platform.selectEndpointsError = _routeFailed();

        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();

        final failures = records.where(
          (record) => record.message == 'pipeline.catalog result=selectFailed',
        );
        expect(failures, hasLength(1));
        expect(failures.single.level, Level.WARNING);
        expect(failures.single.error, isA<PlatformException>());
        expect(session.diagnostics.desired.captureId, 'usb-in');
        expect(session.diagnostics.observedMatchesDesired, isFalse);
        expect(statuses, isNotEmpty);
        expect(
          statuses.last.generation,
          session.diagnostics.selectionGeneration,
        );
        expect(session.isStopped, isFalse);
        platform.selectEndpointsError = null;
        await _waitUntil(
          () => session.diagnostics.observedMatchesDesired,
          description: 'the failed catalog apply is retried by convergence',
        );
        expect(platform.selectedCaptureId, 'usb-in');
        expect(platform.selectedRenderId, 'usb-out');
        await statusSub.cancel();
        await session.stop();
        await logSub.cancel();
      },
    );

    test('a persistent select error on the convergence walk-on is logged, '
        'published, and retried', () async {
      Session.convergenceDeadline = const Duration(milliseconds: 300);
      final records = <LogRecord>[];
      final logger = Logger.detached('walk-on-fail')..level = Level.ALL;
      final logSub = logger.onRecord.listen(records.add);
      final logged = CommunicationsManager(platform: platform, logger: logger);
      final session = ((await logged.start()) as StartReady).session;
      expect(session.diagnostics.desired.captureId, 'airpods-in');
      final statuses = <SessionStatus>[];
      final statusSub = session.statuses.listen(statuses.add);
      platform.selectEndpointsError = _routeFailed();

      platform.osRouteController.add(
        const OsRouteChange(captureId: 'handset-in', renderId: 'handset-out'),
      );
      await _waitUntil(
        () => records.any(
          (record) =>
              record.message == 'pipeline.route.applied result=selectFailed',
        ),
        description: 'the walk-on select failure is logged',
      );

      final failure = records.firstWhere(
        (record) =>
            record.message == 'pipeline.route.applied result=selectFailed',
      );
      expect(failure.level, Level.WARNING);
      expect(failure.error, isA<PlatformException>());
      expect(session.diagnostics.desired.captureId, isNot('airpods-in'));
      expect(session.diagnostics.observedMatchesDesired, isFalse);
      expect(statuses.last.generation, session.diagnostics.selectionGeneration);
      expect(session.isStopped, isFalse);
      platform.selectEndpointsError = null;
      await _waitUntil(
        () => session.diagnostics.observedMatchesDesired,
        description: 'the failed walk-on is retried by convergence',
      );
      expect(session.status.code, isNot(SessionStatusCode.stopped));
      await statusSub.cancel();
      await session.stop();
      await logSub.cancel();
    });

    test(
      'select propagates a failed route change, publishes it, and retries',
      () async {
        Session.convergenceDeadline = const Duration(milliseconds: 1500);
        final session = await speakerSession();
        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();
        platform.selectEndpointsError = _routeFailed();

        await expectLater(
          session.select(renderId: 'usb-out'),
          throwsA(isA<PlatformException>()),
        );

        expect(session.isStopped, isFalse);
        expect(session.diagnostics.desired.renderId, 'usb-out');
        expect(session.diagnostics.observedMatchesDesired, isFalse);
        expect(
          session.status.generation,
          session.diagnostics.selectionGeneration,
        );
        platform.selectEndpointsError = null;
        await _waitUntil(
          () => session.diagnostics.observedMatchesDesired,
          description: 'the failed select is retried by convergence',
        );
        expect(platform.selectedRenderId, 'usb-out');
      },
    );

    test('a non-PlatformException Exception is a route failure too', () async {
      Session.convergenceDeadline = const Duration(milliseconds: 1500);
      final records = <LogRecord>[];
      final logger = Logger.detached('select-timeout')..level = Level.ALL;
      final logSub = logger.onRecord.listen(records.add);
      final logged = CommunicationsManager(platform: platform, logger: logger);
      await logged.bindPreference(usbFirst);
      final session = ((await logged.start()) as StartReady).session;
      platform.selectEndpointsError = TimeoutException('route');

      platform.publishCatalog([...platform.catalog, ...usb]);
      await _eventLoopTurn();

      final failures = records.where(
        (record) => record.message == 'pipeline.catalog result=selectFailed',
      );
      expect(failures, hasLength(1));
      expect(failures.single.error, isA<TimeoutException>());
      expect(session.isStopped, isFalse);
      platform.selectEndpointsError = null;
      await _waitUntil(
        () => session.diagnostics.observedMatchesDesired,
        description: 'the timed-out apply is retried by convergence',
      );
      await session.stop();
      await logSub.cancel();
    });

    test('a programming Error on a catalog push is not logged as selectFailed, '
        'but the status is published and convergence is re-armed', () async {
      Session.convergenceDeadline = const Duration(milliseconds: 1500);
      final records = <LogRecord>[];
      final logger = Logger.detached('select-bug')..level = Level.ALL;
      final logSub = logger.onRecord.listen(records.add);
      final uncaught = <Object>[];
      await runZonedGuarded(() async {
        final logged = CommunicationsManager(
          platform: platform,
          logger: logger,
        );
        await logged.bindPreference(usbFirst);
        final session = ((await logged.start()) as StartReady).session;
        platform.selectEndpointsError = StateError('a bug, not a route');

        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();

        expect(
          session.status.generation,
          session.diagnostics.selectionGeneration,
        );
        expect(session.diagnostics.observedMatchesDesired, isFalse);
        platform.selectEndpointsError = null;
        await _waitUntil(
          () => session.diagnostics.observedMatchesDesired,
          description: 'convergence is re-armed after the bug',
        );
        await session.stop();
      }, (error, stack) => uncaught.add(error));

      expect(uncaught, [isA<StateError>()]);
      expect(
        records.where((record) => record.message.contains('selectFailed')),
        isEmpty,
      );
      await logSub.cancel();
    });

    test(
      'a programming Error during a convergence attempt does not stall it',
      () async {
        Session.convergenceDeadline = const Duration(milliseconds: 1500);
        final uncaught = <Object>[];
        await runZonedGuarded(() async {
          final session = await ready();
          expect(session.diagnostics.desired.captureId, 'airpods-in');
          platform.selectEndpointsError = StateError('a bug, not a route');
          final selects = platform.selectEndpointsCalls;

          platform.osRouteController.add(
            const OsRouteChange(
              captureId: 'handset-in',
              renderId: 'handset-out',
            ),
          );
          await _waitUntil(
            () => platform.selectEndpointsCalls > selects,
            description: 'the first convergence attempt runs',
          );
          platform.selectEndpointsError = null;

          await _waitUntil(
            () => session.diagnostics.observedMatchesDesired,
            description: 'convergence went on after the Error',
          );
        }, (error, stack) => uncaught.add(error));

        expect(uncaught, isNotEmpty);
        expect(uncaught, everyElement(isA<StateError>()));
      },
    );

    test(
      'a paused catalog change updates Desired and applies at resume',
      () async {
        await manager.bindPreference(usbFirst);
        final session = await ready();
        expect(session.diagnostics.desired.captureId, 'speaker-in');
        await session.pause();
        final selects = platform.selectEndpointsCalls;

        platform.publishCatalog([...platform.catalog, ...usb]);
        await _eventLoopTurn();

        expect(session.diagnostics.desired.captureId, 'usb-in');
        expect(platform.selectEndpointsCalls, selects);
        expect(session.status.code, SessionStatusCode.paused);

        await session.resume();
        await _eventLoopTurn();

        expect(platform.selectedCaptureId, 'usb-in');
        expect(platform.selectedRenderId, 'usb-out');
        expect(session.diagnostics.observedMatchesDesired, isTrue);
      },
    );

    test('a paused select updates Desired and applies at resume', () async {
      final session = await speakerSession();
      platform.publishCatalog([...platform.catalog, ...usb]);
      await _eventLoopTurn();
      await session.pause();
      final selects = platform.selectEndpointsCalls;

      await session.select(captureId: 'usb-in', renderId: 'usb-out');

      expect(session.diagnostics.desired.captureId, 'usb-in');
      expect(session.diagnostics.preferenceControlled, isFalse);
      expect(platform.selectEndpointsCalls, selects);
      expect(session.status.code, SessionStatusCode.paused);

      await session.resume();
      await _eventLoopTurn();

      expect(platform.selectedCaptureId, 'usb-in');
      expect(platform.selectedRenderId, 'usb-out');
      expect(session.diagnostics.observedMatchesDesired, isTrue);
    });
  });

  group('directed Sessions', () {
    test('competing start names the active Session purpose', () async {
      await ready(purpose: 'scribe');
      final second = await manager.start(purpose: 'review');
      expect(second, isA<StartAlreadyActive>());
      expect((second as StartAlreadyActive).purpose, 'scribe');
    });

    test('playback-only does not request the microphone', () async {
      platform.permission = MicrophonePermission.denied;
      final result = await manager.start(
        direction: SessionDirection.playbackOnly,
        purpose: 'review',
      );
      expect(result, isA<StartReady>());
      expect(platform.permissionRequests, 0);
      expect(
        (result as StartReady).session.direction,
        SessionDirection.playbackOnly,
      );
    });

    test('capture-only play is a no-op', () async {
      final session = await ready(direction: SessionDirection.captureOnly);
      await session.play(Uint8List.fromList([1, 2, 3, 4]));
      expect(platform.played, isEmpty);
      expect(session.direction, SessionDirection.captureOnly);
    });

    test('capture-only does not acquire unused playback', () async {
      final session = await ready(direction: SessionDirection.captureOnly);
      expect(platform.selectedRenderId, isNull);
      expect(session.diagnostics.desired.renderId, isNull);
      expect(session.diagnostics.nativePlaybackFormat, isNull);
    });

    test('playback-only does not acquire unused capture', () async {
      final session = await ready(direction: SessionDirection.playbackOnly);
      expect(platform.selectedCaptureId, isNull);
      expect(session.diagnostics.desired.captureId, isNull);
      expect(session.diagnostics.nativeCaptureFormat, isNull);
      expect(platform.permissionRequests, 0);
    });

    test(
      'playback-only is playbackReady after the graph is Observed',
      () async {
        final session = await ready(direction: SessionDirection.playbackOnly);
        expect(session.status.code, SessionStatusCode.playbackReady);
        expect(session.diagnostics.nativePlaybackFormat, isNotNull);
      },
    );

    test('capture-only is captureLive after frames arrive', () async {
      final session = await ready(direction: SessionDirection.captureOnly);
      expect(session.status.code, SessionStatusCode.starting);
      platform.feedCapture(_voiceFrame());
      await _eventLoopTurn();
      expect(session.status.code, SessionStatusCode.captureLive);
    });
  });

  group('status and diagnostics', () {
    test('late status subscriber receives the current snapshot', () async {
      final session = await ready(purpose: 'scribe');
      expect(session.status.code, SessionStatusCode.starting);
      expect(session.status.severity, StatusSeverity.warning);

      platform.feedCapture(_voiceFrame());
      await _eventLoopTurn();
      expect(session.status.code, SessionStatusCode.ready);
      expect(session.status.severity, StatusSeverity.success);

      final seen = <SessionStatus>[];
      final sub = session.statuses.listen(seen.add);
      await _eventLoopTurn();
      expect(seen, isNotEmpty);
      expect(seen.first.code, SessionStatusCode.ready);
      expect(seen.first.purpose, 'scribe');
      await sub.cancel();
    });

    test(
      'diagnostics keep Desired when OS reports a different Observed Pair',
      () async {
        final session = await ready();
        await session.select(captureId: 'airpods-in', renderId: 'speaker-out');
        expect(session.diagnostics.desired.captureId, 'airpods-in');
        expect(session.diagnostics.desired.renderId, 'speaker-out');
        expect(session.diagnostics.applied.renderId, 'speaker-out');

        platform.osRouteController.add(
          const OsRouteChange(captureId: 'airpods-in', renderId: 'airpods-out'),
        );
        await _eventLoopTurn();
        expect(session.diagnostics.desired.renderId, 'speaker-out');
        expect(session.diagnostics.observed.renderId, 'airpods-out');
        expect(session.diagnostics.observedMatchesDesired, isFalse);
        expect(session.status.code, isNot(SessionStatusCode.ready));
      },
    );

    test('command completion does not mark Observed as matching', () async {
      platform.observeOnApply = false;
      final session = await ready();
      expect(session.diagnostics.desired.captureId, 'airpods-in');
      expect(session.diagnostics.applied.captureId, 'airpods-in');
      expect(session.diagnostics.observed.captureId, isNull);
      expect(session.diagnostics.observedMatchesDesired, isFalse);
      platform.feedCapture(_voiceFrame());
      await _eventLoopTurn();
      expect(session.status.code, isNot(SessionStatusCode.ready));
    });

    test(
      'OS mismatch reasserts Desired at most three times then faults',
      () async {
        Session.convergenceDeadline = const Duration(milliseconds: 40);
        platform.observeOnApply = false;
        final session = await ready();
        await session.select(captureId: 'airpods-in', renderId: 'speaker-out');
        final before = platform.selectEndpointsCalls;
        platform.osRouteController.add(
          const OsRouteChange(captureId: 'airpods-in', renderId: 'airpods-out'),
        );
        await _waitUntil(
          () =>
              session.status.code == SessionStatusCode.routeMismatch &&
              session.status.severity == StatusSeverity.error,
          description: 'explicit Desired exhausts to routeMismatch error',
        );
        expect(session.diagnostics.desired.renderId, 'speaker-out');
        expect(session.diagnostics.preferenceControlled, isFalse);
        expect(session.status.code, SessionStatusCode.routeMismatch);
        expect(session.status.severity, StatusSeverity.error);
        expect(session.status.usability, StatusUsability.unusable);
        expect(platform.selectEndpointsCalls - before, lessThanOrEqualTo(3));
        expect(platform.selectEndpointsCalls - before, greaterThan(0));
      },
    );

    test('preference Pair that cannot converge walks downward', () async {
      Session.convergenceDeadline = const Duration(milliseconds: 30);
      platform.observeOnApply = false;
      final session = await ready();
      expect(session.diagnostics.desired.captureId, 'airpods-in');
      platform.osRouteController.add(
        const OsRouteChange(captureId: 'speaker-in', renderId: 'speaker-out'),
      );
      await _waitUntil(
        () => session.diagnostics.desired.captureId != 'airpods-in',
        description: 'preference walk off airpods-in',
      );
      expect(session.diagnostics.desired.captureId, isNot('airpods-in'));
      expect(session.diagnostics.preferenceControlled, isTrue);
    });

    test(
      'self-generated Observed matching Desired does not loop select',
      () async {
        final session = await ready();
        final before = platform.selectEndpointsCalls;
        platform.osRouteController.add(
          OsRouteChange(
            captureId: session.diagnostics.desired.captureId,
            renderId: session.diagnostics.desired.renderId,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(platform.selectEndpointsCalls, before);
        expect(session.diagnostics.observedMatchesDesired, isTrue);
      },
    );

    test('diagnostics expose capture cadence without audio bytes', () async {
      final session = await ready();
      final before = session.diagnostics;
      expect(before.captureFrameCount, 0);
      expect(before.edgeCaptureFormat, AudioFormat.pcm16le24k);
      platform.feedCapture(_voiceFrame());
      await _eventLoopTurn();
      expect(session.diagnostics.captureFrameCount, 1);
      expect(session.diagnostics.recentRms, greaterThan(0));
      expect(session.diagnostics.lastCaptureAt, isNotNull);
    });
  });

  group('pipeline logs', () {
    test(
      'start through capture emits structured codes without audio bytes',
      () async {
        final records = <String>[];
        final sub = PipelineLog.listen((record) => records.add(record.message));
        final session = await ready(purpose: 'scribe');
        platform.feedCapture(_voiceFrame());
        await _eventLoopTurn();
        await session.play(Uint8List.fromList([1, 2, 3, 4]));
        await session.stop();
        await sub.cancel();

        final codes = records.map((line) => PipelineLog.parse(line)['code']);
        expect(codes, contains(PipelineLog.startRequested));
        expect(codes, contains(PipelineLog.permission));
        expect(codes, contains(PipelineLog.catalog));
        expect(codes, contains(PipelineLog.preferenceResolved));
        expect(codes, contains(PipelineLog.nativeStart));
        expect(codes, contains(PipelineLog.desired));
        expect(codes, contains(PipelineLog.applied));
        expect(codes, contains(PipelineLog.observed));
        expect(codes, contains(PipelineLog.status));
        expect(codes, contains(PipelineLog.isolation));
        expect(codes, contains(PipelineLog.capture));
        expect(codes, contains(PipelineLog.playback));
        expect(codes, contains(PipelineLog.stopped));
        expect(records.any((line) => line.contains('state=required')), isTrue);
        expect(records.any((line) => line.contains('purpose=scribe')), isTrue);
        expect(records.any((line) => line.contains('frames=1')), isTrue);
        expect(
          records.any(
            (line) => line.contains(String.fromCharCodes([1, 2, 3, 4])),
          ),
          isFalse,
        );
      },
    );
  });
}

const _handsetFirst = EndpointPreference(
  entries: [
    EndpointPreferenceEntry(
      renderId: 'handset-out',
      captures: [EndpointPreferenceCapture(id: 'handset-in')],
    ),
  ],
);

Future<void> _eventLoopTurn() => Future<void>.delayed(Duration.zero);

/// Poll until [condition], instead of guessing Timer/CI wall-clock delay.
Future<void> _waitUntil(
  bool Function() condition, {
  required String description,
  Duration timeout = const Duration(seconds: 2),
  Duration poll = const Duration(milliseconds: 10),
}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed >= timeout) {
      fail(
        'Timed out waiting for $description after ${timeout.inMilliseconds}ms',
      );
    }
    await Future<void>.delayed(poll);
  }
}

Uint8List _voiceFrame() {
  const sampleRate = 24000;
  const hz = 700.0;
  const amplitude = 14000;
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

/// What a method-channel adapter throws when the OS refuses a route change.
PlatformException _routeFailed() =>
    PlatformException(code: 'route_failed', message: 'selectEndpoints failed');
