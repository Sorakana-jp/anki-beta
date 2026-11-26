import Foundation
import SwiftData

enum DocumentMode: String, Codable, CaseIterable {
    case image
    case material

    var title: String {
        switch self {
        case .image: "スキャンモード"
        case .material: "取り込みモード"
        }
    }

    var systemImage: String {
        switch self {
        case .image: "camera.viewfinder"
        case .material: "doc.richtext"
        }
    }
}

enum PageKind: String, Codable, Sendable {
    case image
    case pdf
}

@Model
final class Folder {
    var name: String
    var createdAt: Date
    var parent: Folder?

    @Relationship(deleteRule: .cascade, inverse: \Folder.parent)
    var subfolders: [Folder] = []

    @Relationship(deleteRule: .cascade, inverse: \StudyDocument.folder)
    var documents: [StudyDocument] = []

    init(name: String, parent: Folder? = nil) {
        self.name = name
        self.createdAt = .now
        self.parent = parent
    }
}

@Model
final class StudyDocument {
    var uuid: UUID = UUID()
    var name: String
    var modeRaw: String
    var createdAt: Date
    var updatedAt: Date
    var folder: Folder?
    var lastZoomScale: Double = 1.0
    var lastOffsetX: Double = 0.0
    var lastOffsetY: Double = 0.0
    var lastOpenedAt: Date?
    var maskColorHex: String = "E53935"

    @Relationship(deleteRule: .cascade, inverse: \DocumentPage.document)
    var pages: [DocumentPage] = []

    var mode: DocumentMode {
        get { DocumentMode(rawValue: modeRaw) ?? .image }
        set { modeRaw = newValue.rawValue }
    }

    var sortedPages: [DocumentPage] {
        pages.sorted { $0.index < $1.index }
    }

    init(name: String, mode: DocumentMode, folder: Folder? = nil) {
        self.name = name
        self.modeRaw = mode.rawValue
        self.createdAt = .now
        self.updatedAt = .now
        self.folder = folder
    }
}

@Model
final class DocumentPage {
    var uuid: UUID = UUID()
    var index: Int
    var kindRaw: String
    var relativePath: String
    var pdfPageIndex: Int
    var aspectRatio: Double
    var originalRelativePath: String?
    var document: StudyDocument?

    @Relationship(deleteRule: .cascade, inverse: \StudyMask.page)
    var masks: [StudyMask] = []

    var kind: PageKind {
        PageKind(rawValue: kindRaw) ?? .image
    }

    var source: PageSource {
        let url = FileStore.url(for: relativePath)
        switch kind {
        case .image: return .image(url)
        case .pdf: return .pdf(url, pageIndex: pdfPageIndex)
        }
    }

    init(index: Int, kind: PageKind, relativePath: String, pdfPageIndex: Int, aspectRatio: Double, originalRelativePath: String? = nil) {
        self.index = index
        self.kindRaw = kind.rawValue
        self.relativePath = relativePath
        self.pdfPageIndex = pdfPageIndex
        self.aspectRatio = aspectRatio
        self.originalRelativePath = originalRelativePath
    }
}

@Model
final class StudyMask {
    static let defaultColorHex = "E53935"

    var uuid: UUID = UUID()
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var isCovered: Bool = true
    var colorHex: String = StudyMask.defaultColorHex
    var createdAt: Date = Date.now
    var isAuto: Bool = false
    var page: DocumentPage?

    var normalizedRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    init(normalizedRect rect: CGRect, colorHex: String = StudyMask.defaultColorHex, isAuto: Bool = false) {
        let clampedRect = StudyMask.clamp(rect)
        self.x = clampedRect.minX
        self.y = clampedRect.minY
        self.width = clampedRect.width
        self.height = clampedRect.height
        self.colorHex = colorHex
        self.isAuto = isAuto
    }

    func setNormalizedRect(_ rect: CGRect) {
        let clampedRect = StudyMask.clamp(rect)
        x = clampedRect.minX
        y = clampedRect.minY
        width = clampedRect.width
        height = clampedRect.height
    }

    static func clamp(_ rect: CGRect) -> CGRect {
        let minX = min(max(rect.minX, 0), 1)
        let minY = min(max(rect.minY, 0), 1)
        return CGRect(
            x: minX,
            y: minY,
            width: min(max(rect.width, 0), 1 - minX),
            height: min(max(rect.height, 0), 1 - minY)
        )
    }
}
