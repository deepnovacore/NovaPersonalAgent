// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "nova_local_ai",
    platforms: [.iOS("17.0")],
    products: [.library(name: "nova-local-ai", targets: ["nova_local_ai"])],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        // Building MLX needs Xcode's Metal Toolchain component: xcodebuild -downloadComponent MetalToolchain
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0")
    ],
    targets: [
        .target(
            name: "nova_local_ai",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                "NovaBz2",
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "Tokenizers", package: "swift-transformers")
            ]
        ),
        .target(name: "NovaBz2", linkerSettings: [.linkedLibrary("bz2")])
    ]
)
