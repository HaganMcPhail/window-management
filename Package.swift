// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "mwmtwisb",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "mwmtwisb", targets: ["mwmtwisb"]),
    ],
    targets: [
        .target(name: "MWMCore"),
        .executableTarget(
            name: "mwmtwisb",
            dependencies: ["MWMCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(name: "MWMCoreTests", dependencies: ["MWMCore"]),
    ],
    swiftLanguageModes: [.v5]
)
