import CoreGraphics
import Foundation
import UIKit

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
            return h > 170 && h <= 255 && s >= 0.12 && s <= 0.85 && v >= 0.65
        case .bluePen:
            return h > 195 && h <= 260 && s >= 0.40 && v >= 0.15 && v < 0.85
        }
    }
}

enum ColorDetector {
    static let workingLongSide: CGFloat = 1800

    static func detect(source: PageSource, colors: [DetectionColor]) -> [CGRect] {
        guard !colors.isEmpty, let image = renderImage(for: source) else { return [] }
        return detect(in: image, colors: colors)
    }

    static func detect(in image: CGImage, colors: [DetectionColor]) -> [CGRect] {
        let width = image.width
        let height = image.height
        guard width > 8, height > 8, let pixels = rgbaPixels(of: image) else { return [] }
        let count = width * height
        var masks = colors.map { _ in [UInt8](repeating: 0, count: count) }

        pixels.withUnsafeBufferPointer { px in
            for index in 0..<count {
                let base = index * 4
                let r = Float(px[base]) / 255
                let g = Float(px[base + 1]) / 255
                let b = Float(px[base + 2]) / 255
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
                for colorIndex in 0..<colors.count
                where colors[colorIndex].matches(hue: hue, saturation: saturation, value: maxC) {
                    masks[colorIndex][index] = 1
                }
            }
        }

        var boxes: [CGRect] = []
        for (colorIndex, color) in colors.enumerated() {
            boxes.append(contentsOf: regions(in: masks[colorIndex], width: width, height: height, color: color))
        }
        let imageWidth = CGFloat(width)
        let imageHeight = CGFloat(height)
        return mergeOverlapping(boxes)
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

    private static func renderImage(for source: PageSource) -> CGImage? {
        switch source {
        case .image(let url):
            return PageImageLoader.downsampledImage(at: url, maxPixelSize: Int(workingLongSide))?.cgImage
        case .pdf(let url, let pageIndex):
            guard let document = CGPDFDocument(url as CFURL),
                  let page = document.page(at: pageIndex + 1) else { return nil }
            let size = PDFPageGeometry.displaySize(of: page)
            guard size.width > 0, size.height > 0 else { return nil }
            let pixelWidth = (workingLongSide * min(1, size.width / size.height)).rounded()
            return PageImageLoader.renderPDFPage(page, pixelWidth: pixelWidth)?.cgImage
        }
    }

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

    private static func regions(in mask: [UInt8], width: Int, height: Int, color: DetectionColor) -> [CGRect] {
        let unit = Double(min(width, height))
        let radiusX = max(2, Int(unit * (color.isMarker ? 0.006 : 0.010)))
        let radiusY = max(1, Int(unit * (color.isMarker ? 0.004 : 0.003)))
        let minPixels = max(8, Int(unit * unit * (color.isMarker ? 0.00006 : 0.00001)))
        let minSide = max(3, Int(unit * 0.006))
        let padding = max(1, Int(unit * 0.003))
        let maxArea = Double(width * height) * 0.3

        let dilated = dilate(mask, width: width, height: height, radiusX: radiusX, radiusY: radiusY)
        var visited = [Bool](repeating: false, count: mask.count)
        var stack: [Int] = []
        var boxes: [CGRect] = []

        for start in 0..<mask.count where dilated[start] != 0 && !visited[start] {
            visited[start] = true
            stack.append(start)
            var minX = Int.max
            var minY = Int.max
            var maxX = -1
            var maxY = -1
            var hits = 0

            while let index = stack.popLast() {
                let x = index % width
                let y = index / width
                if mask[index] != 0 {
                    hits += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
                if x > 0 {
                    let next = index - 1
                    if dilated[next] != 0 && !visited[next] { visited[next] = true; stack.append(next) }
                }
                if x < width - 1 {
                    let next = index + 1
                    if dilated[next] != 0 && !visited[next] { visited[next] = true; stack.append(next) }
                }
                if y > 0 {
                    let next = index - width
                    if dilated[next] != 0 && !visited[next] { visited[next] = true; stack.append(next) }
                }
                if y < height - 1 {
                    let next = index + width
                    if dilated[next] != 0 && !visited[next] { visited[next] = true; stack.append(next) }
                }
            }

            guard hits >= minPixels, maxX >= minX, maxY >= minY else { continue }
            let boxWidth = maxX - minX + 1
            let boxHeight = maxY - minY + 1
            guard boxWidth >= minSide, boxHeight >= minSide,
                  Double(boxWidth * boxHeight) <= maxArea else { continue }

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
        return mergeOverlapping(boxes)
    }

    private static func dilate(_ mask: [UInt8], width: Int, height: Int, radiusX: Int, radiusY: Int) -> [UInt8] {
        var horizontal = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<height {
            let row = y * width
            var last = Int.min / 2
            for x in 0..<width {
                if mask[row + x] != 0 { last = x }
                if x - last <= radiusX { horizontal[row + x] = 1 }
            }
            var next = Int.max / 2
            for x in stride(from: width - 1, through: 0, by: -1) {
                if mask[row + x] != 0 { next = x }
                if next - x <= radiusX { horizontal[row + x] = 1 }
            }
        }

        var result = [UInt8](repeating: 0, count: mask.count)
        for x in 0..<width {
            var last = Int.min / 2
            for y in 0..<height {
                let index = y * width + x
                if horizontal[index] != 0 { last = y }
                if y - last <= radiusY { result[index] = 1 }
            }
            var next = Int.max / 2
            for y in stride(from: height - 1, through: 0, by: -1) {
                let index = y * width + x
                if horizontal[index] != 0 { next = y }
                if next - y <= radiusY { result[index] = 1 }
            }
        }
        return result
    }

    private static func mergeOverlapping(_ input: [CGRect]) -> [CGRect] {
        var rects = input
        var didMerge = true
        while didMerge {
            didMerge = false
            outer: for i in 0..<rects.count {
                for j in (i + 1)..<rects.count where rects[i].intersects(rects[j]) {
                    rects[i] = rects[i].union(rects[j])
                    rects.remove(at: j)
                    didMerge = true
                    break outer
                }
            }
        }
        return rects
    }
}
