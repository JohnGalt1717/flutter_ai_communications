part of '../flutter_ai_communications.dart';

/// Public module that creates and drives at most one live [Session].
final class CommunicationsManager {
  /// Creates a Communications manager.
  ///
  /// [platform] defaults to the registered federated adapter. Tests inject a
  /// fake adapter from the unpublished test-support package.
  CommunicationsManager({
    FlutterAiCommunicationsPlatform? platform,
    CoverageSource? coverageSource,
    Logger? logger,
  }) : _basePlatform = platform ?? FlutterAiCommunicationsPlatform.instance,
       _coverageSource = coverageSource ?? DefaultCoverageSource(),
       _logger = logger ?? Logger(PipelineLog.loggerName);

  final FlutterAiCommunicationsPlatform _basePlatform;
  late FlutterAiCommunicationsPlatform _platform = _basePlatform;
  var _startsInFlight = 0;
  String? _startingPurpose;
  FlutterAiCommunicationsPlatform? _hookedStart;
  final CoverageSource _coverageSource;
  final Logger _logger;
  static const _resolver = PreferenceResolver();

  Session? _session;
  CameraPreview? _preview;
  EndpointPreference _boundPreference = const EndpointPreference();
  CameraPreference _boundCameraPreference = const CameraPreference();

  /// The live Session, if [start] succeeded and [Session.stop] has not run.
  Session? get session => _session;

  /// In-call Camera preview, if running.
  CameraPreview? get cameraPreview => _preview;

  /// Replaces the platform adapter this manager drives with [decorate] of the
  /// original one, or restores the original with null (ADR-0035). For the
  /// Sessions and Camera previews started after this call. Returns false and
  /// changes nothing while a Session or Camera preview is live, so a live
  /// Session never straddles two adapters.
  bool decoratePlatform(
    FlutterAiCommunicationsPlatform Function(
      FlutterAiCommunicationsPlatform inner,
    )?
    decorate,
  ) {
    final live = _session;
    if ((live != null && !live.isStopped) ||
        _preview != null ||
        _startsInFlight > 0) {
      return false;
    }
    _platform = decorate == null ? _basePlatform : decorate(_basePlatform);
    return true;
  }

  /// Idle camera catalog snapshot.
  Future<List<CameraEndpoint>> cameras() => _platform.enumerateCameras();

  /// Live Camera Endpoint catalog. Full snapshots, not connect/disconnect
  /// deltas.
  Stream<List<CameraEndpoint>> get cameraCatalog => _platform.cameraCatalog;

  /// Idle or live Screen source catalog snapshot.
  Future<List<ScreenSource>> screenSources() =>
      _platform.enumerateScreenSources();

  /// Host-persisted Camera preference. Does not end a live Session.
  CameraPreference get boundCameraPreference => _boundCameraPreference;

  /// Replaces the bound Camera preference. Does not stop a Session.
  void bindCameraPreference(CameraPreference preference) {
    _boundCameraPreference = preference;
  }

  /// Idle or live Endpoint catalog from the platform adapter.
  Future<List<Endpoint>> endpoints() => _platform.enumerateEndpoints();

  /// Holds an observation session so the Endpoint catalog includes voice ports.
  Future<void> beginCatalogObservation() => _platform.beginCatalogObservation();

  /// Ends catalog observation. Must not tear down a live Session.
  Future<void> endCatalogObservation() => _platform.endCatalogObservation();

  /// Live catalog updates.
  Stream<List<Endpoint>> get endpointCatalog => _platform.endpointCatalog;

  /// Host-persisted Endpoint preference used when start omits
  /// [SessionPreference.endpoints].
  EndpointPreference get boundPreference => _boundPreference;

  /// Replaces the bound Endpoint preference. Does not stop a Session.
  ///
  /// A live Session that follows the bound preference (it was started without
  /// [SessionPreference.endpoints]) keeps capturing and playing, and its route
  /// switches at once to the best available Endpoint in the new order. A
  /// user's Explicit pick on that Session still wins. A Session started with
  /// its own [SessionPreference.endpoints] keeps that order. The next start
  /// resolves the new order either way.
  ///
  /// A paused Session takes the new order when it resumes. An order with no
  /// Endpoint present leaves the Session on its current route and reports
  /// [SessionStatusCode.noUsablePair], as a catalog change does. A failed
  /// route change is logged as a warning and does not fail the bind.
  Future<void> bindPreference(EndpointPreference preference) async {
    _boundPreference = preference;
    _log(PipelineLog.preferenceBound, {
      'count': preference.entries.length,
      'empty': preference.isEmpty,
    });
    final live = _session;
    if (live != null && live.preference.endpoints.isEmpty) {
      await live._followBoundPreference(preference);
    }
  }

  /// Requests permission, then starts at most one Session.
  ///
  /// Expected failures are [StartResult] values, not thrown exceptions.
  Future<StartResult> start({
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    SessionPreference preference = const SessionPreference(),
    BargeInPolicy bargeInPolicy = BargeInPolicy.local,
    SessionDirection direction = SessionDirection.duplex,
    String? purpose,
    SessionSettings? settings,
    bool cameraSend = false,
    VideoFormat? videoFormat,
    CameraPreference cameraPreference = const CameraPreference(),
    String? cameraId,
    VideoProcessor videoProcessor = const NoneVideoProcessor(),
    bool cameraEnabled = true,
    bool muted = false,
  }) async {
    // One live Session per manager: a start that begins while another is still
    // before its Session is attached gets the same answer a live Session
    // gets, not a second Session.
    if (_startsInFlight > 0) {
      _log(PipelineLog.startAlreadyActive, {'purpose': _startingPurpose});
      return StartAlreadyActive(purpose: _startingPurpose);
    }
    _startsInFlight++;
    _startingPurpose = purpose ?? settings?.purpose;
    try {
      return await _start(
        captureFormat: captureFormat,
        playbackFormat: playbackFormat,
        preference: preference,
        bargeInPolicy: bargeInPolicy,
        direction: direction,
        purpose: purpose,
        settings: settings,
        cameraSend: cameraSend,
        videoFormat: videoFormat,
        cameraPreference: cameraPreference,
        cameraId: cameraId,
        videoProcessor: videoProcessor,
        cameraEnabled: cameraEnabled,
        muted: muted,
      );
    } finally {
      _startsInFlight--;
      final hooked = _hookedStart;
      _hookedStart = null;
      hooked?.endSessionStart(attached: _session != null);
    }
  }

  Future<StartResult> _start({
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    SessionPreference preference = const SessionPreference(),
    BargeInPolicy bargeInPolicy = BargeInPolicy.local,
    SessionDirection direction = SessionDirection.duplex,
    String? purpose,
    SessionSettings? settings,
    bool cameraSend = false,
    VideoFormat? videoFormat,
    CameraPreference cameraPreference = const CameraPreference(),
    String? cameraId,
    VideoProcessor videoProcessor = const NoneVideoProcessor(),
    bool cameraEnabled = true,
    bool muted = false,
  }) async {
    // One adapter for the whole start: a swap or an override change between
    // the awaits below cannot move it onto another device (ADR-0035).
    final platform = _platform;
    final requestedPurpose = purpose;
    if (settings != null) {
      captureFormat ??= settings.captureFormat;
      playbackFormat ??= settings.playbackFormat;
      preference = settings.preference;
      bargeInPolicy = settings.bargeInPolicy;
      direction = settings.direction;
      purpose = settings.purpose ?? purpose;
      cameraSend = settings.cameraSend;
      videoFormat = settings.videoFormat ?? videoFormat;
      cameraPreference = settings.cameraPreference;
      cameraId = settings.cameraId ?? cameraId;
      videoProcessor = settings.videoProcessor;
      cameraEnabled = settings.cameraEnabled;
      muted = settings.muted;
    }
    purpose = requestedPurpose ?? purpose;
    _log(PipelineLog.startRequested, {
      'direction': direction.name,
      'purpose': purpose,
      'cameraSend': cameraSend,
    });
    final live = _session;
    if (live != null && !live.isStopping) {
      _log(PipelineLog.startAlreadyActive, {'purpose': live.purpose});
      return StartAlreadyActive(purpose: live.purpose);
    }
    if (live != null && live.isStopping) {
      await live.whenStopped;
    }
    if (_session != null) {
      _log(PipelineLog.startAlreadyActive, {'purpose': _session!.purpose});
      return StartAlreadyActive(purpose: _session!.purpose);
    }

    // From here this start owns the adapter: the decorator decides per Session
    // now, for every direction, and drops it again if no Session attaches.
    platform.beginSessionStart();
    _hookedStart = platform;
    final endpointOverride = platform.endpointOverride;

    final capture = captureFormat ?? AudioTranscoder.defaultEdge;
    final playback = playbackFormat ?? AudioTranscoder.defaultEdge;
    if (!capture.isSupported || !playback.isSupported) {
      return StartFailed(ArgumentError('unsupported Format'));
    }
    if (capture.encoding == AudioEncoding.opus ||
        playback.encoding == AudioEncoding.opus) {
      return StartFailed(UnsupportedError('opus'));
    }

    if (direction.hasCapture) {
      final MicrophonePermission permission;
      try {
        permission = await platform.requestMicrophonePermission();
      } catch (error, stack) {
        _logger.warning(
          PipelineLog.line(PipelineLog.permission, {'result': 'failed'}),
          error,
          stack,
        );
        return StartFailed(error);
      }
      _log(PipelineLog.permission, {
        'requested': true,
        'result': permission.name,
      });
      switch (permission) {
        case MicrophonePermission.denied:
          return const StartDenied();
        case MicrophonePermission.restricted:
          return const StartRestricted();
        case MicrophonePermission.granted:
          break;
      }
    } else {
      _log(PipelineLog.permission, {'requested': false, 'result': 'skipped'});
    }

    late List<Endpoint> catalog;
    late final EndpointPreference resolvedPreference;
    late final PreferenceResolution resolution;
    await platform.beginCatalogObservation();
    try {
      catalog = await platform.enumerateEndpoints();
      _log(PipelineLog.catalog, {'count': catalog.length});
      resolvedPreference = preference.endpoints.isEmpty
          ? _boundPreference
          : preference.endpoints;
      // An adapter's Endpoint override (ADR-0035) is an Explicit selection
      // taken before the saved ranking. A refusal is a failed start: the
      // ranking is never a fallback onto a device the override did not name.
      final override = endpointOverride;
      if (override != null && (direction.hasCapture || direction.hasPlayback)) {
        final pick = override.pick(
          catalog,
          requireCapture: direction.hasCapture,
          requireRender: direction.hasPlayback,
        );
        _log(PipelineLog.preferenceResolved, {
          'override': pick.refused ? 'refused' : 'picked',
        });
        if (pick.refused) {
          return const StartUnavailable();
        }
        preference = SessionPreference(
          captureId: pick.captureId ?? preference.captureId,
          renderId: pick.renderId ?? preference.renderId,
          soundFloor: preference.soundFloor,
          processor: preference.processor,
          noiseCancelling: preference.noiseCancelling,
          endpoints: preference.endpoints,
        );
      }
      resolution = _resolver.resolve(
        catalog: catalog,
        preference: resolvedPreference,
        requireCapture: direction.hasCapture,
        requireRender: direction.hasPlayback,
        explicitCaptureId: preference.captureId,
        explicitRenderId: preference.renderId,
      );
      _log(PipelineLog.preferenceResolved, {
        'preferenceControlled': resolution.preferenceControlled,
        'captureId': resolution.desired.captureId,
        'renderId': resolution.desired.renderId,
        'exhausted': resolution.exhausted,
      });
      if (resolution.exhausted &&
          (direction.hasCapture || direction.hasPlayback)) {
        return const StartUnavailable();
      }

      if (direction.hasCapture || direction.hasPlayback) {
        final NativeGraphStart native;
        try {
          native = await platform.startNative(
            captureId: direction.hasCapture
                ? resolution.desired.captureId
                : null,
            renderId: direction.hasPlayback
                ? resolution.desired.renderId
                : null,
            captureFormat: capture,
            playbackFormat: playback,
            noiseCancelling: preference.noiseCancelling,
          );
        } catch (error, stack) {
          _logger.warning(
            PipelineLog.line(PipelineLog.nativeStart, {'result': 'failed'}),
            error,
            stack,
          );
          return StartFailed(error);
        }
        _log(PipelineLog.nativeStart, {'result': native.name});
        if (native != NativeGraphStart.started) {
          return switch (native) {
            NativeGraphStart.unavailable => const StartUnavailable(),
            NativeGraphStart.failed => const StartFailed(),
            NativeGraphStart.started => const StartFailed(),
          };
        }
        // Observed capabilities: the idle catalog above predates them and the
        // Session is not yet listening for the platform's post-start push.
        if (platform.observesCapabilitiesAfterStart) {
          // A failed re-read must not strand the running graph: the catalog
          // read before the start is still the right one to start the Session on.
          try {
            catalog = await platform.enumerateEndpoints();
          } on Object catch (error, stack) {
            _logger.warning(
              PipelineLog.line(PipelineLog.catalog, {'result': 'rereadFailed'}),
              error,
              stack,
            );
          }
        }
      }
    } finally {
      await platform.endCatalogObservation();
    }

    var resolvedCameraId = cameraId;
    var cameraEnabledOut = cameraEnabled;
    // A Session takes a surface only from a camera graph it starts here, never
    // from one already running on the adapter (a Camera preview).
    VideoSurface? videoSurface;
    VideoFormat? nativeVideo;
    String? videoReason;
    var cameraGraphStarted = false;
    if (cameraSend) {
      final cameraResult = await _startCamera(
        cameraId: cameraId,
        videoFormat: videoFormat ?? VideoFormat.defaultFormat,
        preference: cameraPreference.isEmpty
            ? _boundCameraPreference
            : cameraPreference,
        enabled: cameraEnabled,
        platform: platform,
      );
      resolvedCameraId = cameraResult.cameraId;
      cameraEnabledOut = cameraResult.enabled;
      videoSurface = cameraResult.surface;
      nativeVideo = cameraResult.nativeFormat;
      videoReason = cameraResult.reason;
      cameraGraphStarted = cameraResult.reason == null;
    }

    final ready = _attachSession(
      captureFormat: capture,
      playbackFormat: playback,
      preference: preference,
      bargeInPolicy: bargeInPolicy,
      direction: direction,
      purpose: purpose,
      resolution: resolution,
      resolvedPreference: resolvedPreference,
      catalog: catalog,
      cameraSend: cameraSend,
      videoFormat: videoFormat ?? VideoFormat.defaultFormat,
      cameraPreference: cameraPreference.isEmpty
          ? _boundCameraPreference
          : cameraPreference,
      videoProcessor: videoProcessor,
      cameraId: resolvedCameraId,
      cameraPreferenceControlled: cameraId == null,
      cameraEnabled: cameraEnabledOut,
      videoMuted: false,
      videoSurface: videoSurface,
      nativeVideoFormat: nativeVideo,
      videoUnavailableReason: videoReason,
      cameraGraphStarted: cameraGraphStarted,
    );
    if (muted) {
      ready.session.mute();
    }
    if (cameraSend &&
        cameraEnabledOut &&
        videoProcessor is! NoneVideoProcessor) {
      await ready.session.setVideoProcessor(videoProcessor);
    }
    return ready;
  }

  Future<
    ({
      String? cameraId,
      bool enabled,
      VideoSurface? surface,
      VideoFormat? nativeFormat,
      String? reason,
    })
  >
  _startCamera({
    required String? cameraId,
    required VideoFormat videoFormat,
    required CameraPreference preference,
    required bool enabled,
    required FlutterAiCommunicationsPlatform platform,
  }) async {
    try {
      final permission = await platform.requestCameraPermissionFor(
        cameraId: cameraId,
        preference: preference,
      );
      if (permission != CameraPermission.granted) {
        return (
          cameraId: cameraId,
          enabled: false,
          surface: null,
          nativeFormat: null,
          reason: permission.name,
        );
      }
    } on Object {
      return (
        cameraId: cameraId,
        enabled: false,
        surface: null,
        nativeFormat: null,
        reason: 'denied',
      );
    }
    final cameras = await platform.enumerateCameras();
    final resolved = cameraId != null
        ? cameras.where((camera) => camera.id == cameraId).firstOrNull
        : preference.resolve(cameras);
    if (resolved == null) {
      return (
        cameraId: cameraId,
        enabled: false,
        surface: null,
        nativeFormat: null,
        reason: 'none',
      );
    }
    final start = await platform.startCameraNative(
      cameraId: resolved.id,
      videoFormat: videoFormat,
      enabled: enabled,
      muted: false,
    );
    if (start != NativeGraphStart.started) {
      return (
        cameraId: resolved.id,
        enabled: false,
        surface: null,
        nativeFormat: null,
        reason: 'none',
      );
    }
    if (platform.lastNativeVideoFormat == null) {
      return (
        cameraId: resolved.id,
        enabled: false,
        surface: null,
        nativeFormat: null,
        reason: 'no-mode',
      );
    }
    return (
      cameraId: resolved.id,
      enabled: enabled,
      surface: platform.lastVideoSurface,
      nativeFormat: platform.lastNativeVideoFormat,
      reason: enabled ? null : null,
    );
  }

  StartReady _attachSession({
    required AudioFormat captureFormat,
    required AudioFormat playbackFormat,
    required SessionPreference preference,
    required BargeInPolicy bargeInPolicy,
    required SessionDirection direction,
    required String? purpose,
    required PreferenceResolution resolution,
    required EndpointPreference resolvedPreference,
    required List<Endpoint> catalog,
    bool cameraSend = false,
    VideoFormat videoFormat = VideoFormat.defaultFormat,
    CameraPreference cameraPreference = const CameraPreference(),
    VideoProcessor videoProcessor = const NoneVideoProcessor(),
    String? cameraId,
    bool cameraPreferenceControlled = true,
    bool cameraEnabled = true,
    bool videoMuted = false,
    VideoSurface? videoSurface,
    VideoFormat? nativeVideoFormat,
    String? videoUnavailableReason,
    bool cameraGraphStarted = false,
  }) {
    final session = Session._(
      platform: _platform,
      captureFormat: captureFormat,
      playbackFormat: playbackFormat,
      preference: preference,
      bargeInPolicy: bargeInPolicy,
      direction: direction,
      purpose: purpose,
      coverageSource: _coverageSource,
      desired: resolution.desired,
      preferenceControlled: resolution.preferenceControlled,
      endpoints: resolvedPreference,
      catalog: catalog,
      onStopped: () => _session = null,
      logger: _logger,
      nativeFormats: _platform.lastNativeFormats,
      cameraSend: cameraSend,
      videoFormat: videoFormat,
      cameraPreference: cameraPreference,
      videoProcessor: videoProcessor,
      cameraId: cameraId,
      cameraPreferenceControlled: cameraPreferenceControlled,
      cameraEnabled: cameraEnabled,
      videoMuted: videoMuted,
      videoSurface: videoSurface,
      nativeVideoFormat: nativeVideoFormat,
      videoUnavailableReason: videoUnavailableReason,
      cameraGraphStarted: cameraGraphStarted,
    );
    _session = session;
    _log(PipelineLog.sessionAttached, {
      'direction': direction.name,
      'purpose': purpose,
      'generation': session.diagnostics.selectionGeneration,
    });
    return StartReady(session);
  }

  /// In-call Camera preview. Fails if the Session is still sending video.
  Future<PreviewStartResult> startCameraPreview({
    String? cameraId,
    VideoFormat? videoFormat,
  }) async {
    final live = _session;
    if (live != null && live.isSendingVideo) {
      return const PreviewBlocked();
    }
    if (_preview != null) {
      await _preview!.stop();
    }
    final cameras = await _platform.enumerateCameras();
    final resolved =
        cameraId ??
        live?.selectedCameraId ??
        _boundCameraPreference.resolve(cameras)?.id ??
        cameras.firstOrNull?.id;
    if (resolved == null) {
      return const PreviewFailed('none');
    }
    final permission = await _platform.requestCameraPermissionFor(
      cameraId: resolved,
    );
    if (permission != CameraPermission.granted) {
      return PreviewFailed(permission.name);
    }
    final start = await _platform.startCameraNative(
      cameraId: resolved,
      videoFormat: videoFormat ?? VideoFormat.defaultFormat,
      enabled: true,
      muted: false,
    );
    final surface = _platform.lastVideoSurface;
    if (start != NativeGraphStart.started || surface == null) {
      return const PreviewFailed('none');
    }
    final preview = CameraPreview._(
      platform: _platform,
      surface: surface,
      cameraId: resolved,
      onStopped: () => _preview = null,
      videoProcessor: live?.videoProcessor ?? const NoneVideoProcessor(),
    );
    _preview = preview;
    final inherited = live?.videoProcessor;
    if (inherited != null && inherited is! NoneVideoProcessor) {
      await preview.setVideoProcessor(inherited);
    }
    return PreviewReady(preview);
  }

  void _log(String code, [Map<String, Object?> fields = const {}]) {
    _logger.info(PipelineLog.line(code, fields));
  }
}
