import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_ai_communications_linux/src/pulse_backend.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:flutter_test/flutter_test.dart';

/// The microphones of the host this was proven on. A source that is absent
/// skips its test, so a host without them (CI) does not fail.
const _microphones = {
  'LifeCam Studio (USB, suspended until opened)':
      'alsa_input.usb-Microsoft_Microsoft___LifeCam_Studio_TM_-02.mono-fallback',
  'Plantronics Savi 8200 (USB, 16 kHz)': 'alsa_input.usb-Plantronics_',
  'PCI analog': 'alsa_input.pci-0000_2f_00.4.analog-stereo',
};

/// Streams this test process holds, read from the daemon (`pactl`). Other
/// processes' streams are not counted.
Future<List<int>> _ours(String kind) async {
  final result = await Process.run('pactl', ['-f', 'json', 'list', kind]);
  final streams = jsonDecode(result.stdout as String) as List<dynamic>;
  return [
    for (final stream in streams.cast<Map<String, dynamic>>())
      if ((stream['properties']
              as Map<String, dynamic>)['application.process.id'] ==
          '$pid')
        stream['index'] as int,
  ];
}

Future<List<int>> _sourceOutputs() => _ours('source-outputs');

Future<List<int>> _sinkInputs() => _ours('sink-inputs');

Future<bool> _pulseReachable() async {
  try {
    return (await Process.run('pactl', ['info'])).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

/// `pactl subscribe`: waits on the daemon's own stream events, no sleeps.
final class _PulseEvents {
  _PulseEvents._(this._process, this._lines);

  static Future<_PulseEvents> start() async {
    final process = await Process.start('pactl', ['subscribe']);
    unawaited(process.stderr.drain<void>());
    final lines = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .where((l) => l.contains('source-output') || l.contains('sink-input'))
        .asBroadcastStream();
    return _PulseEvents._(process, lines);
  }

  final Process _process;
  final Stream<String> _lines;

  /// True once [condition] holds, checked now and after each stream event;
  /// false if it does not hold within [within].
  Future<bool> until(
    Future<bool> Function() condition, {
    Duration within = const Duration(seconds: 1),
  }) async {
    final done = Completer<bool>();
    final events = _lines.listen((_) async {
      if (!done.isCompleted && await condition() && !done.isCompleted) {
        done.complete(true);
      }
    });
    final timeout = Timer(within, () {
      if (!done.isCompleted) {
        done.complete(false);
      }
    });
    if (await condition() && !done.isCompleted) {
      done.complete(true);
    }
    final held = await done.future;
    timeout.cancel();
    await events.cancel();
    return held;
  }

  void close() => _process.kill();
}

Future<String> _pactl(List<String> args) async =>
    ((await Process.run('pactl', args)).stdout as String).trim();

Uint8List _tone(int frame) {
  final bytes = Uint8List(480);
  final samples = bytes.buffer.asInt16List();
  for (var i = 0; i < 240; i++) {
    samples[i] = (sin(2 * pi * 1000 * (frame * 240 + i) / 24000) * 12000)
        .round();
  }
  return bytes;
}

void main() {
  late bool reachable;
  late _PulseEvents events;
  late List<Endpoint> catalog;

  setUpAll(() async {
    reachable = await _pulseReachable();
    if (reachable) {
      events = await _PulseEvents.start();
      final probe = PulseAudioBackend();
      catalog = probe.enumerate();
      probe.dispose();
    }
  });

  tearDownAll(() {
    if (reachable) {
      events.close();
    }
  });

  String? source(String prefix) => catalog
      .where((e) => e.isCapture && e.id.startsWith(prefix))
      .map((e) => e.id)
      .firstOrNull;

  for (final MapEntry(key: name, value: prefix) in _microphones.entries) {
    test('$name: stop releases the capture stream within one second', () async {
      final id = reachable ? source(prefix) : null;
      if (id == null) {
        markTestSkipped('no Pulse server or no $prefix source');
        return;
      }
      final backend = PulseAudioBackend();
      addTearDown(backend.dispose);
      final frames = <Uint8List>[];
      final sub = backend.capture.listen(frames.add);
      addTearDown(sub.cancel);
      expect(await _sourceOutputs(), isEmpty);

      expect(backend.start(captureId: id), NativeGraphStart.started);
      expect(
        await events.until(
          () async => (await _sourceOutputs()).length == 1,
          within: const Duration(seconds: 3),
        ),
        isTrue,
        reason: 'one capture stream while capturing',
      );
      // The silence frame from start, then real frames from the device.
      final got = Completer<void>();
      final counted = backend.capture.listen((_) {
        if (frames.length > 10 && !got.isCompleted) {
          got.complete();
        }
      });
      await got.future.timeout(const Duration(seconds: 5));
      await counted.cancel();
      expect(frames.every((f) => f.length == 480), isTrue);

      final stopped = Stopwatch()..start();
      backend.stop();
      final released = await events.until(
        () async => (await _sourceOutputs()).isEmpty,
      );
      // ignore: avoid_print
      print('$id released=$released in ${stopped.elapsedMilliseconds} ms');
      expect(released, isTrue, reason: 'stream still open 1 s after stop');
      final after = frames.length;
      await events.until(
        () async => false,
        within: const Duration(milliseconds: 200),
      );
      expect(frames.length, after, reason: 'no frame after stop');
    });
  }

  test('the convergence select keeps the one capture stream; a new id '
      'replaces it', () async {
    final ids = reachable
        ? _microphones.values.map(source).whereType<String>().toList()
        : const <String>[];
    if (ids.length < 2) {
      markTestSkipped('needs two capture sources');
      return;
    }
    final backend = PulseAudioBackend();
    addTearDown(backend.dispose);
    expect(backend.start(captureId: ids[0]), NativeGraphStart.started);
    expect(
      await events.until(
        () async => (await _sourceOutputs()).length == 1,
        within: const Duration(seconds: 3),
      ),
      isTrue,
    );
    final first = (await _sourceOutputs()).single;

    backend.select(captureId: ids[0]);
    expect(
      await events.until(
        () async => !listEquals(await _sourceOutputs(), [first]),
        within: const Duration(milliseconds: 500),
      ),
      isFalse,
      reason: 'select to the same id must not open a second stream',
    );

    backend.select(captureId: ids[1]);
    expect(
      await events.until(() async {
        final now = await _sourceOutputs();
        return now.length == 1 && now.single != first;
      }, within: const Duration(seconds: 3)),
      isTrue,
      reason: 'a new id is exactly one new stream',
    );

    backend.stop();
    expect(
      await events.until(() async => (await _sourceOutputs()).isEmpty),
      isTrue,
    );
  });

  test('start with no ids opens one render and one capture stream; stop '
      'releases both within one second', () async {
    if (!reachable || catalog.where((e) => e.isCapture).isEmpty) {
      markTestSkipped('no Pulse server or no capture source');
      return;
    }
    final backend = PulseAudioBackend();
    addTearDown(backend.dispose);
    expect(backend.start(), NativeGraphStart.started);
    expect(
      await events.until(
        () async =>
            (await _sourceOutputs()).length == 1 &&
            (await _sinkInputs()).length == 1,
        within: const Duration(seconds: 3),
      ),
      isTrue,
    );
    final opened = (await _sourceOutputs(), await _sinkInputs());
    backend.select();
    expect(
      await events.until(
        () async =>
            !listEquals(await _sourceOutputs(), opened.$1) ||
            !listEquals(await _sinkInputs(), opened.$2),
        within: const Duration(milliseconds: 500),
      ),
      isFalse,
    );
    backend.stop();
    expect(
      await events.until(
        () async =>
            (await _sourceOutputs()).isEmpty && (await _sinkInputs()).isEmpty,
      ),
      isTrue,
    );
  });

  test('playback reaches the sink and stop releases it within one second; '
      'loopback hears it', () async {
    if (!reachable) {
      markTestSkipped('no Pulse server');
      return;
    }
    const sink = 'fac_stream_test';
    final module = await _pactl([
      'load-module',
      'module-null-sink',
      'sink_name=$sink',
    ]);
    addTearDown(() => _pactl(['unload-module', module]));
    final backend = PulseAudioBackend();
    addTearDown(backend.dispose);
    expect(backend.start(renderId: sink), NativeGraphStart.started);
    expect(backend.startLoopback(), isTrue);
    expect(
      await events.until(
        () async =>
            (await _sinkInputs()).length == 1 &&
            (await _sourceOutputs()).length == 1,
        within: const Duration(seconds: 3),
      ),
      isTrue,
      reason: 'one render stream and one loopback stream',
    );
    final heard = Completer<void>();
    final loopback = backend.loopback.listen((frame) {
      if (frame.any((b) => b != 0) && !heard.isCompleted) {
        heard.complete();
      }
    });
    addTearDown(loopback.cancel);
    // Two seconds of tone at once: more than the daemon takes, so the write
    // callback feeds the rest as room opens.
    for (var i = 0; i < 200; i++) {
      backend.play(_tone(i));
    }
    await heard.future.timeout(const Duration(seconds: 3));
    backend.flush();

    backend.stopLoopback();
    expect(
      await events.until(() async => (await _sourceOutputs()).isEmpty),
      isTrue,
    );
    backend.stop();
    expect(
      await events.until(() async => (await _sinkInputs()).isEmpty),
      isTrue,
    );
  });

  test(
    'a capture id missing from the catalog fails start and opens nothing',
    () async {
      if (!reachable) {
        markTestSkipped('no Pulse server');
        return;
      }
      final backend = PulseAudioBackend();
      addTearDown(backend.dispose);
      expect(
        backend.start(captureId: 'fac_no_such_source'),
        NativeGraphStart.failed,
      );
      expect(await _sourceOutputs(), isEmpty);
    },
  );

  test(
    'pause holds capture frames back and resume lets them through',
    () async {
      final id = reachable
          ? _microphones.values.map(source).whereType<String>().firstOrNull
          : null;
      if (id == null) {
        markTestSkipped('no capture source');
        return;
      }
      final backend = PulseAudioBackend();
      addTearDown(backend.dispose);
      var frames = 0;
      final sub = backend.capture.listen((_) => frames++);
      addTearDown(sub.cancel);
      expect(backend.start(captureId: id), NativeGraphStart.started);
      await backend.capture.skip(3).first.timeout(const Duration(seconds: 3));
      backend.pause();
      // Frames added before the pause are still being delivered.
      await Future<void>.delayed(Duration.zero);
      final paused = frames;
      await events.until(
        () async => false,
        within: const Duration(milliseconds: 500),
      );
      expect(frames, paused, reason: 'no frame while paused');
      backend.resume();
      final resumed = Completer<void>();
      final more = backend.capture.listen((_) {
        if (!resumed.isCompleted) {
          resumed.complete();
        }
      });
      addTearDown(more.cancel);
      await resumed.future.timeout(const Duration(seconds: 3));
      backend.stop();
    },
  );
}
