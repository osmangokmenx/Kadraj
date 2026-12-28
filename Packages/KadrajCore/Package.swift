// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KadrajCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "KadrajCore", targets: ["KadrajCore"])
    ],
    targets: [
        // Pixel loops are up to 90 times slower without optimisation, too slow to use a debug build.
        .target(name: "KadrajCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "KadrajBenchmark", dependencies: ["KadrajCore"]),
        .testTarget(name: "KadrajCoreTests", dependencies: ["KadrajCore"])
    ],
    swiftLanguageModes: [.v6]
)
