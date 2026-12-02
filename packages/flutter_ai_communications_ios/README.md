# flutter_ai_communications_ios

iOS implementation of flutter_ai_communications.

This package is part of [flutter_ai_communications](https://github.com/JohnGalt1717/flutter_ai_communications). Apps depend on `flutter_ai_communications`; it pulls in this package. See the [repository README](https://github.com/JohnGalt1717/flutter_ai_communications#readme) for setup and usage.

## Build requirements

The plugin is a Swift package (no CocoaPods). Building it needs Xcode 16 or newer (Swift 6 tools for the `IosRoutePolicy` package). The iOS 26 available-inputs notification is observed only when built with Xcode 26 (Swift 6.2) or newer and run on iOS 26 or newer; otherwise the catalog still updates on route-change and media-services-reset events.
