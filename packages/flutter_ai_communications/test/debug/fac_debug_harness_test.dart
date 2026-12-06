import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

import 'manual_clock.dart';
import 'pcm_fixtures.dart';

bool isInjectedEndpoint(Endpoint endpoint) =>
    FacDebugEndpoints.isVirtual(endpoint.id);

final isInjected = predicate<Endpoint>(
  isInjectedEndpoint,
  'an injected Endpoint',
);

void main() {
  late FakeCommunicationsPlatform platform;
  late CommunicationsManager manager;
  late Map<String, FacExtensionHandler> registered;
  late ManualClock clock;

  void register(String name, FacExtensionHandler handler) =>
      registered[name] = handler;

  setUp(() {
    FlutterAiCommunicationsPlatform.debugReset();
    platform = FakeCommunicationsPlatform();
    FlutterAiCommunicationsPlatform.instance = platform;
    manager = CommunicationsManager(platform: platform);
    registered = {};
    clock = ManualClock();
  });

  tearDown(() async {
    await manager.session?.stop();
    FacDebugHarness.uninstall();
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  Future<Map<String, Object?>> call(
    String name,
    Map<String, String> params,
  ) async {
    final response = await registered[name]!(name, params);
    return jsonDecode(response.result!) as Map<String, Object?>;
  }

  Future<Map<String, Object?>> inject(Map<String, String> params) =>
      call(FacDebugHarness.injectExtension, params);

  /// An installed harness whose source a Session is reading, without starting
  /// a Session.
  FacDebugHandle install({FacDebugOptions? options}) {
    final effective = options ?? const FacDebugOptions();
    final handle = FacDebugHarness.installWith(
      manager,
      debugMode: true,
      register: register,
      options: effective,
      // Frames and the rate window move only when the test says so.
      source: InjectedCaptureSource(
        frameDuration: effective.effectiveFrameDuration,
        maxQueued: effective.effectiveMaxQueued,
        periodic: clock.periodic,
      ),
      clock: () => clock.now,
    )!;
    handle.source.frames(AudioFormat.pcm16le24k).listen((_) {});
    return handle;
  }

  group('a path that is not an opted-in debug build registers nothing', () {
    test('a non-debug build', () async {
      final handle = FacDebugHarness.installWith(
        manager,
        debugMode: false,
        register: register,
      );

      expect(handle, isNull);
      expect(registered, isEmpty);
      expect(FacDebugHarness.current, isNull);
      expect(await manager.endpoints(), isNot(contains(isInjected)));
    });

    test('a debug build whose host narrowed it off', () async {
      final handle = FacDebugHarness.installWith(
        manager,
        debugMode: true,
        register: register,
        options: const FacDebugOptions(enabled: false),
      );

      expect(handle, isNull);
      expect(registered, isEmpty);
      expect(await manager.endpoints(), isNot(contains(isInjected)));
    });

    test(
      'a Session is live: nothing is installed, nothing registered',
      () async {
        final started = await manager.start();
        expect(started, isA<StartReady>());

        final handle = FacDebugHarness.installWith(
          manager,
          debugMode: true,
          register: register,
        );

        expect(handle, isNull);
        expect(registered, isEmpty);
        await (started as StartReady).session.stop();
      },
    );
  });

  group('install in a debug build', () {
    test(
      'lists the injected Endpoints and opens exactly six extensions',
      () async {
        final handle = FacDebugHarness.installWith(
          manager,
          debugMode: true,
          register: register,
        );

        expect(handle, isNotNull);
        expect(FacDebugHarness.current, same(handle));
        expect(
          registered.keys,
          unorderedEquals([
            'ext.fac.inject',
            'ext.fac.injectCamera',
            'ext.fac.injectScreen',
            'ext.fac.playback',
            'ext.fac.override',
            'ext.fac.info',
          ]),
        );
        final catalog = await manager.endpoints();
        expect(catalog.where(isInjectedEndpoint).map((e) => e.id), [
          FacDebugEndpoints.captureId,
          FacDebugEndpoints.renderId,
        ]);
        // The real catalog is still there, ahead of them.
        expect(
          catalog.length,
          FakeCommunicationsPlatform.defaultCatalog.length + 2,
        );
      },
    );

    test(
      'the host supplies the display names; the library holds none',
      () async {
        FacDebugHarness.installWith(
          manager,
          debugMode: true,
          register: register,
          options: const FacDebugOptions(
            captureName: 'Injected microphone (test)',
            renderName: 'Injected output (silent, test)',
          ),
        );
        final injected = (await manager.endpoints())
            .where(isInjectedEndpoint)
            .toList();

        expect(injected.map((e) => e.name), [
          'Injected microphone (test)',
          'Injected output (silent, test)',
        ]);
        expect(injected.map((e) => e.pairId).toSet(), hasLength(1));
      },
    );

    test('without names the Endpoints show their ids', () async {
      FacDebugHarness.installWith(manager, debugMode: true, register: register);
      final injected = (await manager.endpoints()).where(isInjectedEndpoint);

      expect(injected.map((e) => e.name), injected.map((e) => e.id));
    });

    test('the live catalog stream carries them, first', () async {
      FacDebugHarness.installWith(manager, debugMode: true, register: register);

      final first = await manager.endpointCatalog.first;

      expect(first.where(isInjectedEndpoint), hasLength(2));
    });

    test(
      'a second install moves the harness and restores the first manager',
      () async {
        final other = FakeCommunicationsPlatform();
        addTearDown(other.dispose);
        final otherManager = CommunicationsManager(platform: other);

        FacDebugHarness.installWith(
          manager,
          debugMode: true,
          register: register,
        );
        FacDebugHarness.installWith(
          otherManager,
          debugMode: true,
          register: register,
        );

        expect(await manager.endpoints(), isNot(contains(isInjected)));
        expect(await otherManager.endpoints(), contains(isInjected));
      },
    );

    test(
      'install() is idempotent with the VM service, uninstall restores',
      () async {
        FacDebugHarness.install(manager);
        FacDebugHarness.install(manager);
        expect(await manager.endpoints(), contains(isInjected));

        expect(FacDebugHarness.uninstall(), isTrue);

        expect(await manager.endpoints(), isNot(contains(isInjected)));
        expect(FacDebugHarness.current, isNull);
      },
    );

    test('uninstall keeps everything while a Session is live on it', () async {
      final handle = FacDebugHarness.installWith(
        manager,
        debugMode: true,
        register: register,
      );
      final started = await manager.start(
        preference: const SessionPreference(
          captureId: FacDebugEndpoints.captureId,
          renderId: FacDebugEndpoints.renderId,
        ),
      );
      expect(started, isA<StartReady>());

      expect(FacDebugHarness.uninstall(), isFalse);
      expect(FacDebugHarness.current, same(handle));

      await (started as StartReady).session.stop();
      expect(FacDebugHarness.uninstall(), isTrue);
    });

    test('ext.fac.info reports the state and never a path', () async {
      final directory = Directory.systemTemp.createTempSync('fac-info');
      addTearDown(() => directory.deleteSync(recursive: true));
      install(options: FacDebugOptions(injectDirectory: directory.path));

      final info = await call(FacDebugHarness.infoExtension, {});

      expect(info['ok'], isTrue);
      expect(info['sourceActive'], isTrue);
      expect(info['sessionLive'], isFalse);
      expect(info['virtualSession'], isFalse);
      expect(info['captureFormat'], AudioFormat.pcm16le24k.toString());
      expect(info['frameMs'], 20);
      expect(info['fileInjection'], isTrue);
      expect(info['maxInlineBytes'], FacDebugOptions.defaultMaxInlineBytes);
      expect(info['virtualCaptureId'], FacDebugEndpoints.captureId);
      expect(info['virtualRenderId'], FacDebugEndpoints.renderId);
      expect(info['override'], isNull);
      expect(jsonEncode(info), isNot(contains(directory.path)));
    });

    test('option limits are clamped to the hard ceilings', () async {
      install(
        options: const FacDebugOptions(
          maxInlineBytes: 1 << 40,
          maxFileBytes: 1 << 40,
          maxPlaybackBytes: 1 << 40,
        ),
      );

      final info = await call(FacDebugHarness.infoExtension, {});

      expect(info['maxInlineBytes'], FacDebugOptions.hardMaxInlineBytes);
      expect(info['maxFileBytes'], FacDebugOptions.hardMaxFileBytes);
      expect(info['maxPlaybackBytes'], FacDebugOptions.hardMaxPlaybackBytes);
    });
  });

  group('ext.fac.inject with data', () {
    test('queues base64 PCM at the capture Format', () async {
      final source = install().source;

      final reply = await inject({'data': base64.encode(tonePcm())});

      expect(reply, {'ok': true, 'queuedMs': 100});
      expect(source.queued, const Duration(milliseconds: 100));
    });

    test('queues a base64 WAV of another rate', () async {
      final source = install().source;
      final wav = wavOf(tonePcm(sampleRate: 16000), sampleRate: 16000);

      final reply = await inject({'data': base64.encode(wav), 'kind': 'wav'});

      expect(reply['ok'], isTrue);
      expect(source.queued.inMilliseconds, closeTo(100, 20));
    });

    test('refuses with a code and queues nothing', () async {
      final source = install(
        options: const FacDebugOptions(maxInlineBytes: 1000),
      ).source;
      final good = base64.encode(tonePcm());

      Future<void> refused(Map<String, String> params, String code) async {
        expect(await inject(params), {'ok': false, 'code': code});
        expect(source.queued, Duration.zero);
      }

      await refused({}, 'badParams');
      await refused({'data': good, 'file': 'a.wav'}, 'badParams');
      await refused({'data': good, 'kind': 'mp3'}, 'badParams');
      await refused({'data': good, 'path': '/etc/passwd'}, 'badParams');
      await refused({'data': good}, 'tooLarge');
      await refused({'data': 'x' * 100000}, 'tooLarge');
      await refused({'data': '!!notbase64!!'}, 'badBase64');
      await refused({'data': base64.encode(Uint8List(3))}, 'malformed');
      await refused({'data': base64.encode(Uint8List(0))}, 'malformed');
      await refused({
        'data': base64.encode(Uint8List(20)),
        'kind': 'wav',
      }, 'notWav');
    });

    test('answers noSession when no Session reads the source', () async {
      FacDebugHarness.installWith(manager, debugMode: true, register: register);

      expect(await inject({'data': base64.encode(tonePcm())}), {
        'ok': false,
        'code': 'noSession',
      });
    });

    test('answers queueFull when the clip does not fit', () async {
      final source = install(
        options: const FacDebugOptions(
          maxQueued: Duration(seconds: 1),
          maxCallsPerSecond: 1000,
        ),
      ).source;
      final clip = base64.encode(tonePcm());

      for (var i = 0; i < 10; i++) {
        expect((await inject({'data': clip}))['ok'], isTrue);
      }
      expect(await inject({'data': clip}), {'ok': false, 'code': 'queueFull'});
      expect(source.queued, const Duration(seconds: 1));
    });
  });

  group('ext.fac.inject with a file', () {
    late Directory directory;
    late Directory outside;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('fac-inject');
      outside = Directory.systemTemp.createTempSync('fac-outside');
    });

    tearDown(() {
      directory.deleteSync(recursive: true);
      outside.deleteSync(recursive: true);
    });

    InjectedCaptureSource installWithDirectory({int? maxFileBytes}) => install(
      options: FacDebugOptions(
        injectDirectory: directory.path,
        maxFileBytes: maxFileBytes ?? FacDebugOptions.defaultMaxFileBytes,
      ),
    ).source;

    test('reads a WAV and a raw PCM file by bare name', () async {
      final source = installWithDirectory();
      File('${directory.path}/hello.wav').writeAsBytesSync(wavOf(tonePcm()));
      File('${directory.path}/hello.pcm').writeAsBytesSync(tonePcm());

      expect((await inject({'file': 'hello.wav'}))['ok'], isTrue);
      expect((await inject({'file': 'hello.pcm'}))['ok'], isTrue);
      expect(source.queued, const Duration(milliseconds: 200));
    });

    test('refuses any name that is not a bare file name', () async {
      final source = installWithDirectory();
      File('${outside.path}/secret.wav').writeAsBytesSync(wavOf(tonePcm()));
      File('${directory.path}/a.wav').writeAsBytesSync(wavOf(tonePcm()));
      Directory('${directory.path}/sub').createSync();
      File('${directory.path}/sub/b.wav').writeAsBytesSync(wavOf(tonePcm()));

      for (final name in [
        '../${outside.path.split('/').last}/secret.wav',
        '${outside.path}/secret.wav',
        '/etc/passwd',
        'sub/b.wav',
        r'..\a.wav',
        '..a.wav',
        'a..wav',
        '.hidden.wav',
        'a.wav\u0000.txt',
        'a b.wav',
        '',
        '${'x' * 70}.wav',
        'NUL.wav',
        'con.pcm',
        'COM1.wav',
        'lpt9.x.wav',
      ]) {
        expect(await inject({'file': name}), {
          'ok': false,
          'code': 'badName',
        }, reason: name);
      }
      expect(source.queued, Duration.zero);
    });

    test('refuses a wrong extension and a missing file', () async {
      installWithDirectory();
      File('${directory.path}/a.txt').writeAsBytesSync(Uint8List(8));

      expect(await inject({'file': 'a.txt'}), {'ok': false, 'code': 'badName'});
      expect(await inject({'file': 'gone.wav'}), {
        'ok': false,
        'code': 'notFound',
      });
    });

    test(
      'refuses a symbolic link, inside the directory or out of it',
      () async {
        final source = installWithDirectory();
        File('${directory.path}/real.wav').writeAsBytesSync(wavOf(tonePcm()));
        File('${outside.path}/secret.wav').writeAsBytesSync(wavOf(tonePcm()));
        Link(
          '${directory.path}/inside.wav',
        ).createSync('${directory.path}/real.wav');
        Link(
          '${directory.path}/leak.wav',
        ).createSync('${outside.path}/secret.wav');

        expect(await inject({'file': 'inside.wav'}), {
          'ok': false,
          'code': 'notFound',
        });
        expect(await inject({'file': 'leak.wav'}), {
          'ok': false,
          'code': 'notFound',
        });
        expect(source.queued, Duration.zero);
      },
    );

    test('refuses a directory named like a file', () async {
      installWithDirectory();
      Directory('${directory.path}/dir.wav').createSync();

      expect(await inject({'file': 'dir.wav'}), {
        'ok': false,
        'code': 'notFound',
      });
    });

    test('refuses a file over the limit', () async {
      installWithDirectory(maxFileBytes: 1000);
      File('${directory.path}/big.pcm').writeAsBytesSync(Uint8List(1002));

      expect(await inject({'file': 'big.pcm'}), {
        'ok': false,
        'code': 'tooLarge',
      });
    });

    test('refuses a malformed WAV file', () async {
      installWithDirectory();
      File('${directory.path}/bad.wav').writeAsBytesSync(Uint8List(100));

      expect(await inject({'file': 'bad.wav'}), {
        'ok': false,
        'code': 'notWav',
      });
    });

    test('is off when no directory is configured', () async {
      install();

      expect(await inject({'file': 'a.wav'}), {
        'ok': false,
        'code': 'fileInjectionOff',
      });
    });

    test('answers directoryMissing when the directory is gone', () async {
      final gone = Directory('${directory.path}/gone');
      install(options: FacDebugOptions(injectDirectory: gone.path));

      expect(await inject({'file': 'a.wav'}), {
        'ok': false,
        'code': 'directoryMissing',
      });
    });
  });

  group('ext.fac.playback', () {
    Future<Map<String, Object?>> playback(Map<String, String> params) =>
        call(FacDebugHarness.playbackExtension, params);

    test('reads what was played, by offset, and nothing twice', () async {
      final handle = install();
      handle.playback.add(
        Uint8List.fromList([1, 2, 3, 4]),
        AudioFormat.pcm16le24k,
      );
      handle.playback.add(Uint8List.fromList([5, 6]), AudioFormat.pcm16le24k);

      final first = await playback({});
      expect(base64.decode(first['data']! as String), [1, 2, 3, 4, 5, 6]);
      expect(first['from'], 0);
      expect(first['next'], 6);
      expect(first['format'], AudioFormat.pcm16le24k.toString());

      handle.playback.add(Uint8List.fromList([7]), null);
      final next = await playback({'offset': '${first['next']}'});
      expect(base64.decode(next['data']! as String), [7]);
      expect(next['next'], 7);
    });

    test('a call returns at most max bytes, never above the ceiling', () async {
      final handle = install(
        options: const FacDebugOptions(maxPlaybackBytes: 4),
      );
      handle.playback.add(Uint8List(10)..fillRange(0, 10, 9), null);

      final capped = await playback({});
      expect(base64.decode(capped['data']! as String), hasLength(4));
      final smaller = await playback({'max': '2'});
      expect(base64.decode(smaller['data']! as String), hasLength(2));
      final larger = await playback({'max': '9999'});
      expect(base64.decode(larger['data']! as String), hasLength(4));
    });

    test(
      'a full record drops the oldest bytes and says where it starts',
      () async {
        final handle = install(
          options: const FacDebugOptions(playbackCapacity: 4),
        );
        handle.playback.add(Uint8List.fromList([1, 2, 3]), null);
        handle.playback.add(Uint8List.fromList([4, 5, 6]), null);

        final reply = await playback({});

        expect(reply['from'], 3);
        expect(base64.decode(reply['data']! as String), [4, 5, 6]);
      },
    );

    test('clear forgets the record', () async {
      final handle = install();
      handle.playback.add(Uint8List(8), null);

      expect(await playback({'clear': 'true'}), {'ok': true, 'next': 0});
      expect(handle.playback.endOffset, 0);
    });

    test('refuses bad parameters', () async {
      install();

      for (final params in [
        {'offset': '-1'},
        {'offset': 'x'},
        {'max': '-5'},
        {'path': '/tmp/x'},
      ]) {
        expect(await playback(params), {'ok': false, 'code': 'badParams'});
      }
    });

    test('is rate limited', () async {
      install(options: const FacDebugOptions(maxCallsPerSecond: 3));

      final replies = [for (var i = 0; i < 5; i++) await playback({})];

      expect(replies.where((r) => r['ok'] == true), hasLength(3));
      expect(replies.last, {'ok': false, 'code': 'rateLimited'});
    });
  });

  group('every extension', () {
    test(
      'ignores the isolateId the VM service adds, and nothing else',
      () async {
        final source = install().source;

        expect(
          await inject({
            'isolateId': 'isolates/1',
            'data': base64.encode(tonePcm()),
          }),
          {'ok': true, 'queuedMs': 100},
        );
        expect(source.queued, const Duration(milliseconds: 100));
        expect(
          await call(FacDebugHarness.playbackExtension, {
            'isolateId': 'isolates/1',
            'offset': '0',
          }),
          containsPair('ok', true),
        );
        expect(
          await call(FacDebugHarness.overrideExtension, {
            'isolateId': 'isolates/1',
            'virtualOnly': 'true',
          }),
          {'ok': true},
        );
        expect(
          await inject({'isolateId': 'isolates/1', 'path': '/etc/passwd'}),
          {'ok': false, 'code': 'badParams'},
        );
      },
    );

    test('shares one rate limit', () async {
      install(options: const FacDebugOptions(maxCallsPerSecond: 4));

      final replies = <Map<String, Object?>>[
        await call(FacDebugHarness.infoExtension, {}),
        await inject({'data': base64.encode(tonePcm(milliseconds: 20))}),
        await call(FacDebugHarness.overrideExtension, {'clear': 'true'}),
        await call(FacDebugHarness.playbackExtension, {}),
        await call(FacDebugHarness.infoExtension, {}),
        await inject({'data': base64.encode(tonePcm(milliseconds: 20))}),
      ];

      expect(replies.take(4).every((r) => r['ok'] == true), isTrue);
      expect(replies[4], {'ok': false, 'code': 'rateLimited'});
      expect(replies[5], {'ok': false, 'code': 'rateLimited'});
    });
  });

  group('the clocks the tests hold', () {
    test('a frame tick drains exactly one frame', () async {
      final source = install().source;
      await inject({'data': base64.encode(tonePcm())});
      expect(source.queued, const Duration(milliseconds: 100));

      clock.tick();
      expect(source.queued, const Duration(milliseconds: 80));
      clock.tick(4);
      expect(source.queued, Duration.zero);
    });

    test('the rate window frees after a second', () async {
      install(options: const FacDebugOptions(maxCallsPerSecond: 2));

      expect((await call(FacDebugHarness.infoExtension, {}))['ok'], isTrue);
      expect((await call(FacDebugHarness.infoExtension, {}))['ok'], isTrue);
      expect(await call(FacDebugHarness.infoExtension, {}), {
        'ok': false,
        'code': 'rateLimited',
      });

      clock.now = const Duration(milliseconds: 1100);
      expect((await call(FacDebugHarness.infoExtension, {}))['ok'], isTrue);
    });
  });

  group('ext.fac.override', () {
    Future<Map<String, Object?>> override(Map<String, String> params) =>
        call(FacDebugHarness.overrideExtension, params);

    test('sets and clears the Endpoint override', () async {
      final handle = install();

      expect(await override({'virtualOnly': 'true'}), {'ok': true});
      expect(handle.override!.virtualOnly, isTrue);
      expect((await call(FacDebugHarness.infoExtension, {}))['override'], {
        'capture': null,
        'render': null,
        'virtualOnly': true,
        'injectedCamera': false,
        'injectedScreen': false,
      });

      expect(await override({'capture': 'Mic', 'render': 'out'}), {'ok': true});
      expect(handle.override!.capture, 'Mic');
      expect(handle.override!.render, 'out');
      expect(handle.override!.virtualOnly, isFalse);

      expect(await override({'clear': 'true'}), {'ok': true, 'override': null});
      expect(handle.override, isNull);
    });

    test('a locked override refuses every change', () async {
      final handle = install(
        options: const FacDebugOptions(
          override: FacEndpointOverride.virtualOnly(),
          lockOverride: true,
        ),
      );

      expect(await override({'clear': 'true'}), {
        'ok': false,
        'code': 'locked',
      });
      expect(await override({'virtualOnly': 'false'}), {
        'ok': false,
        'code': 'locked',
      });
      expect(handle.override!.virtualOnly, isTrue);
    });

    test('refuses bad parameters and changes nothing', () async {
      final handle = install();

      for (final params in [
        <String, String>{},
        {'virtualOnly': 'yes'},
        {'clear': 'true', 'capture': 'x'},
        {'path': '/dev/null'},
      ]) {
        expect(await override(params), {'ok': false, 'code': 'badParams'});
      }
      expect(await override({'capture': 'x' * 200}), {
        'ok': false,
        'code': 'tooLarge',
      });
      expect(handle.override, isNull);
    });
  });
}
