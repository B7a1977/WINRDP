// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MawjaCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "MawjaCore", targets: ["MawjaCore"]),
        .library(name: "MawjaMedia", targets: ["MawjaMedia"]),
    ],
    targets: [
        // Xiph RNNoise 0.1.1 (BSD-3) including its trained network weights.
        .target(name: "CRNNoise", exclude: ["COPYING"], cSettings: [.define("NDEBUG")]),
        // LAME 3.100 encoder (LGPL-2.0).
        .target(
            name: "CLame",
            exclude: ["COPYING", "LICENSE"],
            cSettings: [.define("HAVE_CONFIG_H"), .headerSearchPath(".")]
        ),
        .target(name: "CAudioSupport"),
        // Platform independent model, DSP, renderer, analysis and WAV/MP3 writers.
        .target(name: "MawjaCore", dependencies: ["CRNNoise", "CLame", "CAudioSupport"]),
        // AVFoundation layer: import, live playback, recording, AAC/FLAC encoding.
        .target(name: "MawjaMedia", dependencies: ["MawjaCore", "CAudioSupport"]),
        .testTarget(name: "MawjaCoreTests", dependencies: ["MawjaCore", "CAudioSupport"], resources: [.copy("Fixtures")]),
        .testTarget(name: "MawjaMediaTests", dependencies: ["MawjaMedia", "MawjaCore"]),
    ]
)
