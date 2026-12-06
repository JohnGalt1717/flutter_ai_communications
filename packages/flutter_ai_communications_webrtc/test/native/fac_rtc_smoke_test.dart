// Smoke test of the fac_rtc shared library that hook/build.dart builds (A6a).
//
// It runs where the hook is enabled on Linux x64:
//   hooks.user_defines.flutter_ai_communications_webrtc.fac_rtc: true
// Anywhere else (macOS, Windows, web, Linux without the define) the library is
// not built and these tests are skipped, unless FAC_RTC_REQUIRE=1 is set, as it
// is in CI, which turns "not built" into a failure.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_ai_communications_webrtc/src/native/fac_rtc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final required = Platform.environment['FAC_RTC_REQUIRE'] == '1';
  final available = Platform.isLinux && facRtcAvailable;

  test('fac_rtc is built when required', () {
    if (required) {
      expect(
        available,
        isTrue,
        reason: 'FAC_RTC_REQUIRE=1 but the fac_rtc native asset is missing',
      );
    }
  });

  group('fac_rtc', () {
    test('reports its ABI and the libwebrtc archive it links', () {
      expect(facRtcLibwebrtcVersion, 'm150.7871.6-r2');
    }, skip: available ? false : 'fac_rtc is not built on this host');

    test('creates and destroys a factory 100 times without leaking', () {
      // Warm up: the first factories allocate libwebrtc's process-wide state.
      for (var i = 0; i < 10; i++) {
        FacRtcFactory.create().dispose();
      }
      final before = ProcessInfo.currentRss;
      for (var i = 0; i < 100; i++) {
        FacRtcFactory.create().dispose();
      }
      final growthMiB = (ProcessInfo.currentRss - before) / (1024 * 1024);
      // A factory is three threads, two 48 kHz rings of 1 s (192 KiB each) and
      // libwebrtc's engine: a leak of any of them is far above this.
      expect(growthMiB, lessThan(16), reason: 'RSS grew $growthMiB MiB');
    }, skip: available ? false : 'fac_rtc is not built on this host');

    test('stores what fits in the send ring and counts what does not', () {
      // 8 kHz x 100 ms = 800 samples, rounded up to a ring of 1024.
      final factory = FacRtcFactory.create(
        sampleRateHz: 8000,
        sendRingMs: 100,
        recvRingMs: 100,
      );
      addTearDown(factory.dispose);
      final stored = factory.writeSend(Int16List(2000));
      expect(stored, lessThanOrEqualTo(2000));
      expect(stored, greaterThanOrEqualTo(800));
      expect(factory.stats().sendDroppedSamples, 2000 - stored);
      expect(factory.readRecv(64), isEmpty);
    }, skip: available ? false : 'fac_rtc is not built on this host');

    test('refuses an invalid sample rate', () {
      expect(
        () => FacRtcFactory.create(sampleRateHz: 44123),
        throwsA(isA<FacRtcException>().having((e) => e.code, 'code', 1)),
      );
    }, skip: available ? false : 'fac_rtc is not built on this host');

    test('refuses a ring shorter than two frames, on either side', () {
      for (final (send, recv) in [(10, 0), (0, 19), (19, 100)]) {
        expect(
          () => FacRtcFactory.create(sendRingMs: send, recvRingMs: recv),
          throwsA(isA<FacRtcException>().having((e) => e.code, 'code', 1)),
          reason: 'send $send ms, recv $recv ms',
        );
      }
      // Exactly two frames is accepted.
      FacRtcFactory.create(sendRingMs: 20, recvRingMs: 20).dispose();
    }, skip: available ? false : 'fac_rtc is not built on this host');

    test('a disposed factory refuses use and dispose is idempotent', () {
      final factory = FacRtcFactory.create()..dispose();
      factory.dispose();
      expect(() => factory.stats(), throwsStateError);
    }, skip: available ? false : 'fac_rtc is not built on this host');
  });
}
