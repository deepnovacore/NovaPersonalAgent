import XCTest
@testable import NovaLocalAiCore

#if canImport(MLXVLM)
import MLX
import MLXLMCommon
import MLXVLM

/// How far a quantized model drifts from its unquantized one, read through the app's own loaders, run by hand: with
/// NOVA_DRIFT_REFERENCE (the bf16 directory), NOVA_DRIFT_MODELS (directories, comma separated) and NOVA_DRIFT_KIND
/// (`qwen` or `minicpm`), through `TEST_RUNNER_`. Teacher-forced over one fixed chat, it prints each model's mean and
/// 95th-percentile KL(reference ‖ model) and how often their likeliest next token agrees. It asserts nothing.
final class QuantDriftTests: XCTestCase {
    static let chat: [Chat.Message] = [
        .system("你是啾啾。今天是 2026-11-30。在这里你只陪用户聊天，没有工具，不能联网、读写文件或操作手机。像朋友一样自然地聊，不要写括号里的动作、神态或旁白，只写你说出口的话。用户要你记待办、建日程或提醒时，不要假装已经做了。"),
        .user("你好？"),
        .assistant("嗨，小林！我是啾啾。今天想聊点什么？"),
        .user("讲个故事"),
        .assistant("好呀，给你讲个关于时间的小故事。从前有个钟表匠，他做了好多钟。有一天，他做了一个特别的钟，它不显示时间，只在你最需要的时候轻轻响一下。镇上的人一开始觉得它没用，后来才发现，它总在有人快要错过重要的事情之前响起。钟表匠笑着说：时间不用看，用心记就好。"),
        .user("我明天要面试，有点紧张，怎么准备比较好？"),
        .assistant("先别慌，紧张说明你在乎。今晚做三件事：第一，把简历上的每段经历都准备一个一分钟的小故事，讲清楚你做了什么、结果怎样；第二，查一下这家公司最近的产品和新闻，准备两个想问面试官的问题；第三，把衣服和路线定好，早点睡。明天提前十五分钟到，深呼吸几次就好。"),
        .user("Can you summarize that in English?"),
        .assistant("Sure. Tonight, prepare a one-minute story for each item on your résumé, read up on the company and think of two questions to ask, then lay out your clothes, plan the route and get some sleep. Tomorrow, arrive fifteen minutes early and take a few deep breaths."),
        .user("谢谢，那我晚上几点睡比较合适？"),
        .assistant("如果明天上午面试，最好十一点前躺下，保证七到八个小时睡眠。睡前一小时别刷手机，可以把明天要带的东西再过一遍，心里有底就更容易睡着。"),
    ]

    func testDriftFromTheUnquantizedModel() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let reference = environment["NOVA_DRIFT_REFERENCE"], let models = environment["NOVA_DRIFT_MODELS"] else {
            throw XCTSkip("NOVA_DRIFT_REFERENCE and NOVA_DRIFT_MODELS are not set")
        }
        let minicpm = environment["NOVA_DRIFT_KIND"] == "minicpm"
        func load(_ path: String) async throws -> ModelContext {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            return minicpm
                ? try await MiniCPMV.load(from: url, using: TokenizerDirectory())
                : try await Qwen.load(from: url, using: TokenizerDirectory())
        }
        func tokens(_ context: ModelContext, _ chat: [Chat.Message]) async throws -> [Int32] {
            let input = try await context.processor.prepare(input: UserInput(chat: chat, additionalContext: ["enable_thinking": false]))
            // The processor always adds the assistant's opening; after the full chat it is only scored, harmlessly.
            return input.text.tokens.reshaped(-1).asArray(Int32.self)
        }
        func logProbabilities(_ context: ModelContext, _ ids: [Int32], from start: Int) throws -> MLXArray {
            let model = context.model
            let logits = model(MLXArray(ids)[.newAxis, 0...], cache: try model.newCache(parameters: nil))[0, (start - 1)..<(ids.count - 1), 0...]
                .asType(.float32)
            let result = logits - logSumExp(logits, axis: -1, keepDims: true)
            eval(result)
            return result
        }

        var context: ModelContext? = try await load(reference)
        let ids = try await tokens(context!, Self.chat)
        let start = try await tokens(context!, Array(Self.chat.prefix(2))).count
        let expected = try logProbabilities(context!, ids, from: start)
        context = nil
        print("reference \(reference): \(expected.dim(0)) positions of \(ids.count) tokens")
        for path in models.split(separator: ",").map(String.init) {
            var model: ModelContext? = try await load(path)
            let actual = try logProbabilities(model!, ids, from: start)
            model = nil
            let width = min(expected.dim(1), actual.dim(1))
            let p = expected[0..., ..<width], q = actual[0..., ..<width]
            let kl = (exp(p) * (p - q)).sum(axis: -1)
            let agree = (argMax(p, axis: -1) .== argMax(q, axis: -1)).asType(.float32).mean().item(Float.self)
            let sorted = kl.asArray(Float.self).sorted()
            print(String(
                format: "DRIFT %@: KL mean %.4f  p95 %.4f  top1 %.1f%%", path.split(separator: "/").last.map(String.init) ?? path,
                kl.mean().item(Float.self), sorted[Int(Double(sorted.count) * 0.95)], agree * 100))
        }
    }
}
#endif
