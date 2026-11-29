import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

struct Quad: Equatable, Sendable {
    var topLeft: CGPoint
    var topRight: CGPoint
    var bottomRight: CGPoint
    var bottomLeft: CGPoint

    static let full = Quad(
        topLeft: CGPoint(x: 0, y: 0),
        topRight: CGPoint(x: 1, y: 0),
        bottomRight: CGPoint(x: 1, y: 1),
        bottomLeft: CGPoint(x: 0, y: 1)
    )

    var isFull: Bool {
        (0..<4).allSatisfy { index in
            let point = self[index]
            let target = Quad.full[index]
            return abs(point.x - target.x) < 0.002 && abs(point.y - target.y) < 0.002
        }
    }

    subscript(index: Int) -> CGPoint {
        get {
            switch index {
            case 0: topLeft
            case 1: topRight
            case 2: bottomRight
            default: bottomLeft
            }
        }
        set {
            switch index {
            case 0: topLeft = newValue
            case 1: topRight = newValue
            case 2: bottomRight = newValue
            default: bottomLeft = newValue
            }
        }
    }
}

extension Quad {
    /// Axis-aligned rectangle in normalized, top-left-origin coordinates.
    init(rect: CGRect) {
        self.init(
            topLeft: CGPoint(x: rect.minX, y: rect.minY),
            topRight: CGPoint(x: rect.maxX, y: rect.minY),
            bottomRight: CGPoint(x: rect.maxX, y: rect.maxY),
            bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        )
    }

    var boundingRect: CGRect {
        let xs = (0..<4).map { min(max(self[$0].x, 0), 1) }
        let ys = (0..<4).map { min(max(self[$0].y, 0), 1) }
        let minX = xs.min() ?? 0
        let minY = ys.min() ?? 0
        return CGRect(x: minX, y: minY, width: (xs.max() ?? 1) - minX, height: (ys.max() ?? 1) - minY)
    }
}

enum ToneFilter: String, CaseIterable, Sendable {
    case original
    case enhance

    var title: String {
        switch self {
        case .original: "そのまま"
        case .enhance: "補正"
        }
    }
}

struct ImageAdjustment: Equatable, Sendable {
    var quad = Quad.full
    var quarterTurns = 0
    var filter = ToneFilter.original
    var brightness = 0.0
    var contrast = 1.0

    var isIdentity: Bool { self == ImageAdjustment() }
}

enum ImageAdjuster {
    static let context = CIContext(options: [.cacheIntermediates: false])

    static func apply(_ adjustment: ImageAdjustment, to input: CIImage) -> CIImage {
        var image = input
        let inputExtent = input.extent

        if !adjustment.quad.isFull {
            let rect = adjustment.quad.boundingRect
            let cropRect = CGRect(
                x: inputExtent.minX + rect.minX * inputExtent.width,
                y: inputExtent.minY + (1 - rect.maxY) * inputExtent.height,
                width: rect.width * inputExtent.width,
                height: rect.height * inputExtent.height
            ).integral.intersection(inputExtent)
            if cropRect.width >= 8, cropRect.height >= 8 {
                image = image.cropped(to: cropRect)
            }
        }

        switch ((adjustment.quarterTurns % 4) + 4) % 4 {
        case 1: image = image.oriented(.right)
        case 2: image = image.oriented(.down)
        case 3: image = image.oriented(.left)
        default: break
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let baseExtent = image.extent

        if adjustment.filter == .enhance {
            if let enhancer = CIFilter(name: "CIDocumentEnhancer") {
                enhancer.setValue(image, forKey: kCIInputImageKey)
                enhancer.setValue(1.0, forKey: "inputAmount")
                if let output = enhancer.outputImage {
                    image = output.cropped(to: baseExtent)
                }
            } else {
                let controls = CIFilter.colorControls()
                controls.inputImage = image
                controls.contrast = 1.25
                controls.brightness = 0.04
                controls.saturation = 1.1
                if let output = controls.outputImage {
                    image = output.cropped(to: baseExtent)
                }
            }
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = image
            sharpen.sharpness = 0.4
            if let output = sharpen.outputImage {
                image = output.cropped(to: baseExtent)
            }
            // CIDocumentEnhancer calibrates against the whole input frame, so a page photographed
            // with a lot of surrounding background (rather than filling the frame) can come out
            // visibly flatter than one that's tightly framed. Measure the actual result and stretch
            // its tonal range back out; an already well-corrected image is left effectively untouched.
            if let leveled = autoLevels(image, extent: baseExtent) {
                image = leveled
            }
        }

        if adjustment.brightness != 0 || adjustment.contrast != 1 {
            let controls = CIFilter.colorControls()
            controls.inputImage = image
            controls.brightness = Float(adjustment.brightness)
            controls.contrast = Float(adjustment.contrast)
            controls.saturation = 1
            if let output = controls.outputImage {
                image = output.cropped(to: baseExtent)
            }
        }
        return image
    }

    /// Adaptive levels stretch: measures the enhanced image's actual tonal range on a tiny
    /// downsample and remaps it toward full black/white, correcting under-corrected inputs
    /// without doing anything meaningful to inputs whose range is already close to full.
    private static func autoLevels(_ image: CIImage, extent: CGRect) -> CIImage? {
        guard extent.width >= 8, extent.height >= 8 else { return nil }
        let maxDimension: CGFloat = 96
        let scale = min(maxDimension / extent.width, maxDimension / extent.height, 1)
        guard scale > 0 else { return nil }
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgSmall = context.createCGImage(small, from: small.extent.integral),
              let histogram = luminanceHistogram(of: cgSmall) else { return nil }

        let low = percentileLevel(histogram, percentile: 0.02)
        let high = percentileLevel(histogram, percentile: 0.98)
        // Skip when there's no real headroom to recover: a range that's already close to full
        // (or degenerate) would gain nothing from stretching and risks amplifying noise.
        guard high > low, high - low < 230, (low > 6 || high < 248) else { return nil }

        let toneCurve = CIFilter.toneCurve()
        toneCurve.inputImage = image
        let lowN = CGFloat(low) / 255
        let highN = CGFloat(high) / 255
        toneCurve.point0 = CGPoint(x: 0, y: 0)
        toneCurve.point1 = CGPoint(x: lowN, y: 0.02)
        toneCurve.point2 = CGPoint(x: (lowN + highN) / 2, y: 0.5)
        toneCurve.point3 = CGPoint(x: highN, y: 0.98)
        toneCurve.point4 = CGPoint(x: 1, y: 1)
        return toneCurve.outputImage?.cropped(to: extent)
    }

    private static func luminanceHistogram(of image: CGImage) -> [Int]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let bitmapContext = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        bitmapContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var histogram = [Int](repeating: 0, count: 256)
        var offset = 0
        for _ in 0..<(width * height) {
            let r = Int(buffer[offset])
            let g = Int(buffer[offset + 1])
            let b = Int(buffer[offset + 2])
            let luminance = (r * 299 + g * 587 + b * 114) / 1000
            histogram[min(max(luminance, 0), 255)] += 1
            offset += bytesPerPixel
        }
        return histogram
    }

    private static func percentileLevel(_ histogram: [Int], percentile: Double) -> Int {
        let total = histogram.reduce(0, +)
        guard total > 0 else { return 0 }
        let target = Double(total) * percentile
        var cumulative = 0
        for (level, count) in histogram.enumerated() {
            cumulative += count
            if Double(cumulative) >= target {
                return level
            }
        }
        return 255
    }

    static func render(_ adjustment: ImageAdjustment, image: CGImage) -> CGImage? {
        let output = apply(adjustment, to: CIImage(cgImage: image))
        let extent = output.extent.integral
        guard extent.width >= 1, extent.height >= 1 else { return nil }
        return context.createCGImage(output, from: extent)
    }

    static func renderFile(from source: URL, adjustment: ImageAdjustment, to destination: URL) throws -> Double {
        guard let input = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]) else {
            throw ImportError.unreadableImage
        }
        let output = apply(adjustment, to: input)
        let extent = output.extent.integral
        guard extent.width >= 1, extent.height >= 1,
              let cgImage = context.createCGImage(output, from: extent) else {
            throw ImportError.unreadableImage
        }
        try ImportProcessor.writeJPEG(cgImage, to: destination)
        return Double(cgImage.height) / Double(cgImage.width)
    }

    static func detectQuad(in image: CGImage) -> Quad? {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let segmentation = VNDetectDocumentSegmentationRequest()
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 1
        rectangles.minimumConfidence = 0.6
        rectangles.minimumSize = 0.3
        rectangles.minimumAspectRatio = 0.3
        rectangles.quadratureTolerance = 30
        try? handler.perform([segmentation, rectangles])

        let observation = segmentation.results?.first(where: { $0.confidence >= 0.5 })
            ?? rectangles.results?.first
        guard let observation else { return nil }

        func convert(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, 0), 1), y: min(max(1 - point.y, 0), 1))
        }
        let quad = Quad(
            topLeft: convert(observation.topLeft),
            topRight: convert(observation.topRight),
            bottomRight: convert(observation.bottomRight),
            bottomLeft: convert(observation.bottomLeft)
        )
        let width = max(quad.topRight.x - quad.topLeft.x, quad.bottomRight.x - quad.bottomLeft.x)
        let height = max(quad.bottomLeft.y - quad.topLeft.y, quad.bottomRight.y - quad.topRight.y)
        guard width > 0.2, height > 0.2 else { return nil }
        return quad
    }

    /// Default scan-mode correction: readability enhancement plus an axis-aligned rectangular trim.
    static func autoAdjustment(at url: URL, trims: Bool) -> ImageAdjustment {
        var adjustment = ImageAdjustment()
        adjustment.filter = .enhance
        guard trims,
              let image = PageImageLoader.downsampledImage(at: url, maxPixelSize: 1200)?.cgImage,
              let quad = detectQuad(in: image),
              !quad.isFull else { return adjustment }
        adjustment.quad = boundingRectangle(of: quad)
        return adjustment
    }

    static func boundingRectangle(of quad: Quad) -> Quad {
        let xs = (0..<4).map { quad[$0].x }
        let ys = (0..<4).map { quad[$0].y }
        let minX = min(max(xs.min() ?? 0, 0), 1)
        let maxX = min(max(xs.max() ?? 1, 0), 1)
        let minY = min(max(ys.min() ?? 0, 0), 1)
        let maxY = min(max(ys.max() ?? 1, 0), 1)
        guard maxX - minX > 0.2, maxY - minY > 0.2 else { return .full }
        return Quad(
            topLeft: CGPoint(x: minX, y: minY),
            topRight: CGPoint(x: maxX, y: minY),
            bottomRight: CGPoint(x: maxX, y: maxY),
            bottomLeft: CGPoint(x: minX, y: maxY)
        )
    }
}
