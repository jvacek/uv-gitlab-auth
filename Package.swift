// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UVGitLabAuth",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "UVGitLabAuth", targets: ["UVGitLabAuth"]),
        // Its own product so Xcode has a scheme to render the SwiftUI previews with.
        .library(name: "App", targets: ["App"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .target(name: "Core"),
        .target(name: "App", dependencies: ["Core", .product(name: "Sparkle", package: "Sparkle")]),
        .executableTarget(
            name: "UVGitLabAuth",
            dependencies: ["App"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
    ]
)
