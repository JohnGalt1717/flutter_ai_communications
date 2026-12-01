import 'dart:async';

import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// Wraps an adapter's pushed Endpoint catalog [changes] so every new
/// subscriber gets the [current] catalog first, then every change (ADR-0034).
///
/// The result is a broadcast stream. Each listener subscribes to [changes]
/// before it asks for [current], so no push between the two is lost. A push
/// that reaches a listener before the snapshot completes is newer than the
/// snapshot and replaces it. A failed [current] is an error event on that
/// listener's stream, and later changes still arrive.
Stream<List<Endpoint>> replayEndpointCatalog(
  Stream<List<Endpoint>> changes,
  Future<List<Endpoint>> Function() current,
) {
  return Stream<List<Endpoint>>.multi((listener) {
    var delivered = false;
    final subscription = changes.listen((catalog) {
      delivered = true;
      listener.add(catalog);
    }, onDone: listener.close);
    listener.onCancel = subscription.cancel;
    current().then(
      (snapshot) {
        if (!delivered && !listener.isClosed) {
          delivered = true;
          listener.add(List<Endpoint>.of(snapshot));
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!listener.isClosed) {
          listener.addError(error, stack);
        }
      },
    );
  }, isBroadcast: true);
}
