// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SoundScope",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "SoundScope",
            path: "Sources/SoundScope",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
