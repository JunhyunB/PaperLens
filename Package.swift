// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PaperLens",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "PaperLensCore", targets: ["PaperLensCore"]),
        .executable(name: "paperlens-cli", targets: ["paperlens-cli"]),
        .executable(name: "PaperLens", targets: ["PaperLens"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.7.0"),
    ],
    targets: [
        .target(
            name: "PaperLensCore",
            dependencies: ["SwiftSoup"],
            resources: [.copy("Reader")]
        ),
        .executableTarget(
            name: "paperlens-cli",
            dependencies: ["PaperLensCore"]
        ),
        .executableTarget(
            name: "PaperLens",
            dependencies: ["PaperLensCore"]
        ),
        .testTarget(
            name: "PaperLensCoreTests",
            dependencies: ["PaperLensCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
