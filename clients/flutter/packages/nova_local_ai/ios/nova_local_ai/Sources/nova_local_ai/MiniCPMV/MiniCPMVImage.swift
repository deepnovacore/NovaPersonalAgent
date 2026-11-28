// Image slicing and preprocessing of MiniCPM-V 4.7, ported from mlx-vlm 0.8.1
// (models/minicpmv4_6/processing_minicpmv4_6.py, MIT License). Free of MLX so it can be tested.
import Foundation

enum MiniCPMVImage {
    static let patchSize = 14
    static let scaleResolution = 448
    /// A crop's sides are multiples of this, so 16x token compression divides evenly.
    private static let mergeSize = patchSize * 4

    /// An 8-bit RGB picture, rows first.
    struct Rgb: Equatable {
        let width: Int, height: Int
        var pixels: [UInt8]

        func crop(x: Int, y: Int, width: Int, height: Int) -> Rgb {
            var out = [UInt8]()
            out.reserveCapacity(width * height * 3)
            for row in y..<(y + height) {
                let start = (row * self.width + x) * 3
                out += pixels[start..<(start + width * 3)]
            }
            return Rgb(width: width, height: height, pixels: out)
        }
    }

    /// Python's `round` goes half to even.
    private static func ensureDivide(_ length: Double, _ divisor: Int) -> Int {
        max(Int((length / Double(divisor)).rounded(.toNearestOrEven)) * divisor, divisor)
    }

    static func bestResize(width: Double, height: Double, allowUpscale: Bool) -> (width: Int, height: Int) {
        var width = width, height = height
        let scale = Double(scaleResolution)
        if width * height > scale * scale || allowUpscale {
            let ratio = width / max(height, 1)
            height = (scale / max(ratio, 1e-6).squareRoot()).rounded(.towardZero)
            width = (height * ratio).rounded(.towardZero)
        }
        return (ensureDivide(width, mergeSize), ensureDivide(height, mergeSize))
    }

    /// How a large picture is cut: (columns, rows), or nil when one crop is enough.
    static func slicedGrid(width: Int, height: Int, maxSlices: Int) -> (columns: Int, rows: Int)? {
        let ratio = Double(width * height) / Double(scaleResolution * scaleResolution)
        let multiple = min(Int(ratio.rounded(.up)), maxSlices)
        if multiple <= 1 { return nil }
        let logRatio = log(Double(width) / max(Double(height), 1))
        var best = (columns: 1, rows: 1)
        var smallest = Double.infinity
        for count in [multiple - 1, multiple, multiple + 1] where count != 1 && count <= maxSlices {
            for columns in 1...count where count % columns == 0 {
                let error = abs(logRatio - log(Double(columns) / Double(count / columns)))
                if error < smallest {
                    best = (columns, count / columns)
                    smallest = error
                }
            }
        }
        return best
    }

    /// The crops the model reads: a thumbnail of the whole picture, then its slices row by row.
    static func crops(_ image: Rgb, maxSlices: Int) -> (crops: [Rgb], grid: (columns: Int, rows: Int)?) {
        guard let grid = slicedGrid(width: image.width, height: image.height, maxSlices: maxSlices) else {
            let size = bestResize(width: Double(image.width), height: Double(image.height), allowUpscale: true)
            return ([resize(image, width: size.width, height: size.height)], nil)
        }
        let thumbnail = bestResize(width: Double(image.width), height: Double(image.height), allowUpscale: false)
        let refinedWidth = ensureDivide(Double(image.width), grid.columns)
        let refinedHeight = ensureDivide(Double(image.height), grid.rows)
        let cell = bestResize(
            width: Double(refinedWidth) / Double(grid.columns), height: Double(refinedHeight) / Double(grid.rows),
            allowUpscale: true)
        let refined = resize(image, width: cell.width * grid.columns, height: cell.height * grid.rows)
        var crops = [resize(image, width: thumbnail.width, height: thumbnail.height)]
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                crops.append(refined.crop(x: column * cell.width, y: row * cell.height, width: cell.width, height: cell.height))
            }
        }
        return (crops, grid)
    }

    /// A crop as `[patches, 14, 14, 3]` values in -1...1, patches in raster order.
    static func patches(_ crop: Rgb) -> (values: [Float], rows: Int, columns: Int) {
        let size = patchSize
        let rows = crop.height / size, columns = crop.width / size
        var values = [Float]()
        values.reserveCapacity(rows * columns * size * size * 3)
        for row in 0..<rows {
            for column in 0..<columns {
                for y in 0..<size {
                    let start = ((row * size + y) * crop.width + column * size) * 3
                    for offset in 0..<(size * 3) {
                        values.append((Float(crop.pixels[start + offset]) / 255 - 0.5) / 0.5)
                    }
                }
            }
        }
        return (values, rows, columns)
    }

    /// Pillow's bicubic resampling (a = -0.5, antialiased when shrinking): horizontal pass, then vertical, each
    /// rounded to 8 bits, so crops match the reference implementation's.
    static func resize(_ image: Rgb, width: Int, height: Int) -> Rgb {
        var current = image
        if width != current.width { current = resample(current, size: width, horizontal: true) }
        if height != current.height { current = resample(current, size: height, horizontal: false) }
        return current
    }

    private static func resample(_ image: Rgb, size: Int, horizontal: Bool) -> Rgb {
        let source = horizontal ? image.width : image.height
        let scale = Double(source) / Double(size)
        let filterScale = max(scale, 1)
        let support = 2 * filterScale
        func bicubic(_ value: Double) -> Double {
            let x = abs(value), a = -0.5
            if x < 1 { return ((a + 2) * x - (a + 3)) * x * x + 1 }
            if x < 2 { return (((x - 5) * x + 8) * x - 4) * a }
            return 0
        }
        var starts = [Int](), weights = [[Double]]()
        for index in 0..<size {
            let center = (Double(index) + 0.5) * scale
            let low = max(Int(center - support + 0.5), 0)
            let high = min(Int(center + support + 0.5), source)
            var row = (low..<high).map { bicubic((Double($0) - center + 0.5) / filterScale) }
            let total = row.reduce(0, +)
            if total != 0 { row = row.map { $0 / total } }
            starts.append(low)
            weights.append(row)
        }
        let width = horizontal ? size : image.width
        let height = horizontal ? image.height : size
        var out = [UInt8](repeating: 0, count: width * height * 3)
        image.pixels.withUnsafeBufferPointer { input in
            for y in 0..<height {
                for x in 0..<width {
                    let along = horizontal ? x : y
                    for channel in 0..<3 {
                        var sum = 0.0
                        for (offset, weight) in weights[along].enumerated() {
                            let position = starts[along] + offset
                            let index = horizontal ? (y * image.width + position) : (position * image.width + x)
                            sum += Double(input[index * 3 + channel]) * weight
                        }
                        out[(y * width + x) * 3 + channel] = UInt8(max(0, min(255, (sum + 0.5).rounded(.down))))
                    }
                }
            }
        }
        return Rgb(width: width, height: height, pixels: out)
    }

    /// Token ids around a picture's features.
    struct Markers {
        let image, imageStart, imageEnd, sliceStart, sliceEnd, newline: Int
    }

    /// What replaces one image placeholder: its number, the thumbnail, then each slice, rows split by newlines.
    /// [tokens] is the feature count of each crop.
    static func placeholder(tokens: [Int], grid: (columns: Int, rows: Int)?, number: [Int], markers: Markers) -> [Int] {
        func block(_ count: Int, _ start: Int, _ end: Int) -> [Int] {
            [start] + [Int](repeating: markers.image, count: count) + [end]
        }
        var ids = number + block(tokens[0], markers.imageStart, markers.imageEnd)
        guard let grid else { return ids }
        let slice = block(tokens.count > 1 ? tokens[1] : 0, markers.sliceStart, markers.sliceEnd)
        for row in 0..<grid.rows {
            for _ in 0..<grid.columns { ids += slice }
            if row != grid.rows - 1 { ids.append(markers.newline) }
        }
        return ids
    }
}
