// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WirePin",
    platforms: [.macOS("27.2")],
    products: [
        .library(name: "WirePinCore", type: .static, targets: ["WirePinCore"]),
        .executable(name: "WirePinHelper", targets: ["WirePinHelper"])
    ],
    targets: [
        .target(name: "WirePinCore", swiftSettings: [.defaultIsolation(nil)]),
        .executableTarget(name: "WirePinHelper", dependencies: ["WirePinCore"], path: "Helper/WirePinHelper", swiftSettings: [.defaultIsolation(nil)]),
        .testTarget(name: "WirePinCoreTests", dependencies: ["WirePinCore"], swiftSettings: [.defaultIsolation(nil)]),
        .testTarget(name: "WirePinHelperTests", dependencies: ["WirePinHelper", "WirePinCore"], swiftSettings: [.defaultIsolation(nil)]),
        .testTarget(name: "WirePinScriptTests", dependencies: ["WirePinCore"], swiftSettings: [.defaultIsolation(nil)])
    ],
    swiftLanguageModes: [.v6]
)
