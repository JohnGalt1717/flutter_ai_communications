// swift-tools-version: 6.0
// Flutter-free package so echo policy can be tested without FlutterFramework.

import PackageDescription

let package = Package(
    name: "MacRoutePolicy",
    platforms: [
        .macOS("12.0"),
    ],
    products: [
        .library(name: "MacRoutePolicy", targets: ["MacRoutePolicy"]),
    ],
    targets: [
        .target(name: "MacRoutePolicy"),
        .testTarget(
            name: "MacRoutePolicyTests",
            dependencies: ["MacRoutePolicy"]
        ),
    ]
)
