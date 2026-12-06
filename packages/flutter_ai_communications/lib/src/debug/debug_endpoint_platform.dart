import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

import 'debug_endpoints.dart';
import 'fac_endpoint_override.dart';
import 'forwarding_platform.dart';
import 'injected_capture_source.dart';
import 'injected_video_source.dart';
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
/// The injected camera and the injected screen are two more virtual devices, in
/// the Camera catalog and the Screen source catalog. A camera or screen start
/// that names one starts the adapter's injected video path
/// ([FlutterAiCommunicationsPlatform.startInjectedVideoNative]): no camera is
/// opened, no display captured, no OS permission asked and no Share frame
/// drawn, and the frames come from an [InjectedVideoSource] through the same
/// native Production video path a device feeds.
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
    InjectedVideoSource? cameraSource,
    InjectedVideoSource? screenSource,
    this.cameraName,
    this.screenName,
    this.cameraFormat = const VideoFormat(
      width: 640,
      height: 360,
      frameRate: 10,
    ),
    this.screenFormat = const VideoFormat(
      width: 960,
      height: 540,
      frameRate: 5,
    ),
  }) : _override = initialOverride,
       cameraSource =
           cameraSource ?? InjectedVideoSource(kind: InjectedVideoKind.camera),
       screenSource =
           screenSource ?? InjectedVideoSource(kind: InjectedVideoKind.screen);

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

  /// The injected camera's frames.
  final InjectedVideoSource cameraSource;

  /// The injected screen's frames.
  final InjectedVideoSource screenSource;

  /// Display name of the injected camera, or null for its id.
  final String? cameraName;

  /// Display name of the injected screen, or null for its id.
  final String? screenName;

  /// The one native mode the injected camera advertises and runs at.
  final VideoFormat cameraFormat;

  /// Size and rate of the injected screen path.
  final VideoFormat screenFormat;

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

  /// Whether the camera graph on the adapter is the injected one: it was
  /// started by this decorator through the injected video seam and no device
  /// start has replaced it. While it is, calls on the camera path (enable,
  /// mute, processor, still, sinks, surfaces) reach a graph that has no device
  /// behind it, so they are open even when the Session started closed.
  var _injectedCamera = false;

  /// Bumped by every camera start, select, stop and drop, so an injected start
  /// whose answer arrives after one of those does not raise [_injectedCamera]:
  /// the graph it started was replaced or stopped meanwhile, and a flag left up
  /// would open the closed-Session calls onto a real camera.
  var _cameraGeneration = 0;

  /// The same for the screen-send graph.
  var _injectedScreen = false;

  /// The same for the screen-send graph.
  var _screenGeneration = 0;

  /// What the last camera start asked for, so a pick of the injected camera
  /// restarts the path the way the Session left it.
  var _cameraEnabled = true;
  var _cameraMuted = false;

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
    if (!_overrideChanges.isClosed) {
      _overrideChanges.add(null);
    }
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

  /// Whether the camera is closed to devices: [_closed], or the Endpoint
  /// override selects the injected camera ([FacEndpointOverride.injectedCamera]).
  /// Evaluated now, and only ever narrower than [_closed] allows, so it needs no
  /// latch.
  bool get _cameraClosed => _closed || (_override?.injectedCamera ?? false);

  /// The same for the screen ([FacEndpointOverride.injectedScreen]).
  bool get _screenClosed => _closed || (_override?.injectedScreen ?? false);

  /// Records a refused camera or screen ask as the Session's when the whole
  /// adapter is closed. A device closed by the override alone is not a Session
  /// decision and latches nothing.
  void _refuseDevice() {
    if (_closed) {
      _refuse();
    }
  }

  /// Whether a call on the camera path is open: nothing is closed, or the
  /// graph is the injected one (no device can open behind it).
  bool get _cameraOpen => !_cameraClosed || _injectedCamera;

  /// The same for the screen-send path.
  bool get _screenOpen => !_screenClosed || _injectedScreen;

  bool get _cameraSupported => supportsInjectedVideo(InjectedVideoKind.camera);

  bool get _screenSupported => supportsInjectedVideo(InjectedVideoKind.screen);

  /// Whether the adapter behind this decorator can run an injected [kind] path.
  bool supportsInjectedVideo(InjectedVideoKind kind) =>
      inner.injectedVideoKinds.contains(kind);

  List<CameraEndpoint> _overlayCameras(List<CameraEndpoint> real) {
    final injected = _cameraSupported
        ? [FacDebugEndpoints.camera(name: cameraName, mode: cameraFormat)]
        : const <CameraEndpoint>[];
    return _cameraClosed ? injected : [...real, ...injected];
  }

  List<ScreenSource> _overlayScreens(List<ScreenSource> real) {
    final injected = _screenSupported
        ? [FacDebugEndpoints.screen(name: screenName, mode: screenFormat)]
        : const <ScreenSource>[];
    return _screenClosed ? injected : [...real, ...injected];
  }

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
      final changes = _overrideChanges.stream.listen(
        (_) async {
          bind();
          try {
            final catalog = await enumerateEndpoints();
            if (!listener.isClosed) {
              listener.add(catalog);
            }
          } on Object catch (error, stack) {
            if (!listener.isClosed) {
              listener.addError(error, stack);
            }
          }
        },
        // [dispose]: stop forwarding the real catalog and end the stream.
        onDone: () {
          unawaited(real?.cancel());
          real = null;
          unawaited(listener.close());
        },
      );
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
  // The injected camera and screen are the exception that opens nothing: a
  // start that names one runs the adapter's injected video path, and while that
  // path is the live graph its calls reach a graph with no device behind it.
  @override
  Future<List<CameraEndpoint>> enumerateCameras() async => _overlayCameras(
    _cameraClosed ? const [] : await inner.enumerateCameras(),
  );

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog => _deviceCatalog(
    closed: () => _cameraClosed,
    real: () => inner.cameraCatalog,
    overlay: _overlayCameras,
    snapshot: enumerateCameras,
  );

  /// A camera or screen catalog that follows the override: while that side is
  /// closed it lists the injected device alone and never listens to the
  /// adapter; when the override changes it rebinds, as [endpointCatalog] does,
  /// and pushes the catalog the new state implies.
  Stream<List<T>> _deviceCatalog<T>({
    required bool Function() closed,
    required Stream<List<T>> Function() real,
    required List<T> Function(List<T>) overlay,
    required Future<List<T>> Function() snapshot,
  }) => Stream<List<T>>.multi((listener) {
    StreamSubscription<List<T>>? subscription;
    void bind() {
      unawaited(subscription?.cancel());
      subscription = closed()
          ? null
          : real().listen(
              (catalog) => listener.add(overlay(catalog)),
              onError: listener.addError,
            );
    }

    bind();
    if (closed()) {
      listener.add(overlay(const []));
    }
    final changes = _overrideChanges.stream.listen(
      (_) async {
        bind();
        try {
          final catalog = closed() ? overlay(const []) : await snapshot();
          if (!listener.isClosed) {
            listener.add(catalog);
          }
        } on Object catch (error, stack) {
          if (!listener.isClosed) {
            listener.addError(error, stack);
          }
        }
      },
      // [dispose]: stop forwarding the real catalog and end the stream.
      onDone: () {
        unawaited(subscription?.cancel());
        subscription = null;
        unawaited(listener.close());
      },
    );
    listener.onCancel = () async {
      await subscription?.cancel();
      await changes.cancel();
    };
  }, isBroadcast: true);

  @override
  Future<CameraPermission> requestCameraPermission() async {
    if (_cameraClosed) {
      _refuseDevice();
      // The injected camera needs no permission: nothing is opened.
      return _cameraSupported
          ? CameraPermission.granted
          : CameraPermission.denied;
    }
    return inner.requestCameraPermission();
  }

  /// A start of the injected camera, chosen by id or because the saved Camera
  /// preference resolves to it, asks the OS for nothing and probes no device,
  /// with or without the override: nothing is opened.
  ///
  /// With no id, the choice is what the Session will make next:
  /// [CameraPreference.resolve] over the catalog, which skips an enabled entry
  /// the catalog does not list. The injected camera need not be the first
  /// enabled entry (`[unplugged-cam, injected]` resolves to it), so the
  /// preference is resolved when it holds an enabled injected entry at all.
  @override
  Future<CameraPermission> requestCameraPermissionFor({
    String? cameraId,
    CameraPreference preference = const CameraPreference(),
  }) async {
    final injected = FacDebugEndpoints.isVirtualCamera(
      cameraId ?? await _preferredInjectedCameraId(preference),
    );
    if (injected && _cameraSupported) {
      return CameraPermission.granted;
    }
    if (FacDebugEndpoints.isVirtualCamera(cameraId)) {
      // Named, but the adapter has no injected path: nothing to ask for.
      _refuseDevice();
      return CameraPermission.denied;
    }
    if (_cameraClosed) {
      return requestCameraPermission();
    }
    return inner.requestCameraPermissionFor(
      cameraId: cameraId,
      preference: preference,
    );
  }

  /// The id the Camera preference resolves to when it holds an enabled injected
  /// entry, else null (nothing for the decorator to answer). Resolved against
  /// the catalog the Session sees: under the camera override that is the
  /// injected camera alone, so no real device is listed.
  Future<String?> _preferredInjectedCameraId(
    CameraPreference preference,
  ) async {
    final holdsInjected = preference.entries.any(
      (entry) => entry.enabled && FacDebugEndpoints.isVirtualCamera(entry.id),
    );
    if (!holdsInjected || !_cameraSupported) {
      return null;
    }
    final cameras = await enumerateCameras();
    return (preference.resolve(cameras) ?? cameras.firstOrNull)?.id;
  }

  @override
  Future<NativeGraphStart> startCameraNative({
    String? cameraId,
    VideoFormat? videoFormat,
    bool enabled = true,
    bool muted = false,
  }) async {
    if (FacDebugEndpoints.isVirtualCamera(cameraId)) {
      return _startInjectedCamera(enabled: enabled, muted: muted);
    }
    if (_cameraClosed) {
      _refuseDevice();
      return NativeGraphStart.unavailable;
    }
    // A device start replaces the graph, the injected one included.
    _dropInjectedCamera();
    _cameraEnabled = enabled;
    _cameraMuted = muted;
    final generation = _cameraGeneration;
    try {
      return await inner.startCameraNative(
        cameraId: cameraId,
        videoFormat: videoFormat,
        enabled: enabled,
        muted: muted,
      );
    } finally {
      // Also when the inner start throws: an injected start may have raised
      // the flag while it was in flight, and which graph the adapter is on is
      // unknown then.
      _failClosedIfRaced(generation);
    }
  }

  /// A device start was in flight while an injected one began: which graph the
  /// adapter ended on is not known, so the injected flag stays down. Closed is
  /// the safe side.
  void _failClosedIfRaced(int cameraGeneration) {
    if (cameraGeneration != _cameraGeneration) {
      _log.warning('device camera start raced an injected one: fail closed');
      _dropInjectedCamera();
    }
  }

  Future<NativeGraphStart> _startInjectedCamera({
    required bool enabled,
    required bool muted,
  }) async {
    _dropInjectedCamera();
    if (!_cameraSupported) {
      _log.warning('injected camera refused: the adapter has no injected path');
      _refuseDevice();
      return NativeGraphStart.unavailable;
    }
    final generation = _cameraGeneration;
    final started = await inner.startInjectedVideoNative(
      InjectedVideoKind.camera,
      format: cameraFormat,
      enabled: enabled,
      muted: muted,
    );
    if (generation != _cameraGeneration) {
      // Another start, a pick or a stop came in while this one was in flight:
      // that one owns the graph now. Raise no flag and start no clock.
      _log.warning('injected camera start superseded');
      return NativeGraphStart.unavailable;
    }
    if (started != NativeGraphStart.started) {
      return started;
    }
    _injectedCamera = true;
    _cameraEnabled = enabled;
    _cameraMuted = muted;
    _syncCameraClock();
    _log.info('injected camera started: no camera is opened');
    return started;
  }

  void _dropInjectedCamera() {
    _cameraGeneration++;
    cameraSource.stop();
    _injectedCamera = false;
  }

  void _syncCameraClock() {
    if (_injectedCamera && _cameraEnabled) {
      if (!cameraSource.isActive) {
        cameraSource.start(
          cameraFormat,
          (rgba, width, height) => inner.pushInjectedVideoFrameNative(
            InjectedVideoKind.camera,
            rgba: rgba,
            width: width,
            height: height,
          ),
        );
      }
    } else {
      cameraSource.stop();
    }
  }

  /// Closing: always reaches the adapter.
  @override
  Future<void> stopCameraNative() async {
    _dropInjectedCamera();
    await inner.stopCameraNative();
  }

  // Attaching a consumer to a camera or screen path is OPENING: it is how a
  // Transport plugin starts sending the path. Detaching stays forwarded. While
  // closed no surface is published either, so nothing running on the adapter (a
  // Camera preview that started real) can reach a Session. The injected path is
  // the one thing a closed Session may attach to: it has no device behind it.
  @override
  Future<void> attachProductionVideoPathNative({required String token}) async {
    if (_cameraOpen) {
      await inner.attachProductionVideoPathNative(token: token);
    }
  }

  @override
  Future<void> attachScreenProductionVideoPathNative({
    required String token,
  }) async {
    if (_screenOpen) {
      await inner.attachScreenProductionVideoPathNative(token: token);
    }
  }

  @override
  VideoSurface? get lastVideoSurface =>
      _cameraOpen ? inner.lastVideoSurface : null;

  @override
  VideoSurface? get lastScreenSurface =>
      _screenOpen ? inner.lastScreenSurface : null;

  @override
  Stream<VideoSurface?> get videoSurfaces =>
      inner.videoSurfaces.where((_) => _cameraOpen);

  @override
  Stream<VideoSurface?> get screenSurfaces =>
      inner.screenSurfaces.where((_) => _screenOpen);

  @override
  Future<List<ScreenSource>> enumerateScreenSources() async => _overlayScreens(
    _screenClosed ? const [] : await inner.enumerateScreenSources(),
  );

  @override
  Stream<List<ScreenSource>> get screenSourceCatalog => _deviceCatalog(
    closed: () => _screenClosed,
    real: () => inner.screenSourceCatalog,
    overlay: _overlayScreens,
    snapshot: enumerateScreenSources,
  );

  @override
  Future<ScreenPermission> requestScreenPermission() async {
    if (_screenClosed) {
      _refuseDevice();
      // Only the injected screen is left to pick from, and it needs none.
      return _screenSupported
          ? ScreenPermission.granted
          : ScreenPermission.denied;
    }
    return inner.requestScreenPermission();
  }

  /// A start of the injected screen asks the OS for nothing, whatever the
  /// override says: no sheet, no recording permission.
  @override
  Future<ScreenPermission> requestScreenPermissionFor(String sourceId) async {
    if (FacDebugEndpoints.isVirtualScreen(sourceId)) {
      return _screenSupported
          ? ScreenPermission.granted
          : ScreenPermission.denied;
    }
    if (_screenClosed) {
      _refuseDevice();
      return ScreenPermission.denied;
    }
    return inner.requestScreenPermissionFor(sourceId);
  }

  /// Under virtual-only the pick has only the injected screen, so it opens no
  /// OS picker and captures no thumb.
  @override
  Future<NativeGraphStart> beginScreenPickNative() async {
    if (_screenClosed) {
      _refuseDevice();
      return _screenSupported
          ? NativeGraphStart.started
          : NativeGraphStart.unavailable;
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
    if (FacDebugEndpoints.isVirtualScreen(sourceId)) {
      return _startInjectedScreen();
    }
    if (_screenClosed) {
      _refuseDevice();
      return NativeGraphStart.unavailable;
    }
    // A device start replaces the graph, the injected one included.
    _dropInjectedScreen();
    final generation = _screenGeneration;
    try {
      return await inner.startScreenShareNative(
        sourceId: sourceId,
        includeSystemAudio: includeSystemAudio,
        cursor: cursor,
        motion: motion,
      );
    } finally {
      _failClosedScreenIfRaced(generation);
    }
  }

  /// The screen's [_failClosedIfRaced]: an injected start began while the
  /// device start was in flight, and the device start may have thrown.
  void _failClosedScreenIfRaced(int screenGeneration) {
    if (screenGeneration != _screenGeneration) {
      _log.warning('device screen start raced an injected one: fail closed');
      _dropInjectedScreen();
    }
  }

  Future<NativeGraphStart> _startInjectedScreen() async {
    _dropInjectedScreen();
    if (!_screenSupported) {
      _log.warning('injected screen refused: the adapter has no injected path');
      _refuseDevice();
      return NativeGraphStart.unavailable;
    }
    final generation = _screenGeneration;
    final started = await inner.startInjectedVideoNative(
      InjectedVideoKind.screen,
      format: screenFormat,
    );
    if (generation != _screenGeneration) {
      _log.warning('injected screen start superseded');
      return NativeGraphStart.unavailable;
    }
    if (started != NativeGraphStart.started) {
      return started;
    }
    _injectedScreen = true;
    screenSource.start(
      screenFormat,
      (rgba, width, height) => inner.pushInjectedVideoFrameNative(
        InjectedVideoKind.screen,
        rgba: rgba,
        width: width,
        height: height,
      ),
    );
    _log.info('injected screen started: no display is captured');
    return started;
  }

  void _dropInjectedScreen() {
    _screenGeneration++;
    screenSource.stop();
    _injectedScreen = false;
  }

  /// Closing: always reaches the adapter.
  @override
  Future<void> stopScreenShareNative() async {
    _dropInjectedScreen();
    await inner.stopScreenShareNative();
  }

  /// The decorator is the only caller of the injected seam, on [inner]. A
  /// caller that reaches it through the decorator gets nothing.
  @override
  Future<NativeGraphStart> startInjectedVideoNative(
    InjectedVideoKind kind, {
    required VideoFormat format,
    bool enabled = true,
    bool muted = false,
  }) async => NativeGraphStart.unavailable;

  @override
  Future<bool> pushInjectedVideoFrameNative(
    InjectedVideoKind kind, {
    required Uint8List rgba,
    required int width,
    required int height,
  }) async => false;

  @override
  Stream<Uint8List> get nativeCapture =>
      _closed ? const Stream.empty() : inner.nativeCapture;

  @override
  Future<void> openIsolationSettings() async {
    if (!_closed) {
      await inner.openIsolationSettings();
    }
  }

  /// Picking the injected camera starts the injected path; any other pick is a
  /// device and is closed under virtual-only.
  @override
  Future<void> selectCameraNative(String cameraId) async {
    if (FacDebugEndpoints.isVirtualCamera(cameraId)) {
      if (!_injectedCamera) {
        await _startInjectedCamera(
          enabled: _cameraEnabled,
          muted: _cameraMuted,
        );
      }
      return;
    }
    if (!_cameraClosed) {
      // The device pick replaces the injected graph.
      _dropInjectedCamera();
      final generation = _cameraGeneration;
      try {
        await inner.selectCameraNative(cameraId);
      } finally {
        _failClosedIfRaced(generation);
      }
    }
  }

  /// Off closes the camera and always reaches the adapter; on opens it, unless
  /// the graph is the injected one, which has no camera to open.
  @override
  Future<void> setCameraEnabledNative(bool enabled) async {
    if (!enabled) {
      _cameraEnabled = false;
      _syncCameraClock();
      await inner.setCameraEnabledNative(false);
    } else if (_cameraOpen) {
      await inner.setCameraEnabledNative(true);
      _cameraEnabled = true;
      _syncCameraClock();
    }
  }

  /// Muting (black frames) always reaches the adapter; unmuting is opening.
  @override
  Future<void> setMuteVideoNative(bool muted) async {
    if (muted || _cameraOpen) {
      await inner.setMuteVideoNative(muted);
      _cameraMuted = muted;
    }
  }

  @override
  Future<NativeProcessorResult> setVideoProcessorNative(
    VideoProcessor processor,
  ) async => _cameraOpen
      ? inner.setVideoProcessorNative(processor)
      : NativeProcessorResult.unavailable;

  @override
  Future<StillFrame?> captureStillNative() async =>
      _cameraOpen ? inner.captureStillNative() : null;

  @override
  Future<StillFrame?> captureScreenStillNative() async =>
      _screenOpen ? inner.captureScreenStillNative() : null;

  /// Clearing the Share frame closes. Pointing it at a real source opens. The
  /// injected screen has no display to draw a frame around, so it never
  /// reaches the adapter.
  @override
  Future<void> indicateScreenSourceNative(String? sourceId) async {
    if (sourceId == null) {
      await inner.indicateScreenSourceNative(null);
    } else if (!FacDebugEndpoints.isVirtualScreen(sourceId) && !_screenClosed) {
      await inner.indicateScreenSourceNative(sourceId);
    }
  }

  /// The injected screen has no thumb: nothing is captured to draw one.
  @override
  VideoSurface? screenPreviewNative(String sourceId) =>
      _screenClosed || FacDebugEndpoints.isVirtualScreen(sourceId)
      ? null
      : inner.screenPreviewNative(sourceId);

  /// Off closes the system-audio capture; on opens it. The injected screen has
  /// no system audio, and a device capture must never open behind it.
  @override
  Future<bool> setIncludeSystemAudioNative(bool enabled) async =>
      !enabled || (!_screenClosed && !_injectedScreen)
      ? inner.setIncludeSystemAudioNative(enabled)
      : false;

  @override
  Future<void> setScreenMotionNative(bool motion) async {
    if (!_screenClosed && !_injectedScreen) {
      await inner.setScreenMotionNative(motion);
    }
  }

  @override
  Future<void> setScreenCursorNative(bool cursor) async {
    if (!_screenClosed && !_injectedScreen) {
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
  ///
  /// A catalog stream (Endpoint, camera, screen) obtained from this decorator
  /// is cancelled from the real adapter and completes, so a subscriber that
  /// outlives the decorator (an uninstall with a live listener) no longer
  /// receives the real catalog through it.
  Future<void> dispose() {
    cameraSource.stop();
    screenSource.stop();
    return _overrideChanges.close();
  }
}

final class _NoCaptureSource implements CaptureSource {
  const _NoCaptureSource();

  @override
  bool get framesAreNative => false;

  @override
  Stream<Uint8List> frames(AudioFormat edge) => const Stream.empty();
}
