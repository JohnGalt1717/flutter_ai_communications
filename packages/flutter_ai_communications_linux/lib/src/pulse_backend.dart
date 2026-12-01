import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:logging/logging.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'aec_processor.dart';
import 'audio_backend.dart';
import 'pulse_ffi.dart';
import 'route_class.dart';

const _sampleRate = 24000;
const _silenceBytes = 480;
const _frameBytes = 480;
const _playbackAheadBytes = _frameBytes * 10;

final _log = Logger('PulseAudioBackend');

/// Pulse / PipeWire-Pulse capture and render.
final class PulseAudioBackend implements AudioBackend {
  /// Opens `libpulse`.
  ///
  /// [server] overrides `PULSE_SERVER` for the device watch (`unix:/path`).
  PulseAudioBackend({this._server})
    : _async = PulseAsync(DynamicLibrary.open('libpulse.so.0'));

  final String? _server;
  final PulseAsync _async;

  /// The capture and render streams of the running graph.
  _PulseClient? _graph;

  /// What [_graph] was opened for; a start or select for the same is a no-op.
  ({String? capture, String? render, bool aec})? _graphKey;
  SpeexAec? _aec;
  var _running = false;
  var _paused = false;
  String? _captureId;
  String? _renderId;
  Pointer<PaThreadedMainloop> _watchLoop = nullptr;
  Pointer<PaContext> _watchContext = nullptr;
  NativeCallable<Void Function(Pointer<PaContext>, Pointer<Void>)>? _watchState;
  NativeCallable<
    Void Function(Pointer<PaContext>, Uint32, Uint32, Pointer<Void>)
  >?
  _watchEvent;
  NativeCallable<Void Function(Pointer<PaContext>, Int32, Pointer<Void>)>?
  _watchSubscribed;
  var _watchSubscribing = false;
  var _watchLive = false;
  StreamSubscription<FileSystemEvent>? _serverWatch;
  String? _serverWatchDirectory;
  var _serverEventPending = false;
  var _deviceWatching = false;
  var _deviceWatchGeneration = 0;
  _PulseClient? _loopbackClient;
  var _loopbackWanted = false;
  var _noiseCancelling = true;
  NativeFormatReport _nativeFormats = const NativeFormatReport();
  final StreamController<void> _deviceChanges =
      StreamController<void>.broadcast();

  final StreamController<Uint8List> _captureOut =
      StreamController<Uint8List>.broadcast();
  final StreamController<Uint8List> _loopbackOut =
      StreamController<Uint8List>.broadcast();

  @override
  Stream<Uint8List> get capture => _captureOut.stream;

  @override
  Stream<Uint8List> get loopback => _loopbackOut.stream;

  @override
  bool startLoopback() {
    _loopbackWanted = true;
    return _restartLoopback();
  }

  @override
  void stopLoopback() {
    _loopbackWanted = false;
    _teardownLoopback();
  }

  bool _restartLoopback() {
    _teardownLoopback();
    final device = _monitorSourceForRender();
    if (device == null) {
      return false;
    }
    _loopbackClient = _PulseClient.open(
      _async,
      record: true,
      recordDevice: device,
      recordName: 'loopback',
      onFrame: _loopbackOut.add,
    );
    return _loopbackClient != null;
  }

  void _teardownLoopback() {
    _loopbackClient?.close();
    _loopbackClient = null;
  }

  @override
  List<Endpoint> enumerate() => _enumerateSync();

  @override
  MicrophonePermission probePermission() {
    try {
      final started = start();
      stop();
      return started == NativeGraphStart.started
          ? MicrophonePermission.granted
          : MicrophonePermission.denied;
    } on Object {
      return MicrophonePermission.denied;
    }
  }

  @override
  NativeGraphStart start({
    String? captureId,
    String? renderId,
    bool noiseCancelling = true,
  }) {
    _captureId = captureId;
    _renderId = renderId;
    _noiseCancelling = noiseCancelling;
    return _startGraph() ? NativeGraphStart.started : NativeGraphStart.failed;
  }

  @override
  void stop() {
    _running = false;
    _stopGraph();
  }

  @override
  void pause() {
    _paused = true;
  }

  @override
  void resume() {
    _paused = false;
  }

  @override
  void play(Uint8List bytes) {
    if (!_running || _paused || bytes.isEmpty) {
      return;
    }
    _graph?.play(bytes);
  }

  @override
  void select({String? captureId, String? renderId}) {
    if (captureId != null) {
      _captureId = captureId;
    }
    if (renderId != null) {
      _renderId = renderId;
    }
    if (_running) {
      _startGraph();
    }
    if (_loopbackWanted) {
      _restartLoopback();
    }
  }

  @override
  PairingSnapshot get observed => PairingSnapshot(
    captureId: _wantCapture ? _presentId(_captureId) ?? _captureId : null,
    renderId: _wantRender ? _presentId(_renderId) ?? _renderId : null,
  );

  @override
  NativeFormatReport get nativeFormats => _nativeFormats;

  @override
  void flush() {
    _aec?.flush();
    _graph?.flush();
  }

  @override
  Stream<void> get deviceChanges => _deviceChanges.stream;

  @override
  void startDeviceWatch() {
    if (_deviceWatching) {
      return;
    }
    _deviceWatching = true;
    final generation = ++_deviceWatchGeneration;
    _closeDeviceWatch();
    // Armed before the first connect: a daemon that appears from here on is
    // seen, there is no gap between "failed to connect" and "waiting".
    _armServerWatch(generation);
    _connectDeviceWatch(generation);
  }

  /// Opens one threaded-mainloop context and subscribes to catalog events.
  ///
  /// Pulse runs its own thread, so nothing pumps and nothing polls. Every
  /// callback is a `NativeCallable.listener`: Pulse posts it from its thread
  /// and Dart runs it on this isolate.
  void _connectDeviceWatch(int generation) {
    final loop = _async.threadedMainloopNew();
    if (loop == nullptr) {
      _deviceWatchFailed(generation);
      return;
    }
    final name = 'flutter_ai_communications_watch'.toNativeUtf8();
    final context = _async.contextNew(
      _async.threadedMainloopGetApi(loop),
      name.cast(),
    );
    malloc.free(name);
    if (context == nullptr) {
      _async.threadedMainloopFree(loop);
      _deviceWatchFailed(generation);
      return;
    }
    _watchLoop = loop;
    _watchContext = context;
    _watchSubscribing = false;
    _watchState =
        NativeCallable<
          Void Function(Pointer<PaContext>, Pointer<Void>)
        >.listener((Pointer<PaContext> _, Pointer<Void> userdata) {
          _onWatchState(generation);
        });
    _watchEvent =
        NativeCallable<
          Void Function(Pointer<PaContext>, Uint32, Uint32, Pointer<Void>)
        >.listener((
          Pointer<PaContext> _,
          int type,
          int index,
          Pointer<Void> userdata,
        ) {
          if (generation == _deviceWatchGeneration &&
              !_deviceChanges.isClosed) {
            _deviceChanges.add(null);
          }
        });
    _watchSubscribed =
        NativeCallable<
          Void Function(Pointer<PaContext>, Int32, Pointer<Void>)
        >.listener((Pointer<PaContext> _, int ok, Pointer<Void> userdata) {
          if (generation != _deviceWatchGeneration) {
            return;
          }
          if (ok == 0) {
            _deviceWatchFailed(generation);
          } else {
            _watchLive = true;
          }
        });
    _async.contextSetStateCallback(
      context,
      _watchState!.nativeFunction,
      nullptr,
    );
    _async.contextSetSubscribeCallback(
      context,
      _watchEvent!.nativeFunction,
      nullptr,
    );
    _async.threadedMainloopLock(loop);
    final address = _server?.toNativeUtf8();
    final connected = _async.contextConnect(
      context,
      address?.cast() ?? nullptr,
      paContextNoAutospawn,
      nullptr,
    );
    if (address != null) {
      malloc.free(address);
    }
    final started = connected < 0 ? -1 : _async.threadedMainloopStart(loop);
    _async.threadedMainloopUnlock(loop);
    if (started < 0) {
      _deviceWatchFailed(generation);
    }
  }

  void _onWatchState(int generation) {
    if (generation != _deviceWatchGeneration || _watchLoop == nullptr) {
      return;
    }
    final loop = _watchLoop;
    _async.threadedMainloopLock(loop);
    final state = _async.contextGetState(_watchContext);
    var subscribed = false;
    var refused = false;
    if (state == paContextReady && !_watchSubscribing) {
      _watchSubscribing = true;
      final op = _async.contextSubscribe(
        _watchContext,
        _pulseSubscribeMask,
        _watchSubscribed!.nativeFunction.cast(),
        nullptr,
      );
      if (op == nullptr) {
        refused = true;
      } else {
        subscribed = true;
        _async.operationUnref(op);
      }
    }
    _async.threadedMainloopUnlock(loop);
    if (refused || state == paContextFailed || state == paContextTerminated) {
      _deviceWatchFailed(generation);
    } else if (subscribed) {
      // Anything that changed before the subscription was live is not an event.
      _deviceChanges.add(null);
    }
  }

  /// The connection is gone or never came up. A live connection that is lost
  /// is retried once at once (a socket-activated daemon, as systemd starts
  /// pipewire-pulse, comes back with no file event). Otherwise a daemon that is
  /// not running is waited for through the socket directory watch: if it changed
  /// while this attempt ran, try once more now, otherwise the next change does.
  void _deviceWatchFailed(int generation) {
    final wasLive = _watchLive;
    _closeDeviceWatch();
    if ((wasLive || _serverEventPending) &&
        generation == _deviceWatchGeneration) {
      _retryDeviceWatch(generation);
    }
  }

  void _retryDeviceWatch(int generation) {
    _serverEventPending = false;
    _connectDeviceWatch(generation);
  }

  /// Watches the daemon's socket directory with inotify (`Directory.watch`).
  ///
  /// libpulse raises no event for a daemon that appears later (`NOFAIL` does
  /// not wait for it either), so the file system is the event source. A TCP
  /// daemon, or no known runtime directory, has no local file to watch, so a
  /// failed connect there is final until `stopDeviceWatch` and `startDeviceWatch`.
  /// If inotify itself fails (watch limit) there is no reconnect either.
  void _armServerWatch(int generation) {
    unawaited(_serverWatch?.cancel());
    _serverWatch = null;
    final directory = _pulseServerDirectory();
    if (directory == null) {
      return;
    }
    _serverWatchDirectory = directory.path;
    var failed = false;
    _serverWatch = directory.watch().listen(
      (_) {
        if (generation != _deviceWatchGeneration) {
          return;
        }
        if (_pulseServerDirectory()?.path != _serverWatchDirectory) {
          _armServerWatch(generation); // The real directory has appeared.
        }
        _serverEventPending = true;
        if (_watchLoop == nullptr) {
          _retryDeviceWatch(generation);
        }
      },
      onError: (Object _) {
        failed = true;
        _serverWatch = null;
      },
      onDone: () {
        if (!failed && generation == _deviceWatchGeneration) {
          _armServerWatch(
            generation,
          ); // The directory was removed and made again.
        }
      },
    );
  }

  /// The directory holding the daemon's socket, or its nearest existing parent.
  Directory? _pulseServerDirectory() {
    final env = Platform.environment;
    final server = _server ?? env['PULSE_SERVER'];
    String? socket;
    if (server != null && server.trim().isNotEmpty) {
      socket = _unixSocketOf(server);
    } else {
      final runtime =
          env['PULSE_RUNTIME_PATH'] ??
          (env['XDG_RUNTIME_DIR'] == null
              ? null
              : '${env['XDG_RUNTIME_DIR']}/pulse');
      socket = runtime == null ? null : '$runtime/native';
    }
    if (socket == null) {
      return null;
    }
    var directory = File(socket).parent;
    while (!directory.existsSync() && directory.parent.path != directory.path) {
      directory = directory.parent;
    }
    return directory;
  }

  /// The first local socket in a `PULSE_SERVER` list, read as libpulse does:
  /// whitespace separated, an optional `{machine-id}` prefix, `unix:path` or a
  /// bare absolute path.
  static String? _unixSocketOf(String server) {
    for (final entry in server.trim().split(RegExp(r'\s+'))) {
      final address = entry.replaceFirst(RegExp(r'^\{[^}]*\}'), '');
      if (address.startsWith('unix:')) {
        return address.substring('unix:'.length);
      }
      if (address.startsWith('/')) {
        return address;
      }
    }
    return null;
  }

  void _closeDeviceWatch() {
    final loop = _watchLoop;
    final context = _watchContext;
    _watchLoop = nullptr;
    _watchContext = nullptr;
    _watchLive = false;
    if (loop != nullptr) {
      if (context != nullptr) {
        _async.threadedMainloopLock(loop);
        _async.contextDisconnect(context);
        _async.threadedMainloopUnlock(loop);
      }
      _async.threadedMainloopStop(loop);
      if (context != nullptr) {
        _async.contextUnref(context);
      }
      _async.threadedMainloopFree(loop);
    }
    _watchState?.close();
    _watchEvent?.close();
    _watchSubscribed?.close();
    _watchState = null;
    _watchEvent = null;
    _watchSubscribed = null;
  }

  @override
  void stopDeviceWatch() {
    _deviceWatching = false;
    _deviceWatchGeneration++;
    unawaited(_serverWatch?.cancel());
    _serverWatch = null;
    _serverEventPending = false;
    _closeDeviceWatch();
  }

  @override
  void dispose() {
    stopDeviceWatch();
    stopLoopback();
    stop();
    unawaited(_captureOut.close());
    unawaited(_loopbackOut.close());
    unawaited(_deviceChanges.close());
  }

  String? _presentId(String? id) => id == null || id.isEmpty ? null : id;

  bool get _wantCapture =>
      _presentId(_captureId) != null || _presentId(_renderId) == null;

  bool get _wantRender =>
      _presentId(_renderId) != null || _presentId(_captureId) == null;

  bool _startGraph() {
    final capture = _wantCapture ? _presentId(_captureId) : null;
    final render = _wantRender ? _presentId(_renderId) : null;
    final key = (capture: capture, render: render, aec: _noiseCancelling);
    final live = _graph;
    // The convergence select repeats the ids start opened: keep that stream.
    if (_running && live != null && key == _graphKey && live.healthy) {
      return true;
    }
    if (_wantCapture) {
      _emitSilence();
    }
    _stopGraph();
    // A stream to a missing device, or to no daemon, fails later on the
    // Pulse thread; start answers now, as `pa_simple_new` did, from the
    // catalog. No id needs some device of that direction.
    final catalog = _enumerateSync();
    bool present(String? id, {required bool isCapture}) => catalog.any(
      (e) => e.isCapture == isCapture && (id == null || e.id == id),
    );
    if (_wantCapture && !present(capture, isCapture: true) ||
        _wantRender && !present(render, isCapture: false)) {
      return false;
    }
    final aec = _wantCapture && _noiseCancelling ? SpeexAec.tryStart() : null;
    final graph = _PulseClient.open(
      _async,
      record: _wantCapture,
      recordDevice: capture,
      playback: _wantRender,
      playbackDevice: render,
      onFrame: _onCaptureFrame,
      onWritten: (bytes) => _aec?.playback(bytes),
    );
    if (graph == null) {
      aec?.dispose();
      return false;
    }
    _graph = graph;
    _graphKey = key;
    _aec = aec;
    _running = true;
    _nativeFormats = NativeFormatReport(
      capture: _wantCapture ? AudioFormat.pcm16le24k : null,
      playback: _wantRender ? AudioFormat.pcm16le24k : null,
    );
    return true;
  }

  void _onCaptureFrame(Uint8List frame) {
    if (!_running || _paused) {
      return;
    }
    final aec = _aec;
    _captureOut.add(aec == null ? frame : aec.process(frame));
  }

  void _stopGraph() {
    _running = false;
    _nativeFormats = const NativeFormatReport();
    _graph?.close();
    _graph = null;
    _graphKey = null;
    _aec?.dispose();
    _aec = null;
  }

  /// The monitor source of the render sink, or null when that sink is gone.
  String? _monitorSourceForRender() {
    final monitors = _sinkMonitors();
    final want = _presentId(_renderId) ?? _defaultSinkName();
    return want == null ? monitors.values.firstOrNull : monitors[want];
  }

  void _emitSilence() {
    _captureOut.add(Uint8List(_silenceBytes));
  }

  List<Endpoint> _enumerateSync() {
    final items = <Endpoint>[];
    final loop = _async.mainloopNew();
    if (loop == nullptr) {
      return items;
    }
    final api = _async.mainloopGetApi(loop);
    final name = 'flutter_ai_communications'.toNativeUtf8();
    final context = _async.contextNew(api, name.cast());
    malloc.free(name);
    if (context == nullptr) {
      _async.mainloopFree(loop);
      return items;
    }
    if (_async.contextConnect(context, nullptr, 0, nullptr) < 0) {
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return items;
    }
    if (!_waitReady(loop, context)) {
      _async.contextDisconnect(context);
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return items;
    }

    final defaultSource = _namedDevice(loop, context, sources: true);
    final defaultSink = _namedDevice(loop, context, sources: false);
    items.addAll(
      _collect(loop, context, sources: true, defaultId: defaultSource),
    );
    items.addAll(
      _collect(loop, context, sources: false, defaultId: defaultSink),
    );

    _async.contextDisconnect(context);
    _async.contextUnref(context);
    _async.mainloopFree(loop);
    return items;
  }

  bool _waitReady(Pointer<PaMainloop> loop, Pointer<PaContext> context) {
    for (var i = 0; i < 2000; i++) {
      final state = _async.contextGetState(context);
      if (state == paContextReady) {
        return true;
      }
      if (state == paContextFailed || state == paContextTerminated) {
        return false;
      }
      _async.mainloopIterate(loop, 1, nullptr);
    }
    return false;
  }

  List<Endpoint> _collect(
    Pointer<PaMainloop> loop,
    Pointer<PaContext> context, {
    required bool sources,
    String? defaultId,
  }) {
    final collected = <Endpoint>[];
    late final NativeCallable<
      Void Function(
        Pointer<PaContext>,
        Pointer<PaNamedDevice>,
        Int32,
        Pointer<Void>,
      )
    >
    callable;
    callable =
        NativeCallable<
          Void Function(
            Pointer<PaContext>,
            Pointer<PaNamedDevice>,
            Int32,
            Pointer<Void>,
          )
        >.isolateLocal((
          Pointer<PaContext> _,
          Pointer<PaNamedDevice> info,
          int eol,
          Pointer<Void> userdata,
        ) {
          if (eol != 0 || info == nullptr) {
            return;
          }
          final id = pulseString(info.ref.name) ?? '';
          if (id.isEmpty) {
            return;
          }
          if (sources &&
              (id.startsWith('auto_null.') || id.contains('.monitor'))) {
            return;
          }
          final name = pulseString(info.ref.description) ?? id;
          var bus = '';
          var formFactor = '';
          var card = 0xffffffff;
          try {
            final props = pulseProplist(info);
            bus =
                _async.proplistGets(props, 'device.bus') ??
                _async.proplistGets(props, 'device.api') ??
                '';
            formFactor = _async.proplistGets(props, 'device.form_factor') ?? '';
            card = pulseCard(info);
          } on Object {
            // Pulse layout drift must not drop the Endpoint.
          }
          collected.add(
            linuxEndpointFromPulse(
              id: id,
              name: name,
              isCapture: sources,
              bus: bus,
              formFactor: formFactor,
              card: card,
              osDefault: defaultId != null && id == defaultId,
            ),
          );
        });
    final op = sources
        ? _async.getSourceInfoList(context, callable.nativeFunction, nullptr)
        : _async.getSinkInfoList(context, callable.nativeFunction, nullptr);
    if (op == nullptr) {
      callable.close();
      return collected;
    }
    for (var i = 0; i < 200; i++) {
      if (_async.operationGetState(op) != paOperationRunning) {
        break;
      }
      _async.mainloopIterate(loop, 1, nullptr);
    }
    _async.operationUnref(op);
    callable.close();
    return collected;
  }

  Map<String, String> _sinkMonitors() {
    final monitors = <String, String>{};
    final loop = _async.mainloopNew();
    if (loop == nullptr) {
      return monitors;
    }
    final api = _async.mainloopGetApi(loop);
    final name = 'flutter_ai_communications'.toNativeUtf8();
    final context = _async.contextNew(api, name.cast());
    malloc.free(name);
    if (context == nullptr) {
      _async.mainloopFree(loop);
      return monitors;
    }
    if (_async.contextConnect(context, nullptr, 0, nullptr) < 0) {
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return monitors;
    }
    if (!_waitReady(loop, context)) {
      _async.contextDisconnect(context);
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return monitors;
    }
    late final NativeCallable<
      Void Function(
        Pointer<PaContext>,
        Pointer<PaNamedDevice>,
        Int32,
        Pointer<Void>,
      )
    >
    callable;
    callable =
        NativeCallable<
          Void Function(
            Pointer<PaContext>,
            Pointer<PaNamedDevice>,
            Int32,
            Pointer<Void>,
          )
        >.isolateLocal((
          Pointer<PaContext> _,
          Pointer<PaNamedDevice> info,
          int eol,
          Pointer<Void> userdata,
        ) {
          if (eol != 0 || info == nullptr) {
            return;
          }
          final id = pulseString(info.ref.name) ?? '';
          if (id.isEmpty) {
            return;
          }
          final monitor = pulseString(info.ref.monitorName) ?? '$id.monitor';
          monitors[id] = monitor;
        });
    final op = _async.getSinkInfoList(
      context,
      callable.nativeFunction,
      nullptr,
    );
    if (op == nullptr) {
      callable.close();
      _async.contextDisconnect(context);
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return monitors;
    }
    for (var i = 0; i < 200; i++) {
      if (_async.operationGetState(op) != paOperationRunning) {
        break;
      }
      _async.mainloopIterate(loop, 1, nullptr);
    }
    _async.operationUnref(op);
    callable.close();
    _async.contextDisconnect(context);
    _async.contextUnref(context);
    _async.mainloopFree(loop);
    return monitors;
  }

  String? _namedDevice(
    Pointer<PaMainloop> loop,
    Pointer<PaContext> context, {
    required bool sources,
  }) {
    String? id;
    late final NativeCallable<
      Void Function(
        Pointer<PaContext>,
        Pointer<PaNamedDevice>,
        Int32,
        Pointer<Void>,
      )
    >
    callable;
    callable =
        NativeCallable<
          Void Function(
            Pointer<PaContext>,
            Pointer<PaNamedDevice>,
            Int32,
            Pointer<Void>,
          )
        >.isolateLocal((
          Pointer<PaContext> _,
          Pointer<PaNamedDevice> info,
          int eol,
          Pointer<Void> userdata,
        ) {
          if (eol != 0 || info == nullptr || id != null) {
            return;
          }
          final name = pulseString(info.ref.name) ?? '';
          if (name.isNotEmpty) {
            id = name;
          }
        });
    final query = (sources ? '@DEFAULT_SOURCE@' : '@DEFAULT_SINK@')
        .toNativeUtf8();
    final op = sources
        ? _async.getSourceInfoByName(
            context,
            query.cast(),
            callable.nativeFunction,
            nullptr,
          )
        : _async.getSinkInfoByName(
            context,
            query.cast(),
            callable.nativeFunction,
            nullptr,
          );
    malloc.free(query);
    if (op == nullptr) {
      callable.close();
      return null;
    }
    for (var i = 0; i < 200; i++) {
      if (_async.operationGetState(op) != paOperationRunning) {
        break;
      }
      _async.mainloopIterate(loop, 1, nullptr);
    }
    _async.operationUnref(op);
    callable.close();
    return id;
  }

  String? _defaultSinkName() {
    final loop = _async.mainloopNew();
    if (loop == nullptr) {
      return null;
    }
    final api = _async.mainloopGetApi(loop);
    final name = 'flutter_ai_communications'.toNativeUtf8();
    final context = _async.contextNew(api, name.cast());
    malloc.free(name);
    if (context == nullptr) {
      _async.mainloopFree(loop);
      return null;
    }
    if (_async.contextConnect(context, nullptr, 0, nullptr) < 0) {
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return null;
    }
    if (!_waitReady(loop, context)) {
      _async.contextDisconnect(context);
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return null;
    }
    String? sink;
    late final NativeCallable<
      Void Function(
        Pointer<PaContext>,
        Pointer<PaNamedDevice>,
        Int32,
        Pointer<Void>,
      )
    >
    callable;
    callable =
        NativeCallable<
          Void Function(
            Pointer<PaContext>,
            Pointer<PaNamedDevice>,
            Int32,
            Pointer<Void>,
          )
        >.isolateLocal((
          Pointer<PaContext> _,
          Pointer<PaNamedDevice> info,
          int eol,
          Pointer<Void> userdata,
        ) {
          if (eol != 0 || info == nullptr || sink != null) {
            return;
          }
          final id = pulseString(info.ref.name) ?? '';
          if (id.isNotEmpty) {
            sink = id;
          }
        });
    final query = '@DEFAULT_SINK@'.toNativeUtf8();
    final op = _async.getSinkInfoByName(
      context,
      query.cast(),
      callable.nativeFunction,
      nullptr,
    );
    malloc.free(query);
    if (op == nullptr) {
      callable.close();
      _async.contextDisconnect(context);
      _async.contextUnref(context);
      _async.mainloopFree(loop);
      return null;
    }
    for (var i = 0; i < 200; i++) {
      if (_async.operationGetState(op) != paOperationRunning) {
        break;
      }
      _async.mainloopIterate(loop, 1, nullptr);
    }
    _async.operationUnref(op);
    callable.close();
    _async.contextDisconnect(context);
    _async.contextUnref(context);
    _async.mainloopFree(loop);
    return sink;
  }
}

/// One Pulse client: a threaded mainloop, its context, and the record and
/// playback streams on that context. [close] ends the client connection, so
/// the daemon drops its streams at once, whatever state the source is in.
///
/// Thread model: libpulse runs the mainloop on its own thread and calls every
/// callback there with the mainloop lock held. Each callback is a
/// `NativeCallable.listener`, which only posts to this isolate; the handler
/// runs later on the isolate thread. A handler re-reads Pulse state under the
/// lock and does nothing once the client is closed, so a stale post is
/// harmless.
///
/// Lock rules: every libpulse call from this isolate holds the mainloop lock,
/// and this isolate never waits for the Pulse thread while holding it, so the
/// two threads cannot deadlock. `pa_threaded_mainloop_stop` joins the thread
/// and is called without the lock. The callables are closed after the thread
/// is joined and the streams and context are released, so Pulse never calls
/// a closed callable.
final class _PulseClient {
  _PulseClient._(
    this._pulse,
    this._loop,
    this._context, {
    required this._record,
    required this._recordDevice,
    required this._recordName,
    required this._playback,
    required this._playbackDevice,
    required this._onFrame,
    required this._onWritten,
  });

  /// Opens the client and starts its connection, or null when libpulse
  /// refuses at once. The streams are connected when the context is ready.
  static _PulseClient? open(
    PulseAsync pulse, {
    bool record = false,
    String? recordDevice,
    String recordName = 'capture',
    bool playback = false,
    String? playbackDevice,
    required void Function(Uint8List frame) onFrame,
    void Function(Uint8List bytes)? onWritten,
  }) {
    final loop = pulse.threadedMainloopNew();
    if (loop == nullptr) {
      return null;
    }
    final name = 'flutter_ai_communications'.toNativeUtf8();
    final context = pulse.contextNew(
      pulse.threadedMainloopGetApi(loop),
      name.cast(),
    );
    malloc.free(name);
    if (context == nullptr) {
      pulse.threadedMainloopFree(loop);
      return null;
    }
    final client = _PulseClient._(
      pulse,
      loop,
      context,
      record: record,
      recordDevice: recordDevice,
      recordName: recordName,
      playback: playback,
      playbackDevice: playbackDevice,
      onFrame: onFrame,
      onWritten: onWritten,
    );
    pulse.contextSetStateCallback(
      context,
      client._contextState.nativeFunction,
      nullptr,
    );
    pulse.threadedMainloopLock(loop);
    final connected = pulse.contextConnect(context, nullptr, 0, nullptr);
    final started = connected < 0 ? -1 : pulse.threadedMainloopStart(loop);
    pulse.threadedMainloopUnlock(loop);
    if (started < 0) {
      _log.warning(
        'pulse.client result=connectFailed '
        'error=${pulse.strerror(pulse.contextErrno(context))}',
      );
      client.close();
      return null;
    }
    return client;
  }

  final PulseAsync _pulse;
  final Pointer<PaThreadedMainloop> _loop;
  final Pointer<PaContext> _context;
  final bool _record;
  final String? _recordDevice;
  final String _recordName;
  final bool _playback;
  final String? _playbackDevice;
  final void Function(Uint8List frame) _onFrame;
  final void Function(Uint8List bytes)? _onWritten;

  late final _contextState =
      NativeCallable<Void Function(Pointer<PaContext>, Pointer<Void>)>.listener(
        (Pointer<PaContext> _, Pointer<Void> _) => _onContextState(),
      );

  /// Made when the context is ready, for the streams this client opens.
  NativeCallable<PaStreamNotify>? _streamState;
  NativeCallable<PaStreamRequest>? _readable;
  NativeCallable<PaStreamRequest>? _writable;

  Pointer<PaStream> _recordStream = nullptr;
  Pointer<PaStream> _playbackStream = nullptr;
  var _streamsOpened = false;
  var _closed = false;

  /// The context or the playback stream failed: playback is dropped, not
  /// queued for a stream that will never take it.
  var _playbackDead = false;

  /// The odd byte of a chunk, held so every write is whole 16-bit samples
  /// (`pa_stream_write` refuses a partial frame).
  int? _carry;

  /// Captured bytes short of a whole frame.
  final _captured = BytesBuilder(copy: false);

  /// Playback not yet taken by the daemon; the head is consumed from
  /// [_pendingOffset].
  final _pending = Queue<Uint8List>();
  var _pendingOffset = 0;

  final _peekData = calloc<Pointer<Void>>();
  final _peekSize = calloc<Size>();
  static const _writeChunk = 16384;
  final _writeBuffer = calloc<Uint8>(_writeChunk);

  /// False once the context or one of its streams has failed.
  bool get healthy {
    if (_closed ||
        (_streamsOpened &&
            ((_record && _recordStream == nullptr) ||
                (_playback && _playbackStream == nullptr)))) {
      return false;
    }
    _pulse.threadedMainloopLock(_loop);
    final context = _pulse.contextGetState(_context);
    bool failed(Pointer<PaStream> stream) {
      if (stream == nullptr) {
        return false;
      }
      final state = _pulse.streamGetState(stream);
      return state == paStreamFailed || state == paStreamTerminated;
    }

    final ok =
        context != paContextFailed &&
        context != paContextTerminated &&
        !failed(_recordStream) &&
        !failed(_playbackStream);
    _pulse.threadedMainloopUnlock(_loop);
    return ok;
  }

  /// Queues [bytes] for playback and writes what the daemon accepts now; the
  /// write callback takes the rest as room opens.
  void play(Uint8List bytes) {
    if (_closed || !_playback || _playbackDead) {
      return;
    }
    final carry = _carry;
    final chunk = carry == null
        ? Uint8List.fromList(bytes)
        : (Uint8List(bytes.length + 1)
            ..[0] = carry
            ..setRange(1, bytes.length + 1, bytes));
    final whole = chunk.length & ~1;
    _carry = whole < chunk.length ? chunk[whole] : null;
    if (whole > 0) {
      _pending.add(Uint8List.sublistView(chunk, 0, whole));
      _onWritable();
    }
  }

  /// Drops queued playback here and on the daemon.
  void flush() {
    if (_closed) {
      return;
    }
    _pending.clear();
    _pendingOffset = 0;
    _carry = null;
    if (_playbackStream == nullptr) {
      return;
    }
    _pulse.threadedMainloopLock(_loop);
    final op = _pulse.streamFlush(_playbackStream, nullptr, nullptr);
    if (op != nullptr) {
      _pulse.operationUnref(op);
    }
    _pulse.threadedMainloopUnlock(_loop);
  }

  /// Ends the client. The daemon drops its streams when the connection
  /// closes; nothing of this client runs after this returns.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _pulse.threadedMainloopLock(_loop);
    _pulse.contextDisconnect(_context);
    _pulse.threadedMainloopUnlock(_loop);
    _pulse.threadedMainloopStop(_loop);
    if (_recordStream != nullptr) {
      _pulse.streamUnref(_recordStream);
    }
    if (_playbackStream != nullptr) {
      _pulse.streamUnref(_playbackStream);
    }
    _recordStream = nullptr;
    _playbackStream = nullptr;
    _pulse.contextUnref(_context);
    _pulse.threadedMainloopFree(_loop);
    _contextState.close();
    _streamState?.close();
    _readable?.close();
    _writable?.close();
    calloc.free(_peekData);
    calloc.free(_peekSize);
    calloc.free(_writeBuffer);
    _pending.clear();
  }

  void _onContextState() {
    if (_closed) {
      return;
    }
    _pulse.threadedMainloopLock(_loop);
    final state = _pulse.contextGetState(_context);
    if (state == paContextReady && !_streamsOpened) {
      _streamsOpened = true;
      _streamState = NativeCallable<PaStreamNotify>.listener(
        (Pointer<PaStream> stream, Pointer<Void> _) => _onStreamState(stream),
      );
      if (_record) {
        _readable = NativeCallable<PaStreamRequest>.listener(
          (Pointer<PaStream> _, int _, Pointer<Void> _) => _onReadable(),
        );
        _recordStream = _openStream(record: true);
      }
      if (_playback) {
        _writable = NativeCallable<PaStreamRequest>.listener(
          (Pointer<PaStream> _, int _, Pointer<Void> _) => _onWritable(),
        );
        _playbackStream = _openStream(record: false);
        if (_playbackStream == nullptr) {
          _dropPlayback();
        }
      }
    }
    final error = _pulse.contextErrno(_context);
    _pulse.threadedMainloopUnlock(_loop);
    if (state == paContextFailed || state == paContextTerminated) {
      _dropPlayback();
      _log.warning(
        'pulse.client result=contextFailed error=${_pulse.strerror(error)}',
      );
    }
  }

  /// Creates and connects one stream: s16le, 24 kHz, mono, Pulse converts
  /// from the device format. The lock is held.
  Pointer<PaStream> _openStream({required bool record}) {
    final spec = calloc<PaSampleSpec>();
    spec.ref
      ..format = paSampleS16le
      ..rate = _sampleRate
      ..channels = 1;
    // Capture: one frame per fragment, so a frame arrives every 10 ms.
    // Playback: 100 ms ahead of the device; the rest waits in [_pending].
    // Speex gets the far end when it is written here, so this bound is how
    // far the reference leads the echo, and it must stay inside the 200 ms
    // filter. The daemon default (2 s on PipeWire-Pulse) would not.
    final attr = calloc<PaBufferAttr>();
    attr.ref
      ..maxlength = paBufferDefault
      ..tlength = record ? paBufferDefault : _playbackAheadBytes
      ..prebuf = paBufferDefault
      ..minreq = paBufferDefault
      ..fragsize = record ? _frameBytes : paBufferDefault;
    final name = (record ? _recordName : 'render').toNativeUtf8();
    final device = (record ? _recordDevice : _playbackDevice)?.toNativeUtf8();
    try {
      final stream = _pulse.streamNew(_context, name.cast(), spec, nullptr);
      if (stream == nullptr) {
        _log.warning(
          'pulse.stream name=${record ? _recordName : 'render'} '
          'result=createFailed '
          'error=${_pulse.strerror(_pulse.contextErrno(_context))}',
        );
        return nullptr;
      }
      _pulse.streamSetStateCallback(
        stream,
        _streamState!.nativeFunction,
        nullptr,
      );
      final int connected;
      if (record) {
        _pulse.streamSetReadCallback(
          stream,
          _readable!.nativeFunction,
          nullptr,
        );
        connected = _pulse.streamConnectRecord(
          stream,
          device?.cast() ?? nullptr,
          attr,
          paStreamAdjustLatency,
        );
      } else {
        _pulse.streamSetWriteCallback(
          stream,
          _writable!.nativeFunction,
          nullptr,
        );
        connected = _pulse.streamConnectPlayback(
          stream,
          device?.cast() ?? nullptr,
          attr,
          paStreamAdjustLatency,
          nullptr,
          nullptr,
        );
      }
      if (connected < 0) {
        _log.warning(
          'pulse.stream name=${record ? _recordName : 'render'} '
          'result=connectFailed '
          'error=${_pulse.strerror(_pulse.contextErrno(_context))}',
        );
        _pulse.streamUnref(stream);
        return nullptr;
      }
      return stream;
    } finally {
      calloc.free(spec);
      calloc.free(attr);
      malloc.free(name);
      if (device != null) {
        malloc.free(device);
      }
    }
  }

  void _onStreamState(Pointer<PaStream> stream) {
    if (_closed || (stream != _recordStream && stream != _playbackStream)) {
      return;
    }
    _pulse.threadedMainloopLock(_loop);
    final state = _pulse.streamGetState(stream);
    final error = _pulse.contextErrno(_context);
    _pulse.threadedMainloopUnlock(_loop);
    if (state == paStreamFailed || state == paStreamTerminated) {
      if (stream == _playbackStream) {
        _dropPlayback();
      }
      _log.warning(
        'pulse.stream name=${stream == _recordStream ? _recordName : 'render'} '
        'result=failed error=${_pulse.strerror(error)}',
      );
    }
  }

  void _dropPlayback() {
    _playbackDead = true;
    _pending.clear();
    _pendingOffset = 0;
    _carry = null;
  }

  /// Takes every fragment Pulse holds and hands on whole frames.
  void _onReadable() {
    if (_closed || _recordStream == nullptr) {
      return;
    }
    _pulse.threadedMainloopLock(_loop);
    while (_pulse.streamPeek(_recordStream, _peekData, _peekSize) >= 0) {
      final size = _peekSize.value;
      if (size == 0) {
        break;
      }
      final data = _peekData.value;
      // A null pointer is a hole in the stream: it is silence.
      _captured.add(
        data == nullptr
            ? Uint8List(size)
            : Uint8List.fromList(data.cast<Uint8>().asTypedList(size)),
      );
      _pulse.streamDrop(_recordStream);
    }
    _pulse.threadedMainloopUnlock(_loop);
    if (_captured.length < _frameBytes) {
      return;
    }
    final bytes = _captured.takeBytes();
    final whole = bytes.length - bytes.length % _frameBytes;
    if (whole < bytes.length) {
      _captured.add(Uint8List.sublistView(bytes, whole));
    }
    for (var at = 0; at < whole && !_closed; at += _frameBytes) {
      _onFrame(bytes.sublist(at, at + _frameBytes));
    }
  }

  /// Writes queued playback while the daemon has room.
  void _onWritable() {
    if (_closed || _playbackStream == nullptr || _pending.isEmpty) {
      return;
    }
    final written = <Uint8List>[];
    _pulse.threadedMainloopLock(_loop);
    // -1 (not ready, or failed) is no room; the write callback comes when
    // the daemon asks for data.
    var room = _pulse.streamWritableSize(_playbackStream);
    while (room > 0 && _pending.isNotEmpty) {
      final head = _pending.first;
      // Whole samples only: every queued chunk has an even length.
      final count =
          min(min(room, head.length - _pendingOffset), _writeChunk) & ~1;
      if (count == 0) {
        break;
      }
      _writeBuffer.asTypedList(count).setRange(0, count, head, _pendingOffset);
      if (_pulse.streamWrite(
            _playbackStream,
            _writeBuffer.cast(),
            count,
            nullptr,
            0,
            paSeekRelative,
          ) <
          0) {
        break;
      }
      written.add(
        Uint8List.sublistView(head, _pendingOffset, _pendingOffset + count),
      );
      room -= count;
      _pendingOffset += count;
      if (_pendingOffset == head.length) {
        _pending.removeFirst();
        _pendingOffset = 0;
      }
    }
    _pulse.threadedMainloopUnlock(_loop);
    final onWritten = _onWritten;
    if (onWritten != null) {
      written.forEach(onWritten);
    }
  }
}

const _pulseSubscribeMask = 0x0001 | 0x0002 | 0x0080 | 0x0200;
