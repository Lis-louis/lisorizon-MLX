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
            .product(name: "MLXLLM", package: "mlx-swift-lm"),
            .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            .product(name: "MLXVLM", package: "mlx-swift-lm"),
            .product(name: "Tokenizers", package: "swift-transformers"),
        ]),
        .executableTarget(name: "LisorizonApp", dependencies: [
            "LisorizonEngine",
            .product(name: "ProtectionCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
            .product(name: "MacSensors", package: "Core"),
            .product(name: "Hub", package: "swift-transformers"),
        ]),
        .executableTarget(name: "lisorizon-bench", dependencies: [
            "LisorizonEngine",
            .product(name: "ProtectionCore", package: "Core"),
            .product(name: "ServerCore", package: "Core"),
            .product(name: "MacSensors", package: "Core"),
        ]),
    ]
)
