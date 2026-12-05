import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

import 'debug_endpoints.dart';
import 'fac_endpoint_override.dart';
import 'forwarding_platform.dart';
import 'injected_capture_source.dart';
import 'playback_tap.dart';

/// The platform adapter the Debug harness puts in front of the real one
/// (ADR-0035).
///
/// It lists the injected microphone and the silent output in the one Endpoint
/// catalog, so the saved Endpoint preference, the Explicit selection and the
/// Endpoint override all reach them through the normal path. A Session whose
/// capture and render Endpoints are both injected runs with no native graph:
/// nothing real is opened, the capture frames come from the
/// [InjectedCaptureSource], and the played bytes go to the [PlaybackTap].
///
/// Any other Session reaches the real adapter unchanged; the tap sits beside
/// it only when [tapRealSessions] is on. Fails closed: a start that mixes an injected Endpoint with a real one,
/// or any start under [FacEndpointOverride.virtualOnly] that is not entirely
/// injected, is `unavailable` and never reaches the real adapter.
final class DebugEndpointPlatform extends ForwardingPlatform {
  /// Decorates [inner].
  DebugEndpointPlatform(
    super.inner, {
    required this.source,
    required this.tap,
    this.captureName,
    this.renderName,
    FacEndpointOverride? initialOverride,
    this.tapRealSessions = false,
  }) : _override = initialOverride;

  static final Logger _log = Logger('fac.debug');

  /// The injected microphone's frames.
  final InjectedCaptureSource source;

  /// The record of played bytes.
  final PlaybackTap tap;

  /// Whether a Session on real devices also feeds the [tap]. Off by default:
  /// only a Session on the injected Endpoints is recorded.
  final bool tapRealSessions;

  /// Display name of the injected microphone, or null for its id.
  final String? captureName;

  /// Display name of the silent output, or null for its id.
  final String? renderName;

  final StreamController<void> _overrideChanges =
      StreamController<void>.broadcast();
  FacEndpointOverride? _override;
  var _virtual = false;

  /// The OS answered `granted` to the microphone permission this adapter asked
  /// for, for the one start that asked. A real capture start spends it. It is
  /// never set by a skipped ask (virtual-only), so a start that skipped the
  /// permission can never open a real microphone, whatever the override or any
  /// other call says by then.
  var _micGranted = false;

  /// For each begun catalog observation, whether the real adapter was told, so
  /// the matching end reaches the same adapter even if virtual-only toggled
  /// in between.
  final List<bool> _observations = [];
  String? _captureId;
  String? _renderId;
  AudioFormat? _playbackFormat;

  /// The Endpoint override in force, or null.
  FacEndpointOverride? get currentOverride => _override;

  /// Replaces the Endpoint override for the Sessions started after this call
  /// and pushes the catalog it implies. Null removes it.
  void setOverride(FacEndpointOverride? value) {
    _override = value;
    if (!_sessionLive) {
      // No Session owns a latch (a refused Camera preview left one): it is gone
      // with the override. A Session that started closed keeps its own.
      _latchedClosed = false;
    }
    _overrideChanges.add(null);
  }

  /// Whether the running Session is on the injected Endpoints, with no native
  /// graph.
  bool get isVirtualSession => _virtual;

  bool get _virtualOnly => _override?.virtualOnly ?? false;

  /// A sticky "closed" for the Session now running: it started under
  /// virtual-only, whatever its direction. Only the closed side is ever stored.
  /// `beginSessionStart` sets it for every start (a video-only or screen-only
  /// Session included), a real audio start clears it, and `stopNative` ends it
  /// (every Session stop calls it). A Camera preview's stop does not, and a
  /// refused ask with no Session running stores nothing. Nothing stores an open
  /// decision: opening is closed whenever the override is virtual-only now, so a
  /// Camera preview, a failed start or a Session that stopped cannot leave a
  /// real-device decision behind.
  var _latchedClosed = false;

  /// Whether a Session start has begun or a Session is running, so a latch
  /// belongs to someone.
  var _sessionLive = false;

  /// Whether a call that could OPEN a device is closed: the override is
  /// virtual-only now, or the Session started closed. Calls that CLOSE a device
  /// (stop, off, mute, system audio off, flush, pause) are never gated, so a
  /// real device is always closable.
  bool get _closed => _virtualOnly || _latchedClosed;

  @override
  void beginSessionStart() {
    _sessionLive = true;
    _latchedClosed = _virtualOnly;
    inner.beginSessionStart();
  }

  @override
  void endSessionStart({required bool attached}) {
    if (!attached) {
      // No Session came of it: nothing owns the latch.
      _sessionLive = false;
      _latchedClosed = false;
    }
    inner.endSessionStart(attached: attached);
  }

  /// Records a refused ask as the Session's, and answers closed.
  bool _refuse() => _latchedClosed = _latchedClosed || _sessionLive;

  List<Endpoint> _overlay(List<Endpoint> real) {
    final injected = FacDebugEndpoints.catalog(
      captureName: captureName,
      renderName: renderName,
    );
    return _virtualOnly ? injected : [...real, ...injected];
  }

  @override
  EndpointOverride? get endpointOverride => _override;

  @override
  CaptureSource get captureSource {
    if (!_virtual) {
      return _closed ? _noCapture : inner.captureSource;
    }
    // A virtual Session never reaches the real adapter's capture, even to
    // listen: without an injected microphone it reads nothing at all.
    return FacDebugEndpoints.isVirtual(_captureId) ? source : _noCapture;
  }

  static const CaptureSource _noCapture = _NoCaptureSource();

  @override
  Future<List<Endpoint>> enumerateEndpoints() async =>
      _overlay(_virtualOnly ? const [] : await inner.enumerateEndpoints());

  @override
  Future<void> beginCatalogObservation() async {
    final forwarded = !_virtualOnly;
    _observations.add(forwarded);
    if (forwarded) {
      await inner.beginCatalogObservation();
    }
  }

  @override
  Future<void> endCatalogObservation() async {
    if (_observations.isNotEmpty) {
      if (_observations.removeLast()) {
        await inner.endCatalogObservation();
      }
    } else if (!_virtualOnly) {
      // An end alone is harmless (the catalog contract), so it is forwarded.
      await inner.endCatalogObservation();
    }
  }

  @override
  Stream<List<Endpoint>> get endpointCatalog => replayEndpointCatalog(
    Stream<List<Endpoint>>.multi((listener) {
      // The real adapter is listened to only while virtual-only is off, so
      // a virtual-only run does not even enumerate the OS.
      StreamSubscription<List<Endpoint>>? real;
      void bind() {
        unawaited(real?.cancel());
        real = _virtualOnly
            ? null
            : inner.endpointCatalog.listen(
                (catalog) => listener.add(_overlay(catalog)),
                onError: listener.addError,
              );
      }

      bind();
      final changes = _overrideChanges.stream.listen((_) async {
        bind();
        try {
          listener.add(await enumerateEndpoints());
        } on Object catch (error, stack) {
          listener.addError(error, stack);
        }
      });
      listener.onCancel = () async {
        await real?.cancel();
        await changes.cancel();
      };
    }, isBroadcast: true),
    enumerateEndpoints,
  );

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async {
    _micGranted = false;
    if (_virtualOnly) {
      return MicrophonePermission.granted;
    }
    final permission = await inner.requestMicrophonePermission();
    _micGranted = permission == MicrophonePermission.granted;
    return permission;
  }

  @override
  Future<NativeGraphStart> startNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    final anyVirtual =
        FacDebugEndpoints.isVirtual(captureId) ||
        FacDebugEndpoints.isVirtual(renderId);
    // One start, one permission: the token is spent here whatever happens.
    final granted = _micGranted;
    _micGranted = false;
    if (!anyVirtual &&
        !_virtualOnly &&
        !_latchedClosed &&
        (captureId == null || granted)) {
      _virtual = false;
      final started = await inner.startNative(
        captureId: captureId,
        renderId: renderId,
        captureFormat: captureFormat,
        playbackFormat: playbackFormat,
        noiseCancelling: noiseCancelling,
      );
      if (started == NativeGraphStart.started) {
        _sessionLive = true;
      }
      return started;
    }
    final captureOk =
        captureId == null || FacDebugEndpoints.isVirtual(captureId);
    final renderOk = renderId == null || FacDebugEndpoints.isVirtual(renderId);
    if (!captureOk || !renderOk || (captureId == null && renderId == null)) {
      _log.warning('start refused: not entirely on the injected Endpoints');
      _virtual = false;
      return NativeGraphStart.unavailable;
    }
    _virtual = true;
    _sessionLive = true;
    // The latch the start began with only goes up: a virtual start never lowers
    // it, whatever the override says by now.
    _latchedClosed = _latchedClosed || _virtualOnly;
    _captureId = captureId;
    _renderId = renderId;
    _playbackFormat = playbackFormat;
    _log.info('virtual Session: no native graph is opened');
    return NativeGraphStart.started;
  }

  @override
  NativeFormatReport get lastNativeFormats =>
      _virtual ? const NativeFormatReport() : inner.lastNativeFormats;

  @override
  Future<void> stopNative() async {
    _latchedClosed = false;
    _sessionLive = false;
    if (_virtual) {
      _virtual = false;
      return;
    }
    await inner.stopNative();
  }

  @override
  Future<NativeGraphStart> resetNative({
    String? captureId,
    String? renderId,
    AudioFormat? captureFormat,
    AudioFormat? playbackFormat,
    bool noiseCancelling = true,
  }) async {
    if (_virtual) {
      return NativeGraphStart.started;
    }
    if (_closed) {
      return NativeGraphStart.unavailable;
    }
    return inner.resetNative(
      captureId: captureId,
      renderId: renderId,
      captureFormat: captureFormat,
      playbackFormat: playbackFormat,
      noiseCancelling: noiseCancelling,
    );
  }

  @override
  Future<void> pauseNative() async {
    if (!_virtual) {
      await inner.pauseNative();
    }
  }

  @override
  Future<void> resumeNative() async {
    if (!_virtual && !_closed) {
      await inner.resumeNative();
    }
  }

  @override
  Future<void> play(Uint8List bytes) async {
    if (!_virtual && _closed) {
      return;
    }
    if (_virtual || tapRealSessions) {
      tap.add(
        bytes,
        _virtual ? _playbackFormat : inner.lastNativeFormats.playback,
      );
    }
    if (_virtual) {
      return;
    }
    await inner.play(bytes);
  }

  @override
  Future<void> flushPlayback() async {
    if (!_virtual) {
      await inner.flushPlayback();
    }
  }

  @override
  Future<void> selectEndpoints({String? captureId, String? renderId}) async {
    final anyVirtual =
        FacDebugEndpoints.isVirtual(captureId) ||
        FacDebugEndpoints.isVirtual(renderId);
    if (_virtual) {
      final captureOk =
          captureId == null || FacDebugEndpoints.isVirtual(captureId);
      final renderOk =
          renderId == null || FacDebugEndpoints.isVirtual(renderId);
      if (captureOk && renderOk) {
        _captureId = captureId ?? _captureId;
        _renderId = renderId ?? _renderId;
      } else {
        _log.warning('select refused: a virtual Session opens no real device');
      }
      return;
    }
    if (anyVirtual) {
      _log.warning(
        'select refused: a running real graph cannot switch to an '
        'injected Endpoint',
      );
      return;
    }
    if (_closed) {
      _log.warning('select refused: virtual-only opens no real device');
      return;
    }
    await inner.selectEndpoints(captureId: captureId, renderId: renderId);
  }

  // The camera, the screen and the rest of the adapter, decided one member at
  // a time. A member that could OPEN a device does nothing under `_closed` and
  // answers with a value; one that CLOSES a device always reaches the adapter;
  // one that only reads state or listens to an event stream stays forwarded.
  @override
  Future<List<CameraEndpoint>> enumerateCameras() async =>
      _closed ? const [] : inner.enumerateCameras();

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog =>
      _closed ? Stream.value(const <CameraEndpoint>[]) : inner.cameraCatalog;

  @override
  Future<CameraPermission> requestCameraPermission() async {
    if (_closed) {
      _refuse();
      return CameraPermission.denied;
    }
    return inner.requestCameraPermission();
  }

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
    if (_closed) {
      _refuse();
      return NativeGraphStart.unavailable;
    }
    return inner.startCameraNative(
      cameraId: cameraId,
      videoFormat: videoFormat,
      enabled: enabled,
      muted: muted,
    );
  }

  // Attaching a consumer to a camera or screen path is OPENING: it is how a
  // Transport plugin starts sending the path. Detaching stays forwarded. While
  // closed no surface is published either, so nothing running on the adapter (a
  // Camera preview that started real) can reach a Session.
  @override
  Future<void> attachProductionVideoPathNative({required String token}) async {
    if (!_closed) {
      await inner.attachProductionVideoPathNative(token: token);
    }
  }

  @override
  Future<void> attachScreenProductionVideoPathNative({
    required String token,
  }) async {
    if (!_closed) {
      await inner.attachScreenProductionVideoPathNative(token: token);
    }
  }

  @override
  VideoSurface? get lastVideoSurface => _closed ? null : inner.lastVideoSurface;

  @override
  VideoSurface? get lastScreenSurface =>
      _closed ? null : inner.lastScreenSurface;

  @override
  Stream<VideoSurface?> get videoSurfaces =>
      inner.videoSurfaces.where((_) => !_closed);

  @override
  Stream<VideoSurface?> get screenSurfaces =>
      inner.screenSurfaces.where((_) => !_closed);

  @override
  Future<List<ScreenSource>> enumerateScreenSources() async =>
      _closed ? const [] : inner.enumerateScreenSources();

  @override
  Stream<List<ScreenSource>> get screenSourceCatalog => _closed
      ? Stream.value(const <ScreenSource>[])
      : inner.screenSourceCatalog;

  @override
  Future<ScreenPermission> requestScreenPermission() async {
    if (_closed) {
      _refuse();
      return ScreenPermission.denied;
    }
    return inner.requestScreenPermission();
  }

  @override
  Future<NativeGraphStart> beginScreenPickNative() async {
    if (_closed) {
      _refuse();
      return NativeGraphStart.unavailable;
    }
    return inner.beginScreenPickNative();
  }

  @override
  Future<NativeGraphStart> startScreenShareNative({
    required String sourceId,
    bool includeSystemAudio = false,
    bool cursor = true,
    bool motion = false,
  }) async {
    if (_closed) {
      _refuse();
      return NativeGraphStart.unavailable;
    }
    return inner.startScreenShareNative(
      sourceId: sourceId,
      includeSystemAudio: includeSystemAudio,
      cursor: cursor,
      motion: motion,
    );
  }

  @override
  Stream<Uint8List> get nativeCapture =>
      _closed ? const Stream.empty() : inner.nativeCapture;

  @override
  Future<void> openIsolationSettings() async {
    if (!_closed) {
      await inner.openIsolationSettings();
    }
  }

  @override
  Future<void> selectCameraNative(String cameraId) async {
    if (!_closed) {
      await inner.selectCameraNative(cameraId);
    }
  }

  /// Off closes the camera and always reaches the adapter; on opens it.
  @override
  Future<void> setCameraEnabledNative(bool enabled) async {
    if (!enabled || !_closed) {
      await inner.setCameraEnabledNative(enabled);
    }
  }

  /// Muting (black frames) always reaches the adapter; unmuting is opening.
  @override
  Future<void> setMuteVideoNative(bool muted) async {
    if (muted || !_closed) {
      await inner.setMuteVideoNative(muted);
    }
  }

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) async => _closed
      ? NativeProcessorResult.unavailable
      : inner.setVideoProcessorNative(processor);

  @override
  Future<StillFrame?> captureStillNative() async =>
      _closed ? null : inner.captureStillNative();

  @override
  Future<StillFrame?> captureScreenStillNative() async =>
      _closed ? null : inner.captureScreenStillNative();

  /// Clearing the Share frame closes; pointing it at a source opens.
  @override
  Future<void> indicateScreenSourceNative(String? sourceId) async {
    if (sourceId == null || !_closed) {
      await inner.indicateScreenSourceNative(sourceId);
    }
  }

  @override
  VideoSurface? screenPreviewNative(String sourceId) =>
      _closed ? null : inner.screenPreviewNative(sourceId);

  /// Off closes the system-audio capture; on opens it.
  @override
  Future<bool> setIncludeSystemAudioNative(bool enabled) async =>
      !enabled || !_closed ? inner.setIncludeSystemAudioNative(enabled) : false;

  @override
  Future<void> setScreenMotionNative(bool motion) async {
    if (!_closed) {
      await inner.setScreenMotionNative(motion);
    }
  }

  @override
  Future<void> setScreenCursorNative(bool cursor) async {
    if (!_closed) {
      await inner.setScreenCursorNative(cursor);
    }
  }

  @override
  Stream<OsRouteChange> get osRouteChanges =>
      inner.osRouteChanges.where((_) => !_virtual);

  @override
  PairingSnapshot get lastObservedRoute => _virtual
      ? PairingSnapshot(captureId: _captureId, renderId: _renderId)
      : inner.lastObservedRoute;

  /// Closes the streams this decorator owns. The inner adapter is the host's.
  Future<void> dispose() => _overrideChanges.close();
}

final class _NoCaptureSource implements CaptureSource {
  const _NoCaptureSource();

  @override
  bool get framesAreNative => false;

  @override
  Stream<Uint8List> frames(AudioFormat edge) => const Stream.empty();
}
