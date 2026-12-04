// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FotoSyncCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "FotoSyncCore", targets: ["FotoSyncCore"]),
    ],
    targets: [
        .target(name: "FotoSyncCore"),
        .testTarget(name: "FotoSyncCoreTests", dependencies: ["FotoSyncCore"]),
    ]
)
