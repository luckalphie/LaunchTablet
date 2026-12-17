// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LaunchTablet",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LaunchTablet", targets: ["LaunchTablet"])
    ],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.6")],
    targets: [
        .executableTarget(
            name: "LaunchTablet",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "LaunchTabletTests", dependencies: ["LaunchTablet"])
    ]
)
