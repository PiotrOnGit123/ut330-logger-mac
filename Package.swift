// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "THCLogger",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "THCLogger", targets: ["THCLogger"]),
        .executable(name: "hwtest", targets: ["hwtest"]),
        .library(name: "LoggerKit", targets: ["LoggerKit"]),
    ],
    targets: [
        .target(
            name: "LoggerKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOUSBHost"),
            ]
        ),
        .executableTarget(name: "THCLogger", dependencies: ["LoggerKit"]),
        .executableTarget(name: "hwtest", dependencies: ["LoggerKit"]),
        .testTarget(
            name: "LoggerKitTests",
            dependencies: ["LoggerKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
