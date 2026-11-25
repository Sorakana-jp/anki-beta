import SwiftUI
import SwiftData

struct HomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StudyDocument.updatedAt, order: .reverse) private var documents: [StudyDocument]

    @State private var path: [StudyDocument] = []
    @State private var pendingMode: DocumentMode?
    @State private var newDocumentName = ""

    var body: some View {
        NavigationStack(path: $path) {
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
                            NavigationLink(value: document) {
                                DocumentRow(document: document)
                            }
                        }
                        .onDelete(perform: deleteDocuments)
                    }
                }
            }
            .navigationTitle("暗記ノート")
            .navigationDestination(for: StudyDocument.self) { document in
                DocumentView(document: document)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(DocumentMode.allCases, id: \.self) { mode in
                            Button {
                                newDocumentName = ""
                                pendingMode = mode
                            } label: {
                                Label("\(mode.title)で新規作成", systemImage: mode.systemImage)
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("新規ファイル", isPresented: isShowingNameAlert) {
                TextField("ファイル名", text: $newDocumentName)
                Button("作成") { createDocument() }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text(pendingMode?.title ?? "")
            }
        }
    }

    private var isShowingNameAlert: Binding<Bool> {
        Binding(
            get: { pendingMode != nil },
            set: { isPresented in
                if !isPresented { pendingMode = nil }
            }
        )
    }

    private func createDocument() {
        guard let mode = pendingMode else { return }
        let trimmed = newDocumentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let document = StudyDocument(name: trimmed.isEmpty ? "新規ファイル" : trimmed, mode: mode)
        modelContext.insert(document)
        try? modelContext.save()
        pendingMode = nil
        path.append(document)
    }

    private func deleteDocuments(at offsets: IndexSet) {
        for index in offsets {
            let document = documents[index]
            FileStore.deleteFiles(for: document.uuid)
            modelContext.delete(document)
        }
        try? modelContext.save()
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
                HStack(spacing: 8) {
                    Text("\(document.pages.count)ページ")
                    Text(document.updatedAt, format: .dateTime.year().month().day().hour().minute())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    HomeView()
        .modelContainer(for: [Folder.self, StudyDocument.self, DocumentPage.self, StudyMask.self], inMemory: true)
}
