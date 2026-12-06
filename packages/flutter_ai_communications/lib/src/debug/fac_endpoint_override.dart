import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'debug_endpoints.dart';

/// The Debug harness's Endpoint override (ADR-0035): which capture and render
/// Endpoint every Session starts on, taken before the saved ranking.
///
/// [capture] and [render] name an Endpoint by id, or failing that by exact
/// name (the first listed wins). A side left null is the saved ranking's,
/// except under [virtualOnly].
///
/// [injectedCamera] and [injectedScreen] select the injected camera or screen
/// as the only one, for a Session that is otherwise real (a real microphone, a
/// real camera that is not asked for): nothing real is captured on that side.
///
/// [virtualOnly] fails closed: only the two injected Endpoints exist for the
/// Session, so nothing real is opened. The real catalog is hidden, the saved
/// ranking cannot reach it, and a start that cannot be met by the injected
/// Endpoints is refused, not run on a real device. The camera and the screen
/// are shut too: no catalog, no permission, no graph. The override a start
/// began with is the one it keeps, and an adapter that skipped the OS
/// microphone permission for it refuses every real start until that start ends.
final class FacEndpointOverride implements EndpointOverride {
  /// An override naming [capture] and/or [render].
  const FacEndpointOverride({
    this.capture,
    this.render,
    this.virtualOnly = false,
    this.injectedCamera = false,
    this.injectedScreen = false,
  });

  /// The injected microphone and silent output, and nothing real.
  const FacEndpointOverride.virtualOnly()
    : capture = null,
      render = null,
      virtualOnly = true,
      injectedCamera = false,
      injectedScreen = false;

  /// Capture Endpoint id or exact name, or null.
  final String? capture;

  /// Render Endpoint id or exact name, or null.
  final String? render;

  /// Whether nothing but the injected Endpoints may be opened.
  final bool virtualOnly;

  /// Whether the injected camera is the only camera: the Camera catalog lists
  /// it alone and no real camera is asked for, started or picked, with or
  /// without [virtualOnly]. Audio is untouched.
  final bool injectedCamera;

  /// Whether the injected screen is the only screen source: the Screen source
  /// catalog lists it alone, and Screen pick, a screen preview, a still and a
  /// share ask the OS for nothing and capture no display, with or without
  /// [virtualOnly]. Audio is untouched.
  final bool injectedScreen;

  @override
  EndpointPick pick(
    List<Endpoint> catalog, {
    required bool requireCapture,
    required bool requireRender,
  }) {
    String? captureId;
    String? renderId;
    if (requireCapture) {
      captureId = _find(catalog, capture, true, FacDebugEndpoints.captureId);
      if (captureId == null && (capture != null || virtualOnly)) {
        return const EndpointPick.refused();
      }
    }
    if (requireRender) {
      renderId = _find(catalog, render, false, FacDebugEndpoints.renderId);
      if (renderId == null && (render != null || virtualOnly)) {
        return const EndpointPick.refused();
      }
    }
    return EndpointPick(captureId: captureId, renderId: renderId);
  }

  String? _find(
    List<Endpoint> catalog,
    String? wanted,
    bool isCapture,
    String virtualDefault,
  ) {
    final side = [
      for (final e in catalog)
        if (e.isCapture == isCapture &&
            (!virtualOnly || FacDebugEndpoints.isVirtual(e.id)))
          e,
    ];
    final ref = wanted ?? (virtualOnly ? virtualDefault : null);
    if (ref == null) {
      return null;
    }
    for (final e in side) {
      if (e.id == ref) {
        return e.id;
      }
    }
    for (final e in side) {
      if (e.name == ref) {
        return e.id;
      }
    }
    return null;
  }
}
