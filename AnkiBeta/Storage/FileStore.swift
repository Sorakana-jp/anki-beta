import Foundation

enum FileStore {
    static let rootURL: URL = {
        let url = URL.applicationSupportDirectory.appending(path: "StudyFiles", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func url(for relativePath: String) -> URL {
        rootURL.appending(path: relativePath, directoryHint: .notDirectory)
    }

    static func newRelativePath(documentID: UUID, fileExtension: String) -> String {
        let directory = rootURL.appending(path: documentID.uuidString, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return "\(documentID.uuidString)/\(UUID().uuidString).\(fileExtension)"
    }

    static func removeFile(at relativePath: String) {
        try? FileManager.default.removeItem(at: url(for: relativePath))
    }

    static func deleteFiles(for documentID: UUID) {
        let directory = rootURL.appending(path: documentID.uuidString, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
    }
}
