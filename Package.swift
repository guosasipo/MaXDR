// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MaXDR",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "MaXDRCore"),
        .executableTarget(name: "MaXDR", dependencies: ["MaXDRCore"]),
    ],
    swiftLanguageModes: [.v5]
)
