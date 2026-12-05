// swift-tools-version:5.8
// AMSMB2 3.4.0 (https://github.com/amosavian/AMSMB2) mit libsmb2, unverändert bis auf
// den schnellen AES-Weg über CommonCrypto (lib/aes128ccm.c, lib/smb2-signing.c, siehe README.md).
// Lizenz: LGPL 2.1 (LICENSE, Dependencies/libsmb2/COPYING).
import PackageDescription

let package = Package(
    name: "AMSMB2",
    platforms: [
        .iOS(.v13),
        .macOS(.v10_15),
    ],
    products: [
        .library(name: "AMSMB2", type: .dynamic, targets: ["AMSMB2"]),
    ],
    targets: [
        .target(
            name: "libsmb2",
            path: "Dependencies/libsmb2",
            sources: ["lib"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .headerSearchPath("include/apple"),
                .headerSearchPath("include/smb2"),
                .headerSearchPath("lib"),
                .define("_U_", to: "__attribute__((unused))"),
                .define("HAVE_CONFIG_H", to: "1"),
            ]
        ),
        .target(
            name: "AMSMB2",
            dependencies: ["libsmb2"],
            path: "AMSMB2",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency=complete")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
