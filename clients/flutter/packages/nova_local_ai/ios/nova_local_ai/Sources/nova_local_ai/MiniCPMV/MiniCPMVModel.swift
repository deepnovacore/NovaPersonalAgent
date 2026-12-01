// MiniCPM-V 4.7 for mlx-swift-lm: the SigLIP vision tower with its mergers, feeding the library's Qwen3.5 hybrid
// language model with canvas M-RoPE positions. Ported from mlx-vlm 0.8.1 (models/minicpmv4_6, minicpmv4_7; MIT).
import Foundation
import MLX
import MLXFast
import MLXLMCommon
import MLXNN
import MLXVLM

struct MiniCPMVConfiguration: Decodable {
    struct Vision: Decodable {
        let hidden_size: Int
        let intermediate_size: Int
        let num_hidden_layers: Int
        let num_attention_heads: Int
        let patch_size: Int
        let image_size: Int
        let layer_norm_eps: Float?
    }
    private struct Layers: Decodable { let layer_types: [String] }

    let text: Qwen35Configuration.TextConfiguration
    let layerTypes: [String]
    let vision: Vision
    let insertLayer: Int
    let markers: MiniCPMVImage.Markers

    private enum Key: String, CodingKey {
        case text_config, vision_config, insert_layer_id, image_token_id, image_start_id, image_end_id
        case slice_start_id, slice_end_id, newline_id
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        text = try values.decode(Qwen35Configuration.TextConfiguration.self, forKey: .text_config)
        layerTypes = try values.decode(Layers.self, forKey: .text_config).layer_types
        vision = try values.decode(Vision.self, forKey: .vision_config)
        insertLayer = try values.decode(Int.self, forKey: .insert_layer_id)
        markers = MiniCPMVImage.Markers(
            image: try values.decode(Int.self, forKey: .image_token_id),
            imageStart: try values.decode(Int.self, forKey: .image_start_id),
            imageEnd: try values.decode(Int.self, forKey: .image_end_id),
            sliceStart: try values.decode(Int.self, forKey: .slice_start_id),
            sliceEnd: try values.decode(Int.self, forKey: .slice_end_id),
            newline: try values.decode(Int.self, forKey: .newline_id))
    }
}

// MARK: - Vision

private final class SelfAttention: Module {
    @ModuleInfo(key: "q_proj") var query: Linear
    @ModuleInfo(key: "k_proj") var key: Linear
    @ModuleInfo(key: "v_proj") var value: Linear
    @ModuleInfo(key: "out_proj") var output: Linear
    let heads: Int
    let headSize: Int

    init(_ size: Int, heads: Int) {
        self.heads = heads
        headSize = size / heads
        _query.wrappedValue = Linear(size, size)
        _key.wrappedValue = Linear(size, size)
        _value.wrappedValue = Linear(size, size)
        _output.wrappedValue = Linear(size, size)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let (batch, length) = (x.dim(0), x.dim(1))
        func split(_ projected: MLXArray) -> MLXArray {
            projected.reshaped(batch, length, heads, headSize).transposed(0, 2, 1, 3)
        }
        let attended = MLXFast.scaledDotProductAttention(
            queries: split(query(x)), keys: split(key(x)), values: split(value(x)),
            scale: 1 / Float(headSize).squareRoot(), mask: nil as MLXArray?)
        return output(attended.transposed(0, 2, 1, 3).reshaped(batch, length, heads * headSize))
    }
}

private final class SiglipMLP: Module {
    @ModuleInfo var fc1: Linear
    @ModuleInfo var fc2: Linear
    init(_ size: Int, _ hidden: Int) {
        _fc1.wrappedValue = Linear(size, hidden)
        _fc2.wrappedValue = Linear(hidden, size)
    }
    func callAsFunction(_ x: MLXArray) -> MLXArray { fc2(geluApproximate(fc1(x))) }
}

private final class SiglipLayer: Module {
    @ModuleInfo(key: "layer_norm1") var norm1: LayerNorm
    @ModuleInfo(key: "layer_norm2") var norm2: LayerNorm
    @ModuleInfo(key: "self_attn") var attention: SelfAttention
    @ModuleInfo var mlp: SiglipMLP

    init(_ vision: MiniCPMVConfiguration.Vision) {
        let eps = vision.layer_norm_eps ?? 1e-6
        _norm1.wrappedValue = LayerNorm(dimensions: vision.hidden_size, eps: eps)
        _norm2.wrappedValue = LayerNorm(dimensions: vision.hidden_size, eps: eps)
        _attention.wrappedValue = SelfAttention(vision.hidden_size, heads: vision.num_attention_heads)
        _mlp.wrappedValue = SiglipMLP(vision.hidden_size, vision.intermediate_size)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let attended = x + attention(norm1(x))
        return attended + mlp(norm2(attended))
    }
}

private final class SiglipEncoder: Module {
    @ModuleInfo var layers: [SiglipLayer]
    init(_ vision: MiniCPMVConfiguration.Vision) {
        _layers.wrappedValue = (0..<vision.num_hidden_layers).map { _ in SiglipLayer(vision) }
    }
}

private final class SiglipEmbeddings: Module {
    @ModuleInfo(key: "patch_embedding") var patchEmbedding: Conv2d
    @ModuleInfo(key: "position_embedding") var positionEmbedding: Embedding
    let side: Int

    init(_ vision: MiniCPMVConfiguration.Vision) {
        side = vision.image_size / vision.patch_size
        _patchEmbedding.wrappedValue = Conv2d(
            inputChannels: 3, outputChannels: vision.hidden_size,
            kernelSize: .init(vision.patch_size), stride: .init(vision.patch_size))
        _positionEmbedding.wrappedValue = Embedding(embeddingCount: side * side, dimensions: vision.hidden_size)
    }

    /// [patches] is `[count, 14, 14, 3]` in raster order over a grid of [rows] by [columns].
    func callAsFunction(_ patches: MLXArray, rows: Int, columns: Int) -> MLXArray {
        let embedded = patchEmbedding(patches).reshaped(1, rows * columns, -1)
        // Positions of the learned table the grid's rows and columns fall into.
        let step = 1 / Double(side)
        let boundaries = (0..<(side - 1)).map { Float(step + Double($0) * step) }
        func buckets(_ count: Int) -> [Int] {
            (0..<count).map { index in
                let fraction = min(max(Float(index) / Float(count), 0), 1 - 1e-6)
                return boundaries.reduce(0) { $0 + (fraction >= $1 ? 1 : 0) }
            }
        }
        let across = buckets(columns)
        let positions = buckets(rows).flatMap { row in across.map { Int32(row * side + $0) } }
        return embedded + positionEmbedding(MLXArray(positions)).expandedDimensions(axis: 0)
    }
}

private final class VisionTower: Module {
    @ModuleInfo var embeddings: SiglipEmbeddings
    @ModuleInfo var encoder: SiglipEncoder
    @ModuleInfo(key: "post_layernorm") var norm: LayerNorm
    init(_ vision: MiniCPMVConfiguration.Vision) {
        _embeddings.wrappedValue = SiglipEmbeddings(vision)
        _encoder.wrappedValue = SiglipEncoder(vision)
        _norm.wrappedValue = LayerNorm(dimensions: vision.hidden_size, eps: vision.layer_norm_eps ?? 1e-6)
    }
}

/// `[rows * columns, size]` to groups of 2 by 2 neighbours: `[rows/2 * columns/2, 4, size]`.
private func neighbourhoods(_ x: MLXArray, rows: Int, columns: Int) -> MLXArray {
    let size = x.dim(-1)
    return x.reshaped(rows / 2, 2, columns / 2, 2, size).transposed(0, 2, 1, 3, 4).reshaped(rows * columns / 4, 4, size)
}

/// The early 4-to-1 token compression inside the vision tower.
private final class VitMerger: Module {
    @ModuleInfo(key: "pre_norm") var preNorm: LayerNorm
    @ModuleInfo(key: "self_attn") var attention: SelfAttention
    @ModuleInfo(key: "layer_norm1") var norm: LayerNorm
    @ModuleInfo(key: "linear_1") var linear1: Linear
    @ModuleInfo(key: "linear_2") var linear2: Linear

    init(_ vision: MiniCPMVConfiguration.Vision) {
        let size = vision.hidden_size
        _preNorm.wrappedValue = LayerNorm(dimensions: size * 4, eps: 1e-6)
        _attention.wrappedValue = SelfAttention(size, heads: vision.num_attention_heads)
        _norm.wrappedValue = LayerNorm(dimensions: size, eps: 1e-6)
        _linear1.wrappedValue = Linear(size * 4, vision.intermediate_size * 4)
        _linear2.wrappedValue = Linear(vision.intermediate_size * 4, size)
    }

    func callAsFunction(_ x: MLXArray, rows: Int, columns: Int) -> MLXArray {
        var windows = neighbourhoods(x, rows: rows, columns: columns)
        windows = windows + attention(norm(windows))
        let residual = windows.mean(axis: 1)
        let merged = preNorm(windows.reshaped(windows.dim(0), -1))
        return linear2(geluApproximate(linear1(merged))) + residual
    }
}

private final class MergerBlock: Module {
    @ModuleInfo(key: "pre_norm") var preNorm: LayerNorm
    @ModuleInfo(key: "linear_1") var linear1: Linear
    @ModuleInfo(key: "linear_2") var linear2: Linear
    init(_ size: Int, out: Int) {
        _preNorm.wrappedValue = LayerNorm(dimensions: size, eps: 1e-6)
        _linear1.wrappedValue = Linear(size, size)
        _linear2.wrappedValue = Linear(size, out)
    }
    func callAsFunction(_ x: MLXArray) -> MLXArray { linear2(geluApproximate(linear1(preNorm(x)))) }
}

private final class Merger: Module {
    @ModuleInfo var mlp: [MergerBlock]
    init(_ size: Int, out: Int) { _mlp.wrappedValue = [MergerBlock(size * 4, out: out)] }
    func callAsFunction(_ x: MLXArray, rows: Int, columns: Int) -> MLXArray {
        mlp[0](neighbourhoods(x, rows: rows, columns: columns).reshaped(rows * columns / 4, -1))
    }
}

// MARK: - Model

private final class Language: Module {
    @ModuleInfo var model: Qwen35Language.Model
    @ModuleInfo(key: "lm_head") var head: Linear
    init(_ text: Qwen35Configuration.TextConfiguration) {
        _model.wrappedValue = Qwen35Language.Model(text)
        _head.wrappedValue = Linear(text.hiddenSize, text.vocabularySize, bias: false)
    }

    /// The word embeddings, which the library keeps to itself; looked up each time because quantization replaces it.
    var embedding: Embedding {
        model.namedModules().first { $0.0 == "embed_tokens" }!.1 as! Embedding
    }
}

/// The position the next text token takes, carried between calls over one cache.
private let nextPositionKey = LMOutput.Key<Int>("minicpmv.nextPosition")

final class MiniCPMVModel: Module, VLMModel {
    @ModuleInfo(key: "language_model") private var language: Language
    @ModuleInfo(key: "vision_tower") private var vision: VisionTower
    @ModuleInfo(key: "vit_merger") private var vitMerger: VitMerger
    @ModuleInfo private var merger: Merger
    let config: MiniCPMVConfiguration
    /// A JANG bundle stores the convolutions in MLX layout but the norm weights as the original checkpoint does.
    var normsAsPublished = false

    init(_ config: MiniCPMVConfiguration) {
        self.config = config
        _language.wrappedValue = Language(config.text)
        _vision.wrappedValue = VisionTower(config.vision)
        _vitMerger.wrappedValue = VitMerger(config.vision)
        _merger.wrappedValue = Merger(config.vision.hidden_size, out: config.text.hiddenSize)
    }

    var vocabularySize: Int { config.text.vocabularySize }
    var loraLayers: [Module] { [] }

    func newCache(parameters: GenerateParameters?) throws -> [KVCache] {
        try config.layerTypes.map { $0 == "linear_attention" ? MambaCache() : try makeAttentionKVCache(parameters: parameters) }
    }

    /// Tokens already in [cache], read from an attention layer.
    private func cachedTokens(_ cache: [KVCache]?) -> Int {
        guard let cache, let index = config.layerTypes.firstIndex(of: "full_attention"), index < cache.count else { return 0 }
        return cache[index].offset
    }

    /// One crop's features, `[grid rows/4 * grid columns/4, hidden]`.
    func features(patches: MLXArray, rows: Int, columns: Int) -> MLXArray {
        var hidden = vision.embeddings(patches, rows: rows, columns: columns)
        var (rows, columns) = (rows, columns)
        for (index, layer) in vision.encoder.layers.enumerated() {
            hidden = layer(hidden)
            if index == config.insertLayer {
                hidden = vitMerger(hidden[0], rows: rows, columns: columns).expandedDimensions(axis: 0)
                (rows, columns) = (rows / 2, columns / 2)
            }
        }
        return merger(vision.norm(hidden)[0], rows: rows, columns: columns)
    }

    /// Text embeddings with the pictures' features written over their placeholders.
    private func embeddings(_ ids: MLXArray, tokens: [Int], image: LMInput.ProcessedImage?) throws -> MLXArray {
        let embedded = language.embedding(ids)
        let places = tokens.indices.filter { tokens[$0] == config.markers.image }
        guard let image, let frames = image.frames, !places.isEmpty else { return embedded }
        var offset = 0
        var crops: [MLXArray] = []
        let dtype = vision.embeddings.patchEmbedding.weight.dtype
        for frame in frames {
            // Stop, or leaving the foreground (where GPU work is forbidden), ends the picture between crops.
            try Task.checkCancellation()
            let count = frame.h * frame.w
            let patches = image.pixels[offset..<(offset + count)].asType(dtype)
            let encoded = features(patches: patches, rows: frame.h, columns: frame.w)
            // One crop at a time keeps the vision tower's peak memory to one crop.
            eval(encoded)
            crops.append(encoded)
            offset += count
        }
        let all = concatenated(crops, axis: 0).asType(embedded.dtype)
        precondition(all.dim(0) == places.count, "picture features do not match their placeholders")
        let merged = embedded[0]
        merged[MLXArray(places.map { Int32($0) })] = all
        return merged.expandedDimensions(axis: 0)
    }

    private func run(_ ids: MLXArray, embedded: MLXArray?, positions: [Int32]?, cache: [KVCache]?) -> MLXArray {
        let positionIds = positions.map { MLXArray($0, [3, 1, $0.count / 3]) }
        return language.model(ids, inputsEmbeds: embedded, cache: cache, positionIds: positionIds)
    }

    func prepare(_ input: LMInput, cache: [KVCache], state: LMOutput.State?, prefill: PrefillParameters) throws -> PrepareResult {
        let ids = input.text.tokens.ndim == 1 ? input.text.tokens[.newAxis, 0...] : input.text.tokens
        let tokens = ids.asArray(Int32.self).map { Int($0) }
        let cached = cachedTokens(cache)
        let start = cached == 0 ? 0 : (state?[nextPositionKey] ?? cached)
        let grids = (input.image?.frames ?? []).map { (rows: $0.h, columns: $0.w) }
        let positions = MiniCPMVCanvas.positions(ids: tokens, start: start, grids: grids, markers: config.markers)
        let embedded = try embeddings(ids, tokens: tokens, image: input.image)

        func forward(_ range: Range<Int>) -> MLXArray {
            let flat = [positions.t, positions.h, positions.w].flatMap { $0[range].map { Int32($0) } }
            return run(ids[0..., range], embedded: embedded[0..., range, 0...], positions: flat, cache: cache)
        }
        let done = try prefill.forEachChunk(total: tokens.count) { range in
            _ = forward(range)
            eval(cache)
        }
        let hidden = forward(done..<tokens.count)
        var next = LMOutput.State()
        next[nextPositionKey] = positions.next
        prefill.progress?(tokens.count, tokens.count)
        return .logits(LMOutput(logits: language.head(hidden[0..., (hidden.dim(1) - 1)..., 0...]), state: next))
    }

    func callAsFunction(_ input: LMInput.Text, cache: [KVCache]?, state: LMOutput.State?) -> LMOutput {
        let ids = input.tokens.ndim == 1 ? input.tokens[.newAxis, 0...] : input.tokens
        let length = ids.dim(1)
        let cached = cachedTokens(cache)
        let start = cached == 0 ? 0 : (state?[nextPositionKey] ?? cached)
        let one = (start..<(start + length)).map { Int32($0) }
        let hidden = run(ids, embedded: nil, positions: one + one + one, cache: cache)
        var next = state ?? LMOutput.State()
        next[nextPositionKey] = start + length
        return LMOutput(logits: language.head(hidden), state: next)
    }

    func callAsFunction(_ inputs: MLXArray, cache: [KVCache]?) -> MLXArray {
        callAsFunction(LMInput.Text(tokens: inputs), cache: cache, state: nil).logits
    }

    /// A checkpoint's tensor or layer name as the model's module path.
    static func path(_ name: String) -> String {
        var key = name
        if key.hasPrefix("model.") { key.removeFirst("model.".count) }
        if key.hasPrefix("vision_tower.vit_merger.") { key.removeFirst("vision_tower.".count) }
        else if key.hasPrefix("lm_head") { key = "language_model." + key }
        else if key.hasPrefix("language_model."), !key.hasPrefix("language_model.model."), !key.hasPrefix("language_model.lm_head") {
            key = "language_model.model." + key.dropFirst("language_model.".count)
        }
        return key
    }

    func sanitize(weights: [String: MLXArray]) throws -> [String: MLXArray] {
        // The published checkpoint keeps PyTorch layouts and names; a converted MLX one is already mapped.
        let raw = weights.contains { $0.key.contains("conv1d.weight") && $0.value.dim(-1) != 1 }
        let norms = [".input_layernorm.weight", ".post_attention_layernorm.weight", "model.norm.weight", ".q_norm.weight", ".k_norm.weight"]
        var out: [String: MLXArray] = [:]
        for (original, originalValue) in weights {
            if original.contains("position_ids") || original.contains("mtp") { continue }
            let key = Self.path(original)
            var value = originalValue
            if raw, key.contains("conv1d.weight"), value.ndim == 3, value.dim(-1) != 1 { value = value.movedAxis(source: 2, destination: 1) }
            if key.hasSuffix("patch_embedding.weight"), value.ndim == 4, value.dim(1) == 3 { value = value.transposed(0, 2, 3, 1) }
            if raw || normsAsPublished, key.hasPrefix("language_model."), value.ndim == 1, norms.contains(where: { key.hasSuffix($0) }) {
                value = value + MLXArray(1, dtype: value.dtype)
            }
            out[key] = value
        }
        return out
    }
}
