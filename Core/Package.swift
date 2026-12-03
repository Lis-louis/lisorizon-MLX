// swift-tools-version:6.0
// MLX に依存しない部分。AI を動かさずに短時間でテストできるよう、別のパッケージにしている。
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v15)],
    products: [.library(name: "ProtectionCore", targets: ["ProtectionCore"])],
    targets: [
        .target(name: "ProtectionCore"),
        .testTarget(name: "ProtectionCoreTests", dependencies: ["ProtectionCore"]),
    ]
)
