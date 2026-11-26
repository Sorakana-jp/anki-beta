import ImageIO
import UIKit

enum PageSource: Hashable, Sendable {
    case image(URL)
    case pdf(URL, pageIndex: Int)

    var cacheKey: String {
        switch self {
        case .image(let url): url.path
        case .pdf(let url, let pageIndex): "\(url.path)#\(pageIndex)"
        }
    }
}

enum PDFPageGeometry {
    static func displaySize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox).standardized
        if page.rotationAngle % 180 == 0 {
            return box.size
        }
        return CGSize(width: box.height, height: box.width)
    }
}

final class PageImageLoader {
    static let shared = PageImageLoader()

    private static let pixelWidthBuckets: [CGFloat] = [512, 768, 1024, 1536, 2048, 2560]

    static func bucket(for pixelWidth: CGFloat) -> CGFloat {
        pixelWidthBuckets.first { $0 >= pixelWidth } ?? pixelWidthBuckets[pixelWidthBuckets.count - 1]
    }

    private let cache = NSCache<NSString, UIImage>()
    private let queue = OperationQueue()
    private var pdfDocuments: [URL: CGPDFDocument] = [:]

    private init() {
        let megabyte: UInt64 = 1024 * 1024
        let budget: UInt64 = ProcessInfo.processInfo.physicalMemory / 20
        let lower: UInt64 = 96 * megabyte
        let upper: UInt64 = 320 * megabyte
        let limit: UInt64 = Swift.min(Swift.max(budget, lower), upper)
        cache.totalCostLimit = Int(limit)
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    @discardableResult
    func load(
        _ source: PageSource,
        aspectRatio: CGFloat,
        pixelWidth: CGFloat,
        completion: @escaping (UIImage?) -> Void
    ) -> Operation? {
        let key = "\(source.cacheKey)@\(Int(pixelWidth))" as NSString
        if let cached = cache.object(forKey: key) {
            completion(cached)
            return nil
        }

        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let operation, !operation.isCancelled else { return }
            let image = self.render(source, aspectRatio: aspectRatio, pixelWidth: pixelWidth)
            if let image, let cgImage = image.cgImage {
                self.cache.setObject(image, forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
            }
            DispatchQueue.main.async {
                guard !operation.isCancelled else { return }
                completion(image)
            }
        }
        queue.addOperation(operation)
        return operation
    }

    private func render(_ source: PageSource, aspectRatio: CGFloat, pixelWidth: CGFloat) -> UIImage? {
        switch source {
        case .image(let url):
            return Self.downsampledImage(at: url, maxPixelSize: Int(pixelWidth * max(1, aspectRatio)))
        case .pdf(let url, let pageIndex):
            return renderPDFPage(url: url, pageIndex: pageIndex, pixelWidth: pixelWidth)
        }
    }

    static func downsampledImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func pdfDocument(at url: URL) -> CGPDFDocument? {
        if let document = pdfDocuments[url] { return document }
        guard let document = CGPDFDocument(url as CFURL) else { return nil }
        if pdfDocuments.count > 8 { pdfDocuments.removeAll() }
        pdfDocuments[url] = document
        return document
    }

    private func renderPDFPage(url: URL, pageIndex: Int, pixelWidth: CGFloat) -> UIImage? {
        guard let document = pdfDocument(at: url), let page = document.page(at: pageIndex + 1) else { return nil }
        return Self.renderPDFPage(page, pixelWidth: pixelWidth)
    }

    static func renderPDFPage(_ page: CGPDFPage, pixelWidth: CGFloat) -> UIImage? {
        let nativeSize = PDFPageGeometry.displaySize(of: page)
        guard nativeSize.width > 0, nativeSize.height > 0 else { return nil }

        let scale = pixelWidth / nativeSize.width
        let size = CGSize(width: pixelWidth, height: (nativeSize.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            UIColor.white.setFill()
            rendererContext.fill(CGRect(origin: .zero, size: size))
            let context = rendererContext.cgContext
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: scale, y: -scale)
            let transform = page.getDrawingTransform(
                .cropBox,
                rect: CGRect(origin: .zero, size: nativeSize),
                rotate: 0,
                preserveAspectRatio: true
            )
            context.concatenate(transform)
            context.drawPDFPage(page)
        }
    }
}
