import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// An Endpoint pick imposed on a Session start before the saved ranking
/// (ADR-0035).
///
/// The Communications manager asks the platform adapter's override, if it has
/// one, once per `start()`. A pick becomes an Explicit selection for that
/// Session. A refusal fails the start with a value; the saved ranking is never
/// a fallback, so a run that asked for one device never opens another.
abstract interface class EndpointOverride {
  /// The pick for a Session that needs capture ([requireCapture]) and render
  /// ([requireRender]) out of [catalog].
  EndpointPick pick(
    List<Endpoint> catalog, {
    required bool requireCapture,
    required bool requireRender,
  });
}

/// The result of one [EndpointOverride.pick].
final class EndpointPick {
  /// Picks these Endpoint ids. A null id leaves that side to the saved ranking.
  const EndpointPick({this.captureId, this.renderId}) : refused = false;

  /// Refuses the start: nothing in the catalog satisfies the override.
  const EndpointPick.refused()
    : captureId = null,
      renderId = null,
      refused = true;

  /// Capture Endpoint id, or null.
  final String? captureId;

  /// Render Endpoint id, or null.
  final String? renderId;

  /// Whether the start must fail instead of using any other Endpoint.
  final bool refused;
}
