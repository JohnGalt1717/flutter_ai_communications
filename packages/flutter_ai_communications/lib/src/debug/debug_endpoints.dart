import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// The two virtual Endpoints the Debug harness adds to the Endpoint catalog
/// (ADR-0035): an injected microphone and a silent output.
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

  /// Whether [id] names one of the two.
  static bool isVirtual(String? id) => id == captureId || id == renderId;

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
