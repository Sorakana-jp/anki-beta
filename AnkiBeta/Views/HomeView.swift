import SwiftUI
import SwiftData

struct HomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StudyDocument.updatedAt, order: .reverse) private var documents: [StudyDocument]

    var body: some View {
        NavigationStack {
            Group {
                if documents.isEmpty {
                    ContentUnavailableView(
                        "ファイルがありません",
                        systemImage: "tray",
                        description: Text("右上の + から画像モードまたは資料モードで作成できます。")
                    )
                } else {
                    List {
                        ForEach(documents) { document in
                            DocumentRow(document: document)
                        }
                        .onDelete(perform: deleteDocuments)
                    }
                }
            }
            .navigationTitle("暗記ノート")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(DocumentMode.allCases, id: \.self) { mode in
                            Button {
                                createDocument(mode: mode)
                            } label: {
                                Label("\(mode.title)で新規作成", systemImage: mode.systemImage)
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
    }

    private func createDocument(mode: DocumentMode) {
        let document = StudyDocument(name: "新規ファイル", mode: mode)
        modelContext.insert(document)
    }

    private func deleteDocuments(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(documents[index])
        }
    }
}

private struct DocumentRow: View {
    let document: StudyDocument

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: document.mode.systemImage)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.name)
                    .font(.body)
                Text(document.updatedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    HomeView()
        .modelContainer(for: [Folder.self, StudyDocument.self], inMemory: true)
}
