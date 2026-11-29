import XCTest
@testable import NovaLocalAiCore

private let markers = MiniCPMVImage.Markers(image: 9, imageStart: 1, imageEnd: 2, sliceStart: 3, sliceEnd: 4, newline: 5)

/// Values below were produced by the reference implementation (mlx-vlm 0.8.1).
final class MiniCPMVImageTests: XCTestCase {
    func testResizeAndGridFollowTheReference() {
        let small = MiniCPMVImage.bestResize(width: 400, height: 300, allowUpscale: true)
        XCTAssertEqual([small.width, small.height], [504, 392])
        XCTAssertNil(MiniCPMVImage.slicedGrid(width: 400, height: 300, maxSlices: 4))
        let wide = MiniCPMVImage.slicedGrid(width: 1280, height: 720, maxSlices: 4)!
        XCTAssertEqual([wide.columns, wide.rows], [3, 1])
        let photo = MiniCPMVImage.slicedGrid(width: 4032, height: 3024, maxSlices: 4)!
        XCTAssertEqual([photo.columns, photo.rows], [2, 2])
        let tall = MiniCPMVImage.slicedGrid(width: 1179, height: 2556, maxSlices: 4)!
        XCTAssertEqual([tall.columns, tall.rows], [1, 3])
    }

    func testCropsAreThumbnailThenSlices() {
        let image = MiniCPMVImage.Rgb(width: 1280, height: 720, pixels: [UInt8](repeating: 200, count: 1280 * 720 * 3))
        let (crops, grid) = MiniCPMVImage.crops(image, maxSlices: 4)
        XCTAssertEqual(grid?.columns, 3)
        XCTAssertEqual(crops.map { [$0.width, $0.height] }, [[616, 336], [336, 560], [336, 560], [336, 560]])
        XCTAssertTrue(crops.allSatisfy { $0.width % 56 == 0 && $0.height % 56 == 0 })
        XCTAssertTrue(crops.allSatisfy { $0.pixels.allSatisfy { $0 == 200 } }, "resampling keeps a flat colour")
        XCTAssertEqual(MiniCPMVImage.patches(crops[0]).values.first!, 200.0 / 255 * 2 - 1, accuracy: 1e-6)
    }

    func testNarrowPicturesArePaddedToAShapeQwenReads() {
        for (width, height) in [(1280.0, 16.0), (16, 1280), (20, 20), (8192, 1)] {
            let size = PictureShape.padded(width: width, height: height)
            XCTAssertGreaterThanOrEqual(min(size.width, size.height), 32)
            XCTAssertLessThan(max(size.width, size.height) / min(size.width, size.height), 200)
            XCTAssertTrue(size.width >= width && size.height >= height)
        }
        let ordinary = PictureShape.padded(width: 1179, height: 2556)
        XCTAssertEqual([ordinary.width, ordinary.height], [1179, 2556])
    }

    func testPlaceholderLayout() {
        let ids = MiniCPMVImage.placeholder(tokens: [2, 1, 1, 1, 1], grid: (2, 2), number: [7], markers: markers)
        XCTAssertEqual(ids, [7, 1, 9, 9, 2, 3, 9, 4, 3, 9, 4, 5, 3, 9, 4, 3, 9, 4])
        XCTAssertEqual(MiniCPMVImage.placeholder(tokens: [1], grid: nil, number: [], markers: markers), [1, 9, 2])
    }

    func testTextTakesConsecutivePositionsFromTheStart() {
        let positions = MiniCPMVCanvas.positions(ids: [100, 101, 102], start: 5, grids: [], markers: markers)
        XCTAssertEqual(positions.t, [5, 6, 7])
        XCTAssertEqual(positions.h, positions.t)
        XCTAssertEqual(positions.next, 8)
    }
}

#if canImport(MLXVLM)
import CoreImage
import MLX
import MLXLMCommon
import MLXVLM
import Tokenizers

private struct Bridge: MLXLMCommon.Tokenizer, @unchecked Sendable {
    let upstream: any Tokenizers.Tokenizer
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) throws -> [Int] {
        try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
    }
}

private struct Loader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        Bridge(upstream: try await AutoTokenizer.from(modelFolder: directory))
    }
}

/// Compares the port with `tool/minicpm_reference.py` on the real weights. Set NOVA_MINICPM_DIR (the model
/// directory) and NOVA_MINICPM_REFERENCE (the script's output directory), both through `TEST_RUNNER_`.
final class MiniCPMVParityTests: XCTestCase {
    /// With NOVA_MINICPM_QUANTIZED (the catalog's quantized files) and NOVA_MINICPM_PICTURE, whose text says 三点半.
    func testLoadsThePublishedQuantizedWeights() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["NOVA_MINICPM_QUANTIZED"], let path = environment["NOVA_MINICPM_PICTURE"] else {
            throw XCTSkip("NOVA_MINICPM_QUANTIZED and NOVA_MINICPM_PICTURE are not set")
        }
        MLX.Memory.cacheLimit = 20 * 1024 * 1024
        MLX.Memory.clearCache()
        MLX.Memory.peakMemory = 0
        let before = MLX.Memory.activeMemory
        let context = try await MiniCPMV.load(from: URL(fileURLWithPath: directory), using: Loader())
        let loaded = MLX.Memory.activeMemory - before
        print("memory: weights \(loaded / 1_000_000) MB, peak while loading \(MLX.Memory.peakMemory / 1_000_000) MB")
        XCTAssertLessThan(loaded, 2_000_000_000)

        var parameters = GenerateParameters()
        parameters.maxTokens = 80
        parameters.maxKVSize = 4096 // as the engine runs it
        parameters.temperature = 0
        let session = ChatSession(context, generateParameters: parameters, additionalContext: ["enable_thinking": false])
        let picture = try XCTUnwrap(CIImage(contentsOf: URL(fileURLWithPath: path)))
        MLX.Memory.peakMemory = 0
        var answer = ""
        let started = Date()
        for try await chunk in session.streamResponse(to: "几点开会？在哪里？", images: [.ciImage(picture)], videos: []) { answer += chunk }
        print("answer (\(String(format: "%.1f", Date().timeIntervalSince(started)))s): \(answer)")
        print("memory: peak with a picture \(MLX.Memory.peakMemory / 1_000_000) MB")
        XCTAssertTrue(answer.contains("302"))
        var followUp = ""
        for try await chunk in session.streamResponse(to: "联系人是谁？") { followUp += chunk }
        print("follow-up: \(followUp)")
        XCTAssertTrue(followUp.contains("王敏"))
    }

    func testMatchesTheReference() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["NOVA_MINICPM_DIR"], let reference = environment["NOVA_MINICPM_REFERENCE"] else {
            throw XCTSkip("NOVA_MINICPM_DIR and NOVA_MINICPM_REFERENCE are not set")
        }
        struct Expected: Decodable { let question: String, picture: String, grids: [[Int]], answer: String }
        let expected = try JSONDecoder().decode(Expected.self, from: Data(contentsOf: URL(fileURLWithPath: reference + "/reference.json")))
        let arrays = try MLX.loadArrays(url: URL(fileURLWithPath: reference + "/reference.safetensors"))

        let context = try await MiniCPMV.load(from: URL(fileURLWithPath: directory), using: Loader())
        let model = try XCTUnwrap(context.model as? MiniCPMVModel)
        let picture = try XCTUnwrap(CIImage(contentsOf: URL(fileURLWithPath: expected.picture)))
        let input = try await context.processor.prepare(input: UserInput(
            chat: [.user(expected.question, images: [.ciImage(picture)])], additionalContext: ["enable_thinking": false]))

        let ids = input.text.tokens.reshaped(-1).asArray(Int32.self)
        XCTAssertEqual(ids, arrays["ids"]!.asArray(Int32.self), "tokens")
        let image = try XCTUnwrap(input.image)
        XCTAssertEqual(image.frames?.map { [$0.h, $0.w] }, expected.grids, "crop grids")
        let patches = arrays["patches"]!
        XCTAssertEqual(image.pixels.shape, patches.shape)
        let pixelError = abs(image.pixels - patches)
        print("pixels: mean error \(pixelError.mean().item(Float.self)), max \(pixelError.max().item(Float.self))")
        XCTAssertLessThan(pixelError.mean().item(Float.self), 0.01)

        // The reference's own pixels, so the network is compared without the picture decoder's differences.
        func featureError(_ type: DType, against name: String) -> Float {
            var offset = 0
            var features: [MLXArray] = []
            for grid in expected.grids {
                let count = grid[0] * grid[1]
                features.append(model.features(patches: patches[offset..<(offset + count)].asType(type), rows: grid[0], columns: grid[1]).asType(.float32))
                offset += count
            }
            let actual = concatenated(features, axis: 0)
            XCTAssertEqual(actual.shape, arrays[name]!.shape)
            return (abs(actual - arrays[name]!).mean() / abs(arrays[name]!).mean()).item(Float.self)
        }
        // In bfloat16 the reference itself sits about 3% from its own float32 features.
        let half = featureError(.bfloat16, against: "features")
        print("vision features bfloat16: relative error \(half)")
        XCTAssertLessThan(half, 0.04)

        let positions = MiniCPMVCanvas.positions(
            ids: ids.map { Int($0) }, start: 0, grids: expected.grids.map { (rows: $0[0], columns: $0[1]) }, markers: model.config.markers)
        XCTAssertEqual((positions.t + positions.h + positions.w).map { Int32($0) }, arrays["positions"]!.reshaped(-1).asArray(Int32.self), "positions")

        let referenceInput = LMInput(
            text: input.text, image: .init(pixels: patches.asType(.bfloat16), frames: image.frames))
        let cache = try model.newCache(parameters: nil)
        guard case .logits(let output) = try model.prepare(referenceInput, cache: cache, state: nil, prefill: PrefillParameters()) else {
            return XCTFail("expected logits")
        }
        let logits = output.logits.reshaped(-1).asType(.float32)
        let top = argSort(logits)[(logits.dim(0) - 5)...].asArray(Int32.self)
        let referenceTop = argSort(arrays["logits"]!)[(logits.dim(0) - 5)...].asArray(Int32.self)
        let logitError = abs(logits - arrays["logits"]!).mean().item(Float.self)
        print("logits: mean error \(logitError), top5 \(top) reference \(referenceTop)")
        XCTAssertEqual(top.last, referenceTop.last)

        var parameters = GenerateParameters()
        parameters.maxTokens = 40
        parameters.maxKVSize = 4096
        parameters.temperature = 0
        let session = ChatSession(context, generateParameters: parameters, additionalContext: ["enable_thinking": false])
        var answer = ""
        for try await chunk in session.streamResponse(to: expected.question, images: [.ciImage(picture)], videos: []) { answer += chunk }
        print("answer: \(answer)\nreference: \(expected.answer)")
        XCTAssertFalse(answer.isEmpty)
        var followUp = ""
        for try await chunk in session.streamResponse(to: "再说一遍，只说主角是什么。") { followUp += chunk }
        print("follow-up: \(followUp)")
        XCTAssertFalse(followUp.isEmpty)

        // Last, since it changes the weights: in float32 the port and the reference agree closely.
        model.apply { $0.dtype == .bfloat16 ? $0.asType(.float32) : $0 }
        let full = featureError(.float32, against: "features32")
        print("vision features float32: relative error \(full)")
        XCTAssertLessThan(full, 0.002)
    }
}
#endif
