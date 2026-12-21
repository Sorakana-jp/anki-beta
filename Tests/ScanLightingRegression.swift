// Run with ScanLighting.swift as described in README.md.
import CoreImage
import Foundation

func grayPixels(_ value: UInt8, _ count: Int) -> [UInt8] {
    Array(repeating: [value, value, value, UInt8(255)], count: count).flatMap { $0 }
}

let grayPage = grayPixels(180, 80) + grayPixels(40, 20)
let whitePage = grayPixels(245, 80) + grayPixels(10, 20)
let shadowPage = grayPixels(180, 80) + grayPixels(90, 20)
precondition(ScanLighting.shouldReplace(source: grayPage, output: grayPage))
// A modest increase in brightness does not necessarily whiten the paper.
precondition(ScanLighting.shouldReplace(source: grayPage, output: grayPixels(198, 80) + grayPixels(40, 20)))
precondition(!ScanLighting.shouldReplace(source: grayPage, output: grayPixels(225, 80) + grayPixels(40, 20)))
precondition(ScanLighting.shouldReplace(source: shadowPage, output: whitePage))
precondition(!ScanLighting.shouldReplace(source: grayPage, output: whitePage))
precondition(!ScanLighting.shouldReplace(source: whitePage, output: whitePage))
precondition(!ScanLighting.shouldReplace(source: grayPixels(180, 100), output: grayPixels(180, 100)))
let color: [UInt8] = [245, 145, 130, 255]
let colorPage = Array(repeating: color, count: 80).flatMap { $0 } + grayPixels(40, 20)
precondition(!ScanLighting.shouldReplace(source: colorPage, output: colorPage))

let context = CIContext()
func load(_ name: String) -> CIImage {
    let url = URL(fileURLWithPath: "bugs_report/\(name).jpg")
    guard let image = CIImage(contentsOf: url) else { fatalError("Missing \(url)") }
    return image
}

func pixels(_ image: CIImage) -> [UInt8] {
    let rect = image.extent
    let normalized = image.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    let scaled = normalized.transformed(by: CGAffineTransform(scaleX: 192 / rect.width, y: 144 / rect.height))
    var bytes = [UInt8](repeating: 0, count: 192 * 144 * 4)
    context.render(scaled, toBitmap: &bytes, rowBytes: 192 * 4,
                   bounds: CGRect(x: 0, y: 0, width: 192, height: 144),
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    return bytes
}

func check(_ name: String, screenshot: CGRect, region: CGRect) {
    let source = load("\(name)(元画像)")
    let reported = load("\(name)(補正画面)").cropped(to: screenshot)
    precondition(ScanLighting.shouldReplace(source: pixels(source), output: pixels(reported)), name)
    guard let corrected = ScanLighting.correct(source) else { fatalError(name) }
    precondition(corrected.extent == source.extent)
    func statistics(_ image: CIImage) -> (median: Int, contrast: Int) {
        let bytes = pixels(image.cropped(to: region))
        let values = stride(from: 1, to: bytes.count, by: 4).map { Int(bytes[$0]) }.sorted()
        let median = values[values.count / 2]
        return (median, median - values[values.count / 50])
    }
    let before = statistics(source)
    let after = statistics(corrected)
    precondition(after.median > before.median + 25 && after.contrast >= before.contrast, name)
    print(name, before, after)
}

// Bottom-left Core Image coordinates. Exclude app controls and crop handles.
check("2", screenshot: CGRect(x: 68, y: 777, width: 734, height: 502),
      region: CGRect(x: 153, y: 107, width: 1226, height: 854))
check("2-2", screenshot: CGRect(x: 68, y: 757, width: 734, height: 543),
      region: CGRect(x: 310, y: 321, width: 118, height: 499))
for name in ["4-1", "4-2"] {
    let source = load(name)
    let original = pixels(source)
    precondition(ScanLighting.shouldReplace(source: original, output: original), name)
    let local = ScanLighting.needsCorrection(source, context: context)
    let output = local ? ScanLighting.correct(source) : ScanLighting.standard(source)
    guard let output else { fatalError(name) }
    let rendered = pixels(output)
    precondition(!ScanLighting.shouldReplace(source: original, output: rendered), name)
    print(name, local ? "local" : "standard")
}
print("ScanLighting regression checks passed")
