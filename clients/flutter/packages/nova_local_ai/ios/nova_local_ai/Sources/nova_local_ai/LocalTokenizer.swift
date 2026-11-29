// The model directory's tokenizer, as MLX takes it.
import Foundation
import MLXLMCommon
import Tokenizers

private struct TokenizerBridge: MLXLMCommon.Tokenizer, @unchecked Sendable {
    let upstream: any Tokenizers.Tokenizer
    /// Replaces the model's own chat template; see `ChatTemplate`.
    var template: String?
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) throws -> [Int] {
        do {
            guard let template else { return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext) }
            return try upstream.applyChatTemplate(
                messages: messages, chatTemplate: .literal(template), addGenerationPrompt: true, truncation: false, maxLength: nil,
                tools: tools, additionalContext: additionalContext)
        }
        catch Tokenizers.TokenizerError.missingChatTemplate { throw MLXLMCommon.TokenizerError.missingChatTemplate }
    }
}

struct TokenizerDirectory: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let published = try? String(contentsOf: directory.appendingPathComponent("chat_template.jinja"), encoding: .utf8)
        return TokenizerBridge(
            upstream: try await AutoTokenizer.from(modelFolder: directory), template: published.flatMap(ChatTemplate.keepingEmptyThoughts))
    }
}
