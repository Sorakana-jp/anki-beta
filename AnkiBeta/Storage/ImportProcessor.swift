import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImportedPage: Sendable {
    let kind: PageKind
    let relativePath: String
    let pdfPageIndex: Int
    let aspectRatio: Double
    var originalRelativePath: String? = nil
}

struct StagedPDFPage: Sendable, Equatable {
    let index: Int
    let aspectRatio: Double
}

enum StagedContent: Sendable {
    case image(URL, aspectRatio: Double)
    case pdf(URL, pages: [StagedPDFPage])

    var fileURL: URL {
        switch self {
        case .image(let url, _): url
        case .pdf(let url, _): url
        }
    }

    var pageCount: Int {
        switch self {
        case .image: 1
        case .pdf(_, let pages): pages.count
        }
    }

    var isImage: Bool {
        if case .image = self { return true }
        return false
    }
}

enum ImportError: LocalizedError {
    case unreadableImage
    case unreadablePDF
    case lockedPDF
    case unsupportedFile
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "画像を読み込めませんでした。"
        case .unreadablePDF: "PDFを読み込めませんでした。"
        case .lockedPDF: "パスワード付きのPDFには対応していません。"
        case .unsupportedFile: "対応していないファイル形式です。"
        case .writeFailed: "ファイルを保存できませんでした。"
        }
    }
}

enum ImportProcessor {
    static let maxImagePixelSize = 3200

    // MARK: - Staging

    static func stagingURL(for sessionID: UUID) -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "ImportStaging", directoryHint: .isDirectory)
            .appending(path: sessionID.uuidString, directoryHint: .isDirectory)
    }

    static func removeStaging(for sessionID: UUID) {
        try? FileManager.default.removeItem(at: stagingURL(for: sessionID))
    }

    private static func newStagingFile(sessionID: UUID, fileExtension: String) -> URL {
        let directory = stagingURL(for: sessionID)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "\(UUID().uuidString).\(fileExtension)", directoryHint: .notDirectory)
    }

    static func stageImageData(_ data: Data, sessionID: UUID) throws -> StagedContent {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            throw ImportError.unreadableImage
        }
        return try stageImage(from: source, sessionID: sessionID)
    }

    static func stageFile(at url: URL, sessionID: UUID, rasterizePDF: Bool) throws -> [StagedContent] {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }

        let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        guard let contentType else { throw ImportError.unsupportedFile }

        if contentType.conforms(to: .pdf) {
            return try rasterizePDF
                ? stagePDFAsImages(at: url, sessionID: sessionID)
                : [stagePDF(at: url, sessionID: sessionID)]
        }
        if contentType.conforms(to: .image) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else {
                throw ImportError.unreadableImage
            }
            return [try stageImage(from: source, sessionID: sessionID)]
        }
        throw ImportError.unsupportedFile
    }

    static func stageScannedImage(_ image: CGImage, sessionID: UUID) throws -> StagedContent {
        let prepared = scaledToFit(flattenedOnWhite(image), maxPixelSize: maxImagePixelSize)
        let url = newStagingFile(sessionID: sessionID, fileExtension: "jpg")
        try writeJPEG(prepared, to: url)
        return .image(url, aspectRatio: Double(prepared.height) / Double(prepared.width))
    }

    private static func stageImage(from source: CGImageSource, sessionID: UUID) throws -> StagedContent {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImagePixelSize
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              thumbnail.width > 0, thumbnail.height > 0 else {
            throw ImportError.unreadableImage
        }
        let image = flattenedOnWhite(thumbnail)
        let url = newStagingFile(sessionID: sessionID, fileExtension: "jpg")
        try writeJPEG(image, to: url)
        return .image(url, aspectRatio: Double(image.height) / Double(image.width))
    }

    private static func stagePDF(at url: URL, sessionID: UUID) throws -> StagedContent {
        let destination = newStagingFile(sessionID: sessionID, fileExtension: "pdf")
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw ImportError.writeFailed
        }

        guard let pdf = CGPDFDocument(destination as CFURL) else {
            try? FileManager.default.removeItem(at: destination)
            throw ImportError.unreadablePDF
        }
        if pdf.isEncrypted && !pdf.isUnlocked && !pdf.unlockWithPassword("") {
            try? FileManager.default.removeItem(at: destination)
            throw ImportError.lockedPDF
        }

        var pages: [StagedPDFPage] = []
        if pdf.numberOfPages > 0 {
            for pageNumber in 1...pdf.numberOfPages {
                guard let page = pdf.page(at: pageNumber) else { continue }
                let size = PDFPageGeometry.displaySize(of: page)
                guard size.width > 0, size.height > 0 else { continue }
                pages.append(StagedPDFPage(index: pageNumber - 1, aspectRatio: Double(size.height / size.width)))
            }
        }
        if pages.isEmpty {
            try? FileManager.default.removeItem(at: destination)
            throw ImportError.unreadablePDF
        }
        return .pdf(destination, pages: pages)
    }

    // MARK: - Commit

    private static func stagePDFAsImages(at url: URL, sessionID: UUID) throws -> [StagedContent] {
        guard let pdf = CGPDFDocument(url as CFURL) else { throw ImportError.unreadablePDF }
        if pdf.isEncrypted && !pdf.isUnlocked && !pdf.unlockWithPassword("") {
            throw ImportError.lockedPDF
        }
        guard pdf.numberOfPages > 0 else { throw ImportError.unreadablePDF }

        var result: [StagedContent] = []
        for pageNumber in 1...pdf.numberOfPages {
            try autoreleasepool {
                guard let page = pdf.page(at: pageNumber) else { return }
                let size = PDFPageGeometry.displaySize(of: page)
                guard size.width > 0, size.height > 0 else { return }
                let pixelWidth = (2400 * min(1, size.width / size.height)).rounded()
                guard let image = PageImageLoader.renderPDFPage(page, pixelWidth: pixelWidth)?.cgImage else { return }
                let destination = newStagingFile(sessionID: sessionID, fileExtension: "jpg")
                try writeJPEG(image, to: destination)
                result.append(.image(destination, aspectRatio: Double(image.height) / Double(image.width)))
            }
        }
        if result.isEmpty { throw ImportError.unreadablePDF }
        return result
    }

    static func commit(_ content: StagedContent, adjustment: ImageAdjustment?, documentID: UUID) throws -> [ImportedPage] {
        switch content {
        case .image(let url, let aspectRatio):
            let originalPath = FileStore.newRelativePath(documentID: documentID, fileExtension: "jpg")
            try moveIntoStore(url, relativePath: originalPath)
            if let adjustment, !adjustment.isIdentity {
                let correctedPath = FileStore.newRelativePath(documentID: documentID, fileExtension: "jpg")
                do {
                    let ratio = try ImageAdjuster.renderFile(
                        from: FileStore.url(for: originalPath),
                        adjustment: adjustment,
                        to: FileStore.url(for: correctedPath)
                    )
                    return [ImportedPage(
                        kind: .image,
                        relativePath: correctedPath,
                        pdfPageIndex: 0,
                        aspectRatio: ratio,
                        originalRelativePath: originalPath
                    )]
                } catch {
                    FileStore.removeFile(at: correctedPath)
                }
            }
            return [ImportedPage(kind: .image, relativePath: originalPath, pdfPageIndex: 0, aspectRatio: aspectRatio)]

        case .pdf(let url, let pages):
            let relativePath = FileStore.newRelativePath(documentID: documentID, fileExtension: "pdf")
            try moveIntoStore(url, relativePath: relativePath)
            return pages.map { page in
                ImportedPage(kind: .pdf, relativePath: relativePath, pdfPageIndex: page.index, aspectRatio: page.aspectRatio)
            }
        }
    }

    private static func moveIntoStore(_ source: URL, relativePath: String) throws {
        let destination = FileStore.url(for: relativePath)
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                try? FileManager.default.removeItem(at: source)
            } catch {
                throw ImportError.writeFailed
            }
        }
    }

    // MARK: - Image helpers

    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.9) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ImportError.writeFailed
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw ImportError.writeFailed
        }
    }

    private static func flattenedOnWhite(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return image
        default:
            break
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return image
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    private static func scaledToFit(_ image: CGImage, maxPixelSize: Int) -> CGImage {
        let longSide = max(image.width, image.height)
        guard longSide > maxPixelSize else { return image }
        let scale = Double(maxPixelSize) / Double(longSide)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
