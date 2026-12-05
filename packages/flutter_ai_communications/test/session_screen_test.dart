import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:flutter_ai_communications_test_support/flutter_ai_communications_test_support.dart';
import 'package:flutter_test/flutter_test.dart';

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
    await manager.session?.stop();
    await platform.dispose();
    FlutterAiCommunicationsPlatform.debugReset();
  });

  test('screenSources() works while idle', () async {
    final sources = await manager.screenSources();
    expect(sources.map((source) => source.id), [
      'display-0',
      'window-notepad',
      'all-displays',
      'system-picker',
    ]);
  });

  test('lobby cannot open Screen pick or start screen send', () async {
    final session =
        ((await manager.start(purpose: 'lobby')) as StartReady).session;
    expect(await session.beginScreenPick(), isA<ScreenPickBlocked>());
    expect(
      await session.startScreenShare('display-0'),
      isA<ScreenShareBlocked>(),
    );
    expect(session.isScreenSending, isFalse);
    expect(platform.startScreenShareCalls, 0);
  });

  test('start() does not request screen permission or auto-share', () async {
    final session = ((await manager.start()) as StartReady).session;
    expect(platform.screenPermissionRequests, 0);
    expect(session.isScreenSending, isFalse);
    expect(session.settings.purpose, isNull);
  });

  test('meeting pick then share yields a second Video surface', () async {
    final session =
        ((await manager.start(purpose: 'meeting', cameraSend: true))
                as StartReady)
            .session;
    expect(session.videoSurface?.handle, 1);
    final pick = await session.beginScreenPick();
    expect(pick, isA<ScreenPickReady>());
    expect(session.screenPreview('display-0'), isNotNull);
    await session.indicateScreenSource('display-0');
    expect(platform.indicatedScreenSourceId, 'display-0');
    final share = await session.startScreenShare('display-0');
    expect(share, isA<ScreenShareReady>());
    expect(session.isScreenSending, isTrue);
    expect(session.screenSurface?.handle, 2);
    expect(session.videoSurface?.handle, 1);
    expect(session.screenNativeFormat?.frameRate, 5);
    expect(session.isScreenPickOpen, isFalse);
  });

  test('screenFormat updates screenSurface size', () async {
    final session =
        ((await manager.start(purpose: 'meeting', cameraSend: true))
                as StartReady)
            .session;
    expect(
      await session.startScreenShare('display-0'),
      isA<ScreenShareReady>(),
    );
    expect(session.screenSurface?.width, 1920);
    expect(session.screenSurface?.height, 1080);
    final seen = <VideoSurface?>[];
    final sub = session.screenSurfaces.listen(seen.add);
    addTearDown(sub.cancel);
    platform.publishScreenFormat(width: 886, height: 1920);
    await Future<void>.delayed(Duration.zero);
    expect(session.screenSurface?.handle, 2);
    expect(session.screenSurface?.width, 886);
    expect(session.screenSurface?.height, 1920);
    expect(seen.single?.width, 886);
    expect(seen.single?.height, 1920);
  });

  test('Screen preview ready ids fire during pick', () async {
    final session = ((await manager.start()) as StartReady).session;
    final ids = <String>[];
    final sub = session.screenPreviewReady.listen(ids.add);
    addTearDown(sub.cancel);
    await session.beginScreenPick();
    expect(ids, isNotEmpty);
    expect(session.screenPreview(ids.first), isNotNull);
  });

  test('OS picker decline maps to ScreenShareDenied', () async {
    platform.screenShareStartReason = 'denied';
    final session = ((await manager.start()) as StartReady).session;
    expect(
      await session.startScreenShare('display-0'),
      isA<ScreenShareDenied>(),
    );
    expect(session.isStopped, isFalse);
    expect(session.screenUnavailableReason, 'denied');
  });

  test('denied screen permission does not end the Session', () async {
    platform.screenPermission = ScreenPermission.denied;
    final session = ((await manager.start()) as StartReady).session;
    final share = await session.startScreenShare('display-0');
    expect(share, isA<ScreenShareDenied>());
    expect(session.isStopped, isFalse);
    expect(session.screenUnavailableReason, 'denied');
  });

  test(
    'thrown native start is ScreenShareFailed and does not end Session',
    () async {
      platform.screenShareThrow = StateError('native');
      final session = ((await manager.start()) as StartReady).session;
      expect(
        await session.startScreenShare('display-0'),
        isA<ScreenShareFailed>(),
      );
      expect(session.isStopped, isFalse);
      expect(session.isScreenSending, isFalse);
    },
  );

  test('denied permission on replace stops the live screen send', () async {
    final session = ((await manager.start()) as StartReady).session;
    await session.startScreenShare('display-0');
    expect(session.isScreenSending, isTrue);
    platform.screenPermission = ScreenPermission.denied;
    expect(
      await session.startScreenShare('window-notepad'),
      isA<ScreenShareDenied>(),
    );
    expect(session.isStopped, isFalse);
    expect(session.isScreenSending, isFalse);
    expect(session.screenSurface, isNull);
    expect(session.selectedScreenSourceId, isNull);
  });

  test('failed replace clears selected Screen source', () async {
    final session = ((await manager.start()) as StartReady).session;
    await session.startScreenShare('display-0');
    platform.screenShareStartReason = 'none';
    expect(
      await session.startScreenShare('window-notepad'),
      isA<ScreenShareUnavailable>(),
    );
    expect(session.isScreenSending, isFalse);
    expect(session.selectedScreenSourceId, isNull);
    expect(session.includeSystemAudio, isFalse);
  });

  test('replace startScreenShare does not require stop first', () async {
    final session = ((await manager.start()) as StartReady).session;
    await session.startScreenShare('display-0');
    await session.startScreenShare('window-notepad', motion: true);
    expect(session.isScreenSending, isTrue);
    expect(platform.startScreenShareCalls, 2);
    expect(session.isScreenMotion, isTrue);
  });

  test('includeSystemAudio is not the mic Capture stream', () async {
    final session = ((await manager.start()) as StartReady).session;
    final capture = session.capture;
    await session.startScreenShare('display-0', includeSystemAudio: true);
    expect(identical(session.capture, capture), isTrue);
    expect(session.includeSystemAudio, isTrue);
    expect(session.isMuted, isFalse);
    session.mute();
    expect(session.isMuted, isTrue);
    expect(session.includeSystemAudio, isTrue);
  });

  test('system audio failure is a warning, share stays up', () async {
    platform.systemAudioAvailable = false;
    final session = ((await manager.start()) as StartReady).session;
    final share = await session.startScreenShare(
      'display-0',
      includeSystemAudio: true,
    );
    expect(share, isA<ScreenShareReady>());
    expect(session.includeSystemAudio, isFalse);
    expect(session.status.code, SessionStatusCode.screenAudioUnavailable);
  });

  test('Camera-off does not stop screen send', () async {
    final session =
        ((await manager.start(cameraSend: true)) as StartReady).session;
    await session.startScreenShare('display-0');
    await session.setCameraEnabled(false);
    expect(session.isCameraEnabled, isFalse);
    expect(session.isScreenSending, isTrue);
    expect(session.screenSurface, isNotNull);
  });

  test('vanished send source stops screen send, not the Session', () async {
    final session = ((await manager.start()) as StartReady).session;
    await session.startScreenShare('display-0');
    platform.screenSources = platform.screenSources
        .where((source) => source.id != 'display-0')
        .toList();
    platform.screenCatalogController.add(platform.screenSources);
    await Future<void>.delayed(Duration.zero);
    expect(session.isStopped, isFalse);
    expect(session.isScreenSending, isFalse);
    expect(session.status.code, SessionStatusCode.screenNotRunning);
  });

  test('Join settings do not start screen send', () async {
    final lobby =
        ((await manager.start(purpose: 'lobby')) as StartReady).session;
    final settings = lobby.settings;
    await lobby.stop();
    final meeting =
        ((await manager.start(settings: settings, purpose: 'meeting'))
                as StartReady)
            .session;
    expect(meeting.isScreenSending, isFalse);
    expect(platform.startScreenShareCalls, 0);
  });
}
