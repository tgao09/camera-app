// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CamCore",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [.library(name: "CamCore", targets: ["CamCore"])],
    targets: [
        .target(name: "CamCore"),
        .testTarget(name: "CamCoreTests", dependencies: ["CamCore"]),
    ],
    swiftLanguageModes: [.v6]
)
