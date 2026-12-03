// swift-tools-version:6.0
// MLX に依存しない部分。AI を動かさずに短時間でテストできるよう、別のパッケージにしている。
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ProtectionCore", targets: ["ProtectionCore"]),
        .library(name: "ServerCore", targets: ["ServerCore"]),
        .library(name: "MacSensors", targets: ["MacSensors"]),
    ],
    targets: [
        .target(name: "ProtectionCore"),
        .target(name: "ServerCore"),
        .target(name: "MacSensors", dependencies: ["ProtectionCore"]),
        .testTarget(name: "ProtectionCoreTests", dependencies: ["ProtectionCore"]),
        .testTarget(name: "ServerCoreTests", dependencies: ["ServerCore"]),
        .executableTarget(name: "sensor-check", dependencies: ["MacSensors"]),
    ]
)
