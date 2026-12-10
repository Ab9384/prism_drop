// swift-tools-version:6.2
// PrismDrop — native macOS IDM-style video downloader.
//
//   MediaEngine   : platform-agnostic engine (HLS/DASH parsing, segmented downloads,
//                   header/session pass-through, AES-128 decryption, FFmpeg muxing)
//   PrismDrop     : SwiftUI "Liquid Glass" macOS app (library, picker, HUD, menu bar)
//   prismdrop-host: Chrome/Brave/Edge/Arc Native Messaging host (stdin/stdout bridge)
import PackageDescription

let package = Package(
    name: "PrismDrop",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "PrismDrop", targets: ["PrismDrop"]),
        .executable(name: "prismdrop-host", targets: ["NativeHost"]),
        .library(name: "MediaEngine", targets: ["MediaEngine"]),
    ],
    targets: [
        .target(
            name: "MediaEngine",
            path: "MediaEngine/Sources/MediaEngine"
        ),
        .executableTarget(
            name: "PrismDrop",
            dependencies: ["MediaEngine"],
            path: "MacApp/Sources/PrismDrop"
        ),
        .executableTarget(
            name: "NativeHost",
            path: "MacApp/Sources/NativeHost"
        ),
        .testTarget(
            name: "MediaEngineTests",
            dependencies: ["MediaEngine"],
            path: "MediaEngine/Tests/MediaEngineTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
