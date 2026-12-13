// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Acta",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Acta",
            swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]
        ),
        .testTarget(name: "ActaTests", dependencies: ["Acta"]),
    ]
)
