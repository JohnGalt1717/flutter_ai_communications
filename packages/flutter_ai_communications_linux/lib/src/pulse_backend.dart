import 'dart:async';
import 'dart:io';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'aec_processor.dart';
import 'audio_backend.dart';
import 'pulse_ffi.dart';
import 'route_class.dart';

const _sampleRate = 24000;
const _silenceBytes = 480;
const _frameBytes = 480;

/// Pulse / PipeWire-Pulse capture and render.
final class PulseAudioBackend implements AudioBackend {
  /// Opens `libpulse` and `libpulse-simple`.
  ///
  /// [server] overrides `PULSE_SERVER` for the device watch (`unix:/path`).
  PulseAudioBackend({this._server})
    : _simple = PulseSimple(DynamicLibrary.open('libpulse-simple.so.0')),
      _async = PulseAsync(DynamicLibrary.open('libpulse.so.0'));

  final String? _server;
  final PulseSimple _simple;
  final PulseAsync _async;

  Pointer<PaSimple> _render = nullptr;
  Isolate? _captureIsolate;
  ReceivePort? _capturePort;
  SendPort? _captureControl;
  var _running = false;
  var _paused = false;
  var _captureGeneration = 0;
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
  Isolate? _loopbackIsolate;
  ReceivePort? _loopbackPort;
  SendPort? _loopbackControl;
  var _loopbackGeneration = 0;
  var _loopbackRunning = false;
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
    if (device == null || device.isEmpty) {
      return false;
    }
    final spec = calloc<PaSampleSpec>();
    try {
      spec.ref
        ..format = paSampleS16le
        ..rate = _sampleRate
        ..channels = 1;
      final probe = _simple.open(
        direction: paStreamRecord,
        device: device,
        spec: spec,
        streamName: 'loopback',
      );
      if (probe == nullptr) {
        return false;
      }
      _simple.freeStream(probe);
    } finally {
      calloc.free(spec);
    }
    _startLoopbackIsolate(device);
    return true;
  }

  void _teardownLoopback() {
    _loopbackGeneration++;
    _loopbackRunning = false;
    final isolate = _loopbackIsolate;
    final port = _loopbackPort;
    final control = _loopbackControl;
    _loopbackIsolate = null;
    _loopbackPort = null;
    _loopbackControl = null;
    _releaseCaptureIsolate(isolate: isolate, port: port, control: control);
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
    _captureControl?.send(const _PauseCommand());
  }

  @override
  void resume() {
    _paused = false;
    _captureControl?.send(const _ResumeCommand());
  }

  @override
  void play(Uint8List bytes) {
    if (!_running || _paused || _render == nullptr || bytes.isEmpty) {
      return;
    }
    final error = calloc<Int32>();
    final data = calloc<Uint8>(bytes.length);
    try {
      data.asTypedList(bytes.length).setAll(0, bytes);
      _simple.write(_render, data.cast(), bytes.length, error);
    } finally {
      calloc.free(data);
      calloc.free(error);
    }
    if (_noiseCancelling) {
      _captureControl?.send(_PlaybackCommand(Uint8List.fromList(bytes)));
    }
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
    _captureControl?.send(const _FlushCommand());
    if (_render == nullptr) {
      return;
    }
    final error = calloc<Int32>();
    try {
      _simple.flush(_render, error);
    } finally {
      calloc.free(error);
    }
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
    if (_wantCapture) {
      _emitSilence();
    }
    _stopGraph();
    final spec = calloc<PaSampleSpec>();
    try {
      spec.ref
        ..format = paSampleS16le
        ..rate = _sampleRate
        ..channels = 1;
      if (_wantRender) {
        final render = _simple.open(
          direction: paStreamPlayback,
          device: _renderId,
          spec: spec,
        );
        if (render == nullptr) {
          return false;
        }
        _render = render;
      }
      _running = true;
      if (_wantCapture) {
        _startCaptureIsolate();
      }
      _nativeFormats = NativeFormatReport(
        capture: _wantCapture ? AudioFormat.pcm16le24k : null,
        playback: _wantRender ? AudioFormat.pcm16le24k : null,
      );
      return true;
    } finally {
      calloc.free(spec);
    }
  }

  void _stopGraph() {
    _captureGeneration++;
    _running = false;
    _nativeFormats = const NativeFormatReport();
    final isolate = _captureIsolate;
    final port = _capturePort;
    final control = _captureControl;
    _captureIsolate = null;
    _capturePort = null;
    _captureControl = null;
    _releaseCaptureIsolate(isolate: isolate, port: port, control: control);
    if (_render != nullptr) {
      _simple.freeStream(_render);
      _render = nullptr;
    }
  }

  void _releaseCaptureIsolate({
    Isolate? isolate,
    ReceivePort? port,
    SendPort? control,
  }) {
    control?.send(const _StopCommand());
    if (isolate == null) {
      port?.close();
      return;
    }
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      isolate.kill(priority: Isolate.immediate);
      try {
        port?.close();
      } on Object {
        // Closed on _StoppedAck.
      }
    });
  }

  void _startCaptureIsolate() {
    final generation = ++_captureGeneration;
    final port = ReceivePort();
    _capturePort = port;
    port.listen((message) {
      if (message is _StoppedAck) {
        try {
          port.close();
        } on Object {
          // Already closed by the bounded shutdown.
        }
        return;
      }
      if (generation != _captureGeneration) {
        return;
      }
      if (message is SendPort) {
        _captureControl = message;
        if (_paused) {
          message.send(const _PauseCommand());
        }
        return;
      }
      if (message is Uint8List && _running && !_paused) {
        _captureOut.add(message);
      }
    });
    Isolate.spawn(
      _captureMain,
      _CaptureStart(
        sendPort: port.sendPort,
        device: _captureId,
        aec: _noiseCancelling,
      ),
    ).then((isolate) {
      if (generation != _captureGeneration || !_running) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      _captureIsolate = isolate;
    });
  }

  void _startLoopbackIsolate(String device) {
    final generation = ++_loopbackGeneration;
    _loopbackRunning = true;
    final port = ReceivePort();
    _loopbackPort = port;
    port.listen((message) {
      if (message is _StoppedAck) {
        try {
          port.close();
        } on Object {
          // Already closed by the bounded shutdown.
        }
        return;
      }
      if (generation != _loopbackGeneration) {
        return;
      }
      if (message is SendPort) {
        _loopbackControl = message;
        return;
      }
      if (message is Uint8List && _loopbackRunning) {
        _loopbackOut.add(message);
      }
    });
    Isolate.spawn(
      _captureMain,
      _CaptureStart(
        sendPort: port.sendPort,
        device: device,
        streamName: 'loopback',
      ),
    ).then((isolate) {
      if (generation != _loopbackGeneration || !_loopbackRunning) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      _loopbackIsolate = isolate;
    });
  }

  String? _monitorSourceForRender() {
    final monitors = _sinkMonitors();
    final want = _presentId(_renderId) ?? _defaultSinkName();
    if (want != null) {
      final named = monitors[want];
      if (named != null && named.isNotEmpty) {
        return named;
      }
      return '$want.monitor';
    }
    for (final name in monitors.values) {
      if (name.isNotEmpty) {
        return name;
      }
    }
    return null;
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

final class _CaptureStart {
  const _CaptureStart({
    required this.sendPort,
    this.device,
    this.streamName,
    this.aec = false,
  });

  final SendPort sendPort;
  final String? device;
  final String? streamName;
  final bool aec;
}

sealed class _CaptureCommand {
  const _CaptureCommand();
}

final class _StopCommand extends _CaptureCommand {
  const _StopCommand();
}

final class _StoppedAck {
  const _StoppedAck();
}

final class _PauseCommand extends _CaptureCommand {
  const _PauseCommand();
}

final class _ResumeCommand extends _CaptureCommand {
  const _ResumeCommand();
}

final class _PlaybackCommand extends _CaptureCommand {
  const _PlaybackCommand(this.bytes);

  final Uint8List bytes;
}

final class _FlushCommand extends _CaptureCommand {
  const _FlushCommand();
}

Future<void> _captureMain(_CaptureStart start) async {
  final control = ReceivePort();
  start.sendPort.send(control.sendPort);
  final simple = PulseSimple(DynamicLibrary.open('libpulse-simple.so.0'));
  final spec = calloc<PaSampleSpec>();
  spec.ref
    ..format = paSampleS16le
    ..rate = _sampleRate
    ..channels = 1;
  final stream = simple.open(
    direction: paStreamRecord,
    device: start.device,
    spec: spec,
    streamName: start.streamName,
  );
  calloc.free(spec);
  if (stream == nullptr) {
    control.close();
    start.sendPort.send(const _StoppedAck());
    return;
  }
  final aec = start.aec ? SpeexAec.tryStart() : null;
  var running = true;
  var paused = false;
  control.listen((message) {
    switch (message) {
      case _StopCommand():
        running = false;
      case _PauseCommand():
        paused = true;
      case _ResumeCommand():
        paused = false;
      case _PlaybackCommand(:final bytes):
        aec?.playback(bytes);
      case _FlushCommand():
        aec?.flush();
    }
  });
  final error = calloc<Int32>();
  final buffer = calloc<Uint8>(_frameBytes);
  try {
    while (running) {
      await Future<void>.delayed(Duration.zero);
      if (!running) {
        break;
      }
      if (paused) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        continue;
      }
      final status = simple.read(stream, buffer.cast(), _frameBytes, error);
      if (status < 0) {
        break;
      }
      final raw = Uint8List.fromList(buffer.asTypedList(_frameBytes));
      start.sendPort.send(aec == null ? raw : aec.process(raw));
    }
  } finally {
    aec?.dispose();
    simple.freeStream(stream);
    calloc.free(buffer);
    calloc.free(error);
    control.close();
    start.sendPort.send(const _StoppedAck());
  }
}

const _pulseSubscribeMask = 0x0001 | 0x0002 | 0x0080 | 0x0200;
