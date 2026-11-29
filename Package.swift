// swift-tools-version:5.9
import PackageDescription

// Núcleo de protocolos de iOS Broadcast Pro (Swift puro + libsrt).
// Compila en iOS, macOS y Linux para poder probarlo contra FFmpeg sin un iPhone.
let package = Package(
    name: "BroadcastCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "BroadcastCore", targets: ["BroadcastCore"]),
    ],
    targets: [
        .systemLibrary(
            name: "CSRT",
            path: "Sources/CSRT",
            pkgConfig: "srt",
            providers: [.apt(["libsrt-openssl-dev"]), .brew(["srt"])]
        ),
        .target(name: "BroadcastCore", dependencies: ["CSRT"]),
        .testTarget(name: "BroadcastCoreTests", dependencies: ["BroadcastCore"]),
    ]
)
