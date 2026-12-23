// cat AnkiBeta/Detection/RedTextBoundary.swift AnkiBeta/Detection/ColorDetector.swift Tests/BlueMarkerRegression.swift | xcrun swift -
import CoreGraphics
import Foundation
import ImageIO

private func loadMarkerPage(_ name: String, maxSide: Int) -> CGImage {
    let url = URL(fileURLWithPath: "bugs_report/\(name).jpg")
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSide
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        fatalError("Could not read \(name)")
    }
    return image
}

private func checkBands(_ name: String, size: CGSize, first: [CGPoint], second: [CGPoint]) {
    let analysis = loadMarkerPage(name, maxSide: 800)
    guard let coverage = ColorDetector.coverage(in: analysis) else { fatalError(name) }
    let suggested = ColorDetector.suggestedColors(counts: coverage.counts, total: coverage.total)
    precondition(suggested.contains(.blueMarker), name)
    for side in [800, 1600] {
        let image = loadMarkerPage(name, maxSide: side)
        let selections: [[DetectionColor]] = [[.blueMarker], [.bluePen, .blueMarker], suggested]
        for colors in selections {
            let boxes = ColorDetector.detect(in: image, colors: colors)
            func band(_ points: [CGPoint]) -> CGRect {
                let hits = points.map { point -> CGRect in
                    let probe = CGPoint(x: point.x / size.width, y: point.y / size.height)
                    let matches = boxes.filter { $0.contains(probe) }
                    precondition(matches.count == 1, "\(name) \(side) \(colors) \(point) \(matches)")
                    return matches[0]
                }
                precondition(hits.allSatisfy { $0 == hits[0] }, "Fragmented marker in \(name)")
                return hits[0]
            }
            precondition(band(first) != band(second), "Merged markers in \(name)")
        }
    }
}

checkBands("bug1", size: CGSize(width: 1108, height: 1477),
           first: [CGPoint(x: 380, y: 333), CGPoint(x: 420, y: 333)],
           second: [CGPoint(x: 380, y: 378), CGPoint(x: 420, y: 378)])
checkBands("bug2", size: CGSize(width: 1939, height: 844),
           first: [CGPoint(x: 140, y: 370), CGPoint(x: 660, y: 345)],
           second: [CGPoint(x: 140, y: 445), CGPoint(x: 730, y: 416)])
checkBands("bug3", size: CGSize(width: 1474, height: 1110),
           first: [CGPoint(x: 757, y: 207)],
           second: [CGPoint(x: 625, y: 252), CGPoint(x: 730, y: 252)])

precondition(DetectionColor.blueMarker.matches(hue: 193, saturation: 0.92, value: 0.71))
precondition(DetectionColor.blueMarker.matches(hue: 193, saturation: 0.66, value: 0.50))
precondition(DetectionColor.blueMarker.matches(hue: 219, saturation: 0.20, value: 0.90))
precondition(!DetectionColor.blueMarker.matches(hue: 230, saturation: 0.75, value: 0.50))
precondition(!DetectionColor.blueMarker.matches(hue: 193, saturation: 0.06, value: 0.80))
precondition(DetectionColor.bluePen.matches(hue: 230, saturation: 0.75, value: 0.50))

// A small interruption by handwriting should not fragment a continuous band.
private func interruptedBand(_ color: CGColor, letter: Bool = false, continuous: Bool = false) -> CGImage {
    let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8,
                            bytesPerRow: 2400, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
    context.setFillColor(color)
    context.fill(CGRect(x: 100, y: 150, width: continuous ? 400 : 200, height: 30))
    context.fill(CGRect(x: 305, y: 150, width: 195, height: 30))
    if letter {
        context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 301, y: 158, width: 3, height: 14))
    }
    return context.makeImage()!
}
let pale = interruptedBand(CGColor(red: 0.67, green: 0.78, blue: 0.96, alpha: 1))
precondition(ColorDetector.detect(in: pale, colors: [.blueMarker]).count == 1)
let navy = interruptedBand(CGColor(red: 0.14, green: 0.20, blue: 0.55, alpha: 1))
let penOnly = ColorDetector.detect(in: navy, colors: [.bluePen])
precondition(penOnly.count == 1 && ColorDetector.detect(in: navy, colors: [.blueMarker]).isEmpty)
precondition(ColorDetector.detect(in: navy, colors: [.blueMarker, .bluePen]) == penOnly)
let cyan = CGColor(red: 0.10, green: 0.62, blue: 0.78, alpha: 1)
let interrupted = interruptedBand(cyan, letter: true)
precondition(ColorDetector.detect(in: interrupted, colors: [.blueMarker]).count == 2)
precondition(ColorDetector.detect(in: interrupted, colors: [.blueMarker, .red]).count == 3)
let uninterrupted = interruptedBand(cyan, letter: true, continuous: true)
precondition(ColorDetector.detect(in: uninterrupted, colors: [.blueMarker, .red]).count == 1)
print("Blue marker regression checks passed")
