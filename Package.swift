// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VolKeyPoC",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "VolKeyPoC", targets: ["VolKeyPoC"])
    ],
    targets: [
        .executableTarget(
            name: "VolKeyPoC",
            path: "Sources/VolKeyPoC",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
