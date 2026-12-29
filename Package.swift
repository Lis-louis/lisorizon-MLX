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
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.32.3"),
        // アプリの中からの更新（受け取る・署名を確かめる・入れ替える）
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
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
            .product(name: "Sparkle", package: "Sparkle"),
        ], linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // 端末のコマンド。AI は動かさず、アプリの API に頼む（保護・メモリの上限・順番待ちがそのまま効く）
        .executableTarget(name: "lisorizon", dependencies: [
            .product(name: "AgentCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
        ]),
        // 会話の学習（LoRA）をする補助プログラム。アプリの中に入れ、学習のときだけ動く
        .executableTarget(name: "lisorizon-train", dependencies: ["LisorizonEngine", "FluxParts", .product(name: "ServerCore", package: "Core"),
                                                              .product(name: "MLXOptimizers", package: "mlx-swift"), .product(name: "Tokenizers", package: "swift-transformers")]),
        // 画像の絵柄の学習に使う部品（flux-2-swift-mlx から必要なところだけ。MIT、Sources/FluxParts/LICENSE）
        .target(name: "FluxParts", dependencies: [
            .product(name: "MLX", package: "mlx-swift"), .product(name: "MLXNN", package: "mlx-swift"),
            .product(name: "MLXFast", package: "mlx-swift"), .product(name: "MLXRandom", package: "mlx-swift"),
            .product(name: "Tokenizers", package: "swift-transformers"),
        ], exclude: ["LICENSE"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "lisorizon-bench", dependencies: [
            "LisorizonEngine",
            .product(name: "ProtectionCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
            .product(name: "MacSensors", package: "Core"),
        ]),
    ]
)
