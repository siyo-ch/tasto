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
    targets: [
        .executableTarget(
            name: "Tasto",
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
