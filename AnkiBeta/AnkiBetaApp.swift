import SwiftUI
import SwiftData

@main
struct AnkiBetaApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
        }
        .modelContainer(for: [Folder.self, StudyDocument.self, DocumentPage.self, StudyMask.self])
    }
}
