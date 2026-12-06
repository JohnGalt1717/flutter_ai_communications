import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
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
  expect(result.exitCode, 0, reason: 'pactl list $kind: ${result.stderr}');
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

/// The PipeWire node of a sink-input.
Future<String> _nodeOf(int sinkInput) async {
  final result = await Process.run('pactl', [
    '-f',
    'json',
    'list',
    'sink-inputs',
  ]);
  final streams = (jsonDecode(result.stdout as String) as List<dynamic>)
      .cast<Map<String, dynamic>>();
  final stream = streams.singleWhere((s) => s['index'] == sinkInput);
  return (stream['properties'] as Map<String, dynamic>)['object.id'] as String;
}

Future<bool> _tool(String name, List<String> args) async {
  try {
    return (await Process.run(name, args)).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

Future<bool> _pulseReachable() => _tool('pactl', ['info']);

/// `pactl subscribe`: a wait for a stream change is driven by the daemon's
/// own events, bounded by a deadline.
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
    Future<void> check() async {
      try {
        if (!done.isCompleted && await condition() && !done.isCompleted) {
          done.complete(true);
        }
      } on Object catch (error, stack) {
        if (!done.isCompleted) {
          done.completeError(error, stack);
        }
      }
    }

    final events = _lines.listen((_) => check());
    final timeout = Timer(within, () {
      if (!done.isCompleted) {
        done.complete(false);
      }
    });
    await check();
    try {
      return await done.future;
    } finally {
      timeout.cancel();
      await events.cancel();
    }
  }

  void close() => _process.kill();
}

Future<String> _pactl(List<String> args) async {
  final result = await Process.run('pactl', args);
  expect(result.exitCode, 0, reason: 'pactl $args: ${result.stderr}');
  return (result.stdout as String).trim();
}

/// Loads a null sink of this test; it is unloaded when the test ends.
Future<String> _nullSink(String name) async {
  final module = await _pactl([
    'load-module',
    'module-null-sink',
    'sink_name=$name',
  ]);
  expect(int.tryParse(module), isNotNull, reason: 'load-module said $module');
  addTearDown(() => _pactl(['unload-module', module]));
  return name;
}

/// Completes when [frames] carries a frame that [test] accepts.
Future<void> _frameWhere(
  Stream<Uint8List> frames,
  bool Function(Uint8List frame) test, {
  Duration within = const Duration(seconds: 3),
}) => frames.firstWhere(test).timeout(within);

bool _silent(Uint8List frame) => frame.every((b) => b == 0);

Uint8List _tone(int frame) {
  final bytes = Uint8List(480);
  final samples = bytes.buffer.asInt16List();
  for (var i = 0; i < 240; i++) {
    samples[i] = (sin(2 * pi * 1000 * (frame * 240 + i) / 24000) * 12000)
        .round();
  }
  return bytes;
}

/// Live tests open real capture and playback streams on the host's Pulse
/// daemon. They run only when the opt-in `FAC_LIVE_AUDIO=1` is set (a plain
/// `flutter test` leaves it unset); CI's macOS runner sets it and has no Pulse
/// server, so there every one skips as "no Pulse server".
final bool _live = Platform.environment['FAC_LIVE_AUDIO'] == '1';

/// Why a live test skips. With the opt-in unset that is the reason, whatever
/// the host has; set, it is [whenLive] (what the host lacks).
String _why(String whenLive) =>
    _live ? whenLive : 'the opt-in variable FAC_LIVE_AUDIO=1 is not set';

void main() {
  late bool reachable;
  late _PulseEvents events;
  late List<Endpoint> catalog;

  setUpAll(() async {
    reachable = _live && await _pulseReachable();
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
        markTestSkipped(_why('no Pulse server or no $prefix source'));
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
      expect(backend.observed.captureId, id);
      expect(backend.observed.renderId, isNull);
      expect(backend.nativeFormats.capture, AudioFormat.pcm16le24k);
      expect(backend.nativeFormats.playback, isNull);
      // The silence frame from start, then real frames from the device.
      final got = Completer<void>();
      final counted = backend.capture.listen((_) {
        if (frames.length > 10 && !got.isCompleted) {
          got.complete();
        }
      });
      await got.future.timeout(const Duration(seconds: 5));
      await counted.cancel();
      expect(_silent(frames.first), isTrue, reason: 'start emits silence');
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
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(frames.length, after, reason: 'no frame after stop');
    });
  }

  test('the convergence select keeps the one capture stream; a new id '
      'replaces it', () async {
    final ids = reachable
        ? _microphones.values.map(source).whereType<String>().toList()
        : const <String>[];
    if (ids.length < 2) {
      markTestSkipped(_why('needs two capture sources'));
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
      markTestSkipped(_why('no Pulse server or no capture source'));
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
      'flush, pause and loopback behave', () async {
    if (!reachable) {
      markTestSkipped(_why('no Pulse server'));
      return;
    }
    final sink = await _nullSink('fac_stream_test');
    final backend = PulseAudioBackend();
    addTearDown(backend.dispose);
    expect(backend.start(renderId: sink), NativeGraphStart.started);
    expect(backend.observed.renderId, sink);
    expect(backend.observed.captureId, isNull);
    expect(backend.nativeFormats.playback, AudioFormat.pcm16le24k);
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
    final loopback = backend.loopback.asBroadcastStream();
    // Five seconds of tone at once, in odd-length pieces: more than the
    // daemon takes, so the write callback feeds the rest as room opens, and
    // a split sample is joined before it is written.
    final tone = BytesBuilder();
    for (var i = 0; i < 500; i++) {
      tone.add(_tone(i));
    }
    final bytes = tone.takeBytes();
    for (var at = 0; at < bytes.length; at += 479) {
      backend.play(
        Uint8List.sublistView(bytes, at, min(at + 479, bytes.length)),
      );
    }
    await _frameWhere(loopback, (f) => !_silent(f));

    // Flush drops the seconds still queued: the sink goes quiet.
    backend.flush();
    await _frameWhere(
      loopback.skipWhile((f) => !_silent(f)).skip(10),
      _silent,
      within: const Duration(milliseconds: 800),
    );

    // Paused, play is ignored.
    backend.pause();
    for (var i = 0; i < 50; i++) {
      backend.play(_tone(i));
    }
    await expectLater(
      _frameWhere(
        loopback,
        (f) => !_silent(f),
        within: const Duration(milliseconds: 500),
      ),
      throwsA(isA<TimeoutException>()),
    );
    backend.resume();

    // Loopback does not follow the Session graph.
    backend.stop();
    expect(
      await events.until(() async => (await _sinkInputs()).isEmpty),
      isTrue,
    );
    expect(await _sourceOutputs(), hasLength(1));
    backend.stopLoopback();
    expect(
      await events.until(() async => (await _sourceOutputs()).isEmpty),
      isTrue,
    );
  });

  test('a render stream the daemon kills is replaced by the next select to '
      'the same id', () async {
    if (!reachable || !await _tool('pw-cli', ['--version'])) {
      markTestSkipped(_why('no PipeWire-Pulse server'));
      return;
    }
    final sink = await _nullSink('fac_stream_killed');
    final backend = PulseAudioBackend();
    addTearDown(backend.dispose);
    expect(backend.start(renderId: sink), NativeGraphStart.started);
    expect(
      await events.until(
        () async => (await _sinkInputs()).length == 1,
        within: const Duration(seconds: 3),
      ),
      isTrue,
    );
    final killed = (await _sinkInputs()).single;
    // pactl cannot kill a stream; destroying its PipeWire node is the daemon
    // ending it, as when a device is unplugged under a DONT_MOVE stream.
    final node = await _nodeOf(killed);
    final destroyed = await Process.run('pw-cli', ['destroy', node]);
    expect(destroyed.exitCode, 0, reason: '${destroyed.stderr}');
    expect(
      await events.until(() async => (await _sinkInputs()).isEmpty),
      isTrue,
    );
    // The failure reaches the client as a posted state callback.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    backend.play(_tone(0));
    backend.select(renderId: sink);
    expect(
      await events.until(() async {
        final now = await _sinkInputs();
        return now.length == 1 && now.single != killed;
      }, within: const Duration(seconds: 3)),
      isTrue,
      reason: 'a dead graph is not kept by the same-id select',
    );
    backend.stop();
    expect(
      await events.until(() async => (await _sinkInputs()).isEmpty),
      isTrue,
    );
  });

  test('with no reachable daemon start fails and permission is denied', () {
    if (!reachable) {
      markTestSkipped(_why('no libpulse host'));
      return;
    }
    final libc = DynamicLibrary.process();
    final setenv = libc
        .lookupFunction<
          Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
          int Function(Pointer<Utf8>, Pointer<Utf8>, int)
        >('setenv');
    final unsetenv = libc
        .lookupFunction<
          Int32 Function(Pointer<Utf8>),
          int Function(Pointer<Utf8>)
        >('unsetenv');
    final name = 'PULSE_SERVER'.toNativeUtf8();
    final previous = Platform.environment['PULSE_SERVER'];
    final value = 'unix:${Directory.systemTemp.path}/fac_no_daemon'
        .toNativeUtf8();
    addTearDown(() {
      if (previous == null) {
        unsetenv(name);
      } else {
        final old = previous.toNativeUtf8();
        setenv(name, old, 1);
        malloc.free(old);
      }
      malloc.free(name);
      malloc.free(value);
    });
    setenv(name, value, 1);
    final backend = PulseAudioBackend();
    addTearDown(backend.dispose);
    expect(backend.start(), NativeGraphStart.failed);
    expect(backend.probePermission(), MicrophonePermission.denied);
  });

  test(
    'a capture id missing from the catalog fails start and opens nothing',
    () async {
      if (!reachable) {
        markTestSkipped(_why('no Pulse server'));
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
      // A broadcast stream delivers in a microtask: frames added before the
      // pause are still on their way.
      await Future<void>.delayed(Duration.zero);
      final paused = frames;
      await Future<void>.delayed(const Duration(milliseconds: 500));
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
