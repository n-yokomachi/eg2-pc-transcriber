// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "G2Captions",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "CaptionsCore"),
        .target(name: "CaptionsEngines", dependencies: ["CaptionsCore"]),
        .target(name: "CaptionServer", dependencies: ["CaptionsCore"]),
        .executableTarget(
            name: "G2Captions",
            dependencies: ["CaptionsCore", "CaptionsEngines", "CaptionServer"]
        ),
        .testTarget(name: "CaptionsCoreTests", dependencies: ["CaptionsCore"]),
        .testTarget(name: "CaptionServerTests", dependencies: ["CaptionServer", "CaptionsCore"]),
        .testTarget(name: "CaptionsEnginesTests", dependencies: ["CaptionsEngines", "CaptionsCore"]),
    ],
    swiftLanguageModes: [.v6]
)
