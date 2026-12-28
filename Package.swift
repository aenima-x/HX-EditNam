// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "HXEffectsBuilder",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HXCore", targets: ["HXCore"]),
        .library(name: "HXUSB", targets: ["HXUSB"]),
        .executable(name: "hxfx", targets: ["hxfx"]),
        .executable(name: "HXBuilder", targets: ["HXBuilder"]),
    ],
    targets: [
        .target(name: "HXCore", resources: [.copy("Resources/catalog.json")]),
        .target(name: "HXUSB", dependencies: ["HXCore"]),
        .executableTarget(name: "hxfx", dependencies: ["HXCore", "HXUSB"]),
        .executableTarget(name: "HXBuilder", dependencies: ["HXCore", "HXUSB"]),
        .target(name: "MadeUpUnit", dependencies: ["HXCore", "HXUSB"], path: "Tests/MadeUpUnit"),
        .testTarget(name: "HXBuilderTests", dependencies: ["HXBuilder", "HXCore", "HXUSB", "MadeUpUnit"]),
        .testTarget(name: "HXCoreTests", dependencies: ["HXCore", "MadeUpUnit"]),
        .testTarget(name: "HXUSBTests", dependencies: ["HXUSB", "HXCore", "MadeUpUnit"]),
    ]
)
