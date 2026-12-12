import XCTest
@testable import NovaLocalAiCore

final class ChatTemplateTests: XCTestCase {
    func testEarlierRepliesKeepTheEmptyThoughtOnlyWithThinkingOff() {
        let qwen = #"{%- else %}{{- '<|im_start|>' + message.role + '\n' + content }}{%- endif %}"#
        let kept = ChatTemplate.keepingEmptyThoughts(qwen)
        XCTAssertEqual(
            kept,
            #"{%- else %}{{- '<|im_start|>' + message.role + '\n' + ('<think>\n\n</think>\n\n' if enable_thinking is defined and enable_thinking is false else '') + content }}{%- endif %}"#)
        XCTAssertNil(ChatTemplate.keepingEmptyThoughts(#"{{- '<|im_start|>' + message.role + '\n<think>\n\n</think>\n\n' + content }}"#), "a template that already keeps it is left alone")
    }
}

#if canImport(MLXVLM)
import CoreImage
import MLXLMCommon
import MLXVLM

/// With NOVA_QWEN_DIR (a Qwen3.5 model directory of the catalog) and NOVA_PROMPT_CACHE_PICTURE, whose text says 三点半, both
/// through `TEST_RUNNER_`. The cache cannot be rewound, so a follow-up only skips what it has read when its prompt
/// starts with exactly the cached tokens. A turn that brings a new picture reads the conversation again.
final class PromptCacheTests: XCTestCase {
    func testFollowUpsReuseTheCacheAndAnswerAsAFreshOne() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["NOVA_QWEN_DIR"], let path = environment["NOVA_PROMPT_CACHE_PICTURE"] else {
            throw XCTSkip("NOVA_QWEN_DIR and NOVA_PROMPT_CACHE_PICTURE are not set")
        }
        let picture = UserInput.Image.ciImage(try XCTUnwrap(CIImage(contentsOf: URL(fileURLWithPath: path))))
        let container = ModelContainer(context: try await Qwen.load(
            from: URL(fileURLWithPath: directory, isDirectory: true), using: TokenizerDirectory()))
        var parameters = GenerateParameters()
        parameters.maxTokens = 40
        parameters.maxKVSize = 4096 // as the engine runs it
        parameters.temperature = 0
        func session(_ history: [Chat.Message]) -> ChatSession {
            ChatSession(
                container, instructions: "你是 NearSide。用中文简短回答。", history: history, generateParameters: parameters,
                processing: UserInput.Processing(maxPixels: 512 * 32 * 32), additionalContext: ["enable_thinking": false])
        }
        func ask(_ session: ChatSession, _ question: String, _ images: [UserInput.Image]) async throws -> (reply: String, cached: Int, read: Int) {
            var answer = (reply: "", cached: 0, read: 0)
            for try await item in session.streamDetails(to: question, images: images, videos: []) {
                if case .chunk(let text) = item { answer.reply += text }
                if case .info(let info) = item { (answer.cached, answer.read) = (info.cachedPromptTokenCount, info.promptTokenCount) }
            }
            return answer
        }

        let turns: [(String, [UserInput.Image])] = [
            ("记住这个数字：4821。", []), ("刚才的数字是多少？", []), ("几点开会？在哪里？", [picture]),
            ("联系人是谁？", []), ("刚才的数字是多少？", []), ("列三种水果，每行一个。", []), ("好的，谢谢。", [])
        ]
        let kept = session([])
        var history: [Chat.Message] = []
        var held = 0
        for (turn, (question, images)) in turns.enumerated() {
            let answer = try await ask(kept, question, images)
            let fresh = try await ask(session(history), question, images)
            print("turn \(turn): cached \(answer.cached), read \(answer.read) (fresh reads \(fresh.read)): \(answer.reply)")
            if turn > 0, images.isEmpty { XCTAssertGreaterThanOrEqual(answer.cached, held, "turn \(turn) read the conversation again") }
            XCTAssertEqual(answer.reply, fresh.reply, "turn \(turn) with the kept cache")
            // The engine keeps a session only while the app's trimmed history equals what it generated.
            XCTAssertEqual(answer.reply, answer.reply.trimmingCharacters(in: .whitespacesAndNewlines))
            held = answer.cached + answer.read
            history += [.user(question, images: images), .assistant(answer.reply)]
        }
    }
}
#endif
