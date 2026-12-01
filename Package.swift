// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VideoSDKMediaEffects",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "VideoSDKMediaEffects", targets: ["VideoSDKMediaEffects"]),
    ],
    targets: [
        .target(name: "VideoSDKMediaEffects"),
    ]
)
