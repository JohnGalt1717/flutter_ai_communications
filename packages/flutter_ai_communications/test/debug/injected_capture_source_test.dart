import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_ai_communications/debug.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pcm_fixtures.dart';

const _frame = Duration(milliseconds: 20);

void main() {
  const edge = AudioFormat.pcm16le24k;
  const frameBytes = 960; // 20 ms of PCM16 mono at 24 kHz.

  test('is not the OS capture and names its Format contract', () {
    final source = InjectedCaptureSource();
    expect(source.framesAreNative, isFalse);
    expect(source.isActive, isFalse);
    expect(source.edge, isNull);
  });

  test('emits a silence frame every tick, with no gap, while read', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final frames = <Uint8List>[];
      final sub = source.frames(edge).listen(frames.add);

      async.elapse(const Duration(seconds: 1));

      expect(frames, hasLength(50));
      expect(frames.every((f) => f.length == frameBytes), isTrue);
      expect(frames.every((f) => f.every((b) => b == 0)), isTrue);
      unawaited(sub.cancel());
      async.flushMicrotasks();
      source.dispose();
    });
  });

  test('plays an injected clip frame by frame, then goes back to silence', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final frames = <Uint8List>[];
      final sub = source.frames(edge).listen(frames.add);
      final clip = tonePcm(); // 100 ms: five whole frames.

      final result = source.inject(clip);
      expect(result.outcome, FacInjectOutcome.accepted);
      expect(result.queued, _frame * 5);

      async.elapse(_frame * 7);

      expect(frames, hasLength(7));
      expect(Uint8List.fromList([for (final f in frames.take(5)) ...f]), clip);
      expect(frames[5].every((b) => b == 0), isTrue);
      expect(frames[6].every((b) => b == 0), isTrue);
      expect(source.queued, Duration.zero);
      expect(source.clips, 1);
      unawaited(sub.cancel());
      async.flushMicrotasks();
      source.dispose();
    });
  });

  test('pads the last partial frame with silence', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final frames = <Uint8List>[];
      final sub = source.frames(edge).listen(frames.add);
      final clip = tonePcm(milliseconds: 70); // 3.5 frames.

      expect(source.inject(clip).accepted, isTrue);
      async.elapse(_frame * 4);

      expect(frames, hasLength(4));
      final last = frames.last;
      expect(last.sublist(0, 480), clip.sublist(3 * frameBytes));
      expect(last.sublist(480).every((b) => b == 0), isTrue);
      unawaited(sub.cancel());
      async.flushMicrotasks();
      source.dispose();
    });
  });

  test('converts another sample rate to the capture Format', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final frames = <Uint8List>[];
      final sub = source.frames(edge).listen(frames.add);
      final clip = tonePcm(sampleRate: 16000, milliseconds: 1000);

      final result = source.inject(
        clip,
        format: AudioFormat.pcm16le(sampleRate: 16000),
      );

      expect(result.accepted, isTrue);
      // One second, give or take the resampler's flushed filter delay.
      expect(result.queued.inMilliseconds, closeTo(1000, 40));
      async.elapse(_frame * 10);
      expect(frames.every((f) => f.length == frameBytes), isTrue);
      expect(frames.any((f) => f.any((b) => b != 0)), isTrue);
      unawaited(sub.cancel());
      async.flushMicrotasks();
      source.dispose();
    });
  });

  test('speaks G.711 when the Session capture Format is G.711', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final frames = <Uint8List>[];
      final sub = source.frames(const AudioFormat.pcmu()).listen(frames.add);

      async.elapse(_frame * 2);
      expect(frames.every((f) => f.length == 160), isTrue);
      // µ-law silence is not zero bytes.
      final silence = frames.first;
      expect(silence.every((b) => b == 0xff), isTrue);

      final result = source.inject(
        tonePcm(sampleRate: 8000, milliseconds: 20),
        format: AudioFormat.pcm16le(sampleRate: 8000),
      );
      expect(result.accepted, isTrue);
      async.elapse(_frame);
      expect(frames.last.length, 160);
      expect(frames.last, isNot(silence));
      unawaited(sub.cancel());
      async.flushMicrotasks();
      source.dispose();
    });
  });

  group('refuses with a value, queues nothing', () {
    test('before a Session reads it', () {
      final source = InjectedCaptureSource();
      expect(source.inject(tonePcm()).outcome, FacInjectOutcome.noSession);
    });

    test('after the Session stopped reading', () {
      fakeAsync((async) {
        final source = InjectedCaptureSource();
        final sub = source.frames(edge).listen((_) {});
        unawaited(sub.cancel());
        async.flushMicrotasks();
        expect(source.isActive, isFalse);
        expect(source.inject(tonePcm()).outcome, FacInjectOutcome.noSession);
      });
    });

    test('empty, odd, stereo and unsupported-rate PCM', () {
      fakeAsync((async) {
        final source = InjectedCaptureSource();
        final sub = source.frames(edge).listen((_) {});

        expect(source.inject(Uint8List(0)).outcome, FacInjectOutcome.malformed);
        expect(source.inject(Uint8List(3)).outcome, FacInjectOutcome.malformed);
        expect(
          source
              .inject(
                tonePcm(),
                format: AudioFormat.pcm16le(sampleRate: 24000, channels: 2),
              )
              .outcome,
          FacInjectOutcome.unsupportedFormat,
        );
        expect(
          source
              .inject(tonePcm(), format: AudioFormat.pcm16le(sampleRate: 12345))
              .outcome,
          FacInjectOutcome.unsupportedFormat,
        );
        expect(
          source.inject(tonePcm(), format: const AudioFormat.pcmu()).outcome,
          FacInjectOutcome.unsupportedFormat,
        );
        expect(source.queued, Duration.zero);
        unawaited(sub.cancel());
        async.flushMicrotasks();
        source.dispose();
      });
    });

    test('a clip that does not fit, leaving the queue as it was', () {
      fakeAsync((async) {
        final source = InjectedCaptureSource(
          maxQueued: const Duration(seconds: 1),
        );
        final sub = source.frames(edge).listen((_) {});

        // One second is 50 frames: ten 100 ms clips fill it exactly.
        for (var i = 0; i < 10; i++) {
          expect(source.inject(tonePcm()).accepted, isTrue);
        }
        expect(source.queued, const Duration(seconds: 1));

        final over = source.inject(tonePcm());
        expect(over.outcome, FacInjectOutcome.queueFull);
        expect(source.queued, const Duration(seconds: 1));

        source.clear();
        expect(source.queued, Duration.zero);
        unawaited(sub.cancel());
        async.flushMicrotasks();
        source.dispose();
      });
    });
  });

  test('an Opus Session capture Format is not read: no frames, no inject', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final frames = <Uint8List>[];
      source.frames(const AudioFormat.opus()).listen(frames.add);

      async.elapse(const Duration(seconds: 1));

      expect(frames, isEmpty);
      expect(source.inject(tonePcm()).outcome, FacInjectOutcome.noSession);
    });
  });

  test('a new Session read replaces the old one and drops its queue', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final first = <Uint8List>[];
      final firstDone = <bool>[];
      source.frames(edge).listen(first.add, onDone: () => firstDone.add(true));
      expect(source.inject(tonePcm()).accepted, isTrue);

      final second = <Uint8List>[];
      final sub = source.frames(edge).listen(second.add);
      async.elapse(_frame * 3);

      expect(firstDone, [true]);
      expect(first, isEmpty);
      expect(second, hasLength(3));
      expect(second.every((f) => f.every((b) => b == 0)), isTrue);
      unawaited(sub.cancel());
      async.flushMicrotasks();
      source.dispose();
    });
  });

  test('dispose stops the clock and drops the queue', () {
    fakeAsync((async) {
      final source = InjectedCaptureSource();
      final frames = <Uint8List>[];
      source.frames(edge).listen(frames.add);
      expect(source.inject(tonePcm()).accepted, isTrue);

      source.dispose();
      async.elapse(const Duration(seconds: 1));

      expect(frames, isEmpty);
      expect(source.isActive, isFalse);
      expect(source.queued, Duration.zero);
    });
  });
}
