import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum DetectionColor: String, CaseIterable, Identifiable, Sendable {
    case red
    case orange
    case pinkMarker
    case yellowMarker
    case greenMarker
    case blueMarker
    case bluePen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .red: "赤ペン・赤文字"
        case .orange: "オレンジペン"
        case .pinkMarker: "ピンクマーカー"
        case .yellowMarker: "黄色マーカー"
        case .greenMarker: "緑ペン・緑マーカー"
        case .blueMarker: "青マーカー"
        case .bluePen: "青ペン・青文字"
        }
    }

    var detail: String {
        isMarker ? "塗られた範囲を覆います" : "文字や単語のまとまりを覆います"
    }

    var swatchHex: String {
        switch self {
        case .red: "E53935"
        case .orange: "FB8C00"
        case .pinkMarker: "F48FB1"
        case .yellowMarker: "FFF176"
        case .greenMarker: "66BB6A"
        case .blueMarker: "81D4FA"
        case .bluePen: "1E40C8"
        }
    }

    var isMarker: Bool {
        switch self {
        case .red, .orange, .bluePen: false
        case .pinkMarker, .yellowMarker, .greenMarker, .blueMarker: true
        }
    }

    func matches(hue h: Float, saturation s: Float, value v: Float) -> Bool {
        switch self {
        case .red:
            return (h <= 14 || h >= 340) && s >= 0.40 && v >= 0.30
        case .orange:
            return h > 14 && h <= 40 && s >= 0.50 && v >= 0.50
        case .pinkMarker:
            return h >= 290 && h < 340 && s >= 0.15 && v >= 0.65
        case .yellowMarker:
            return h > 42 && h <= 70 && s >= 0.25 && v >= 0.65
        case .greenMarker:
            return h > 70 && h <= 170 && s >= 0.22 && v >= 0.35
        case .blueMarker:
            // A cyan highlighter can be dim on paper or nearly saturated after scanning.
            let cyan = h >= 182 && h <= 205 && s >= 0.35 && v >= 0.35
            return cyan || (h > 170 && h <= 255 && s >= 0.12 && s <= 0.85 && v >= 0.65)
        case .bluePen:
            return h > 195 && h <= 260 && s >= 0.40 && v >= 0.15 && v < 0.85
        }
    }
}

enum ColorDetector {
    static let workingLongSide: CGFloat = 1600
    static let analysisLongSide: CGFloat = 800

    #if canImport(UIKit)
    static func detect(source: PageSource, colors: [DetectionColor]) -> [CGRect] {
        guard !colors.isEmpty, let image = renderImage(for: source, longSide: workingLongSide) else { return [] }
        return detect(in: image, colors: colors)
    }

    static func coverage(source: PageSource) -> (counts: [Int], total: Int)? {
        guard let image = renderImage(for: source, longSide: analysisLongSide) else { return nil }
        return coverage(in: image)
    }
    #endif

    /// Counts, per detection color, the matching pixels that remain after thin lines are removed.
    static func coverage(in image: CGImage) -> (counts: [Int], total: Int)? {
        let width = image.width
        let height = image.height
        guard width > 8, height > 8, let pixels = rgbaPixels(of: image) else { return nil }
        let colors = DetectionColor.allCases
        let count = width * height
        let (classes, present) = classify(pixels, count: count, table: lookupTable(for: colors))
        var counts = [Int](repeating: 0, count: colors.count)
        for index in colors.indices {
            let bit = UInt8(1) << UInt8(index)
            guard present & bit != 0 else { continue }
            var mask = extractMask(classes, bit: bit)
            removeLines(in: &mask, width: width, height: height)
            counts[index] = mask.reduce(0) { $0 + Int($1) }
        }
        return (counts, count)
    }

    /// Picks the colors that appear often enough to be study targets.
    static func suggestedColors(counts: [Int], total: Int, strictness: Double = 1) -> [DetectionColor] {
        guard total > 0 else { return [] }
        return DetectionColor.allCases.enumerated().compactMap { index, color in
            guard index < counts.count else { return nil }
            let fraction = Double(counts[index]) / Double(total)
            let threshold = (color.isMarker ? 0.002 : 0.0005) * strictness
            return fraction >= threshold ? color : nil
        }
    }

    static func detect(in image: CGImage, colors requested: [DetectionColor]) -> [CGRect] {
        let colors = Array(requested.prefix(8))
        let width = image.width
        let height = image.height
        guard !colors.isEmpty, width > 8, height > 8, let pixels = rgbaPixels(of: image) else { return [] }
        let count = width * height
        let (classes, present) = classify(pixels, count: count, table: lookupTable(for: colors))

        // Resolve highlighter bands first, regardless of selection order. The
        // blue pen range overlaps them and its wider dilation can bridge lines.
        // Don't let a separately detected color bridge a verified separator
        // during the final overlap merge.
        var isolated: [CGRect] = []
        var blueMarkers: [CGRect] = []
        var coveredByBlue: [CGRect] = []
        if let index = colors.firstIndex(of: .blueMarker) {
            let bit = UInt8(1) << UInt8(index)
            if present & bit != 0 {
                var mask = extractMask(classes, bit: bit)
                removeLines(in: &mask, width: width, height: height)
                for band in regions(in: mask, width: width, height: height, color: .blueMarker) {
                    let parts = MaskSeparator.split(band, mask: mask, pixels: pixels, width: width, marker: true)
                    coveredByBlue.append(contentsOf: parts)
                    if parts.count > 1 {
                        isolated.append(contentsOf: parts)
                    } else {
                        blueMarkers.append(band)
                    }
                }
            }
        }
        var boxes: [CGRect] = []
        for (colorIndex, color) in colors.enumerated() where color != .blueMarker {
            let bit = UInt8(1) << UInt8(colorIndex)
            guard present & bit != 0 else { continue }
            var mask = extractMask(classes, bit: bit)
            removeLines(in: &mask, width: width, height: height)
            if color == .bluePen {
                for rect in coveredByBlue {
                    for y in Int(rect.minY)..<Int(rect.maxY) {
                        for x in Int(rect.minX)..<Int(rect.maxX) { mask[y * width + x] = 0 }
                    }
                }
            }
            let candidates = regions(in: mask, width: width, height: height, color: color)
            if color == .red {
                for rect in candidates {
                    let parts = RedTextBoundary.split(rect, mask: mask, pixels: pixels, width: width)
                    if parts.count > 1 {
                        isolated.append(contentsOf: parts)
                    } else {
                        boxes.append(rect)
                    }
                }
            } else {
                boxes.append(contentsOf: candidates)
            }
        }

        // Slanted strokes can have overlapping bounding boxes despite an
        // unmarked gap. Keep isolated blue bands out of cross-color union.
        let otherColors = boxes
        for marker in blueMarkers {
            if otherColors.contains(where: { !$0.intersection(marker).isEmpty }) {
                boxes.append(marker)
            } else {
                isolated.append(marker)
            }
        }
        let imageWidth = CGFloat(width)
        let imageHeight = CGFloat(height)
        // Adjacent red lines can share an edge after splitting. Only combine
        // masks of different runs/colors when they share actual area.
        return (isolated + mergeRepeatedly(boxes) { !$0.intersection($1).isEmpty })
            .sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
            .map { rect in
                CGRect(
                    x: rect.minX / imageWidth,
                    y: rect.minY / imageHeight,
                    width: rect.width / imageWidth,
                    height: rect.height / imageHeight
                )
            }
    }

    // MARK: - Color classification

    private static func classify(_ pixels: [UInt8], count: Int, table: [UInt8]) -> ([UInt8], UInt8) {
        var classes = [UInt8](repeating: 0, count: count)
        var present: UInt8 = 0
        pixels.withUnsafeBufferPointer { px in
            table.withUnsafeBufferPointer { lut in
                classes.withUnsafeMutableBufferPointer { out in
                    var found: UInt8 = 0
                    for index in 0..<count {
                        let base = index &* 4
                        let key = (Int(px[base] >> 3) << 10) | (Int(px[base &+ 1] >> 3) << 5) | Int(px[base &+ 2] >> 3)
                        let value = lut[key]
                        out[index] = value
                        found |= value
                    }
                    present = found
                }
            }
        }
        return (classes, present)
    }

    private static func extractMask(_ classes: [UInt8], bit: UInt8) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: classes.count)
        classes.withUnsafeBufferPointer { source in
            mask.withUnsafeMutableBufferPointer { target in
                for index in 0..<source.count where source[index] & bit != 0 {
                    target[index] = 1
                }
            }
        }
        return mask
    }

    private static func lookupTable(for colors: [DetectionColor]) -> [UInt8] {
        var table = [UInt8](repeating: 0, count: 32 * 32 * 32)
        for red in 0..<32 {
            for green in 0..<32 {
                for blue in 0..<32 {
                    let r = Float(red * 8 + 4) / 255
                    let g = Float(green * 8 + 4) / 255
                    let b = Float(blue * 8 + 4) / 255
                    let maxC = max(r, max(g, b))
                    let minC = min(r, min(g, b))
                    let delta = maxC - minC
                    guard maxC > 0, delta / maxC >= 0.12 else { continue }
                    let saturation = delta / maxC
                    var hue: Float
                    if maxC == r {
                        hue = 60 * ((g - b) / delta)
                    } else if maxC == g {
                        hue = 60 * ((b - r) / delta + 2)
                    } else {
                        hue = 60 * ((r - g) / delta + 4)
                    }
                    if hue < 0 { hue += 360 }
                    var bits: UInt8 = 0
                    for (index, color) in colors.enumerated()
                    where color.matches(hue: hue, saturation: saturation, value: maxC) {
                        bits |= UInt8(1) << UInt8(index)
                    }
                    table[(red << 10) | (green << 5) | blue] = bits
                }
            }
        }
        return table
    }

    // MARK: - Noise removal

    /// Removes long, thin strokes such as ruled lines, margin lines and underlines.
    private static func removeLines(in mask: inout [UInt8], width: Int, height: Int) {
        let unit = Double(min(width, height))
        let minLength = max(24, Int(unit * 0.12))
        let maxThickness = max(2, Int(unit * 0.005))
        let count = width * height
        var horizontal = [UInt16](repeating: 0, count: count)
        var vertical = [UInt16](repeating: 0, count: count)

        mask.withUnsafeBufferPointer { m in
            horizontal.withUnsafeMutableBufferPointer { h in
                for y in 0..<height {
                    let row = y * width
                    var x = 0
                    while x < width {
                        if m[row + x] == 0 {
                            x += 1
                            continue
                        }
                        let start = x
                        while x < width && m[row + x] != 0 { x += 1 }
                        let length = UInt16(min(x - start, Int(UInt16.max)))
                        for i in start..<x { h[row + i] = length }
                    }
                }
            }
            vertical.withUnsafeMutableBufferPointer { v in
                for x in 0..<width {
                    var y = 0
                    while y < height {
                        if m[y * width + x] == 0 {
                            y += 1
                            continue
                        }
                        let start = y
                        while y < height && m[y * width + x] != 0 { y += 1 }
                        let length = UInt16(min(y - start, Int(UInt16.max)))
                        for i in start..<y { v[i * width + x] = length }
                    }
                }
            }
        }

        horizontal.withUnsafeBufferPointer { h in
            vertical.withUnsafeBufferPointer { v in
                mask.withUnsafeMutableBufferPointer { m in
                    for index in 0..<count where m[index] != 0 {
                        let run = Int(h[index])
                        let thickness = Int(v[index])
                        if (run >= minLength && thickness <= maxThickness)
                            || (thickness >= minLength && run <= maxThickness) {
                            m[index] = 0
                        }
                    }
                }
            }
        }
    }

    // MARK: - Regions

    private static func regions(in mask: [UInt8], width: Int, height: Int, color: DetectionColor) -> [CGRect] {
        let unit = Double(min(width, height))
        let radiusX = color == .blueMarker ? 1 : max(2, Int(unit * (color.isMarker ? 0.006 : 0.010)))
        let radiusY = color == .blueMarker ? 1 : max(1, Int(unit * (color.isMarker ? 0.004 : 0.003)))
        let minPixels = max(8, Int(unit * unit * (color.isMarker ? 0.00006 : 0.00001)))
        let minSide = max(3, Int(unit * 0.006))
        let lineThickness = max(2, Int(unit * 0.006))
        let padding = max(1, Int(unit * 0.003))
        let maxArea = Double(width * height) * 0.3
        let count = mask.count

        var labels = dilate(mask, width: width, height: height, radiusX: radiusX, radiusY: radiusY)
        var stack: [Int] = []
        stack.reserveCapacity(4096)
        var boxes: [CGRect] = []

        mask.withUnsafeBufferPointer { m in
            labels.withUnsafeMutableBufferPointer { d in
                for start in 0..<count where d[start] == 1 {
                    d[start] = 2
                    stack.append(start)
                    var minX = Int.max
                    var minY = Int.max
                    var maxX = -1
                    var maxY = -1
                    var hits = 0

                    while let index = stack.popLast() {
                        let y = index / width
                        let x = index - y * width
                        if m[index] != 0 {
                            hits += 1
                            if x < minX { minX = x }
                            if x > maxX { maxX = x }
                            if y < minY { minY = y }
                            if y > maxY { maxY = y }
                        }
                        if x > 0, d[index - 1] == 1 {
                            d[index - 1] = 2
                            stack.append(index - 1)
                        }
                        if x < width - 1, d[index + 1] == 1 {
                            d[index + 1] = 2
                            stack.append(index + 1)
                        }
                        if y > 0, d[index - width] == 1 {
                            d[index - width] = 2
                            stack.append(index - width)
                        }
                        if y < height - 1, d[index + width] == 1 {
                            d[index + width] = 2
                            stack.append(index + width)
                        }
                    }

                    guard hits >= minPixels, maxX >= minX, maxY >= minY else { continue }
                    let boxWidth = maxX - minX + 1
                    let boxHeight = maxY - minY + 1
                    guard boxWidth >= minSide, boxHeight >= minSide,
                          Double(boxWidth * boxHeight) <= maxArea else { continue }

                    let thin = min(boxWidth, boxHeight)
                    let long = max(boxWidth, boxHeight)
                    if thin <= lineThickness && long >= thin * 8 { continue }
                    if color.isMarker && Double(hits) / Double(boxWidth * boxHeight) < 0.15 { continue }

                    let rect = CGRect(
                        x: minX - padding,
                        y: minY - padding,
                        width: boxWidth + padding * 2,
                        height: boxHeight + padding * 2
                    ).intersection(CGRect(x: 0, y: 0, width: width, height: height))
                    if !rect.isNull, !rect.isEmpty {
                        boxes.append(rect)
                    }
                }
            }
        }

        if color == .blueMarker {
            // Rejoin interruptions from dark glyphs only within the same line.
            return mergeLineNeighbors(boxes, gapFactor: 0.1)
        }
        let grouped = mergeLineNeighbors(boxes, gapFactor: color.isMarker ? 0.4 : 0.6)
        return mergeOverlapping(grouped)
    }

    private static func dilate(_ mask: [UInt8], width: Int, height: Int, radiusX: Int, radiusY: Int) -> [UInt8] {
        let count = mask.count
        var horizontal = [UInt8](repeating: 0, count: count)
        var result = [UInt8](repeating: 0, count: count)

        mask.withUnsafeBufferPointer { m in
            horizontal.withUnsafeMutableBufferPointer { h in
                for y in 0..<height {
                    let row = y * width
                    var last = Int.min / 2
                    for x in 0..<width {
                        if m[row + x] != 0 { last = x }
                        if x - last <= radiusX { h[row + x] = 1 }
                    }
                    var next = Int.max / 2
                    for x in stride(from: width - 1, through: 0, by: -1) {
                        if m[row + x] != 0 { next = x }
                        if next - x <= radiusX { h[row + x] = 1 }
                    }
                }
            }
        }

        horizontal.withUnsafeBufferPointer { h in
            result.withUnsafeMutableBufferPointer { r in
                for x in 0..<width {
                    var last = Int.min / 2
                    for y in 0..<height {
                        let index = y * width + x
                        if h[index] != 0 { last = y }
                        if y - last <= radiusY { r[index] = 1 }
                    }
                    var next = Int.max / 2
                    for y in stride(from: height - 1, through: 0, by: -1) {
                        let index = y * width + x
                        if h[index] != 0 { next = y }
                        if next - y <= radiusY { r[index] = 1 }
                    }
                }
            }
        }
        return result
    }

    // MARK: - Merging

    private static func mergeLineNeighbors(_ input: [CGRect], gapFactor: CGFloat) -> [CGRect] {
        mergeRepeatedly(input) { a, b in
            let minHeight = min(a.height, b.height)
            let maxHeight = max(a.height, b.height)
            guard minHeight > 0, maxHeight <= minHeight * 2.2 else { return false }
            let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            guard overlap >= minHeight * 0.6 else { return false }
            let gap = max(a.minX, b.minX) - min(a.maxX, b.maxX)
            return gap <= maxHeight * gapFactor
        }
    }

    private static func mergeOverlapping(_ input: [CGRect]) -> [CGRect] {
        mergeRepeatedly(input) { $0.intersects($1) }
    }

    private static func mergeRepeatedly(_ input: [CGRect], shouldMerge: (CGRect, CGRect) -> Bool) -> [CGRect] {
        var rects = input
        var changed = true
        while changed {
            changed = false
            var i = 0
            while i < rects.count {
                var j = i + 1
                while j < rects.count {
                    if shouldMerge(rects[i], rects[j]) {
                        rects[i] = rects[i].union(rects[j])
                        rects.remove(at: j)
                        changed = true
                    } else {
                        j += 1
                    }
                }
                i += 1
            }
        }
        return rects
    }

    // MARK: - Rendering

    #if canImport(UIKit)
    private static func renderImage(for source: PageSource, longSide: CGFloat) -> CGImage? {
        switch source {
        case .image(let url):
            return PageImageLoader.downsampledImage(at: url, maxPixelSize: Int(longSide))?.cgImage
        case .pdf(let url, let pageIndex):
            guard let document = CGPDFDocument(url as CFURL),
                  let page = document.page(at: pageIndex + 1) else { return nil }
            let size = PDFPageGeometry.displaySize(of: page)
            guard size.width > 0, size.height > 0 else { return nil }
            let pixelWidth = (longSide * min(1, size.width / size.height)).rounded()
            return PageImageLoader.renderPDFPage(page, pixelWidth: pixelWidth)?.cgImage
        }
    }

    #endif

    private static func rgbaPixels(of image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = [UInt8](repeating: 255, count: width * height * 4)
        let didDraw: Bool = data.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return didDraw ? data : nil
    }
}
