// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "SelectionTranslatorModelHelper",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MLXEngine", targets: ["MLXEngine"])],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
        .package(url: "https://github.com/huggingface/swift-huggingface", exact: "1.0.1"),
        .package(url: "https://github.com/huggingface/swift-jinja", exact: "3.2.1"),
    ],
    targets: [.executableTarget(name: "MLXEngine", dependencies: [
        .product(name: "TranslatorCore", package: "translatorapp"),
        .product(name: "MLXLLM", package: "mlx-swift-lm"),
        .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
        .product(name: "MLX", package: "mlx-swift"),
        .product(name: "Tokenizers", package: "swift-transformers"),
        .product(name: "Hub", package: "swift-transformers"),
    ])],
    swiftLanguageModes: [.v5]
)
