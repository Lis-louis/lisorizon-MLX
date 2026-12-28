// swift-tools-version:6.2
// Metal の部品を作るため、ビルドは xcodebuild で行う（scripts/build.sh）。
import PackageDescription

let package = Package(
    name: "lisorizon-MLX",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "Core"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.32.3", traits: []),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.3.5"),
    ],
    targets: [
        .target(name: "LisorizonEngine", dependencies: [
            .product(name: "ProtectionCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
            .product(name: "AgentCore", package: "Core"),
            .product(name: "MLXLLM", package: "mlx-swift-lm"),
            .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            .product(name: "MLXVLM", package: "mlx-swift-lm"),
            .product(name: "MLXEmbedders", package: "mlx-swift-lm"),
            .product(name: "Tokenizers", package: "swift-transformers"),
        ]),
        .executableTarget(name: "LisorizonApp", dependencies: [
            "LisorizonEngine",
            .product(name: "ProtectionCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
            .product(name: "MacSensors", package: "Core"),
            .product(name: "AgentCore", package: "Core"),
            .product(name: "Hub", package: "swift-transformers"),
        ]),
        // 端末のコマンド。AI は動かさず、アプリの API に頼む（保護・メモリの上限・順番待ちがそのまま効く）
        .executableTarget(name: "lisorizon", dependencies: [
            .product(name: "AgentCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
        ]),
        // 会話の学習（LoRA）をする補助プログラム。アプリの中に入れ、学習のときだけ動く
        .executableTarget(name: "lisorizon-train", dependencies: ["LisorizonEngine", .product(name: "ServerCore", package: "Core")]),
        .executableTarget(name: "lisorizon-bench", dependencies: [
            "LisorizonEngine",
            .product(name: "ProtectionCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
            .product(name: "MacSensors", package: "Core"),
        ]),
    ]
)
