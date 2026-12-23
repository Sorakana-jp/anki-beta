import Foundation

enum RedTextBoundary {
    /// Inspect the original red mask after dilation and grouping have joined nearby words.
    static func split(_ rect: CGRect, mask: [UInt8], pixels: [UInt8], width: Int) -> [CGRect] {
        lines(in: rect, mask: mask, width: width).flatMap {
            MaskSeparator.split($0, mask: mask, pixels: pixels, width: width)
        }
    }

    // Dilation can join a descender to the next line. Look for a valley in
    // the original ink, then measure each line independently before padding.
    private static func lines(in rect: CGRect, mask: [UInt8], width: Int) -> [CGRect] {
        let h = Int(rect.height)
        let w = Int(rect.width)
        guard h >= 14, w > h else { return [rect] }
        let x = Int(rect.minX)
        let y = Int(rect.minY)
        var ink = [Int](repeating: 0, count: h)
        var left = [Int](repeating: w, count: h)
        var right = [Int](repeating: 0, count: h)
        for row in 0..<h {
            let offset = (y + row) * width + x
            for col in 0..<w where mask[offset + col] != 0 {
                ink[row] += 1
                left[row] = min(left[row], col)
                right[row] = col + 1
            }
        }

        let middle = h / 2
        let search = (h / 3)..<(h - h / 3)
        // Prefer the middle of a wide gap. A few punctuation pixels may remain.
        func score(_ row: Int) -> (Int, Int, Int) {
            (ink[row], ink[row - 1] + ink[row + 1], abs(row - middle))
        }
        guard let cut = search.min(by: { score($0) < score($1) }) else { return [rect] }
        let blankGap = ink[cut] == 0 && min(ink[cut - 1], ink[cut + 1]) == 0
        let sparseGap = ink[cut] * 100 <= w && (ink[cut - 1] + ink[cut + 1]) * 100 <= w * 6
        guard blankGap || sparseGap else { return [rect] }

        func line(_ rows: Range<Int>) -> (box: CGRect, span: Int)? {
            guard let first = rows.first(where: { ink[$0] > 0 }),
                  let last = rows.last(where: { ink[$0] > 0 }), last > first else { return nil }
            // A single distant speck must not extend a row across black text.
            let starts = left[rows].sorted()
            let ends = right[rows].sorted(by: >)
            let l = starts[1] - starts[0] > rows.count / 3 ? starts[1] : starts[0]
            let r = ends[0] - ends[1] > rows.count / 3 ? ends[1] : ends[0]
            let span = r - l
            // Reject dots, rules, and gaps inside individual glyphs.
            let dense = rows.filter { ink[$0] * 20 >= span }.count
            guard span * 2 >= h, dense * 2 >= rows.count else { return nil }
            let padding = max(1, (last - first + 1) / 16)
            let start = max(0, l - padding)
            let top = max(rows.lowerBound, first - padding)
            let bottom = min(rows.upperBound, last + 1 + padding)
            let box = CGRect(x: x + start, y: y + top, width: min(w, r + padding) - start, height: bottom - top)
            return (box, span)
        }
        guard let upper = line(0..<cut), let lower = line(cut..<h) else { return [rect] }
        if w < h * 2 || min(upper.span, lower.span) < h {
            // Short, staggered words can touch after dilation. Require blank
            // rows and little horizontal overlap to avoid cutting one glyph.
            let overlap = min(upper.box.maxX, lower.box.maxX) - max(upper.box.minX, lower.box.minX)
            guard blankGap, lower.box.minY > upper.box.maxY,
                  overlap * 2 <= min(upper.box.width, lower.box.width) else { return [rect] }
        }
        return [upper.box, lower.box]
    }
}

enum MaskSeparator {
    /// Only inspect gaps between two runs of the target color. For a marker,
    /// even a strip of ink above or below a printed letter connects the band.
    static func split(_ rect: CGRect, mask: [UInt8], pixels: [UInt8], width: Int,
                      marker: Bool = false) -> [CGRect] {
        let height = Int(rect.height)
        guard height >= 6, rect.width > rect.height else { return [rect] }

        let left = Int(rect.minX), right = Int(rect.maxX)
        let top = Int(rect.minY)
        let inset = height * 16 / 100
        let rows = (top + inset)..<(top + height - inset)
        let search = marker ? (top..<(top + height)) : rows
        var start = left
        var gapStart = left
        var parts: [CGRect] = []

        for x in left..<right {
            guard search.contains(where: { mask[$0 * width + x] != 0 }) else { continue }
            let gap = x - gapStart
            if gapStart > left, gap * 100 >= height * 15, gap <= height,
               let ink = separator(in: gapStart..<x, rows: rows, height: height, pixels: pixels, width: width) {
                let end = max(gapStart, ink.lowerBound - 1)
                parts.append(CGRect(x: start, y: top, width: end - start, height: height))
                start = min(x, ink.upperBound + 1)
            }
            gapStart = x + 1
        }
        guard !parts.isEmpty else { return [rect] }
        parts.append(CGRect(x: start, y: top, width: right - start, height: height))
        return parts
    }

    private static func separator(in columns: Range<Int>, rows: Range<Int>, height: Int,
                                  pixels: [UInt8], width: Int) -> Range<Int>? {
        // Use the median of a small grid to estimate the local paper or slide
        // background. A white glyph on blue is as meaningful as black on white.
        func median(_ channel: Int) -> Int {
            var samples: [UInt8] = []
            for i in 0..<5 {
                let y = rows.lowerBound + (2 * i + 1) * rows.count / 10
                for j in 0..<5 {
                    let x = columns.lowerBound + (2 * j + 1) * columns.count / 10
                    samples.append(pixels[(y * width + x) * 4 + channel])
                }
            }
            return Int(samples.sorted()[12])
        }
        let red = median(0), green = median(1), blue = median(2)
        // Ignore the antialiased fringe of the adjacent target text.
        let margin = max(1, columns.count / 14)
        var background = 0
        var ink = Stroke()
        for x in columns {
            var count = 0
            for y in rows {
                let i = (y * width + x) * 4
                let delta = max(abs(Int(pixels[i]) - red), abs(Int(pixels[i + 1]) - green),
                                abs(Int(pixels[i + 2]) - blue))
                if delta <= 48 { background += 1 }
                if delta >= 90, x >= columns.lowerBound + margin, x < columns.upperBound - margin {
                    ink.add(x, y)
                    count += 1
                }
            }
            ink.tallest = max(ink.tallest, count)
        }
        // A textured photograph without a stable background is not a separator.
        guard background * 100 >= columns.count * rows.count * 38 else { return nil }
        return ink.boundsIfGlyph(rows: rows, height: height)
    }

    private struct Stroke {
        var left = Int.max
        var right = -1
        var top = Int.max
        var bottom = -1
        var tallest = 0
        var firstX = Int.max
        var lastX = -1
        var ys: [Int] = []

        mutating func add(_ x: Int, _ y: Int) {
            left = min(left, x)
            right = max(right, x)
            if y < top {
                top = y
                firstX = x
            }
            if y >= bottom {
                bottom = y
                lastX = x
            }
            ys.append(y)
        }

        func boundsIfGlyph(rows: Range<Int>, height: Int) -> Range<Int>? {
            guard !ys.isEmpty else { return nil }
            let bounds = left..<(right + 1)
            let w = bounds.count
            let span = bottom - top + 1
            if tallest * 100 >= height * 35 && w * 100 <= height * 45 { return bounds }
            if span * 2 >= height, w * 5 >= height, ys.count * 10 >= span * w { return bounds }
            guard ys.count >= 3, w * 3 <= height else { return nil }
            // Japanese comma near the baseline, sloping down to the right.
            if top >= rows.lowerBound + rows.count / 2, span * 10 >= height,
               span * 3 <= height, w * 8 >= height,
               lastX - firstX >= max(1, height / 12) { return bounds }
            // Two vertically separated dots, with an empty middle.
            if w * 5 <= height, span * 4 >= height, span * 5 <= height * 3,
               abs(lastX - firstX) <= max(1, height / 8),
               ys.allSatisfy({ abs(2 * $0 - top - bottom) * 5 > span }) { return bounds }
            return nil
        }
    }
}
