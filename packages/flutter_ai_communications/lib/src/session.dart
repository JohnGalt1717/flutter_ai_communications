part of '../flutter_ai_communications.dart';

/// Live capture-only, playback-only, or duplex communications context.
///
/// Owns capture, render, mute, pause, ephemeral Endpoint/floor picks, and
/// Isolation / Coverage streams. Native reset must not replace these streams.
final class Session {
  Session._({
    required FlutterAiCommunicationsPlatform platform,
    required this.captureFormat,
    required this.playbackFormat,
    required this.preference,
    required this.bargeInPolicy,
    required this.direction,
    required this.purpose,
    required CoverageSource coverageSource,
    required PairingSnapshot desired,
    required bool preferenceControlled,
    required this._endpoints,
    required List<Endpoint> catalog,
    required this._onStopped,
    required this._logger,
    NativeFormatReport? nativeFormats,
    this.cameraSend = false,
    this.videoFormat = VideoFormat.defaultFormat,
    this.cameraPreference = const CameraPreference(),
    this._videoProcessor = const NoneVideoProcessor(),
    this._cameraId,
    this._cameraPreferenceControlled = true,
    this._cameraEnabled = true,
    this._videoMuted = false,
    this._videoSurface,
    this._nativeVideoFormat,
    this._videoUnavailableReason,
    this._cameraGraphStarted = false,
  }) : _platform = platform,
       _catalog = List<Endpoint>.of(catalog),
       _desired = desired,
       _applied = desired,
       _observed = platform.lastObservedRoute,
       _preferenceControlled = preferenceControlled,
       _floor = SoundFloor(
         fixed: preference.soundFloor,
         processor: preference.processor,
       ),
       _bargeIn = BargeIn(),
       _echo = EchoGuard(enabled: preference.noiseCancelling),
       _playback = PlaybackTimeline(sampleRate: playbackFormat.sampleRate),
       _captureController = StreamController<Uint8List>.broadcast(),
       _isolationController = StreamController<IsolationEvent>.broadcast(),
       _coverageController = StreamController<Coverage>.broadcast(),
       _statusController = StreamController<SessionStatus>.broadcast() {
    capture = _captureController.stream;
    isolation = _isolationController.stream;
    coverage = _coverageController.stream;
    statuses = _statusController.stream;
    final captureSource = platform.captureSource;
    _captureFramesNative = captureSource.framesAreNative;
    _captureSub = captureSource
        .frames(captureFormat)
        .listen(_onNativeCapture, onError: _captureController.addError);
    _isolationSub = platform.isolation.listen(
      _onIsolation,
      onError: _isolationController.addError,
    );
    _processorUnavailableSub = platform.processorUnavailable.listen(
      (_) => _onProcessorUnavailable(),
    );
    _coverageSub = coverageSource.coverage.listen(
      _onHostCoverage,
      onError: _coverageController.addError,
    );
    _catalogSub = platform.endpointCatalog.listen(
      _onCatalog,
      onError: _onCatalogError,
    );
    _cameraCatalogSub = platform.cameraCatalog.listen(
      _onCameraCatalog,
      onError: (_) {},
    );
    _pathSub = platform.pathCoverage.listen(_onPathCoverage);
    _focusSub = platform.audioFocus.listen(_onAudioFocus);
    _routeSub = platform.osRouteChanges.listen(_onOsRoute);
    _screenCatalogSub = platform.screenSourceCatalog.listen(
      _onScreenCatalog,
      onError: (_) {},
    );
    _videoSurfaceSub = platform.videoSurfaces.listen(_onVideoSurface);
    _screenSurfaceSub = platform.screenSurfaces.listen(_onScreenSurface);
    _onIsolation(platform.lastIsolation);
    if (!preferenceControlled) {
      _explicitCaptureId = preference.captureId;
      _explicitRenderId = preference.renderId;
    }
    if (!direction.hasCapture) {
      _lifecycle = SessionLifecycle.live;
    }
    _adoptNativeFormats(nativeFormats ?? platform.lastNativeFormats);
    _adoptAcousticProfile();
    _log(PipelineLog.desired, _routeFields(_desired, cause: 'start'));
    _log(PipelineLog.applied, _routeFields(_applied, cause: 'start'));
    if (_observed.captureId != null || _observed.renderId != null) {
      _log(PipelineLog.observed, _routeFields(_observed, cause: 'start'));
    }
    _publishStatus(_computeStatus());
    _statusController.onListen = () {
      if (!_statusController.isClosed) {
        _statusController.add(_status);
      }
    };
    if (_videoSurface != null && _cameraEnabled) {
      _videoPathGeneration = 1;
    }
  }

  static const _resolver = PreferenceResolver();

  /// Missing-frame timeout for an active unpaused capture Session.
  static Duration stallTimeout = const Duration(seconds: 2);

  /// Public Route convergence deadline. Three attempts by default.
  static Duration convergenceDeadline = const Duration(seconds: 2);

  /// Maximum Desired reasserts inside [convergenceDeadline].
  static int maxConvergenceAttempts = 3;

  /// Native teardown bound. `Duration.zero` waits only for [stopNative].
  static Duration teardownTimeout = const Duration(seconds: 2);

  final FlutterAiCommunicationsPlatform _platform;
  final void Function() _onStopped;
  final Logger _logger;
  final SoundFloor _floor;
  final BargeIn _bargeIn;
  final EchoGuard _echo;
  final PlaybackTimeline _playback;
  EndpointPreference _endpoints;
  final StreamController<Uint8List> _captureController;
  final StreamController<IsolationEvent> _isolationController;
  final StreamController<Coverage> _coverageController;
  final StreamController<SessionStatus> _statusController;

  StreamSubscription<Uint8List>? _captureSub;
  late final bool _captureFramesNative;
  StreamSubscription<IsolationEvent>? _isolationSub;
  StreamSubscription<void>? _processorUnavailableSub;
  StreamSubscription<Coverage>? _coverageSub;
  StreamSubscription<List<Endpoint>>? _catalogSub;
  StreamSubscription<CoverageHint>? _pathSub;
  StreamSubscription<AudioFocusState>? _focusSub;
  StreamSubscription<OsRouteChange>? _routeSub;

  var _muted = false;
  var _paused = false;
  var _stopped = false;
  var _stopping = false;
  var _isolationMissing = false;
  var _interrupted = false;
  var _stalled = false;
  var _graphGeneration = 1;
  Future<void> _queue = Future<void>.value();
  final Completer<void> _whenStopped = Completer<void>();
  final Set<_ParkReason> _parkReasons = <_ParkReason>{};
  Timer? _stallTimer;
  var _livenessGeneration = 0;
  Timer? _convergenceTimer;
  DateTime? _convergenceStartedAt;
  var _convergenceAttempts = 0;
  final Set<UnusableCombination> _unusableCombinations =
      <UnusableCombination>{};
  IsolationEvent _lastIsolation = const IsolationEvent(IsolationState.unknown);
  PairingSnapshot _desired;
  PairingSnapshot _applied;
  PairingSnapshot _observed;
  var _preferenceControlled = true;
  String? _explicitCaptureId;
  String? _explicitRenderId;
  var _generation = 1;
  String? _routeChangeCause = 'start';
  var _lifecycle = SessionLifecycle.starting;
  SessionStatus _status = const SessionStatus.starting();
  List<Endpoint> _catalog;
  var _awaitingCatalogReplay = true;
  Coverage _hostCoverage = const Coverage.ok();
  Coverage _pathCoverage = const Coverage.ok();
  var _captureFrameCount = 0;
  double? _recentRms;
  DateTime? _lastCaptureAt;
  AudioFormat? _nativeCaptureFormat;
  AudioFormat? _nativePlaybackFormat;
  var _captureConversionPath = ConversionPath.identity;
  var _playbackConversionPath = ConversionPath.identity;
  List<FormatCandidateFailure> _formatFailures = const [];
  final AudioTranscoder _captureTranscoder = AudioTranscoder();
  final AudioTranscoder _playbackTranscoder = AudioTranscoder();
  final AudioTranscoder _floorTranscoder = AudioTranscoder();

  /// Capture-out Format. Defaults to PCM16 LE mono 24 kHz.
  final AudioFormat captureFormat;

  /// Playback-in Format. May differ from [captureFormat].
  final AudioFormat playbackFormat;

  /// Preference the host passed to [CommunicationsManager.start]. Never rewritten.
  final SessionPreference preference;

  /// Whether barge-in is local or left to remote VAD.
  final BargeInPolicy bargeInPolicy;

  /// Capture, playback, duplex, or no audio edges.
  final SessionDirection direction;

  /// Whether this Session requested camera send.
  final bool cameraSend;

  /// Requested Video Format.
  final VideoFormat videoFormat;

  /// Camera preference used at start.
  final CameraPreference cameraPreference;

  /// Selected Video processor. None is the fallback.
  VideoProcessor get videoProcessor => _videoProcessor;
  VideoProcessor _videoProcessor;

  /// Host-provided Session purpose. Named by [StartAlreadyActive].
  final String? purpose;

  /// Floor-applied capture bytes. Mute emits silence on this same stream.
  late final Stream<Uint8List> capture;

  /// Isolation signals. Host owns every prompt string.
  late final Stream<IsolationEvent> isolation;

  /// Combined audio-path and host Coverage.
  late final Stream<Coverage> coverage;

  /// Structured readiness snapshots. Late subscribers receive the current
  /// snapshot.
  late final Stream<SessionStatus> statuses;

  /// Live Camera Video surface size. The host sizes the tile from this.
  Stream<VideoSurface?> get videoSurfaces =>
      _platform.videoSurfaces.where((_) => _cameraGraphStarted);

  /// Live screen-send Video surface size. The host sizes the tile from this.
  Stream<VideoSurface?> get screenSurfaces => _platform.screenSurfaces;

  /// Last Isolation event. Host UI can seed from this before listening.
  IsolationEvent get lastIsolation => _lastIsolation;

  /// Current structured status.
  SessionStatus get status => _status;

  /// Route and media observations. Never includes captured audio bytes.
  SessionDiagnostics get diagnostics {
    _playback.observe();
    return SessionDiagnostics(
      desired: _desired,
      applied: _applied,
      observed: _observed,
      preferenceControlled: _preferenceControlled,
      lifecycle: _lifecycle,
      catalog: List<Endpoint>.unmodifiable(_catalog),
      selectionGeneration: _generation,
      routeChangeCause: _routeChangeCause,
      captureFrameCount: _captureFrameCount,
      recentRms: _recentRms,
      lastCaptureAt: _lastCaptureAt,
      playbackAccepted: _playback.accepted,
      playbackQueued: _playback.queued,
      playbackRendered: _playback.rendered,
      playbackFlushed: _playback.flushed,
      requestedCaptureFormat: captureFormat,
      requestedPlaybackFormat: playbackFormat,
      nativeCaptureFormat: _nativeCaptureFormat,
      nativePlaybackFormat: _nativePlaybackFormat,
      edgeCaptureFormat: captureFormat,
      edgePlaybackFormat: playbackFormat,
      captureConversionPath: _captureConversionPath,
      playbackConversionPath: _playbackConversionPath,
      formatFailures: List<FormatCandidateFailure>.unmodifiable(
        _formatFailures,
      ),
      echoPath: _echo.path,
      acousticProfile: _floor.profile,
      baselineStep: _floor.profile?.baselineStep,
      profileConfidence: _floor.profile?.confidence,
      captureProcessor: _floor.processor,
      activeFloor: _floor.threshold(
        routeClass: _selectedRouteClass(),
        isolationMissing: _isolationMissing,
      ),
    );
  }

  /// Whether the user's voice is replaced with silence frames.
  bool get isMuted => _muted;

  /// Whether capture and playback are parked.
  bool get isPaused => _paused;

  /// Whether [stop] has ended this Session.
  bool get isStopped => _stopped;

  /// Whether native teardown is in flight.
  bool get isStopping => _stopping && !_whenStopped.isCompleted;

  /// Completes when [stop] has released manager ownership.
  Future<void> get whenStopped => _whenStopped.future;

  /// Current sound floor. Ephemeral picks do not write [preference].
  double? get soundFloor => _floor.fixed;

  /// Capture processor applied to the one Capture stream.
  CaptureProcessor get captureProcessor => _floor.processor;

  /// Desired Pair. Ephemeral; does not write [preference].
  PairingSnapshot get pairing => _desired;

  /// Ephemeral capture Endpoint id, if the user overrode [preference].
  String? get selectedCaptureId => _desired.captureId;

  /// Ephemeral render Endpoint id, if the user overrode [preference].
  String? get selectedRenderId => _desired.renderId;

  /// Explicit or resolved camera id.
  String? get selectedCameraId => _cameraId;

  /// Whether outbound video is enabled (not Camera-off).
  bool get isCameraEnabled => _cameraEnabled;

  /// Whether Mute-video is substituting black frames.
  bool get isVideoMuted => _videoMuted;

  /// Local send Video surface, if video is running.
  VideoSurface? get videoSurface => _cameraEnabled && _cameraGraphStarted
      ? (_platform.lastVideoSurface ?? _videoSurface)
      : _videoSurface;

  /// Negotiated Native Video Format, if video is running.
  VideoFormat? get nativeVideoFormat => _cameraEnabled && _cameraGraphStarted
      ? (_platform.lastNativeVideoFormat ?? _nativeVideoFormat)
      : _nativeVideoFormat;

  /// Why video is not running: `denied`, `restricted`, `none`, `no-mode`, or null.
  String? get videoUnavailableReason => _videoUnavailableReason;

  /// Whether remotes are still receiving a video send (including black frames).
  bool get isSendingVideo =>
      cameraSend &&
      _cameraEnabled &&
      _videoSurface != null &&
      !_stopped &&
      !_paused;

  /// Whether screen send is live.
  bool get isScreenSending => _screenSending && !_stopped;

  /// Local screen send Video surface, if running.
  VideoSurface? get screenSurface => _screenSurface;

  /// Negotiated Native Video Format for screen send, if running.
  VideoFormat? get screenNativeFormat => _screenNativeFormat;

  /// Why screen send is not running, if known.
  String? get screenUnavailableReason => _screenUnavailableReason;

  /// Live Screen source id, if sending.
  String? get selectedScreenSourceId => _screenSourceId;

  /// Whether Include-sound is on for the live screen send.
  bool get includeSystemAudio => _includeSystemAudio;

  /// Whether Screen motion is on.
  bool get isScreenMotion => _screenMotion;

  /// Whether cursor is captured.
  bool get isScreenCursor => _screenCursor;

  /// Whether Screen pick is open.
  bool get isScreenPickOpen => _screenPickOpen;

  /// Screen preview handle for [sourceId] during Screen pick.
  VideoSurface? screenPreview(String sourceId) =>
      _platform.screenPreviewNative(sourceId);

  /// Source ids whose Screen preview thumb became ready during pick.
  Stream<String> get screenPreviewReady => _platform.screenPreviewReady;

  /// Live Screen source catalog during pick or send.
  Stream<List<ScreenSource>> get screenSourceCatalog =>
      _platform.screenSourceCatalog;

  /// Start-able snapshot of this Session. Does not include Transport or streams.
  SessionSettings get settings => SessionSettings(
    direction: direction,
    cameraSend: cameraSend,
    captureFormat: captureFormat,
    playbackFormat: playbackFormat,
    videoFormat: videoFormat,
    preference: SessionPreference(
      captureId: _preferenceControlled ? null : _explicitCaptureId,
      renderId: _preferenceControlled ? null : _explicitRenderId,
      soundFloor: preference.soundFloor,
      processor: preference.processor,
      noiseCancelling: preference.noiseCancelling,
      endpoints: preference.endpoints,
    ),
    cameraPreference: cameraPreference,
    cameraId: _cameraId,
    videoProcessor: videoProcessor,
    muted: _muted,
    cameraEnabled: _cameraEnabled,
    purpose: purpose,
    bargeInPolicy: bargeInPolicy,
  );

  String? _cameraId;
  late bool _cameraEnabled;
  late bool _cameraPreferenceControlled;
  late bool _videoMuted;
  VideoSurface? _videoSurface;

  /// Whether this Session started its own camera graph. A Session takes a
  /// surface only from a graph it started, never from one that happens to be
  /// running on the adapter (a Camera preview, another host's camera).
  bool _cameraGraphStarted;
  VideoFormat? _nativeVideoFormat;
  String? _videoUnavailableReason;
  var _videoPathGeneration = 0;
  final Set<VideoSink> _videoSinks = Set<VideoSink>.identity();
  final Map<VideoSink, String> _videoSinkTokens =
      Map<VideoSink, String>.identity();
  var _nextVideoSinkToken = 0;
  var _screenPathGeneration = 0;
  final Set<ScreenVideoSink> _screenVideoSinks =
      Set<ScreenVideoSink>.identity();
  final Map<ScreenVideoSink, String> _screenVideoSinkTokens =
      Map<ScreenVideoSink, String>.identity();
  var _nextScreenVideoSinkToken = 0;
  StreamSubscription<List<ScreenSource>>? _screenCatalogSub;
  StreamSubscription<List<CameraEndpoint>>? _cameraCatalogSub;
  StreamSubscription<VideoSurface?>? _videoSurfaceSub;
  StreamSubscription<VideoSurface?>? _screenSurfaceSub;
  var _screenPickOpen = false;
  var _screenSending = false;
  var _includeSystemAudio = false;
  var _screenMotion = false;
  var _screenCursor = true;
  String? _screenSourceId;
  VideoSurface? _screenSurface;
  VideoFormat? _screenNativeFormat;
  String? _screenUnavailableReason;

  bool get _isLobby => purpose == 'lobby';

  /// Renders [bytes] in [playbackFormat]. No-op while paused, stopped, or
  /// capture-only.
  Future<void> play(Uint8List bytes) async {
    if (_stopped || _paused || !direction.hasPlayback) {
      return;
    }
    _bargeIn.onPlay();
    _echo.markRendering();
    _playback.schedule(bytes);
    _log(PipelineLog.playback, {
      'event': 'accepted',
      'accepted': _playback.accepted,
      'queued': _playback.queued,
    });
    await _platform.play(_toNativePlayback(bytes));
    _playback.observe();
    _log(PipelineLog.playback, {
      'event': 'queued',
      'rendered': _playback.rendered,
      'queued': _playback.queued,
    });
  }

  /// Selects a Video processor on the live Production video path.
  ///
  /// Intensity and still changes do not restart the Session. An invalid still
  /// keeps the previous processor. Unavailable segmentation is none plus a
  /// [SessionStatusCode.processorUnavailable] warning.
  Future<ProcessorSetResult> setVideoProcessor(VideoProcessor processor) async {
    if (_stopped) {
      return const ProcessorInvalid();
    }
    final resolved = await resolveVideoProcessor(processor);
    if (resolved == null) {
      return const ProcessorInvalid();
    }
    final native = await _platform.setVideoProcessorNative(resolved);
    switch (native) {
      case NativeProcessorResult.invalid:
        return const ProcessorInvalid();
      case NativeProcessorResult.unavailable:
        _videoProcessor = const NoneVideoProcessor();
        _notifyVideoSinks();
        _publishStatus(SessionStatus.processorUnavailable(purpose: purpose));
        return const ProcessorUnavailable();
      case NativeProcessorResult.ready:
        _videoProcessor = resolved;
        _notifyVideoSinks();
        return ProcessorReady(resolved);
    }
  }

  /// Live camera switch. Remotes see it. Does not write Camera preference.
  Future<void> selectCamera(String cameraId) async {
    if (_stopped) {
      return;
    }
    _cameraId = cameraId;
    _cameraPreferenceControlled = false;
    await _platform.selectCameraNative(cameraId);
    if (_cameraGraphStarted) {
      _nativeVideoFormat = _platform.lastNativeVideoFormat;
    }
    _notifyVideoSinks();
  }

  /// Mute-video: black frames, graph stays up.
  Future<void> muteVideo() async {
    if (_stopped || !_cameraEnabled) {
      return;
    }
    _videoMuted = true;
    await _platform.setMuteVideoNative(true);
    _notifyVideoSinks();
  }

  /// Restores real frames on the same send path.
  Future<void> unmuteVideo() async {
    if (_stopped || !_cameraEnabled) {
      return;
    }
    _videoMuted = false;
    await _platform.setMuteVideoNative(false);
    _notifyVideoSinks();
  }

  /// Camera-off when [enabled] is false. Audio continues.
  Future<void> setCameraEnabled(bool enabled) async {
    if (_stopped) {
      return;
    }
    final turningOn = enabled && !_cameraEnabled;
    _cameraEnabled = enabled;
    if (!enabled) {
      _videoMuted = false;
      _videoSurface = null;
    }
    await _platform.setCameraEnabledNative(enabled);
    if (enabled && _cameraGraphStarted) {
      _videoSurface = _platform.lastVideoSurface;
      if (turningOn && _videoSurface != null) {
        _videoPathGeneration++;
      }
    }
    _notifyVideoSinks();
  }

  /// Opens Screen pick. Does not send. Lobby is a typed failure.
  Future<ScreenPickResult> beginScreenPick() async {
    if (_stopped) {
      return const ScreenPickFailed();
    }
    if (_isLobby) {
      return const ScreenPickBlocked();
    }
    try {
      final permission = await _platform.requestScreenPermission();
      final start = await _platform.beginScreenPickNative();
      _screenPickOpen = true;
      if (permission != ScreenPermission.granted ||
          start != NativeGraphStart.started) {
        return const ScreenPickReady(previewsGranted: false);
      }
      return const ScreenPickReady();
    } on Object catch (error) {
      return ScreenPickFailed(error);
    }
  }

  /// Tears down Screen pick thumbs. Share frame stays if screen send is live.
  Future<void> endScreenPick() async {
    if (_stopped) {
      return;
    }
    _screenPickOpen = false;
    await _platform.endScreenPickNative();
    await _platform.indicateScreenSourceNative(
      _screenSending ? _screenSourceId : null,
    );
  }

  /// Points the Share frame at [sourceId] without starting send.
  Future<void> indicateScreenSource(String? sourceId) async {
    if (_stopped || _isLobby) {
      return;
    }
    await _platform.indicateScreenSourceNative(sourceId);
  }

  /// Starts or replaces screen send. Lobby is a typed failure.
  Future<ScreenShareResult> startScreenShare(
    String sourceId, {
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) async {
    if (_stopped) {
      return const ScreenShareFailed();
    }
    if (_isLobby) {
      return const ScreenShareBlocked();
    }
    try {
      final permission = await _platform.requestScreenPermissionFor(sourceId);
      if (permission == ScreenPermission.denied) {
        await _clearScreenSend(reason: 'denied');
        return const ScreenShareDenied();
      }
      if (permission == ScreenPermission.restricted) {
        await _clearScreenSend(reason: 'restricted');
        return const ScreenShareRestricted();
      }
      final start = await _platform.startScreenShareNative(
        sourceId: sourceId,
        includeSystemAudio: includeSystemAudio,
        cursor: cursor,
        motion: motion,
      );
      if (start != NativeGraphStart.started) {
        final reason = _platform.lastScreenUnavailableReason ?? 'none';
        await _clearScreenSend(reason: reason);
        return switch (reason) {
          'denied' => const ScreenShareDenied(),
          'restricted' => const ScreenShareRestricted(),
          _ => const ScreenShareUnavailable(),
        };
      }
      _screenSending = true;
      _screenSourceId = sourceId;
      _includeSystemAudio = includeSystemAudio;
      _screenCursor = cursor;
      _screenMotion = motion;
      _screenSurface = _platform.lastScreenSurface;
      _screenNativeFormat = _platform.lastScreenNativeFormat;
      _screenUnavailableReason = null;
      if (includeSystemAudio) {
        final audio = await _platform.setIncludeSystemAudioNative(true);
        _includeSystemAudio = audio;
        if (!audio) {
          _publishStatus(
            SessionStatus.screenAudioUnavailable(purpose: purpose),
          );
        }
      }
      if (_screenPickOpen) {
        await endScreenPick();
      }
      _screenPathGeneration++;
      _notifyScreenVideoSinks();
      return const ScreenShareReady();
    } on Object catch (error) {
      await _clearScreenSend(reason: 'none');
      return ScreenShareFailed(error);
    }
  }

  /// Stops screen send. Camera send is unchanged.
  Future<void> stopScreenShare() async {
    if (_stopped) {
      return;
    }
    await _clearScreenSend();
  }

  Future<void> _clearScreenSend({String? reason}) async {
    _screenSending = false;
    _screenSourceId = null;
    _includeSystemAudio = false;
    _screenSurface = null;
    _screenNativeFormat = null;
    _screenUnavailableReason = reason;
    if (reason != null) {
      _publishStatus(SessionStatus.screenNotRunning(purpose: purpose));
    }
    _notifyScreenVideoSinks();
    await _platform.stopScreenShareNative();
  }

  /// Live Include-sound toggle. Mute does not change this.
  Future<void> setIncludeSystemAudio(bool enabled) async {
    if (_stopped || !_screenSending) {
      return;
    }
    final applied = await _platform.setIncludeSystemAudioNative(enabled);
    _includeSystemAudio = applied;
    if (enabled && !applied) {
      _publishStatus(SessionStatus.screenAudioUnavailable(purpose: purpose));
    }
  }

  /// Live Screen motion toggle.
  Future<void> setScreenMotion(bool motion) async {
    if (_stopped || !_screenSending) {
      return;
    }
    _screenMotion = motion;
    await _platform.setScreenMotionNative(motion);
  }

  /// Live cursor capture toggle.
  Future<void> setScreenCursor(bool cursor) async {
    if (_stopped || !_screenSending) {
      return;
    }
    _screenCursor = cursor;
    await _platform.setScreenCursorNative(cursor);
  }

  void _onVideoSurface(VideoSurface? surface) {
    if (_stopped || !_cameraEnabled || !_cameraGraphStarted) {
      return;
    }
    _videoSurface = surface;
    _nativeVideoFormat = _platform.lastNativeVideoFormat;
    _notifyVideoSinks();
  }

  void _onScreenSurface(VideoSurface? surface) {
    if (_stopped || !_screenSending) {
      return;
    }
    _screenSurface = surface;
    _screenNativeFormat = _platform.lastScreenNativeFormat;
  }

  void _onScreenCatalog(List<ScreenSource> sources) {
    if (_stopped) {
      return;
    }
    if (_screenSending &&
        _screenSourceId != null &&
        sources.every((source) => source.id != _screenSourceId)) {
      unawaited(_handleScreenSourceGone());
    }
  }

  Future<void> _handleScreenSourceGone() => _clearScreenSend(reason: 'gone');

  /// Attach camera send later on the same Session. Does not replace [capture].
  Future<void> enableVideo({
    String? cameraId,
    VideoFormat? videoFormat,
    VideoProcessor processor = const NoneVideoProcessor(),
  }) async {
    if (_stopped) {
      return;
    }
    final permission = await _platform.requestCameraPermissionFor(
      cameraId: cameraId ?? _cameraId,
      preference: cameraPreference,
    );
    if (permission != CameraPermission.granted) {
      _videoUnavailableReason = permission.name;
      _publishStatus(const SessionStatus.videoNotRunning());
      return;
    }
    final cameras = await _platform.enumerateCameras();
    final resolved = cameraPreference.resolve(cameras) ?? cameras.firstOrNull;
    final id = cameraId ?? _cameraId ?? resolved?.id;
    if (id == null) {
      _videoUnavailableReason = 'none';
      _publishStatus(const SessionStatus.videoNotRunning());
      return;
    }
    final start = await _platform.startCameraNative(
      cameraId: id,
      videoFormat: videoFormat ?? this.videoFormat,
      enabled: true,
      muted: false,
    );
    if (start != NativeGraphStart.started) {
      _videoUnavailableReason = 'none';
      _publishStatus(const SessionStatus.videoNotRunning());
      return;
    }
    _cameraId = id;
    _cameraGraphStarted = true;
    _cameraEnabled = true;
    _videoMuted = false;
    _videoUnavailableReason = null;
    _videoSurface = _platform.lastVideoSurface;
    _nativeVideoFormat = _platform.lastNativeVideoFormat;
    _videoPathGeneration++;
    _notifyVideoSinks();
    if (processor is! NoneVideoProcessor) {
      await setVideoProcessor(processor);
    }
  }

  /// Attaches [sink] to this Session's Production video path.
  ///
  /// Immediate snapshot, then updates on generation, Mute-video, Camera-off,
  /// and processor identity. Duplicate attach is idempotent. Camera preview
  /// has no Video sink seam. A Transport plugin binds natively through
  /// [FlutterAiCommunicationsPlatform.attachProductionVideoPathNative];
  /// frames do not copy through Dart.
  void attachVideoSink(VideoSink sink) {
    if (_stopped) {
      return;
    }
    if (_videoSinks.add(sink)) {
      final token = 'video-sink-$_nextVideoSinkToken';
      _nextVideoSinkToken++;
      _videoSinkTokens[sink] = token;
      _unawaitedNative(_platform.attachProductionVideoPathNative(token: token));
    }
    _deliverVideoPath(sink, _videoPathSnapshot());
  }

  /// Detaches [sink]. Idempotent. Does not end the Session or replace
  /// [capture].
  void detachVideoSink(VideoSink sink) {
    if (!_videoSinks.remove(sink)) {
      return;
    }
    final token = _videoSinkTokens.remove(sink);
    if (token != null) {
      _unawaitedNative(_platform.detachProductionVideoPathNative(token: token));
    }
  }

  /// Attaches [sink] to this Session's screen-send Production video path.
  ///
  /// Immediate snapshot, then updates on start, replace, and stop.
  /// Duplicate attach is idempotent. Frames do not copy through Dart.
  void attachScreenVideoSink(ScreenVideoSink sink) {
    if (_stopped) {
      return;
    }
    if (_screenVideoSinks.add(sink)) {
      final token = 'screen-sink-$_nextScreenVideoSinkToken';
      _nextScreenVideoSinkToken++;
      _screenVideoSinkTokens[sink] = token;
      _unawaitedNative(
        _platform.attachScreenProductionVideoPathNative(token: token),
      );
    }
    _deliverScreenVideoPath(sink, _screenPathSnapshot());
  }

  /// Detaches [sink]. Idempotent. Does not end the Session or replace
  /// [capture].
  void detachScreenVideoSink(ScreenVideoSink sink) {
    if (!_screenVideoSinks.remove(sink)) {
      return;
    }
    final token = _screenVideoSinkTokens.remove(sink);
    if (token != null) {
      _unawaitedNative(
        _platform.detachScreenProductionVideoPathNative(token: token),
      );
    }
  }

  /// One JPEG/PNG grab of the camera Production path after Isolation /
  /// Video processor. Fails closed when the path is not running.
  Future<StillResult> captureStill() async {
    if (_stopped || !_cameraEnabled || _videoSurface == null) {
      return const StillUnavailable();
    }
    try {
      final frame = await _platform.captureStillNative();
      if (frame == null) {
        return const StillUnavailable();
      }
      return StillReady(
        frame.bytes,
        width: frame.width,
        height: frame.height,
        mime: frame.mime,
      );
    } on Object catch (error) {
      return StillFailed(error);
    }
  }

  /// One JPEG/PNG grab of the screen-send Production path. Fails closed
  /// when screen send is not running. Not a Screen preview.
  Future<StillResult> captureScreenStill() async {
    if (_stopped || !_screenSending) {
      return const StillUnavailable();
    }
    try {
      final frame = await _platform.captureScreenStillNative();
      if (frame == null) {
        return const StillUnavailable();
      }
      return StillReady(
        frame.bytes,
        width: frame.width,
        height: frame.height,
        mime: frame.mime,
      );
    } on Object catch (error) {
      return StillFailed(error);
    }
  }

  VideoPathSnapshot _videoPathSnapshot() {
    return VideoPathSnapshot(
      generation: _videoPathGeneration,
      muteVideo: _videoMuted,
      cameraOff: !_cameraEnabled || _videoSurface == null,
      processor: videoProcessor,
      surface: _videoSurface,
    );
  }

  void _notifyVideoSinks() {
    if (_videoSinks.isEmpty) {
      return;
    }
    final snapshot = _videoPathSnapshot();
    for (final sink in List<VideoSink>.of(_videoSinks)) {
      _deliverVideoPath(sink, snapshot);
    }
  }

  void _deliverVideoPath(VideoSink sink, VideoPathSnapshot snapshot) {
    try {
      sink.onVideoPath(snapshot);
    } on Object catch (error, stack) {
      _logger.warning(error, error, stack);
    }
  }

  void _releaseVideoSinks() {
    _cameraEnabled = false;
    _videoMuted = false;
    _videoSurface = null;
    _notifyVideoSinks();
    for (final token in List<String>.of(_videoSinkTokens.values)) {
      _unawaitedNative(_platform.detachProductionVideoPathNative(token: token));
    }
    _videoSinks.clear();
    _videoSinkTokens.clear();
  }

  VideoPathSnapshot _screenPathSnapshot() {
    return VideoPathSnapshot(
      generation: _screenPathGeneration,
      muteVideo: false,
      cameraOff: !_screenSending || _screenSurface == null,
      processor: const NoneVideoProcessor(),
      surface: _screenSurface,
    );
  }

  void _notifyScreenVideoSinks() {
    if (_screenVideoSinks.isEmpty) {
      return;
    }
    final snapshot = _screenPathSnapshot();
    for (final sink in List<ScreenVideoSink>.of(_screenVideoSinks)) {
      _deliverScreenVideoPath(sink, snapshot);
    }
  }

  void _deliverScreenVideoPath(
    ScreenVideoSink sink,
    VideoPathSnapshot snapshot,
  ) {
    try {
      sink.onScreenVideoPath(snapshot);
    } on Object catch (error, stack) {
      _logger.warning(error, error, stack);
    }
  }

  void _releaseScreenVideoSinks() {
    _screenSending = false;
    _screenSurface = null;
    _notifyScreenVideoSinks();
    for (final token in List<String>.of(_screenVideoSinkTokens.values)) {
      _unawaitedNative(
        _platform.detachScreenProductionVideoPathNative(token: token),
      );
    }
    _screenVideoSinks.clear();
    _screenVideoSinkTokens.clear();
  }

  void _unawaitedNative(Future<void> future) {
    unawaited(() async {
      try {
        await future;
      } on Object catch (error, stack) {
        _logger.warning(error, error, stack);
      }
    }());
  }

  /// Mute keeps the same capture subscription and emits silence frames.
  void mute() {
    if (_stopped) {
      return;
    }
    _muted = true;
    _log(PipelineLog.mute, {'muted': true});
  }

  /// Restores voice frames on the same capture stream.
  void unmute() {
    if (_stopped) {
      return;
    }
    _muted = false;
    _log(PipelineLog.mute, {'muted': false});
  }

  /// Parks capture and playback. The Session and its streams stay put.
  Future<void> pause() => _pause(_ParkReason.user);

  /// Resumes on the same Session and the same broadcast streams.
  Future<void> resume() => _resume();

  /// Ephemeral Endpoint pick. Does not change [preference].
  ///
  /// A render pick auto-completes capture from that row's list (or the
  /// hardware Pair, or a capture-only walk) and clears a prior capture
  /// Explicit so the list can re-walk. A capture pick alone keeps the
  /// current render.
  Future<void> select({String? captureId, String? renderId}) {
    return _enqueue(() async {
      if (_stopped) {
        return;
      }
      if (captureId != null) {
        _explicitCaptureId = captureId;
        _explicitRenderId ??= _desired.renderId;
      }
      if (renderId != null) {
        _explicitRenderId = renderId;
        if (captureId == null) {
          _explicitCaptureId = null;
        }
      }
      _preferenceControlled = false;
      final failure = await _applyResolution(_resolve(), cause: 'explicit');
      if (failure != null) {
        // The host asked for this route and hears about the failure, but the
        // Session still publishes it and retries like any other apply.
        _publishAndConverge();
        Error.throwWithStackTrace(failure.error, failure.stack);
      }
    });
  }

  /// Hands the live Session the host's changed saved order and re-resolves the
  /// route at once. Does not stop, restart, or reset the Session or its
  /// streams.
  ///
  /// A user's Explicit pick still wins until the rules in [select] expire it.
  /// An unchanged order resolves to the same Desired Pair and applies nothing.
  /// A failed native route change is logged and leaves the Session running.
  Future<void> _followBoundPreference(EndpointPreference endpoints) {
    return _enqueue(() async {
      if (_stopped) {
        return;
      }
      _endpoints = endpoints;
      await _applyResolutionOrRetry(
        _resolve(),
        cause: 'preference',
        event: PipelineLog.preferenceBound,
      );
    });
  }

  /// Ephemeral sound floor. `null` returns to adaptive. Does not write [preference].
  void setSoundFloor(double? value) {
    if (_stopped) {
      return;
    }
    _floor.setFloor(value);
  }

  /// Ephemeral Capture processor. Does not write [preference].
  void setCaptureProcessor(CaptureProcessor processor) {
    if (_stopped) {
      return;
    }
    _floor.setProcessor(processor);
  }

  /// Opens the system Isolation UI. Host still owns copy.
  Future<void> openIsolationSettings() => _platform.openIsolationSettings();

  /// Ends the Session. Streams stay open until this object is discarded.
  Future<void> stop() {
    _stopping = true;
    _livenessGeneration++;
    _stallTimer?.cancel();
    _stallTimer = null;
    _convergenceTimer?.cancel();
    _convergenceTimer = null;
    return _enqueue(() async {
      if (_stopped) {
        return;
      }
      _stopped = true;
      _lifecycle = SessionLifecycle.stopped;
      // Each step runs whether or not the one before threw: the native stop
      // ends the adapter's per-Session state, so it must never be skipped.
      for (final step in <Future<void> Function()>[
        _platform.stopCameraNative,
        _platform.stopScreenShareNative,
        _stopNativeBounded,
      ]) {
        try {
          await step();
        } on Object catch (error, stack) {
          _logger.warning(
            PipelineLog.line(PipelineLog.stopped, {'result': 'teardownFailed'}),
            error,
            stack,
          );
        }
      }
      _releaseVideoSinks();
      _releaseScreenVideoSinks();
      // Do not await cancel/close. Some Dart streams complete those Futures
      // on a Timer, which never fires under FakeAsync unless time is pumped.
      unawaited(_captureSub?.cancel());
      unawaited(_isolationSub?.cancel());
      unawaited(_processorUnavailableSub?.cancel());
      unawaited(_coverageSub?.cancel());
      unawaited(_catalogSub?.cancel());
      unawaited(_cameraCatalogSub?.cancel());
      unawaited(_pathSub?.cancel());
      unawaited(_focusSub?.cancel());
      unawaited(_routeSub?.cancel());
      unawaited(_screenCatalogSub?.cancel());
      unawaited(_videoSurfaceSub?.cancel());
      unawaited(_screenSurfaceSub?.cancel());
      _captureSub = null;
      _isolationSub = null;
      _processorUnavailableSub = null;
      _coverageSub = null;
      _catalogSub = null;
      _cameraCatalogSub = null;
      _pathSub = null;
      _focusSub = null;
      _routeSub = null;
      _screenCatalogSub = null;
      _videoSurfaceSub = null;
      _screenSurfaceSub = null;
      unawaited(_captureController.close());
      unawaited(_isolationController.close());
      unawaited(_coverageController.close());
      _publishStatus(_computeStatus());
      unawaited(_statusController.close());
      _onStopped();
      _log(PipelineLog.stopped, {'generation': _generation});
      if (!_whenStopped.isCompleted) {
        _whenStopped.complete();
      }
    });
  }

  void _onNativeCapture(Uint8List bytes) {
    if (_stopped || _paused) {
      return;
    }
    final edge = _fromNativeCapture(bytes);
    final emitted = _muted ? Uint8List(edge.length) : _processCapture(edge);
    _noteCapture(emitted);
    _captureController.add(emitted);
  }

  Uint8List _fromNativeCapture(Uint8List bytes) {
    if (!_captureFramesNative) {
      // A Capture source that is not the OS one already speaks the capture
      // Format (ADR-0035).
      return bytes;
    }
    final native = _nativeCaptureFormat ?? captureFormat;
    if (native == captureFormat) {
      return bytes;
    }
    return _captureTranscoder.transcode(bytes, native, captureFormat);
  }

  Uint8List _toNativePlayback(Uint8List bytes) {
    final native = _nativePlaybackFormat ?? playbackFormat;
    if (native == playbackFormat) {
      return bytes;
    }
    return _playbackTranscoder.transcode(bytes, playbackFormat, native);
  }

  void _adoptAcousticProfile() {
    final endpoint = _byId(_desired.captureId);
    if (endpoint == null) {
      return;
    }
    const classifier = AcousticClassifier();
    final profile = classifier.classify(endpoint, openEchoPath: _echo.isActive);
    _floor.setProfile(profile);
    _log(PipelineLog.profileClassified, {
      'family': profile.family.name,
      'baselineStep': profile.baselineStep,
      'confidence': profile.confidence.name,
      'provenance': profile.provenance.name,
      'matchId': profile.matchId,
    });
  }

  void _adoptNativeFormats(NativeFormatReport report) {
    final adopted = report.withEdges(
      capture: captureFormat,
      playback: playbackFormat,
      hasCapture: direction.hasCapture,
      hasPlayback: direction.hasPlayback,
    );
    _captureTranscoder.reset();
    _playbackTranscoder.reset();
    _floorTranscoder.reset();
    _nativeCaptureFormat = adopted.capture;
    _nativePlaybackFormat = adopted.playback;
    _captureConversionPath = adopted.capturePath;
    _playbackConversionPath = adopted.playbackPath;
    _formatFailures = adopted.failures;
    _log(PipelineLog.formatNegotiated, {
      'capture': _nativeCaptureFormat?.toString(),
      'playback': _nativePlaybackFormat?.toString(),
      'capturePath': _captureConversionPath.name,
      'playbackPath': _playbackConversionPath.name,
    });
    _adoptEchoPath(adopted.echoPath);
  }

  /// Adopts the Echo path the native graph reported and logs the effective
  /// echo config. The Baseline follows the path, so a profile already adopted
  /// is classified again when the path changed (and logs its Baseline step).
  void _adoptEchoPath(EchoPath path) {
    final changed = _echo.path != path;
    _echo.path = path;
    if (changed && _floor.profile != null) {
      _adoptAcousticProfile();
    }
    _log(PipelineLog.echo, {
      'path': path.name,
      'gate': _echo.isActive ? 'render' : 'none',
      'tailMs': _echo.tail.inMilliseconds,
      'bargeIn': switch (bargeInPolicy) {
        BargeInPolicy.remoteVad => 'remoteVad',
        BargeInPolicy.local when _echo.allowsLocalBargeIn => 'local',
        BargeInPolicy.local => 'disabled',
      },
      'captureId': _applied.captureId,
      'renderId': _applied.renderId,
    });
  }

  Uint8List _processCapture(Uint8List bytes) {
    final working = captureFormat.encoding == AudioEncoding.pcm16le
        ? bytes
        : _floorTranscoder.toWorking(bytes, captureFormat);
    final rate = captureFormat.encoding == AudioEncoding.pcm16le
        ? captureFormat.sampleRate
        : AudioTranscoder.working.sampleRate;
    _bargeIn.remember(working, rate);
    if (bargeInPolicy == BargeInPolicy.local &&
        _echo.allowsLocalBargeIn &&
        _bargeIn.playbackActive &&
        _bargeIn.isVoice(working, rate)) {
      unawaited(_flushBargeIn(rate));
    }
    _playback.observe();
    final gated = _echo.isGating(_playback.remaining)
        ? Uint8List(working.length)
        : _floor.apply(
            working,
            sampleRate: rate,
            routeClass: _selectedRouteClass(),
            isolationMissing: _isolationMissing,
          );
    return captureFormat.encoding == AudioEncoding.pcm16le
        ? gated
        : _floorTranscoder.fromWorking(gated, captureFormat);
  }

  void _noteCapture(Uint8List bytes) {
    _captureFrameCount++;
    _recentRms = _rms(bytes);
    _lastCaptureAt = DateTime.now();
    if (_lifecycle == SessionLifecycle.starting || _stalled) {
      _lifecycle = SessionLifecycle.live;
    }
    _stalled = false;
    _livenessGeneration++;
    _armStallWatch();
    _log(PipelineLog.capture, {
      'frames': _captureFrameCount,
      'rms': _recentRms?.toStringAsFixed(4),
      'muted': _muted,
    });
    _publishStatus(_computeStatus());
  }

  Future<void> _flushBargeIn(int sampleRate) async {
    await _platform.flushPlayback();
    _playback.flush();
    _log(PipelineLog.playback, {
      'event': 'flushed',
      'flushed': _playback.flushed,
    });
    _bargeIn.onIdle();
    for (final frame in _bargeIn.takePreroll()) {
      final gated = _floor.apply(
        frame,
        sampleRate: sampleRate,
        routeClass: _selectedRouteClass(),
        isolationMissing: _isolationMissing,
      );
      if (gated.any((b) => b != 0)) {
        _noteCapture(gated);
        _captureController.add(
          captureFormat.encoding == AudioEncoding.pcm16le
              ? gated
              : _floorTranscoder.fromWorking(gated, captureFormat),
        );
      }
    }
  }

  void _onIsolation(IsolationEvent event) {
    final presented = switch (event.state) {
      IsolationState.off when preference.noiseCancelling =>
        const IsolationEvent(IsolationState.required),
      IsolationState.required when !preference.noiseCancelling =>
        const IsolationEvent(IsolationState.off),
      _ => event,
    };
    _lastIsolation = presented;
    // Prompt via Isolation required. If Isolation stays off, unavailable, or
    // the user refuses, adapt: raise the Sound floor as if there is no
    // Isolation / noise cancelling.
    _isolationMissing = switch (presented.state) {
      IsolationState.off ||
      IsolationState.required ||
      IsolationState.unavailable => true,
      _ => false,
    };
    _isolationController.add(presented);
    _log(PipelineLog.isolation, {
      'state': presented.state.name,
      'missing': _isolationMissing,
    });
  }

  void _onProcessorUnavailable() {
    if (_stopped) {
      return;
    }
    _videoProcessor = const NoneVideoProcessor();
    _notifyVideoSinks();
    _publishStatus(SessionStatus.processorUnavailable(purpose: purpose));
  }

  void _onHostCoverage(Coverage next) {
    _hostCoverage = next;
    _emitCoverage();
  }

  void _onPathCoverage(CoverageHint hint) {
    _pathCoverage = hint.alive
        ? const Coverage.ok()
        : Coverage.lost(
            reason: hint.reason == 'airplane'
                ? CoverageReason.airplane
                : CoverageReason.pathDead,
          );
    _emitCoverage();
  }

  void _emitCoverage() {
    final next = _pathCoverage.level == CoverageLevel.lost
        ? _pathCoverage
        : _hostCoverage;
    _coverageController.add(next);
    if (next.level == CoverageLevel.lost && !_stopped) {
      unawaited(_pause(_ParkReason.coverage));
    } else if (next.level == CoverageLevel.ok && !_stopped) {
      unawaited(_clearPark(_ParkReason.coverage));
    }
  }

  void _onAudioFocus(AudioFocusState state) {
    if (state == AudioFocusState.interrupted) {
      unawaited(_pause(_ParkReason.interruption));
    } else {
      unawaited(_clearPark(_ParkReason.interruption));
    }
  }

  void _onCameraCatalog(List<CameraEndpoint> catalog) {
    unawaited(_enqueue(() => _applyCameraCatalog(catalog)));
  }

  Future<void> _applyCameraCatalog(List<CameraEndpoint> catalog) async {
    if (_stopped) {
      return;
    }
    if (!_cameraPreferenceControlled) {
      if (_cameraId != null &&
          catalog.every((camera) => camera.id != _cameraId)) {
        _cameraPreferenceControlled = true;
        _cameraId = null;
      } else {
        return;
      }
    }
    final resolved = cameraPreference.resolve(catalog);
    final nextId = resolved?.id;
    if (nextId == _cameraId) {
      return;
    }
    if (nextId == null) {
      if (_cameraEnabled && cameraSend) {
        await setCameraEnabled(false);
        _videoUnavailableReason = 'none';
      }
      _cameraId = null;
      return;
    }
    if (_cameraEnabled && cameraSend) {
      await _platform.selectCameraNative(nextId);
      _cameraId = nextId;
      if (_cameraGraphStarted) {
        _nativeVideoFormat = _platform.lastNativeVideoFormat;
      }
      final surface = _cameraGraphStarted ? _platform.lastVideoSurface : null;
      if (surface != null) {
        _videoSurface = surface;
      }
      _notifyVideoSinks();
      return;
    }
    if (cameraSend && !_cameraEnabled && _videoUnavailableReason == 'none') {
      await enableVideo(cameraId: nextId);
      return;
    }
    _cameraId = nextId;
  }

  /// A failed first enumerate is an error event (ADR-0034). The Session keeps
  /// the catalog it has and applies the next push.
  void _onCatalogError(Object error, StackTrace stack) {
    _awaitingCatalogReplay = false;
    _logger.warning(
      PipelineLog.line(PipelineLog.catalog, {'result': 'enumerateFailed'}),
      error,
      stack,
    );
  }

  void _onCatalog(List<Endpoint> catalog) {
    // The Endpoint catalog replays the current catalog first (ADR-0034). That
    // replay is the catalog this Session started with, so it resolves nothing.
    final replayOfStartCatalog = _awaitingCatalogReplay;
    _awaitingCatalogReplay = false;
    if (replayOfStartCatalog && listEquals(catalog, _catalog)) {
      return;
    }
    final capabilities = _byId(_desired.captureId)?.capabilities;
    _catalog = List<Endpoint>.of(catalog);
    if (_byId(_desired.captureId)?.capabilities != capabilities) {
      _adoptAcousticProfile();
    }
    if (!_preferenceControlled) {
      final renderGone =
          _explicitRenderId != null && _byId(_explicitRenderId) == null;
      final captureGone =
          _explicitCaptureId != null && _byId(_explicitCaptureId) == null;
      if (renderGone) {
        _explicitRenderId = null;
        _explicitCaptureId = null;
        _preferenceControlled = true;
      } else if (captureGone) {
        _explicitCaptureId = null;
      }
      if (_explicitCaptureId == null && _explicitRenderId == null) {
        _preferenceControlled = true;
      }
    }
    unawaited(
      _enqueue(() {
        return _applyResolutionOrRetry(
          _resolve(),
          cause: _preferenceControlled ? 'preference' : 'catalog',
          event: PipelineLog.catalog,
        );
      }),
    );
  }

  void _onOsRoute(OsRouteChange change) {
    if (change.generation != null && change.generation! < _graphGeneration) {
      return;
    }
    _observed = PairingSnapshot(
      captureId: change.captureId ?? _observed.captureId,
      renderId: change.renderId ?? _observed.renderId,
    );
    _log(PipelineLog.observed, _routeFields(_observed, cause: 'os'));
    if (diagnostics.observedMatchesDesired) {
      _resetConvergence();
      _publishStatus(_computeStatus());
      return;
    }
    _publishStatus(_computeStatus());
    if (_hasObservedRoute) {
      _scheduleConvergence();
    }
  }

  PreferenceResolution _resolve() => _resolver.resolve(
    catalog: _catalog,
    preference: _endpoints,
    requireCapture: direction.hasCapture,
    requireRender: direction.hasPlayback,
    explicitCaptureId: _explicitCaptureId,
    explicitRenderId: _explicitRenderId,
    unusableCombinations: _unusableCombinations,
  );

  /// [_applyResolution] for the callers no host call waits on: a bound
  /// preference, a catalog push, and the convergence walk-on.
  ///
  /// A failed native route change is an expected failure, not a crash. It is
  /// logged under [event] at Warning, the status is published from the new
  /// Desired Pair, and convergence is re-armed (see [_publishAndConverge]).
  /// [select] reports the same failure to the host instead of logging it.
  /// Only the native call is guarded: a bug in the resolver or in adopting
  /// its result is not a route failure and propagates.
  Future<void> _applyResolutionOrRetry(
    PreferenceResolution resolution, {
    required String cause,
    required String event,
  }) async {
    final failure = await _applyResolution(resolution, cause: cause);
    if (failure == null) {
      return;
    }
    _logger.warning(
      PipelineLog.line(event, {'result': 'selectFailed'}),
      failure.error,
      failure.stack,
    );
    _publishAndConverge();
  }

  /// Publishes the status for the current Desired Pair and, when the OS route
  /// differs from it, re-arms convergence. Convergence needs an Observed
  /// route, so before the first OS route event a failed apply is published
  /// as converging and nothing is armed (the same gate as a successful
  /// apply).
  void _publishAndConverge() {
    _publishStatus(_computeStatus());
    if (!diagnostics.observedMatchesDesired && _hasObservedRoute) {
      _scheduleConvergence();
    }
  }

  /// Applies [resolution]. Returns the native route failure as a value, or
  /// `null` when the route was applied, left alone, or not needed.
  Future<_SelectFailure?> _applyResolution(
    PreferenceResolution resolution, {
    required String cause,
  }) async {
    if (_stopped || _stopping) {
      return null;
    }
    _preferenceControlled = resolution.preferenceControlled;
    if (resolution.exhausted) {
      _desired = const PairingSnapshot();
      _routeChangeCause = cause;
      _generation++;
      _log(PipelineLog.desired, _routeFields(_desired, cause: cause));
      _publishStatus(_computeStatus());
      return null;
    }
    final changed = resolution.desired != _desired;
    _desired = resolution.desired;
    if (changed) {
      _generation++;
      _routeChangeCause = cause;
      _log(PipelineLog.desired, _routeFields(_desired, cause: cause));
      _adoptAcousticProfile();
    }
    // A paused graph keeps its route; resume converges on Desired.
    if (_applied != _desired && !_paused) {
      _applied = _desired;
      _resetConvergence();
      _log(PipelineLog.applied, _routeFields(_applied, cause: cause));
      try {
        await _platform.selectEndpoints(
          captureId: direction.hasCapture ? _applied.captureId : null,
          renderId: direction.hasPlayback ? _applied.renderId : null,
        );
      } on Exception catch (error, stack) {
        return _SelectFailure(error, stack);
      } on Error {
        // A bug is not a route failure and stays loud, but it must not leave
        // a stale status and no retry behind it.
        _publishAndConverge();
        rethrow;
      }
      _adoptNativeFormats(_platform.lastNativeFormats);
    }
    _publishAndConverge();
    return null;
  }

  SessionStatus _computeStatus() {
    if (_stopped) {
      return SessionStatus(
        severity: StatusSeverity.success,
        code: SessionStatusCode.stopped,
        recoverability: StatusRecoverability.none,
        usability: StatusUsability.unusable,
        action: SessionAction.none,
        purpose: purpose,
        generation: _generation,
      );
    }
    if (_paused) {
      return SessionStatus(
        severity: StatusSeverity.warning,
        code: _interrupted
            ? SessionStatusCode.interrupted
            : SessionStatusCode.paused,
        recoverability: StatusRecoverability.hostAction,
        usability: StatusUsability.degraded,
        action: SessionAction.wait,
        purpose: purpose,
        generation: _generation,
      );
    }
    if (_desired.captureId == null && _desired.renderId == null) {
      return SessionStatus.noUsablePair(
        purpose: purpose,
        generation: _generation,
      );
    }
    if (!diagnostics.observedMatchesDesired) {
      final pending = _observed.captureId == null && _observed.renderId == null;
      final exhausted =
          _convergenceAttempts >= maxConvergenceAttempts ||
          (_convergenceStartedAt != null &&
              DateTime.now().difference(_convergenceStartedAt!) >=
                  convergenceDeadline);
      final explicitFault = exhausted && !_preferenceControlled;
      return SessionStatus(
        severity: explicitFault ? StatusSeverity.error : StatusSeverity.warning,
        code: pending
            ? SessionStatusCode.routeConverging
            : SessionStatusCode.routeMismatch,
        recoverability: pending || !exhausted
            ? StatusRecoverability.automatic
            : StatusRecoverability.hostAction,
        usability: explicitFault
            ? StatusUsability.unusable
            : StatusUsability.degraded,
        action: pending || !exhausted
            ? SessionAction.wait
            : SessionAction.selectPair,
        purpose: purpose,
        generation: _generation,
        attempt: _convergenceAttempts,
        maxAttempts: maxConvergenceAttempts,
      );
    }
    if (_stalled) {
      return SessionStatus(
        severity: StatusSeverity.warning,
        code: SessionStatusCode.captureStalled,
        recoverability: StatusRecoverability.automatic,
        usability: StatusUsability.degraded,
        action: SessionAction.wait,
        purpose: purpose,
        generation: _generation,
      );
    }
    if (direction.hasCapture && _captureFrameCount == 0) {
      return SessionStatus.starting(purpose: purpose, generation: _generation);
    }
    if (direction.hasPlayback && _nativePlaybackFormat == null) {
      return SessionStatus.starting(purpose: purpose, generation: _generation);
    }
    if (direction.hasCapture && !direction.hasPlayback) {
      return SessionStatus(
        severity: StatusSeverity.success,
        code: SessionStatusCode.captureLive,
        recoverability: StatusRecoverability.none,
        usability: StatusUsability.usable,
        action: SessionAction.none,
        purpose: purpose,
        generation: _generation,
      );
    }
    if (direction.hasPlayback && !direction.hasCapture) {
      return SessionStatus(
        severity: StatusSeverity.success,
        code: SessionStatusCode.playbackReady,
        recoverability: StatusRecoverability.none,
        usability: StatusUsability.usable,
        action: SessionAction.none,
        purpose: purpose,
        generation: _generation,
      );
    }
    final converting =
        _captureConversionPath == ConversionPath.dart ||
        _playbackConversionPath == ConversionPath.dart;
    if (converting) {
      return SessionStatus(
        severity: StatusSeverity.warning,
        code: SessionStatusCode.formatConverted,
        recoverability: StatusRecoverability.none,
        usability: StatusUsability.usable,
        action: SessionAction.none,
        purpose: purpose,
        generation: _generation,
      );
    }
    return SessionStatus.ready(purpose: purpose, generation: _generation);
  }

  void _publishStatus(SessionStatus next) {
    if (_status == next) {
      return;
    }
    _status = next;
    _log(PipelineLog.status, {
      'statusCode': next.code.name,
      'severity': next.severity.name,
      'action': next.action.name,
      'generation': next.generation,
      'purpose': next.purpose,
    });
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  Map<String, Object?> _routeFields(
    PairingSnapshot pair, {
    required String cause,
  }) => {
    'captureId': pair.captureId,
    'renderId': pair.renderId,
    'cause': cause,
    'generation': _generation,
    'preferenceControlled': _preferenceControlled,
  };

  void _log(String code, [Map<String, Object?> fields = const {}]) {
    _logger.info(PipelineLog.line(code, fields));
  }

  Endpoint? _byId(String? id) {
    if (id == null) {
      return null;
    }
    return _catalog.where((endpoint) => endpoint.id == id).firstOrNull;
  }

  RouteClass? _selectedRouteClass() {
    return _byId(_desired.captureId)?.routeClass;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final previous = _queue;
    final gate = Completer<void>();
    _queue = gate.future;
    return previous.catchError((_) {}).then((_) => action()).whenComplete(() {
      if (!gate.isCompleted) {
        gate.complete();
      }
    });
  }

  Future<void> _pause(_ParkReason reason) {
    return _enqueue(() async {
      if (_stopped) {
        return;
      }
      _parkReasons.add(reason);
      if (reason == _ParkReason.interruption) {
        _interrupted = true;
      }
      if (_paused) {
        _publishStatus(_computeStatus());
        return;
      }
      _paused = true;
      _lifecycle = SessionLifecycle.paused;
      _bargeIn.onIdle();
      _playback.pause();
      _stallTimer?.cancel();
      await _platform.pauseNative();
      _log(PipelineLog.paused, {'reason': reason.name});
      _publishStatus(_computeStatus());
    });
  }

  Future<void> _clearPark(_ParkReason reason) {
    return _enqueue(() async {
      if (_stopped) {
        return;
      }
      _parkReasons.remove(reason);
      if (reason == _ParkReason.interruption) {
        _interrupted = false;
      }
      if (_parkReasons.isEmpty && _paused) {
        await _doResume();
      } else {
        _publishStatus(_computeStatus());
      }
    });
  }

  Future<void> _resume() {
    return _enqueue(() async {
      if (_stopped || !_paused) {
        return;
      }
      _parkReasons.remove(_ParkReason.user);
      _parkReasons.remove(_ParkReason.interruption);
      _interrupted = false;
      if (_parkReasons.isNotEmpty) {
        _publishStatus(_computeStatus());
        return;
      }
      await _doResume();
    });
  }

  Future<void> _doResume() async {
    await _platform.resumeNative();
    _paused = false;
    _interrupted = false;
    _lifecycle = SessionLifecycle.live;
    _playback.resume();
    _log(PipelineLog.resumed);
    _armStallWatch();
    if (!diagnostics.observedMatchesDesired) {
      await _convergeObserved();
    }
    _publishStatus(_computeStatus());
  }

  void _armStallWatch() {
    _stallTimer?.cancel();
    if (_stopped || _stopping || _paused || !direction.hasCapture) {
      return;
    }
    final generation = ++_livenessGeneration;
    _stallTimer = Timer(stallTimeout, () {
      if (generation != _livenessGeneration) {
        return;
      }
      unawaited(_onCaptureStall(generation));
    });
  }

  Future<void> _onCaptureStall(int generation) {
    return _enqueue(() async {
      if (generation != _livenessGeneration ||
          _stopped ||
          _paused ||
          !direction.hasCapture) {
        return;
      }
      _stalled = true;
      _lifecycle = SessionLifecycle.starting;
      _log(PipelineLog.capture, {
        'event': 'stalled',
        'frames': _captureFrameCount,
      });
      _publishStatus(_computeStatus());
      await _resetGraph();
      _armStallWatch();
    });
  }

  bool get _hasObservedRoute =>
      _observed.captureId != null || _observed.renderId != null;

  void _resetConvergence() {
    _convergenceTimer?.cancel();
    _convergenceTimer = null;
    _convergenceStartedAt = null;
    _convergenceAttempts = 0;
  }

  void _scheduleConvergence() {
    if (_stopped ||
        _stopping ||
        _paused ||
        diagnostics.observedMatchesDesired) {
      return;
    }
    _convergenceStartedAt ??= DateTime.now();
    _convergenceTimer?.cancel();
    final elapsed = DateTime.now().difference(_convergenceStartedAt!);
    final remaining = convergenceDeadline - elapsed;
    final remainingMs = remaining.inMilliseconds;
    if (remainingMs < 1 || _convergenceAttempts >= maxConvergenceAttempts) {
      unawaited(_enqueue(_failConvergence));
      return;
    }
    final delay = Duration(
      milliseconds:
          (remainingMs / (maxConvergenceAttempts - _convergenceAttempts))
              .ceil()
              .clamp(1, remainingMs),
    );
    _convergenceTimer = Timer(delay, () {
      unawaited(_enqueue(_convergeObserved));
    });
  }

  Future<void> _convergeObserved() async {
    if (_stopped ||
        _stopping ||
        _paused ||
        diagnostics.observedMatchesDesired) {
      _resetConvergence();
      return;
    }
    _convergenceStartedAt ??= DateTime.now();
    final elapsed = DateTime.now().difference(_convergenceStartedAt!);
    if (_convergenceAttempts >= maxConvergenceAttempts ||
        elapsed >= convergenceDeadline) {
      await _failConvergence();
      return;
    }
    _convergenceAttempts++;
    _applied = _desired;
    _log(PipelineLog.applied, {
      ..._routeFields(_applied, cause: 'converge'),
      'attempt': _convergenceAttempts,
      'maxAttempts': maxConvergenceAttempts,
    });
    try {
      var failed = false;
      try {
        await _platform.selectEndpoints(
          captureId: direction.hasCapture ? _applied.captureId : null,
          renderId: direction.hasPlayback ? _applied.renderId : null,
        );
      } on Exception catch (error, stack) {
        _logger.warning(
          PipelineLog.line(PipelineLog.applied, {
            'result': 'selectFailed',
            'attempt': _convergenceAttempts,
          }),
          error,
          stack,
        );
        failed = true;
      }
      if (!failed) {
        _adoptNativeFormats(_platform.lastNativeFormats);
      }
    } finally {
      // A bug (an Error) propagates, but the next attempt is still armed so
      // convergence does not stall behind it.
      _publishStatus(_computeStatus());
      if (!diagnostics.observedMatchesDesired) {
        _scheduleConvergence();
      } else {
        _resetConvergence();
      }
    }
  }

  Future<void> _failConvergence() async {
    _convergenceTimer?.cancel();
    _convergenceTimer = null;
    final combination = UnusableCombination(
      renderId: _desired.renderId,
      captureId: _desired.captureId,
    );
    if (_desired.captureId != null || _desired.renderId != null) {
      _unusableCombinations.add(combination);
      _log(PipelineLog.desired, {
        ..._routeFields(_desired, cause: 'unusable'),
        'renderId': combination.renderId,
        'captureId': combination.captureId,
      });
      final next = _resolve();
      final captureOk = !direction.hasCapture || next.desired.captureId != null;
      final renderOk = !direction.hasPlayback || next.desired.renderId != null;
      if (next.exhausted ||
          (captureOk && renderOk && next.desired != _desired)) {
        await _applyResolutionOrRetry(
          next,
          cause: _preferenceControlled ? 'preference' : 'explicit',
          event: PipelineLog.applied,
        );
        return;
      }
    }
    _publishStatus(_computeStatus());
  }

  Future<void> _stopNativeBounded() {
    if (teardownTimeout <= Duration.zero) {
      return _platform.stopNative();
    }
    final done = Completer<void>();
    final timer = Timer(teardownTimeout, () {
      if (!done.isCompleted) {
        done.completeError(TimeoutException('stopNative'));
      }
    });
    _platform
        .stopNative()
        .then((_) {
          if (!done.isCompleted) {
            done.complete();
          }
        })
        .catchError((Object error, StackTrace stack) {
          if (!done.isCompleted) {
            done.completeError(error, stack);
          }
        });
    return done.future.whenComplete(timer.cancel);
  }

  Future<void> _resetGraph() async {
    _graphGeneration++;
    _log(PipelineLog.nativeReset, {
      'generation': _graphGeneration,
      'captureId': _applied.captureId,
      'renderId': _applied.renderId,
    });
    try {
      final result = await _platform.resetNative(
        captureId: direction.hasCapture ? _applied.captureId : null,
        renderId: direction.hasPlayback ? _applied.renderId : null,
        captureFormat: captureFormat,
        playbackFormat: playbackFormat,
        noiseCancelling: preference.noiseCancelling,
      );
      if (result == NativeGraphStart.started) {
        _adoptNativeFormats(_platform.lastNativeFormats);
      }
    } on Object catch (error, stack) {
      _logger.warning(
        PipelineLog.line(PipelineLog.nativeReset, {'result': 'failed'}),
        error,
        stack,
      );
    }
  }

  double _rms(Uint8List bytes) {
    if (bytes.length < 2) {
      return 0;
    }
    final data = ByteData.sublistView(bytes);
    var sum = 0.0;
    final n = bytes.length ~/ 2;
    for (var i = 0; i < n; i++) {
      final s = data.getInt16(i * 2, Endian.little) / 32768.0;
      sum += s * s;
    }
    return math.sqrt(sum / n);
  }
}

enum _ParkReason { user, coverage, interruption }

/// A native route change the platform refused, kept as a value so only the
/// native call is guarded and its error can still reach the host.
final class _SelectFailure {
  const _SelectFailure(this.error, this.stack);

  final Exception error;
  final StackTrace stack;
}
