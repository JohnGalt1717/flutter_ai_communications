# Changelog

## 0.0.1

* Initial federated workspace. Audio manager Session APIs land in later tickets.
* Endpoint preference is ordered render rows with capture lists; live render picks auto-complete capture.
* Endorses the macOS, Windows, and Linux adapters.
* A failed native route change on a catalog push or a convergence walk-on is logged, published as status, and retried by convergence instead of surfacing as an unhandled error (#130). `Session.select` still throws.
