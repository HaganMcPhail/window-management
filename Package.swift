// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "window-management",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "window-management", targets: ["window-management"]),
    ],
    targets: [
        .target(name: "WindowManagementCore"),
        .executableTarget(
            name: "window-management",
            dependencies: ["WindowManagementCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(name: "WindowManagementCoreTests", dependencies: ["WindowManagementCore"]),
    ],
    swiftLanguageModes: [.v5]
)
