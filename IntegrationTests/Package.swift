// swift-tools-version:6.0
// Integrationstests gegen einen echten SMB-Server (Samba), unter Linux in der CI.
// Testet SMBRemoteStorage der App (per Symlink eingebunden) zusammen mit dem Sync-Kern,
// vor allem grosse Dateien, Fortsetzen und Abbruch. Start: siehe IntegrationTests/run-samba-tests.sh
import PackageDescription

let package = Package(
    name: "SMBIntegration",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [
        .package(path: "../Packages/FotoSyncCore"),
        .package(url: "https://github.com/amosavian/AMSMB2", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "NASStorage",
            dependencies: ["FotoSyncCore", .product(name: "AMSMB2", package: "AMSMB2")],
            path: "Sources/NASStorage"),
        .testTarget(
            name: "SMBIntegrationTests",
            dependencies: ["NASStorage", "FotoSyncCore", .product(name: "AMSMB2", package: "AMSMB2")]),
    ],
    swiftLanguageModes: [.v5]
)
