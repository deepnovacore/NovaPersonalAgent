// Turns chat messages and pictures into MiniCPM-V's tokens and patches.
import CoreImage
import Foundation
import MLX
import MLXLMCommon

struct MiniCPMVProcessor: UserInputProcessor {
    /// A phone reads at most this many slices of a large picture, besides its thumbnail.
    static let maxSlices = 4

    let tokenizer: any MLXLMCommon.Tokenizer
    let markers = MiniCPMVImage.Markers(image: 248056, imageStart: 248078, imageEnd: 248079, sliceStart: 248088, sliceEnd: 248089, newline: 198)

    func prepare(input: UserInput) async throws -> LMInput {
        var pictures: [UserInput.Image] = []
        let messages: [[String: any Sendable]]
        switch input.prompt {
        case .chat(let chat):
            messages = chat.map { message in
                pictures += message.images
                return Self.template(role: message.role.rawValue, content: message.content, pictures: message.images.count)
            }
        case .text(let text):
            pictures = input.images
            messages = [Self.template(role: "user", content: text, pictures: pictures.count)]
        case .messages(let raw):
            pictures = input.images
            messages = raw
        }
        let ids = try tokenizer.applyChatTemplate(messages: messages, tools: nil, additionalContext: input.additionalContext)

        var blocks: [[Int]] = []
        var values: [Float] = []
        var frames: [THW] = []
        for (number, picture) in pictures.enumerated() {
            let (crops, grid) = MiniCPMVImage.crops(try Self.rgb(picture.asCIImage()), maxSlices: Self.maxSlices)
            var tokens: [Int] = []
            for crop in crops {
                let patches = MiniCPMVImage.patches(crop)
                values += patches.values
                frames.append(THW(1, patches.rows, patches.columns))
                tokens.append(patches.rows * patches.columns / 16)
            }
            let name = tokenizer.encode(text: "<image_id>\(number)</image_id>", addSpecialTokens: false)
            blocks.append(MiniCPMVImage.placeholder(tokens: tokens, grid: grid, number: name, markers: markers))
        }

        var expanded: [Int] = []
        var used = 0
        for id in ids {
            guard id == markers.image else { expanded.append(id); continue }
            guard used < blocks.count else { throw LocalAiError("generation_failed", "The pictures do not match the prompt") }
            expanded += blocks[used]
            used += 1
        }
        guard used == blocks.count else { throw LocalAiError("generation_failed", "The pictures do not match the prompt") }

        let text = LMInput.Text(tokens: MLXArray(expanded.map { Int32($0) }).expandedDimensions(axis: 0))
        guard !frames.isEmpty else { return LMInput(text: text) }
        let size = MiniCPMVImage.patchSize
        let pixels = MLXArray(values, [values.count / (size * size * 3), size, size, 3])
        return LMInput(text: text, image: .init(pixels: pixels, frames: frames))
    }

    /// One message as the checkpoint's template takes it. The picture placeholder is a special token, so text a user
    /// typed may not spell it.
    private static func template(role: String, content: String, pictures: Int) -> [String: any Sendable] {
        let text = content.replacingOccurrences(of: "<|image_pad|>", with: "<image_pad>")
            .replacingOccurrences(of: "<|video_pad|>", with: "<video_pad>")
        guard pictures > 0 else { return ["role": role, "content": text] }
        var parts: [[String: any Sendable]] = Array(repeating: ["type": "image"], count: pictures)
        if !text.isEmpty { parts.append(["type": "text", "text": text]) }
        return ["role": role, "content": parts]
    }

    /// The picture's sRGB bytes, transparency on white.
    static func rgb(_ image: CIImage) throws -> MiniCPMVImage.Rgb {
        let bounds = image.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        guard width > 0, height > 0 else { throw LocalAiError("generation_failed", "The picture could not be decoded") }
        let flat = image.composited(over: CIImage(color: .white).cropped(to: bounds))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        CIContext(options: [.cacheIntermediates: false]).render(
            flat, toBitmap: &rgba, rowBytes: width * 4, bounds: bounds, format: .RGBA8, colorSpace: space)
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            pixels[index * 3] = rgba[index * 4]
            pixels[index * 3 + 1] = rgba[index * 4 + 1]
            pixels[index * 3 + 2] = rgba[index * 4 + 2]
        }
        return MiniCPMVImage.Rgb(width: width, height: height, pixels: pixels)
    }
}
