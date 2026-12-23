// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tasto",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "Tasto", targets: ["Tasto"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .executableTarget(
            name: "Tasto",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/Tasto",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(name: "TastoTests", dependencies: ["Tasto"])
    ],
    swiftLanguageModes: [.v5]
)
