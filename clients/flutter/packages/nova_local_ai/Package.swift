// swift-tools-version: 5.9
// macOS-only harness for the Flutter-free sources; the shipping manifest is ios/nova_local_ai/Package.swift.
import PackageDescription
let sources = "ios/nova_local_ai/Sources"
let package = Package(name: "NovaLocalAiCore", platforms: [.macOS(.v13)], targets: [
    .target(name: "NovaBz2", path: "\(sources)/NovaBz2", linkerSettings: [.linkedLibrary("bz2")]),
    .target(name: "NovaLocalAiCore", dependencies: ["NovaBz2"], path: "\(sources)/nova_local_ai", exclude: ["NovaLocalAiPlugin.swift", "LlmEngine.swift"]),
    .testTarget(name: "NovaLocalAiCoreTests", dependencies: ["NovaLocalAiCore"], path: "Tests/NovaLocalAiCoreTests")
])
