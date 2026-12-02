import 'dart:async';

import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// Wraps an adapter's pushed Endpoint catalog [changes] so every new
/// subscriber gets the [current] catalog first, then every change (ADR-0034).
///
/// The result is a broadcast stream. Each listener subscribes to [changes]
/// before it asks for [current], so no push between the two is lost.
///
/// - A push that reaches a listener before the snapshot completes is newer
///   than the snapshot and replaces it.
/// - A failed [current] is an error event on that listener's stream, and later
///   changes still arrive. If a push was already delivered, the push supersedes
///   the failed snapshot: the listener holds a current catalog and the failure
///   adds nothing, so no error is raised for it.
/// - An error on [changes] (an adapter's re-read after an OS event failed) is
///   an error event on every listener's stream, and later changes still
///   arrive.
/// - If [changes] closes before the snapshot completes, the snapshot is still
///   delivered and then the stream closes.
Stream<List<Endpoint>> replayEndpointCatalog(
  Stream<List<Endpoint>> changes,
  Future<List<Endpoint>> Function() current,
) {
  return Stream<List<Endpoint>>.multi((listener) {
    var delivered = false;
    var snapshotPending = true;
    var changesDone = false;

    void closeWhenFinished() {
      if (changesDone && !snapshotPending && !listener.isClosed) {
        listener.close();
      }
    }

    final subscription = changes.listen(
      (catalog) {
        delivered = true;
        listener.add(catalog);
      },
      onError: (Object error, StackTrace stack) {
        if (!listener.isClosed) {
          listener.addError(error, stack);
        }
      },
      onDone: () {
        changesDone = true;
        closeWhenFinished();
      },
    );
    listener.onCancel = subscription.cancel;
    current().then(
      (snapshot) {
        snapshotPending = false;
        if (!delivered && !listener.isClosed) {
          delivered = true;
          listener.add(List<Endpoint>.of(snapshot));
        }
        closeWhenFinished();
      },
      onError: (Object error, StackTrace stack) {
        snapshotPending = false;
        if (!delivered && !listener.isClosed) {
          listener.addError(error, stack);
        }
        closeWhenFinished();
      },
    );
  }, isBroadcast: true);
}
