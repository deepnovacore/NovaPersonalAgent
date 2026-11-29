// A KV cache is only reused when the next prompt starts with exactly what is in it, and Qwen3.5's hybrid cache cannot
// be rewound. With thinking off its reply is generated after an empty thought, which the published template then drops
// from earlier replies, so every follow-up read the whole conversation again. Earlier replies keep it, as MiniCPM-V's
// template does.
import Foundation

enum ChatTemplate {
    /// How Qwen3.5's template writes an earlier reply.
    private static let earlierReply = #"{{- '<|im_start|>' + message.role + '\n' + content }}"#
    private static let keptThought = #"{{- '<|im_start|>' + message.role + '\n' + ('<think>\n\n</think>\n\n' if enable_thinking is defined and enable_thinking is false else '') + content }}"#

    /// [template] with the empty thought kept, or nil when it has no such line.
    static func keepingEmptyThoughts(_ template: String) -> String? {
        guard template.contains(earlierReply) else { return nil }
        return template.replacingOccurrences(of: earlierReply, with: keptThought)
    }
}
