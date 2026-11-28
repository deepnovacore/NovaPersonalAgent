// Qwen's picture reader refuses a side under 32 pixels or a shape of 200:1 and beyond. Such a picture is kept in the
// conversation, so it would fail every later turn too: it is padded with white instead.
import Foundation

enum PictureShape {
    static func padded(width: Double, height: Double) -> (width: Double, height: Double) {
        func side(_ own: Double, beside other: Double) -> Double { max(own, 32, (other / 100).rounded(.up)) }
        return (side(width, beside: height), side(height, beside: width))
    }
}
