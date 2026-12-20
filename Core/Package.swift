// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NetcattyCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "NetcattyCore", targets: ["NetcattyCore"])],
    dependencies: [
        .package(path: "Vendor/Citadel"),
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", "0.3.4"..<"0.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0")
    ],
    targets: [
        .target(name: "NetcattyCore", dependencies: [
            .product(name: "Citadel", package: "Citadel"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOCore", package: "swift-nio")
        ]),
        .testTarget(name: "NetcattyCoreTests", dependencies: [
            "NetcattyCore",
            .product(name: "Citadel", package: "Citadel"),
            .product(name: "NIOCore", package: "swift-nio")
        ])
    ]
)
