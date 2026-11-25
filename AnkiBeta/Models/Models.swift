import Foundation
import SwiftData

enum DocumentMode: String, Codable, CaseIterable {
    case image
    case material

    var title: String {
        switch self {
        case .image: "画像モード"
        case .material: "資料モード"
        }
    }

    var systemImage: String {
        switch self {
        case .image: "camera.viewfinder"
        case .material: "doc.richtext"
        }
    }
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
    var name: String
    var modeRaw: String
    var createdAt: Date
    var updatedAt: Date
    var folder: Folder?

    var mode: DocumentMode {
        get { DocumentMode(rawValue: modeRaw) ?? .image }
        set { modeRaw = newValue.rawValue }
    }

    init(name: String, mode: DocumentMode, folder: Folder? = nil) {
        self.name = name
        self.modeRaw = mode.rawValue
        self.createdAt = .now
        self.updatedAt = .now
        self.folder = folder
    }
}
