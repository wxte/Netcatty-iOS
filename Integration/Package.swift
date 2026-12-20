// swift-tools-version: 5.10
import PackageDescription

// Copied to build/Smoke by test.sh so that the production FileDirectory is
// compiled alongside the fixture without adding a test-only app dependency.
let package = Package(
    name: "Smoke",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../../Core"),
        .package(path: "../../Core/Vendor/Citadel"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0")
    ],
    targets: [
        .executableTarget(name: "Smoke", dependencies: [
            .product(name: "NetcattyCore", package: "Core"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "Citadel", package: "Citadel")
        ])
    ]
)
