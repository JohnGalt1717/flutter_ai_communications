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
/// Any other Session reaches the real adapter unchanged, with the tap beside
/// it. Fails closed: a start that mixes an injected Endpoint with a real one,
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
  }) : _override = initialOverride;

  static final Logger _log = Logger('fac.debug');

  /// The injected microphone's frames.
  final InjectedCaptureSource source;

  /// The record of played bytes.
  final PlaybackTap tap;

  /// Display name of the injected microphone, or null for its id.
  final String? captureName;

  /// Display name of the silent output, or null for its id.
  final String? renderName;

  final StreamController<void> _overrideChanges =
      StreamController<void>.broadcast();
  FacEndpointOverride? _override;
  var _virtual = false;
  String? _captureId;
  String? _renderId;
  AudioFormat? _playbackFormat;

  /// The Endpoint override in force, or null.
  FacEndpointOverride? get currentOverride => _override;

  /// Replaces the Endpoint override for the Sessions started after this call
  /// and pushes the catalog it implies. Null removes it.
  void setOverride(FacEndpointOverride? value) {
    _override = value;
    _overrideChanges.add(null);
  }

  /// Whether the running Session is on the injected Endpoints, with no native
  /// graph.
  bool get isVirtualSession => _virtual;

  bool get _virtualOnly => _override?.virtualOnly ?? false;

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
      return inner.captureSource;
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
    if (!_virtualOnly) {
      await inner.beginCatalogObservation();
    }
  }

  @override
  Future<void> endCatalogObservation() async {
    if (!_virtualOnly) {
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
  Future<MicrophonePermission> requestMicrophonePermission() async =>
      _virtualOnly
      ? MicrophonePermission.granted
      : inner.requestMicrophonePermission();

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
    if (!anyVirtual && !_virtualOnly) {
      _virtual = false;
      return inner.startNative(
        captureId: captureId,
        renderId: renderId,
        captureFormat: captureFormat,
        playbackFormat: playbackFormat,
        noiseCancelling: noiseCancelling,
      );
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
    if (!_virtual) {
      await inner.resumeNative();
    }
  }

  @override
  Future<void> play(Uint8List bytes) async {
    tap.add(
      bytes,
      _virtual ? _playbackFormat : inner.lastNativeFormats.playback,
    );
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
    await inner.selectEndpoints(captureId: captureId, renderId: renderId);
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
