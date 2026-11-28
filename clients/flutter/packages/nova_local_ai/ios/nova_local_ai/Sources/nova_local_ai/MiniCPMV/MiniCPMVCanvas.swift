// MiniCPM-V 4.7's canvas M-RoPE: image thumbnails and slices share a 3-D canvas. Ported from mlx-vlm 0.8.1
// (models/minicpmv4_7/rope.py, MIT License; adapted there from Transformers, Apache-2.0). Still images only.
import Foundation

enum MiniCPMVCanvas {
    struct Positions: Equatable {
        /// The time, height and width position of every token.
        var t: [Int], h: [Int], w: [Int]
        /// The position the token after this sequence takes.
        var next: Int
    }

    /// Positions of [ids], whose first token is at [start]. [grids] is the patch grid (rows, columns) of every crop
    /// in the order its features appear; [merge] is the patches per token along a side (4 for 16x compression).
    static func positions(ids: [Int], start: Int, grids: [(rows: Int, columns: Int)], markers: MiniCPMVImage.Markers, merge: Int = 4) -> Positions {
        let count = ids.count
        var t = [Int](repeating: 0, count: count), h = t, w = t
        var current = start
        var index = 0
        var gridIndex = 0
        func nextGrid() -> (rows: Int, columns: Int) {
            defer { gridIndex += 1 }
            return gridIndex < grids.count ? grids[gridIndex] : (merge, merge)
        }
        func set(_ at: Int, _ time: Int, _ height: Int, _ width: Int) {
            t[at] = time; h[at] = height; w[at] = width
        }
        func fillText(_ range: Range<Int>) {
            for position in range { set(position, current, current, current); current += 1 }
        }
        /// A crop's tokens spread over [canvas] rows and columns from the offset.
        func place(_ range: Range<Int>, origin: Int, grid: (rows: Int, columns: Int), canvas: (rows: Int, columns: Int)?, offset: (rows: Int, columns: Int)) {
            let rows = grid.rows / merge, columns = grid.columns / merge
            let rowCoordinates = spread((canvas?.rows ?? rows) - 1, rows)
            let columnCoordinates = spread((canvas?.columns ?? columns) - 1, columns)
            for (n, position) in range.enumerated() where columns > 0 && n < rows * columns {
                set(position, origin, origin + rowCoordinates[n / columns] + offset.rows, origin + columnCoordinates[n % columns] + offset.columns)
            }
        }

        for group in groups(ids: ids, markers: markers) {
            if group.start > index { fillText(index..<group.start) }
            var cursor = group.start
            for frame in group.frames {
                let thumbnailGrid = nextGrid()
                let frameStart = frame.thumbnail.lowerBound - 1
                if frameStart > cursor {
                    let length = frameStart - cursor
                    for position in cursor..<frameStart {
                        let value = current + position - cursor
                        set(position, value, value, value)
                    }
                    current += length + 1
                }
                let frameEnd = min(frame.end, group.end)
                let origin = current
                let halo = max(origin - 1, 0)
                var slice = (rows: 0, columns: 0)
                var rows = 0, columns = 0
                var firstSliceGrid = (rows: 0, columns: 0)
                var canvas = (rows: thumbnailGrid.rows / merge, columns: thumbnailGrid.columns / merge)
                if !frame.slices.isEmpty {
                    columns = frame.slices.count
                    for k in 0..<(frame.slices.count - 1) where frame.slices[k + 1].lowerBound - frame.slices[k].upperBound > 2 {
                        columns = k + 1
                        break
                    }
                    rows = frame.slices.count / columns
                    if rows * columns != frame.slices.count { rows = 1; columns = frame.slices.count }
                    firstSliceGrid = nextGrid()
                    slice = (firstSliceGrid.rows / merge, firstSliceGrid.columns / merge)
                    canvas = (rows * slice.rows, columns * slice.columns)
                }
                for position in frameStart..<frameEnd { set(position, origin, origin, origin) }
                h[frameStart] = halo
                w[frameStart] = halo
                if frame.thumbnail.upperBound < frameEnd {
                    h[frame.thumbnail.upperBound] = origin + canvas.rows
                    w[frame.thumbnail.upperBound] = origin + canvas.columns
                }
                place(frame.thumbnail, origin: origin, grid: thumbnailGrid, canvas: canvas, offset: (0, 0))
                for (k, range) in frame.slices.enumerated() {
                    let offset = (rows: k / columns * slice.rows, columns: k % columns * slice.columns)
                    let grid = k == 0 ? firstSliceGrid : nextGrid()
                    let marker = range.lowerBound - 1
                    if marker >= frameStart {
                        h[marker] = origin + offset.rows
                        w[marker] = origin + offset.columns
                    }
                    if range.upperBound < frameEnd {
                        h[range.upperBound] = origin + offset.rows + grid.rows / merge - 1
                        w[range.upperBound] = origin + offset.columns + grid.columns / merge - 1
                    }
                    place(range, origin: origin, grid: grid, canvas: nil, offset: offset)
                }
                if frame.slices.count > 1 {
                    for k in 0..<(frame.slices.count - 1) {
                        let gapStart = frame.slices[k].upperBound, gapEnd = frame.slices[k + 1].lowerBound
                        if gapEnd - gapStart <= 2 { continue }
                        for newline in (gapStart + 1)..<(gapEnd - 1) {
                            h[newline] = origin + (k / columns + 1) * slice.rows - 1
                            w[newline] = origin + columns * slice.columns
                        }
                    }
                }
                current = origin + max(canvas.rows, canvas.columns) + 1
                cursor = frameEnd
            }
            if cursor < group.end {
                fillText(cursor..<group.end)
            }
            index = group.end
        }
        if index < count { fillText(index..<count) }
        return Positions(t: t, h: h, w: w, next: max(t.max() ?? start - 1, h.max() ?? start - 1, w.max() ?? start - 1) + 1)
    }

    /// numpy's `rint(linspace(0, last, count))`.
    private static func spread(_ last: Int, _ count: Int) -> [Int] {
        guard count > 1 else { return count == 1 ? [0] : [] }
        let step = Double(last) / Double(count - 1)
        return (0..<count).map { Int((Double($0) * step).rounded(.toNearestOrEven)) }
    }

    private struct Frame { let thumbnail: Range<Int>; var end: Int; var slices: [Range<Int>] }
    private struct Group { let start: Int; var end: Int; var frames: [Frame] }

    /// The pictures of a sequence: each frame's thumbnail and slice token runs, neighbouring frames grouped.
    private static func groups(ids: [Int], markers: MiniCPMVImage.Markers) -> [Group] {
        let structural: Set<Int> = [markers.sliceStart, markers.sliceEnd, markers.imageStart, markers.imageEnd, markers.newline]
        var groups: [Group] = []
        var previousEnd = 0
        var open = false
        var index = 0
        while index < ids.count {
            guard ids[index] == markers.image else { index += 1; continue }
            var end = index
            while end < ids.count, ids[end] == markers.image { end += 1 }
            let run = index..<end
            if open, ids[run.lowerBound - 1] == markers.sliceStart {
                groups[groups.count - 1].frames[groups[groups.count - 1].frames.count - 1].slices.append(run)
            } else {
                open = true
                let gap = run.lowerBound - 1 > previousEnd ? Array(ids[previousEnd..<(run.lowerBound - 1)]) : []
                let frame = Frame(thumbnail: run, end: 0, slices: [])
                if !groups.isEmpty, gap.allSatisfy({ structural.contains($0) }) {
                    groups[groups.count - 1].frames.append(frame)
                } else {
                    groups.append(Group(start: max(run.lowerBound - 1, 0), end: 0, frames: [frame]))
                }
            }
            previousEnd = run.upperBound
            index = end
        }
        for g in groups.indices {
            for f in groups[g].frames.indices {
                let frame = groups[g].frames[f]
                var end = frame.slices.last?.upperBound ?? frame.thumbnail.upperBound
                while end < ids.count, structural.contains(ids[end]) { end += 1 }
                groups[g].frames[f].end = end
            }
            groups[g].end = groups[g].frames.last!.end
        }
        return groups
    }
}
