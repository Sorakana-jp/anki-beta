import Foundation

enum RedTextBoundary {
    /// Inspect the original red mask after dilation and grouping have joined nearby words.
    static func split(_ rect: CGRect, mask: [UInt8], pixels: [UInt8], width: Int) -> [CGRect] {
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
