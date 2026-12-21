import Foundation

enum RedTextBoundary {
    /// Inspect the original red mask after dilation and grouping have joined nearby words.
    static func split(_ rect: CGRect, mask: [UInt8], pixels: [UInt8], width: Int) -> [CGRect] {
        lines(in: rect, mask: mask, width: width).flatMap {
            splitPunctuation($0, mask: mask, pixels: pixels, width: width)
        }
    }

    // Dilation can join a descender to the next line. Look for a valley in
    // the original ink, then measure each line independently before padding.
    private static func lines(in rect: CGRect, mask: [UInt8], width: Int) -> [CGRect] {
        let h = Int(rect.height)
        let w = Int(rect.width)
        guard h >= 14, w >= h * 2 else { return [rect] }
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

        func line(_ rows: Range<Int>) -> CGRect? {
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
            guard span >= h, dense * 2 >= rows.count else { return nil }
            let padding = max(1, (last - first + 1) / 16)
            let start = max(0, l - padding)
            let top = max(rows.lowerBound, first - padding)
            let bottom = min(rows.upperBound, last + 1 + padding)
            return CGRect(x: x + start, y: y + top, width: min(w, r + padding) - start, height: bottom - top)
        }
        guard let upper = line(0..<cut), let lower = line(cut..<h) else { return [rect] }
        return [upper, lower]
    }

    private static func splitPunctuation(_ rect: CGRect, mask: [UInt8], pixels: [UInt8], width: Int) -> [CGRect] {
        let height = Int(rect.height)
        guard height >= 6, rect.width > rect.height else { return [rect] }

        let left = Int(rect.minX)
        let right = Int(rect.maxX)
        // Ignore underlines and the padding above and below the text.
        let inset = height / 8
        let rows = (Int(rect.minY) + inset)..<(Int(rect.maxY) - inset)
        var start = left
        var gapStart = left
        var firstDark = right
        var lastDark = left
        var tallest = 0
        var parts: [CGRect] = []

        for x in left..<right {
            var hasRed = false
            var dark = 0
            for y in rows {
                let index = y * width + x
                if mask[index] != 0 {
                    hasRed = true
                    break
                }
                let offset = index * 4
                let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
                let brightest = max(r, g, b)
                if brightest < 135 && brightest - min(r, g, b) < 45 { dark += 1 }
            }

            if !hasRed {
                if dark > 0 {
                    firstDark = min(firstDark, x)
                    lastDark = x
                    tallest = max(tallest, dark)
                }
                continue
            }

            // A narrow, tall black stroke between red runs, not a space or a dot.
            let gap = x - gapStart
            if gapStart > left, gap * 100 >= height * 15, gap <= height,
               tallest * 100 >= height * 35, (lastDark - firstDark + 1) * 100 <= height * 45 {
                let end = max(gapStart, firstDark - 1)
                parts.append(CGRect(x: start, y: Int(rect.minY), width: end - start, height: height))
                start = min(x, lastDark + 2)
            }
            gapStart = x + 1
            firstDark = right
            lastDark = left
            tallest = 0
        }

        guard !parts.isEmpty else { return [rect] }
        parts.append(CGRect(x: start, y: Int(rect.minY), width: right - start, height: height))
        return parts
    }
}
