// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Zenith",
    platforms: [.macOS(.v15)],
    targets: [
        // Ephemerides, catalogues, night planning, ilMeteo and Open-Meteo. No UI.
        .target(name: "ZenithCore", path: "Sources/ZenithCore"),
        // selftest against Skyfield reference values and the saved ilMeteo pages; live checks.
        .executableTarget(name: "zenith-cli", dependencies: ["ZenithCore"], path: "Sources/zenith-cli"),
        .executableTarget(name: "ZenithApp", dependencies: ["ZenithCore"], path: "Sources/ZenithApp"),
    ],
    swiftLanguageModes: [.v5]
)
