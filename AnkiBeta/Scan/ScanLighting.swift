import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

enum ScanLighting {
    static func standard(_ image: CIImage) -> CIImage? {
        guard let enhancer = CIFilter(name: "CIDocumentEnhancer") else { return nil }
        enhancer.setValue(image, forKey: kCIInputImageKey)
        enhancer.setValue(1.0, forKey: "inputAmount")
        return enhancer.outputImage?.cropped(to: image.extent)
    }

    static func needsCorrection(_ image: CIImage, context: CIContext) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }

        // Sample in sRGB so the thresholds refer to displayed brightness.
        // Keep thin printed strokes visible in the sample.
        let side = 480
        let count = side * side
        func sample(_ input: CIImage) -> [UInt8] {
            let frame = input.extent
            let scaled = input.transformed(by: CGAffineTransform(
                translationX: -frame.minX, y: -frame.minY
            )).transformed(by: CGAffineTransform(
                scaleX: CGFloat(side) / frame.width, y: CGFloat(side) / frame.height
            ))
            var pixels = [UInt8](repeating: 0, count: count * 4)
            context.render(scaled, toBitmap: &pixels, rowBytes: side * 4,
                           bounds: CGRect(x: 0, y: 0, width: side, height: side),
                           format: .RGBA8, colorSpace: space)
            return pixels
        }
        let source = sample(image)
        return shouldReplace(source: source, output: standard(image).map(sample) ?? source)
    }

    static func shouldReplace(source: [UInt8], output: [UInt8]) -> Bool {
        guard !source.isEmpty, source.count == output.count, source.count % 4 == 0 else { return false }
        var grayPaper = 0
        var brightnessGain = 0
        var dimPaper = 0
        var darkDetail = 0
        var crushed = 0
        var white = 0
        for i in stride(from: 0, to: source.count, by: 4) {
            guard source[i + 3] == 255, output[i + 3] == 255 else { continue }
            let r = Int(source[i]), g = Int(source[i + 1]), b = Int(source[i + 2])
            let before = (r + 2 * g + b) / 4
            let after = (Int(output[i]) + 2 * Int(output[i + 1]) + Int(output[i + 2])) / 4
            if after >= 225 { white += 1 }
            guard max(r, g, b) - min(r, g, b) <= 20 else { continue }
            if (145...222).contains(before) {
                grayPaper += 1
                brightnessGain += after - before
                if after < 215 { dimPaper += 1 }
            }
            if before < 125 { darkDetail += 1 }
            if (60...145).contains(before) && after < 24 { crushed += 1 }
        }
        let count = source.count / 4
        // A relative gain can still leave most of a dim page gray. Check the
        // resulting paper level, excluding dark ink and already white pages.
        let stillDim = grayPaper * 100 >= count * 55 && white * 10 < count && darkDetail * 100 >= count
            && (brightnessGain < grayPaper * 10 || dimPaper * 4 >= grayPaper * 3)
        let lostShadows = grayPaper * 4 >= count && crushed * 100 >= count * 8
        return stillDim || lostShadows
    }

    static func correct(_ image: CIImage) -> CIImage? {
        // Estimate illumination at a fixed scale. Expand paper over thin strokes,
        // then smooth it. Only the illumination map is downsampled.
        let frame = image.extent
        let scale = min(1, 480 / max(frame.width, frame.height))
        let small = image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let gray = CIFilter.colorMatrix()
        gray.inputImage = small
        let luma = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        gray.rVector = luma
        gray.gVector = luma
        gray.bVector = luma
        // Limit shadow amplification and retain headroom on light paper.
        gray.biasVector = CIVector(x: 0.035, y: 0.035, z: 0.035, w: 0)
        let paper = CIFilter.morphologyMaximum()
        paper.inputImage = gray.outputImage
        paper.radius = 3
        guard let map = paper.outputImage?.applyingGaussianBlur(sigma: 3) else { return nil }

        let divide = CIFilter.divideBlendMode()
        divide.inputImage = map.transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        divide.backgroundImage = image
        return divide.outputImage?.cropped(to: frame)
    }
}
