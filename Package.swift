// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MessEarthAssetKit",
    platforms: [.macOS("15.6")],
    products: [.library(name: "MessEarthAssetKit", targets: ["MessEarthAssetKit"])],
    targets: [
        .target(name: "MessEarthAssetKit"),
        .testTarget(name: "MessEarthAssetKitTests", dependencies: ["MessEarthAssetKit"], resources: [.copy("Fixtures")]),
    ]
)
