// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VideoSDKMediaEffects",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "VideoSDKMediaEffects", targets: ["VideoSDKMediaEffects"]),
    ],
    targets: [
        .binaryTarget(name: "VideoSDKMediaEffects", path: "Sources/VideoSDKMediaEffects.xcframework"),
    ]
)
