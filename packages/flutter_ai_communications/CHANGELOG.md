# Changelog

## 0.0.1

* Initial federated workspace. Audio manager Session APIs land in later tickets.
* Endpoint preference is ordered render rows with capture lists; live render picks auto-complete capture.
* Endorses the macOS, Windows, and Linux adapters.
* A failed native route change (an `Exception` from the platform's `selectEndpoints`) on a catalog push or a convergence walk-on is logged, published as status, and retried by convergence once a route is observed, instead of surfacing as an unhandled error (#130). `Session.select` still throws it, after publishing the status and re-arming convergence the same way. A programming `Error` is not treated as a route failure and still propagates, but the Session still publishes its status and re-arms convergence behind it. The web adapter reports any browser failure while it rebuilds the audio graph as a `PlatformException` (`route_failed`), as the method-channel adapters do, because a JS error is not a Dart `Exception`.
