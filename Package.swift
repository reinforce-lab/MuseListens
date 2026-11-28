// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MuseListens",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "MuseListens",
            path: "Sources/MuseListens",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "MuseListensTests",
            dependencies: ["MuseListens"],
            path: "Tests/MuseListensTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
