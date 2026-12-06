import 'package:flutter/services.dart' show PlatformException;

/// Runs a native route change and reports any failure the way the
/// method-channel adapters do: a [PlatformException] with code `route_failed`.
///
/// The Session treats an `Exception` from `selectEndpoints` as an expected
/// route failure and lets an `Error` propagate as a bug. A browser failure is
/// neither: `DOMException` and `JSError` reach Dart as plain objects, so
/// without this translation they would be neither retried nor reported.
Future<void> asRouteFailure(Future<void> Function() route) async {
  try {
    await route();
  } on PlatformException {
    rethrow;
  } on Object catch (error) {
    throw PlatformException(
      code: 'route_failed',
      message: 'selectEndpoints failed',
      details: '$error',
    );
  }
}
