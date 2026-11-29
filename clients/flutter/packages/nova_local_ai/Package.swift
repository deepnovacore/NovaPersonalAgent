// swift-tools-version: 5.9
// macOS-only harness for the Flutter-free sources; the shipping manifest is ios/nova_local_ai/Package.swift.
// With NOVA_MLX_TESTS set it also builds the MiniCPM-V model on MLX; run those tests with `xcodebuild test`,
// which compiles the Metal library that `swift test` cannot.
import Foundation
import PackageDescription
let sources = "ios/nova_local_ai/Sources"
let mlx = ProcessInfo.processInfo.environment["NOVA_MLX_TESTS"] != nil
let model = ["MiniCPMV/MiniCPMVModel.swift", "MiniCPMV/MiniCPMVProcessor.swift", "MiniCPMV/MiniCPMVLoader.swift", "LocalTokenizer.swift", "QwenLoader.swift"]
let products: [(String, String)] = [("MLX", "mlx-swift"), ("MLXFast", "mlx-swift"), ("MLXNN", "mlx-swift"),
    ("MLXLMCommon", "mlx-swift-lm"), ("MLXVLM", "mlx-swift-lm"), ("Tokenizers", "swift-transformers")]
let package = Package(name: "NovaLocalAiCore", platforms: [.macOS(.v14)], dependencies: mlx ? [
    .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
    .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.33.0"),
    .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0")
] : [], targets: [
    .target(name: "NovaBz2", path: "\(sources)/NovaBz2", linkerSettings: [.linkedLibrary("bz2")]),
    .target(name: "NovaLocalAiCore",
        dependencies: ["NovaBz2"] + (mlx ? products.map { .product(name: $0.0, package: $0.1) } : []),
        path: "\(sources)/nova_local_ai", exclude: ["NovaLocalAiPlugin.swift", "LlmEngine.swift"] + (mlx ? [] : model)),
    .testTarget(name: "NovaLocalAiCoreTests", dependencies: ["NovaLocalAiCore"], path: "Tests/NovaLocalAiCoreTests")
])
