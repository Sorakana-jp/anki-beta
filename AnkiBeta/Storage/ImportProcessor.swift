import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImportedPage: Sendable {
    let kind: PageKind
    let relativePath: String
    let pdfPageIndex: Int
    let aspectRatio: Double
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

    static func processImageData(_ data: Data, documentID: UUID) throws -> ImportedPage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            throw ImportError.unreadableImage
        }
        return try saveImage(from: source, documentID: documentID)
    }

    static func processFile(at url: URL, documentID: UUID) throws -> [ImportedPage] {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }

        let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        guard let contentType else { throw ImportError.unsupportedFile }

        if contentType.conforms(to: .pdf) {
            return try importPDF(at: url, documentID: documentID)
        }
        if contentType.conforms(to: .image) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else {
                throw ImportError.unreadableImage
            }
            return [try saveImage(from: source, documentID: documentID)]
        }
        throw ImportError.unsupportedFile
    }

    private static func saveImage(from source: CGImageSource, documentID: UUID) throws -> ImportedPage {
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

        let relativePath = FileStore.newRelativePath(documentID: documentID, fileExtension: "jpg")
        let url = FileStore.url(for: relativePath)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ImportError.writeFailed
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else {
            FileStore.removeFile(at: relativePath)
            throw ImportError.writeFailed
        }

        return ImportedPage(
            kind: .image,
            relativePath: relativePath,
            pdfPageIndex: 0,
            aspectRatio: Double(image.height) / Double(image.width)
        )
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

    private static func importPDF(at url: URL, documentID: UUID) throws -> [ImportedPage] {
        let relativePath = FileStore.newRelativePath(documentID: documentID, fileExtension: "pdf")
        let destination = FileStore.url(for: relativePath)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw ImportError.writeFailed
        }

        guard let pdf = CGPDFDocument(destination as CFURL) else {
            FileStore.removeFile(at: relativePath)
            throw ImportError.unreadablePDF
        }
        if pdf.isEncrypted && !pdf.isUnlocked && !pdf.unlockWithPassword("") {
            FileStore.removeFile(at: relativePath)
            throw ImportError.lockedPDF
        }

        var pages: [ImportedPage] = []
        if pdf.numberOfPages > 0 {
            for pageNumber in 1...pdf.numberOfPages {
                guard let page = pdf.page(at: pageNumber) else { continue }
                let size = PDFPageGeometry.displaySize(of: page)
                guard size.width > 0, size.height > 0 else { continue }
                pages.append(ImportedPage(
                    kind: .pdf,
                    relativePath: relativePath,
                    pdfPageIndex: pageNumber - 1,
                    aspectRatio: Double(size.height / size.width)
                ))
            }
        }
        if pages.isEmpty {
            FileStore.removeFile(at: relativePath)
            throw ImportError.unreadablePDF
        }
        return pages
    }
}
