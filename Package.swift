// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LiveTake",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LiveTake", targets: ["LiveTake"]),
        .executable(name: "livetake-cli", targets: ["livetake-cli"]),
    ],
    targets: [
        // Pure Swift: music analysis, shot picking, the AI montage and the editable timeline.
        .target(name: "LiveTakeCore"),
        // AVFoundation / Vision: reads clips and tracks, builds the live preview and the export.
        .target(name: "LiveTakeMedia", dependencies: ["LiveTakeCore"]),
        // SwiftUI editor (CapCut-style layout).
        .target(name: "LiveTakeUI", dependencies: ["LiveTakeCore", "LiveTakeMedia"]),
        .executableTarget(name: "LiveTake", dependencies: ["LiveTakeUI"]),
        // Headless tool used by CI: auto edit + export timings, and screenshots of the editor.
        .executableTarget(name: "livetake-cli", dependencies: ["LiveTakeCore", "LiveTakeMedia", "LiveTakeUI"]),
        .testTarget(name: "LiveTakeCoreTests", dependencies: ["LiveTakeCore"]),
        .testTarget(name: "LiveTakeMediaTests", dependencies: ["LiveTakeCore", "LiveTakeMedia"]),
    ]
)
