// A Qwen3.5 model as the engine runs it: reading pictures, and keeping its cache from one turn to the next.
import Foundation
import MLX
import MLXLMCommon
import MLXVLM

enum Qwen {
    static func load(from directory: URL, using tokenizerLoader: any TokenizerLoader) async throws -> ModelContext {
        var context = try await VLMModelFactory.shared.load(from: directory, using: tokenizerLoader)
        context.processor = UnmaskedProcessor(base: context.processor)
        return context
    }
}

/// The library reads a whole conversation again whenever its input carries an attention mask, and the picture
/// processor marks every token of one prompt as to be attended to. Such a mask says nothing, so it is left out.
private struct UnmaskedProcessor: UserInputProcessor {
    let base: any UserInputProcessor

    func prepare(input: UserInput) async throws -> LMInput {
        let prepared = try await base.prepare(input: input)
        guard let mask = prepared.text.mask else { return prepared }
        try Task.checkCancellation() // reading the mask is GPU work, forbidden in the background
        guard MLX.all(mask).item(Bool.self) else { return prepared }
        return LMInput(
            text: .init(tokens: prepared.text.tokens), image: prepared.image, video: prepared.video,
            audio: prepared.audio, multimodalTokenTypes: prepared.multimodalTokenTypes)
    }
}
