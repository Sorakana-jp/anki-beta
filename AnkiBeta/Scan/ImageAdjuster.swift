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
    var correctUnevenLighting = false
    var brightness = 0.0
    var contrast = 1.0

    var isIdentity: Bool {
        quad == .full && quarterTurns == 0 && filter == .original && brightness == 0 && contrast == 1
    }
}

enum ImageAdjuster {
    static let context = CIContext(options: [.cacheIntermediates: false])

    private static func framed(_ adjustment: ImageAdjustment, input: CIImage) -> CIImage {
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
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    static func apply(_ adjustment: ImageAdjustment, to input: CIImage) -> CIImage {
        var image = framed(adjustment, input: input)
        let baseExtent = image.extent

        if adjustment.filter == .enhance {
            if adjustment.correctUnevenLighting, let output = ScanLighting.correct(image) {
                image = output
            } else if let output = ScanLighting.standard(image) {
                image = output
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

    static func render(_ adjustment: ImageAdjustment, image: CGImage) -> CGImage? {
        renderOutput(apply(adjustment, to: CIImage(cgImage: image)))
    }

    private static func renderOutput(_ output: CIImage) -> CGImage? {
        let extent = output.extent.integral
        guard extent.width >= 1, extent.height >= 1 else { return nil }
        if let rendered = context.createCGImage(output, from: extent) { return rendered }
        // Retry the same filter chain if the default renderer cannot allocate the frame.
        let fallback = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        return fallback.createCGImage(output, from: extent)
    }

    static func renderFile(from source: URL, adjustment: ImageAdjustment, to destination: URL) throws -> Double {
        guard let input = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]) else {
            throw ImportError.unreadableImage
        }
        guard let cgImage = renderOutput(apply(adjustment, to: input)) else {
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
        guard trims else { return adjustment }
        let preview = PageImageLoader.downsampledImage(at: url, maxPixelSize: 1200)?.cgImage
        if let preview, let quad = detectQuad(in: preview), !quad.isFull {
            adjustment.quad = boundingRectangle(of: quad)
        }
        // Use the same orientation, resolution and crop as renderFile. A preview
        // may lose thin strokes or include dark surroundings outside the page.
        let input = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
            ?? preview.map { CIImage(cgImage: $0) }
        if let input {
            adjustment.correctUnevenLighting = ScanLighting.needsCorrection(
                framed(adjustment, input: input), context: context
            )
        }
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
