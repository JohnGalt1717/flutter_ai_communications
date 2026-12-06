import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_ai_communications/flutter_ai_communications.dart';
import 'package:logging/logging.dart';

import 'debug_endpoint_platform.dart';
import 'debug_endpoints.dart';
import 'fac_debug_options.dart';
import 'fac_endpoint_override.dart';
import 'inject_files.dart';
import 'injected_capture_source.dart';
import 'injected_video_source.dart';
import 'playback_tap.dart';
import 'video_frames.dart';
import 'wav_pcm.dart';

/// One VM service extension handler.
typedef FacExtensionHandler =
    Future<developer.ServiceExtensionResponse> Function(
      String method,
      Map<String, String> params,
    );

/// Registers a VM service extension. The real one is `dart:developer`.
typedef FacExtensionRegistrar =
    void Function(String name, FacExtensionHandler handler);

/// What an installed Debug harness holds, for Dart callers (a test, the
/// example). The same operations are the `ext.fac.*` extensions.
final class FacDebugHandle {
  FacDebugHandle._(this.source, this.playback, this._platform);

  /// The injected microphone's frames. Push PCM with [inject].
  final InjectedCaptureSource source;

  /// The injected camera's frames. Hold one with [injectCamera].
  InjectedVideoSource get cameraSource => _platform.cameraSource;

  /// The injected screen's frames. Hold one with [injectScreen].
  InjectedVideoSource get screenSource => _platform.screenSource;

  /// Holds [rgba] (`width * height * 4` bytes) as the injected camera's frame.
  /// It shows from the next tick of a running injected camera path, scaled to
  /// the path's size.
  FacVideoInjectResult injectCamera(
    Uint8List rgba, {
    required int width,
    required int height,
  }) => _platform.cameraSource.setRgba(rgba, width: width, height: height);

  /// Holds [rgba] as the injected screen's frame. See [injectCamera].
  FacVideoInjectResult injectScreen(
    Uint8List rgba, {
    required int width,
    required int height,
  }) => _platform.screenSource.setRgba(rgba, width: width, height: height);

  /// The record of the bytes the Session played.
  final PlaybackTap playback;

  final DebugEndpointPlatform _platform;

  /// Queues [pcm] behind the Capture stream. See [InjectedCaptureSource.inject].
  FacInjectResult inject(Uint8List pcm, {AudioFormat? format}) =>
      source.inject(pcm, format: format);

  /// The Endpoint override in force.
  FacEndpointOverride? get override => _platform.currentOverride;

  /// Replaces the Endpoint override for the Sessions started after this call.
  /// Null removes it.
  void setOverride(FacEndpointOverride? override) =>
      _platform.setOverride(override);

  /// Whether the running Session is on the injected Endpoints, no native graph.
  bool get isVirtualSession => _platform.isVirtualSession;

  /// Whether the adapter can run an injected [kind] path. False in every
  /// release build and on an adapter with no injected path.
  bool supportsVideo(InjectedVideoKind kind) =>
      _platform.supportsInjectedVideo(kind);
}

/// The Debug harness (ADR-0035): puts the injected microphone and the silent
/// output in the Endpoint catalog of a Communications manager, the injected
/// camera in its Camera catalog and the injected screen in its Screen source
/// catalog, and opens `ext.fac.inject`, `ext.fac.injectCamera`,
/// `ext.fac.injectScreen`, `ext.fac.playback`, `ext.fac.override` and
/// `ext.fac.info`.
///
/// Call it from one place, under `kDebugMode`, on one line:
///
/// ```dart
/// if (kDebugMode) FacDebugHarness.install(manager);
/// ```
///
/// Outside a debug build [install] returns before it touches anything.
abstract final class FacDebugHarness {
  /// The extension that queues PCM behind the Capture stream.
  static const injectExtension = 'ext.fac.inject';

  /// The extension that sets the injected camera's frame.
  static const injectCameraExtension = 'ext.fac.injectCamera';

  /// The extension that sets the injected screen's frame.
  static const injectScreenExtension = 'ext.fac.injectScreen';

  /// The extension that reads the bytes the Session played.
  static const playbackExtension = 'ext.fac.playback';

  /// The extension that sets or clears the Endpoint override.
  static const overrideExtension = 'ext.fac.override';

  /// The extension that reports the harness state.
  static const infoExtension = 'ext.fac.info';

  static final Logger _log = Logger('fac.debug');
  static final Map<String, FacExtensionHandler> _vmHandlers = {};

  /// Names dart:developer already holds. It refuses a second registration, so
  /// this outlives [uninstall]; only the handlers are dropped.
  static final Set<String> _vmRegistered = {};
  static CommunicationsManager? _manager;
  static FacDebugHandle? _handle;

  /// The installed harness, or null.
  static FacDebugHandle? get current => _handle;

  /// Installs the harness on [manager] in a debug build, for the Sessions it
  /// starts after this call. Does nothing while a Session is live, and when
  /// [FacDebugOptions.enabled] is false. A second call moves the harness to the
  /// new manager.
  static void install(
    CommunicationsManager manager, {
    FacDebugOptions options = const FacDebugOptions(),
  }) {
    if (!kDebugMode) {
      return;
    }
    installWith(
      manager,
      options: options,
      debugMode: kDebugMode,
      register: _registerWithVm,
    );
  }

  /// [install] with the build mode and the registrar given, so a test can
  /// prove a non-debug path registers nothing. Returns the handle, or null
  /// when nothing was installed.
  @visibleForTesting
  static FacDebugHandle? installWith(
    CommunicationsManager manager, {
    required bool debugMode,
    required FacExtensionRegistrar register,
    FacDebugOptions options = const FacDebugOptions(),
    InjectedCaptureSource? source,
    InjectedVideoSource? cameraSource,
    InjectedVideoSource? screenSource,
    Duration Function()? clock,
  }) {
    // kDebugMode first: outside a debug build nothing here is reachable, even
    // from a caller that passes debugMode true (MUST 21).
    if (!kDebugMode || !debugMode || !options.enabled) {
      return null;
    }
    if (!uninstall()) {
      return null;
    }
    final injected =
        source ??
        InjectedCaptureSource(
          frameDuration: options.effectiveFrameDuration,
          maxQueued: options.effectiveMaxQueued,
        );
    final playback = PlaybackTap(
      capacity: options.playbackCapacity.clamp(
        1,
        FacDebugOptions.hardPlaybackCapacity,
      ),
    );
    late final DebugEndpointPlatform platform;
    final decorated = manager.decoratePlatform(
      (inner) => platform = DebugEndpointPlatform(
        inner,
        source: injected,
        tap: playback,
        captureName: options.captureName,
        renderName: options.renderName,
        initialOverride: options.override,
        tapRealSessions: options.tapRealSessions,
        cameraSource: cameraSource,
        screenSource: screenSource,
        cameraName: options.cameraName,
        screenName: options.screenName,
        cameraFormat: options.effectiveCameraFormat,
        screenFormat: options.effectiveScreenFormat,
      ),
    );
    if (!decorated) {
      _log.warning('not installed: a Session or Camera preview is live');
      injected.dispose();
      playback.dispose();
      return null;
    }
    final handle = FacDebugHandle._(injected, playback, platform);
    _manager = manager;
    _handle = handle;
    final extensions = _Extensions(manager, handle, options, clock);
    register(injectExtension, extensions.inject);
    register(injectCameraExtension, extensions.injectCamera);
    register(injectScreenExtension, extensions.injectScreen);
    register(playbackExtension, extensions.readPlayback);
    register(overrideExtension, extensions.setOverride);
    register(infoExtension, extensions.info);
    _log.info(
      'installed, file injection '
      '${options.injectDirectory == null ? 'off' : 'on'}',
    );
    return handle;
  }

  /// Restores the real adapter on the installed manager and drops the injected
  /// source and the Playback tap. The VM extensions stay registered and answer
  /// `notInstalled`. Returns false and keeps everything while a Session is
  /// live on the harness.
  static bool uninstall() {
    final manager = _manager;
    final handle = _handle;
    if (manager == null || handle == null) {
      return true;
    }
    if (!manager.decoratePlatform(null)) {
      _log.warning('not uninstalled: a Session or Camera preview is live');
      return false;
    }
    handle.source.dispose();
    handle.playback.dispose();
    handle.cameraSource.dispose();
    handle.screenSource.dispose();
    unawaited(handle._platform.dispose());
    _manager = null;
    _handle = null;
    // The VM extensions stay registered and answer notInstalled.
    _vmHandlers.clear();
    return true;
  }

  static void _registerWithVm(String name, FacExtensionHandler handler) {
    final known = !_vmRegistered.add(name);
    _vmHandlers[name] = handler;
    if (!known) {
      // dart:developer refuses a second registration of a name, so a second
      // install swaps the handler the first one dispatches to.
      developer.registerExtension(name, (method, params) {
        final current = _vmHandlers[name];
        return current == null
            ? Future.value(_fail('notInstalled'))
            : current(method, params);
      });
    }
  }
}

developer.ServiceExtensionResponse _result(Map<String, Object?> body) =>
    developer.ServiceExtensionResponse.result(jsonEncode(body));

developer.ServiceExtensionResponse _fail(String code) =>
    _result({'ok': false, 'code': code});

final class _Extensions {
  _Extensions(
    this._manager,
    this._handle,
    this._options,
    Duration Function()? clock,
  ) : _now = clock ?? _wallClock(),
      _maxInline = math.min(
        _options.maxInlineBytes,
        FacDebugOptions.hardMaxInlineBytes,
      ),
      _maxFile = math.min(
        _options.maxFileBytes,
        FacDebugOptions.hardMaxFileBytes,
      ),
      _maxPlayback = math.min(
        _options.maxPlaybackBytes,
        FacDebugOptions.hardMaxPlaybackBytes,
      );

  static final Logger _log = Logger('fac.debug');
  static const _injectParams = {'file', 'data', 'kind'};
  static const _injectVideoParams = {
    'file',
    'data',
    'kind',
    'width',
    'height',
    'clear',
  };
  static const _playbackParams = {'offset', 'max', 'clear'};
  static const _overrideParams = {
    'capture',
    'render',
    'virtualOnly',
    'injectedCamera',
    'injectedScreen',
    'clear',
  };
  static const _maxNameLength = 128;

  /// The VM service adds `isolateId` to every extension call. It is the only
  /// key the harness did not ask for and ignores.
  static Map<String, String> _own(Map<String, String> params) => {
    for (final entry in params.entries)
      if (entry.key != 'isolateId') entry.key: entry.value,
  };

  final CommunicationsManager _manager;
  final FacDebugHandle _handle;
  final FacDebugOptions _options;
  final int _maxInline;
  final int _maxFile;
  final int _maxPlayback;
  final Duration Function() _now;
  final Queue<Duration> _calls = Queue<Duration>();

  static Duration Function() _wallClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  InjectedCaptureSource get _source => _handle.source;

  /// Whether this is still the installed harness. After [FacDebugHarness.uninstall]
  /// a registrar that kept the handler (a test's, or an old install's) must not
  /// answer for a detached decorator.
  bool get _attached => identical(FacDebugHarness.current, _handle);

  Future<developer.ServiceExtensionResponse> info(
    String method,
    Map<String, String> params,
  ) async {
    if (!_attached) {
      return _fail('notInstalled');
    }
    if (!_allowCall()) {
      return _refuse('info', 'rateLimited');
    }
    final override = _handle.override;
    return _result({
      'ok': true,
      'installed': true,
      'sessionLive': _manager.session != null,
      'virtualSession': _handle.isVirtualSession,
      'sourceActive': _source.isActive,
      'captureFormat': _source.edge?.toString(),
      'frameMs': _source.frameDuration.inMilliseconds,
      'queuedMs': _source.queued.inMilliseconds,
      'clips': _source.clips,
      'fileInjection': _options.injectDirectory != null,
      'maxInlineBytes': _maxInline,
      'maxFileBytes': _maxFile,
      'virtualCameraId': FacDebugEndpoints.cameraId,
      'virtualScreenId': FacDebugEndpoints.screenId,
      'cameraPath': _handle.cameraSource.path?.toString(),
      'screenPath': _handle.screenSource.path?.toString(),
      'cameraFramesPushed': _handle.cameraSource.framesPushed,
      'screenFramesPushed': _handle.screenSource.framesPushed,
      'cameraFrameHeld': _handle.cameraSource.heldSize != null,
      'screenFrameHeld': _handle.screenSource.heldSize != null,
      'maxFrameWidth': hardMaxFrameWidth,
      'maxFrameHeight': hardMaxFrameHeight,
      'virtualCaptureId': FacDebugEndpoints.captureId,
      'virtualRenderId': FacDebugEndpoints.renderId,
      'playbackFormat': _handle.playback.format?.toString(),
      'playbackBytes': _handle.playback.endOffset,
      'playbackFirstOffset': _handle.playback.firstOffset,
      'maxPlaybackBytes': _maxPlayback,
      'override': override == null
          ? null
          : {
              'capture': override.capture,
              'render': override.render,
              'virtualOnly': override.virtualOnly,
              'injectedCamera': override.injectedCamera,
              'injectedScreen': override.injectedScreen,
            },
    });
  }

  Future<developer.ServiceExtensionResponse> setOverride(
    String method,
    Map<String, String> params,
  ) async {
    if (!_attached) {
      return _fail('notInstalled');
    }
    params = _own(params);
    if (!_allowCall()) {
      return _refuse('override', 'rateLimited');
    }
    if (_options.lockOverride) {
      return _refuse('override', 'locked');
    }
    if (params.keys.any((key) => !_overrideParams.contains(key))) {
      return _refuse('override', 'badParams');
    }
    if (params['clear'] == 'true') {
      if (params.length != 1) {
        return _refuse('override', 'badParams');
      }
      _handle.setOverride(null);
      return _result({'ok': true, 'override': null});
    }
    final capture = params['capture'];
    final render = params['render'];
    final virtualOnly = params['virtualOnly'];
    final injectedCamera = params['injectedCamera'];
    final injectedScreen = params['injectedScreen'];
    for (final flag in [virtualOnly, injectedCamera, injectedScreen]) {
      if (flag != null && flag != 'true' && flag != 'false') {
        return _refuse('override', 'badParams');
      }
    }
    if ((capture?.length ?? 0) > _maxNameLength ||
        (render?.length ?? 0) > _maxNameLength) {
      return _refuse('override', 'tooLarge');
    }
    if (capture == null &&
        render == null &&
        virtualOnly == null &&
        injectedCamera == null &&
        injectedScreen == null) {
      return _refuse('override', 'badParams');
    }
    _handle.setOverride(
      FacEndpointOverride(
        capture: capture,
        render: render,
        virtualOnly: virtualOnly == 'true',
        injectedCamera: injectedCamera == 'true',
        injectedScreen: injectedScreen == 'true',
      ),
    );
    _log.info('override set, virtualOnly ${virtualOnly == 'true'}');
    return _result({'ok': true});
  }

  Future<developer.ServiceExtensionResponse> readPlayback(
    String method,
    Map<String, String> params,
  ) async {
    if (!_attached) {
      return _fail('notInstalled');
    }
    params = _own(params);
    if (!_allowCall()) {
      return _refuse('playback', 'rateLimited');
    }
    if (params.keys.any((key) => !_playbackParams.contains(key))) {
      return _refuse('playback', 'badParams');
    }
    if (params['clear'] == 'true') {
      _handle.playback.clear();
      return _result({'ok': true, 'next': 0});
    }
    final offset = int.tryParse(params['offset'] ?? '0');
    final max = int.tryParse(params['max'] ?? '$_maxPlayback');
    if (offset == null || offset < 0 || max == null || max < 0) {
      return _refuse('playback', 'badParams');
    }
    final read = _handle.playback.read(
      offset: offset,
      max: math.min(max, _maxPlayback),
    );
    return _result({
      'ok': true,
      'from': read.from,
      'next': read.from + read.bytes.length,
      'end': _handle.playback.endOffset,
      'format': _handle.playback.format?.toString(),
      'data': base64.encode(read.bytes),
    });
  }

  /// At most [FacDebugOptions.maxCallsPerSecond] calls to any extension in a
  /// second.
  bool _allowCall() {
    final now = _now();
    while (_calls.isNotEmpty &&
        now - _calls.first > const Duration(seconds: 1)) {
      _calls.removeFirst();
    }
    if (_calls.length >= _options.effectiveMaxCallsPerSecond) {
      return false;
    }
    _calls.add(now);
    return true;
  }

  Future<developer.ServiceExtensionResponse> inject(
    String method,
    Map<String, String> params,
  ) async {
    if (!_attached) {
      return _fail('notInstalled');
    }
    params = _own(params);
    if (!_allowCall()) {
      return _refuse('inject', 'rateLimited');
    }
    if (params.keys.any((key) => !_injectParams.contains(key))) {
      return _refuse('inject', 'badParams');
    }
    final file = params['file'];
    final data = params['data'];
    if ((file == null) == (data == null) ||
        (file != null && params.containsKey('kind'))) {
      return _refuse('inject', 'badParams');
    }
    final Uint8List bytes;
    final String kind;
    if (data != null) {
      kind = params['kind'] ?? 'pcm';
      if (kind != 'pcm' && kind != 'wav') {
        return _refuse('inject', 'badParams');
      }
      // Four base64 characters carry at most three bytes.
      if (data.length > (_maxInline + 2) ~/ 3 * 4) {
        return _refuse('inject', 'tooLarge');
      }
      try {
        bytes = base64.decode(data);
      } on FormatException {
        return _refuse('inject', 'badBase64');
      }
      if (bytes.length > _maxInline) {
        return _refuse('inject', 'tooLarge');
      }
    } else {
      final directory = _options.injectDirectory;
      if (directory == null) {
        return _refuse('inject', 'fileInjectionOff');
      }
      final lower = file!.toLowerCase();
      if (lower.endsWith('.wav')) {
        kind = 'wav';
      } else if (lower.endsWith('.pcm')) {
        kind = 'pcm';
      } else {
        return _refuse('inject', 'badName');
      }
      final read = await readInjectFile(
        directory: directory,
        name: file,
        maxBytes: _maxFile,
      );
      final code = read.code;
      if (code != null || read.bytes == null) {
        return _refuse('inject', code ?? 'unreadable');
      }
      bytes = read.bytes!;
    }

    final FacInjectResult result;
    if (kind == 'wav') {
      final parsed = parseWavPcm(bytes);
      final wav = parsed.wav;
      if (wav == null) {
        return _refuse('inject', parsed.code ?? 'notWav');
      }
      result = _source.inject(wav.pcm, format: wav.format);
    } else {
      result = _source.inject(bytes);
    }
    if (!result.accepted) {
      return _refuse('inject', result.outcome.name);
    }
    _log.info(
      'inject accepted ${bytes.length} bytes, '
      'queued ${result.queued.inMilliseconds} ms',
    );
    return _result({'ok': true, 'queuedMs': result.queued.inMilliseconds});
  }

  Future<developer.ServiceExtensionResponse> injectCamera(
    String method,
    Map<String, String> params,
  ) => _injectVideo(
    'injectCamera',
    params,
    _handle.cameraSource,
    InjectedVideoKind.camera,
  );

  Future<developer.ServiceExtensionResponse> injectScreen(
    String method,
    Map<String, String> params,
  ) => _injectVideo(
    'injectScreen',
    params,
    _handle.screenSource,
    InjectedVideoKind.screen,
  );

  /// Holds one frame for an injected video source: `clear=true`, or a `file`
  /// (a bare `.png` or `.rgba` name in the injection directory) or inline
  /// base64 `data` with `kind` `png` or `rgba` (`rgba` also takes `width` and
  /// `height`). Every size is checked before anything is decoded or held.
  Future<developer.ServiceExtensionResponse> _injectVideo(
    String what,
    Map<String, String> params,
    InjectedVideoSource source,
    InjectedVideoKind kind,
  ) async {
    if (!_attached) {
      return _fail('notInstalled');
    }
    params = _own(params);
    if (!_allowCall()) {
      return _refuse(what, 'rateLimited');
    }
    if (params.keys.any((key) => !_injectVideoParams.contains(key))) {
      return _refuse(what, 'badParams');
    }
    if (!_handle.supportsVideo(kind)) {
      return _refuse(what, 'unsupported');
    }
    if (params['clear'] == 'true') {
      if (params.length != 1) {
        return _refuse(what, 'badParams');
      }
      source.clearFrame();
      return _result({'ok': true, 'cleared': true});
    }
    if (params.containsKey('clear')) {
      return _refuse(what, 'badParams');
    }
    final file = params['file'];
    final data = params['data'];
    // A file's kind is its name; a raw `.rgba` file still needs its size.
    if ((file == null) == (data == null) ||
        (file != null && params.containsKey('kind'))) {
      return _refuse(what, 'badParams');
    }
    final Uint8List bytes;
    final String frameKind;
    if (data != null) {
      frameKind = params['kind'] ?? 'png';
      if (frameKind != 'png' && frameKind != 'rgba') {
        return _refuse(what, 'badParams');
      }
      if (data.length > (_maxInline + 2) ~/ 3 * 4) {
        return _refuse(what, 'tooLarge');
      }
      try {
        bytes = base64.decode(data);
      } on FormatException {
        return _refuse(what, 'badBase64');
      }
      if (bytes.length > _maxInline) {
        return _refuse(what, 'tooLarge');
      }
    } else {
      final directory = _options.injectDirectory;
      if (directory == null) {
        return _refuse(what, 'fileInjectionOff');
      }
      final lower = file!.toLowerCase();
      if (lower.endsWith('.png')) {
        frameKind = 'png';
      } else if (lower.endsWith('.rgba')) {
        frameKind = 'rgba';
      } else {
        return _refuse(what, 'badName');
      }
      final read = await readInjectFile(
        directory: directory,
        name: file,
        maxBytes: _maxFile,
      );
      final code = read.code;
      if (code != null || read.bytes == null) {
        return _refuse(what, code ?? 'unreadable');
      }
      bytes = read.bytes!;
    }

    final FacDecodedFrame frame;
    if (frameKind == 'png') {
      if (params.containsKey('width') || params.containsKey('height')) {
        return _refuse(what, 'badParams');
      }
      final decoded = await facDecodePng(bytes);
      if (decoded.frame == null) {
        return _refuse(what, decoded.code ?? 'badImage');
      }
      frame = decoded.frame!;
    } else {
      final width = int.tryParse(params['width'] ?? '');
      final height = int.tryParse(params['height'] ?? '');
      if (width == null || height == null || width < 1 || height < 1) {
        return _refuse(what, 'badParams');
      }
      if (width > hardMaxFrameWidth || height > hardMaxFrameHeight) {
        return _refuse(what, 'dimensionsTooLarge');
      }
      if (bytes.length != width * height * 4) {
        return _refuse(what, 'malformed');
      }
      frame = FacDecodedFrame(bytes, width, height);
    }
    // The attached check again: the decode awaited.
    if (!_attached) {
      return _fail('notInstalled');
    }
    final result = source.setRgba(
      frame.rgba,
      width: frame.width,
      height: frame.height,
    );
    if (!result.accepted) {
      return _refuse(what, result.outcome.name);
    }
    _log.info('$what accepted ${frame.width}x${frame.height}');
    return _result({
      'ok': true,
      'width': frame.width,
      'height': frame.height,
      'live': source.isActive,
    });
  }

  developer.ServiceExtensionResponse _refuse(String what, String code) {
    _log.info('$what refused: $code');
    return _fail(code);
  }
}
