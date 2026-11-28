// Loads MiniCPM-V from a published checkpoint, quantized or not. The library's vision factory is not used: it needs
// a processor class in the checkpoint, which not every publication names.
import Foundation
import MLXLMCommon

enum MiniCPMV {
    static let modelType = "minicpmv4_7"

    static func load(from directory: URL, using tokenizerLoader: any TokenizerLoader) async throws -> ModelContext {
        let tokenizer = try await tokenizerLoader.load(from: directory)
        let (model, eos) = try await withCheckedThrowingContinuation { done in
            // Reading and quantizing block, so they stay off Swift's cooperative threads.
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try model(in: directory) }) }
        }
        let configuration = ModelConfiguration(directory: directory, eosTokenIds: eos)
        return ModelContext(configuration: configuration, model: model, processor: MiniCPMVProcessor(tokenizer: tokenizer), tokenizer: tokenizer)
    }

    private static func model(in directory: URL) throws -> (MiniCPMVModel, Set<Int>) {
        func json<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
            try JSONDecoder().decode(type, from: Data(contentsOf: directory.appendingPathComponent(name)))
        }
        struct Generation: Decodable { let eos_token_id: [Int] }
        let model = MiniCPMVModel(try json(MiniCPMVConfiguration.self, "config.json"))
        // The publisher's own record of its format; Qwen3.5 norm weights are stored one below their value.
        struct Bundle: Decodable { let format: String }
        model.normsAsPublished = (try? json(Bundle.self, "jang_config.json"))?.format == "jang"
        let eos = Set(try json(Generation.self, "generation_config.json").eos_token_id)
        var quantization = try json(BaseConfiguration.self, "config.json").perLayerQuantization
        // Published configs name layers as the checkpoint does; the model's own paths are the sanitized ones.
        if let layers = quantization?.perLayerQuantization {
            quantization?.perLayerQuantization = Dictionary(
                layers.map { (MiniCPMVModel.path($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        try loadWeights(modelDirectory: directory, model: model, perLayerQuantization: quantization)
        return (model, eos)
    }
}
