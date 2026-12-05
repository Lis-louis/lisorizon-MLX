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
        .library(name: "AgentCore", targets: ["AgentCore"]),
    ],
    targets: [
        .target(name: "ProtectionCore"),
        .target(name: "ServerCore"),
        .target(name: "MacSensors", dependencies: ["ProtectionCore"]),
        // 設定・会話の保存・エージェント（アプリと CLI が使う）
        .target(name: "AgentCore", dependencies: ["ServerCore", "ProtectionCore"]),
        .testTarget(name: "ProtectionCoreTests", dependencies: ["ProtectionCore"]),
        .testTarget(name: "ServerCoreTests", dependencies: ["ServerCore"]),
        .testTarget(name: "AgentCoreTests", dependencies: ["AgentCore", "ServerCore"]),
        .executableTarget(name: "sensor-check", dependencies: ["MacSensors"]),
    ]
)
