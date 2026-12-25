// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AuraWall",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AuraWallCore",
            targets: ["AuraWallCore"]
        ),
        .executable(
            name: "AuraWall",
            targets: ["AuraWallApp"]
        )
    ],
    targets: [
        .target(
            name: "CONNXRuntimeBridge",
            path: "Sources/CONNXRuntimeBridge",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("vendor")
            ]
        ),
        .target(
            name: "AuraWallCore",
            dependencies: ["CONNXRuntimeBridge"],
            path: "Sources/AuraWallCore"
        ),
        .executableTarget(
            name: "AuraWallApp",
            dependencies: ["AuraWallCore"],
            path: "Sources/AuraWallApp"
        ),
        .testTarget(
            name: "AuraWallTests",
            dependencies: ["AuraWallCore"],
            path: "Tests/AuraWallTests"
        )
    ]
)
