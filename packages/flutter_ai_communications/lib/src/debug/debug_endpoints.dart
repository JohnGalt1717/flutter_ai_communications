import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// The virtual devices the Debug harness adds to the catalogs (ADR-0035): an
/// injected microphone and a silent output in the Endpoint catalog, an injected
/// camera in the Camera catalog and an injected screen in the Screen source
/// catalog.
///
/// The ids are stable, so a saved Endpoint preference that lists them keeps
/// working across runs. They are one Pair. The library holds no display text
/// (ADR-0005): a name is whatever the host passes in the harness options, and
/// defaults to the id.
abstract final class FacDebugEndpoints {
  /// The injected microphone, a capture Endpoint.
  static const captureId = 'fac-debug-injected-in';

  /// The silent output, a render Endpoint. Played bytes go to the Playback tap.
  static const renderId = 'fac-debug-injected-out';

  /// Pair identity linking the two.
  static const pairId = 'fac-debug-injected';

  /// The injected camera, a Camera Endpoint (ADR-0035).
  static const cameraId = 'fac-debug-injected-camera';

  /// The injected screen, a Screen source (ADR-0035).
  static const screenId = 'fac-debug-injected-screen';

  /// Whether [id] names one of the two audio Endpoints.
  static bool isVirtual(String? id) => id == captureId || id == renderId;

  /// Whether [id] is the injected camera.
  static bool isVirtualCamera(String? id) => id == cameraId;

  /// Whether [id] is the injected screen.
  static bool isVirtualScreen(String? id) => id == screenId;

  /// The injected camera, named [name] (its id when null), advertising
  /// [mode] as its one native mode.
  static CameraEndpoint camera({String? name, required VideoFormat mode}) =>
      CameraEndpoint(
        id: cameraId,
        name: name ?? cameraId,
        facing: CameraFacing.external,
        modes: [mode],
      );

  /// The injected screen, named [name] (its id when null). It is a display of
  /// [mode]'s size. It has no Screen pick thumb: nothing is captured to draw
  /// one.
  static ScreenSource screen({String? name, required VideoFormat mode}) =>
      ScreenSource(
        id: screenId,
        name: name ?? screenId,
        kind: ScreenSourceKind.display,
        x: 0,
        y: 0,
        width: mode.width,
        height: mode.height,
      );

  /// The two Endpoints, named [captureName] and [renderName].
  static List<Endpoint> catalog({String? captureName, String? renderName}) => [
    Endpoint(
      id: captureId,
      name: captureName ?? captureId,
      routeClass: RouteClass.wired,
      isCapture: true,
      pairId: pairId,
    ),
    Endpoint(
      id: renderId,
      name: renderName ?? renderId,
      routeClass: RouteClass.wired,
      isCapture: false,
      pairId: pairId,
    ),
  ];
}
