# The Endpoint catalog replays, then pushes

`FlutterAiCommunicationsPlatform.endpointCatalog` is the one stream of Endpoint changes on every platform. A new subscriber gets the current catalog first, then every change, so a consumer needs no separate `enumerateEndpoints()` seed read and has no race between the seed and the stream.

The change kinds are one stream and one catalog shape: an Endpoint added, an Endpoint removed, the OS default moved (`osDefault`), and an Endpoint's capabilities changed (aec, ns, agc, form factor). A live route move is not a catalog change; it is the OS route event (`osRouteChanges`, `lastObservedRoute`).

The replayed catalog is a snapshot of the catalog at subscribe time. It is not a change, so a consumer that already holds the start catalog may drop it. The Session does: it ignores the first event when it equals the catalog the Session started with. Ordering per subscriber is replay first, then changes in the order the adapter's source reported them. A push that reaches a subscriber before its snapshot completes is newer and replaces the snapshot. Two subscribers each get their own replay and every later change; a late subscriber replays the current catalog, not the first one.

A failed first `enumerateEndpoints()` is an error event on that subscriber's stream; later changes still arrive. An empty catalog is a value, not an error (web before the first permission request).

An adapter pushes only in answer to its source: an OS event, or an enrichment that changed the catalog (a Bluetooth identity read that changes no Endpoint pushes nothing). A source event that leaves the catalog identical may still push an identical catalog; that is the platform's own choice (Windows and Linux push on every device notification) and is not a defect while the source is an OS event.

`begin` and `end` catalog observation are forwarded one for one to the platform that counts them. An `end` without a `begin` is harmless. Neither one tears down a live Session or ends a subscription.

Adapters wrap their pushed stream with `replayEndpointCatalog(changes, current)`. The default `endpointCatalog` (an adapter with no change source) is one `enumerateEndpoints()` snapshot. Polling is a defect: the stream is event-driven, and a poll is allowed only inside a platform plugin that converts an OS signal that provably has no event.

`endpointCatalogContract` (`package:flutter_ai_communications_platform_interface/endpoint_catalog_contract.dart`) is the contract suite every adapter and the fake runs. A case an adapter does not satisfy today is listed as `knownFailing` with its issue number; it fails loudly when the issue is fixed.
