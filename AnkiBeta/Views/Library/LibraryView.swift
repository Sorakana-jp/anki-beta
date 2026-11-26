import SwiftData
import SwiftUI
import UIKit

enum LibraryRoute: Hashable {
    case folder(Folder)
    case document(StudyDocument)
}

struct LibraryView: View {
    @State private var path: [LibraryRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            FolderContentView(folder: nil, path: $path)
                .navigationDestination(for: LibraryRoute.self) { route in
                    switch route {
                    case .folder(let folder):
                        FolderContentView(folder: folder, path: $path)
                    case .document(let document):
                        DocumentView(document: document)
                    }
                }
        }
    }
}

enum LibraryItem: Identifiable {
    case folder(Folder)
    case document(StudyDocument)

    var id: PersistentIdentifier {
        switch self {
        case .folder(let folder): folder.persistentModelID
        case .document(let document): document.persistentModelID
        }
    }

    var name: String {
        switch self {
        case .folder(let folder): folder.name
        case .document(let document): document.name
        }
    }
}

private enum NamePrompt {
    case newDocument(DocumentMode)
    case newFolder
    case rename(LibraryItem)

    var title: String {
        switch self {
        case .newDocument: "新規ファイル"
        case .newFolder: "新規フォルダ"
        case .rename: "名前を変更"
        }
    }

    var message: String {
        switch self {
        case .newDocument(let mode): mode.title
        case .newFolder: "フォルダ名を入力してください"
        case .rename(let item): "「\(item.name)」の新しい名前"
        }
    }

    var placeholder: String {
        switch self {
        case .newFolder: "フォルダ名"
        case .rename(.folder): "フォルダ名"
        default: "ファイル名"
        }
    }
}

struct FolderContentView: View {
    @Environment(\.modelContext) private var modelContext
    let folder: Folder?
    @Binding var path: [LibraryRoute]

    @Query private var allFolders: [Folder]
    @Query(sort: \StudyDocument.updatedAt, order: .reverse) private var allDocuments: [StudyDocument]

    @State private var namePrompt: NamePrompt?
    @State private var nameText = ""
    @State private var moveTarget: LibraryItem?
    @State private var deleteTarget: LibraryItem?
    @State private var importRequest: ImportRequest?
    @State private var pendingOpenDocument: StudyDocument?

    var body: some View {
        Group {
            if subfolders.isEmpty && documents.isEmpty {
                ContentUnavailableView(
                    folder == nil ? "ファイルがありません" : "このフォルダは空です",
                    systemImage: folder == nil ? "tray" : "folder",
                    description: Text("右上の + からファイルやフォルダを作成できます。")
                )
            } else {
                List {
                    if !subfolders.isEmpty {
                        Section("フォルダ") {
                            ForEach(subfolders) { subfolder in
                                NavigationLink(value: LibraryRoute.folder(subfolder)) {
                                    FolderRow(folder: subfolder)
                                }
                                .contextMenu { itemActions(.folder(subfolder)) }
                                .swipeActions(edge: .trailing) { swipeActions(.folder(subfolder)) }
                            }
                        }
                    }
                    if !documents.isEmpty {
                        Section("ファイル") {
                            ForEach(documents) { document in
                                NavigationLink(value: LibraryRoute.document(document)) {
                                    DocumentRow(document: document)
                                }
                                .contextMenu { itemActions(.document(document)) }
                                .swipeActions(edge: .trailing) { swipeActions(.document(document)) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(folder?.name ?? "暗記ノート")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(DocumentMode.allCases, id: \.self) { mode in
                        Button {
                            showPrompt(.newDocument(mode), text: "")
                        } label: {
                            Label("\(mode.title)で新規作成", systemImage: mode.systemImage)
                        }
                    }
                    Divider()
                    Menu {
                        if ImportSource.isCameraAvailable {
                            Button {
                                importRequest = ImportRequest(source: .camera, mode: .image)
                            } label: {
                                Label("カメラでスキャン", systemImage: "doc.viewfinder")
                            }
                        }
                        Button {
                            importRequest = ImportRequest(source: .photos, mode: .image)
                        } label: {
                            Label("写真から", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            importRequest = ImportRequest(source: .files, mode: .material)
                        } label: {
                            Label("ファイルから（PDF・画像）", systemImage: "folder")
                        }
                    } label: {
                        Label("取り込んで新規作成", systemImage: "square.and.arrow.down")
                    }
                    Divider()
                    Button {
                        showPrompt(.newFolder, text: "")
                    } label: {
                        Label("新規フォルダ", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .alert(namePrompt?.title ?? "", isPresented: isShowingPrompt) {
            TextField(namePrompt?.placeholder ?? "", text: $nameText)
            Button("OK") { commitPrompt() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(namePrompt?.message ?? "")
        }
        .confirmationDialog(
            deleteTarget.map { "「\($0.name)」を削除しますか？" } ?? "",
            isPresented: isShowingDelete,
            titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) { performDelete() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .sheet(item: $moveTarget) { item in
            MoveSheet(item: item) { destination in
                move(item, to: destination)
            }
        }
        .sheet(item: $importRequest, onDismiss: openPendingDocument) { request in
            ImportSheet(
                destination: .new(folder: folder),
                initialSource: request.source,
                initialMode: request.mode
            ) { created in
                pendingOpenDocument = created.count == 1 ? created.first : nil
            }
        }
    }

    private func openPendingDocument() {
        guard let document = pendingOpenDocument else { return }
        pendingOpenDocument = nil
        path.append(.document(document))
    }

    // MARK: - Data

    private var subfolders: [Folder] {
        allFolders
            .filter { $0.parent?.persistentModelID == folder?.persistentModelID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var documents: [StudyDocument] {
        allDocuments.filter { $0.folder?.persistentModelID == folder?.persistentModelID }
    }

    private var isShowingPrompt: Binding<Bool> {
        Binding(
            get: { namePrompt != nil },
            set: { isPresented in
                if !isPresented { namePrompt = nil }
            }
        )
    }

    private var isShowingDelete: Binding<Bool> {
        Binding(
            get: { deleteTarget != nil },
            set: { isPresented in
                if !isPresented { deleteTarget = nil }
            }
        )
    }

    private var deleteMessage: String {
        switch deleteTarget {
        case .folder(let target):
            let count = Self.documentCount(in: target)
            return count == 0
                ? "フォルダ内のフォルダもすべて削除されます。"
                : "フォルダ内のファイル\(count)件もすべて削除されます。この操作は取り消せません。"
        case .document:
            return "マスクや学習状態も削除されます。この操作は取り消せません。"
        case nil:
            return ""
        }
    }

    // MARK: - Row actions

    @ViewBuilder
    private func itemActions(_ item: LibraryItem) -> some View {
        Button {
            showPrompt(.rename(item), text: item.name)
        } label: {
            Label("名前を変更", systemImage: "pencil")
        }
        Button {
            moveTarget = item
        } label: {
            Label("移動", systemImage: "folder")
        }
        Button(role: .destructive) {
            deleteTarget = item
        } label: {
            Label("削除", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func swipeActions(_ item: LibraryItem) -> some View {
        Button {
            deleteTarget = item
        } label: {
            Label("削除", systemImage: "trash")
        }
        .tint(.red)
        Button {
            moveTarget = item
        } label: {
            Label("移動", systemImage: "folder")
        }
        .tint(.indigo)
        Button {
            showPrompt(.rename(item), text: item.name)
        } label: {
            Label("名前", systemImage: "pencil")
        }
        .tint(.gray)
    }

    private func showPrompt(_ prompt: NamePrompt, text: String) {
        nameText = text
        namePrompt = prompt
    }

    private func commitPrompt() {
        guard let prompt = namePrompt else { return }
        let trimmed = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch prompt {
        case .newDocument(let mode):
            let document = StudyDocument(name: trimmed.isEmpty ? "新規ファイル" : trimmed, mode: mode)
            modelContext.insert(document)
            document.folder = folder
            try? modelContext.save()
            namePrompt = nil
            path.append(.document(document))
            return
        case .newFolder:
            let newFolder = Folder(name: trimmed.isEmpty ? "新規フォルダ" : trimmed)
            modelContext.insert(newFolder)
            newFolder.parent = folder
        case .rename(let item):
            guard !trimmed.isEmpty else { break }
            switch item {
            case .folder(let target):
                target.name = trimmed
            case .document(let target):
                target.name = trimmed
                target.updatedAt = .now
            }
        }
        try? modelContext.save()
        namePrompt = nil
    }

    private func move(_ item: LibraryItem, to destination: Folder?) {
        switch item {
        case .folder(let target):
            target.parent = destination
        case .document(let target):
            target.folder = destination
        }
        try? modelContext.save()
    }

    private func performDelete() {
        guard let item = deleteTarget else { return }
        switch item {
        case .folder(let target):
            deleteFolderRecursively(target)
        case .document(let target):
            FileStore.deleteFiles(for: target.uuid)
            modelContext.delete(target)
        }
        try? modelContext.save()
        deleteTarget = nil
    }

    private func deleteFolderRecursively(_ target: Folder) {
        for subfolder in target.subfolders {
            deleteFolderRecursively(subfolder)
        }
        for document in target.documents {
            FileStore.deleteFiles(for: document.uuid)
            modelContext.delete(document)
        }
        modelContext.delete(target)
    }

    private static func documentCount(in folder: Folder) -> Int {
        folder.documents.count + folder.subfolders.reduce(0) { $0 + documentCount(in: $1) }
    }
}

// MARK: - Rows

private struct FolderRow: View {
    let folder: Folder

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        if !folder.subfolders.isEmpty { parts.append("フォルダ\(folder.subfolders.count)") }
        parts.append("ファイル\(folder.documents.count)")
        return parts.joined(separator: "・")
    }
}

private struct DocumentRow: View {
    let document: StudyDocument

    var body: some View {
        HStack(spacing: 12) {
            DocumentThumbnail(document: document)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.name)
                HStack(spacing: 6) {
                    Image(systemName: document.mode.systemImage)
                    Text("\(document.pages.count)ページ")
                    Text("マスク\(maskCount)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(document.updatedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var maskCount: Int {
        document.pages.reduce(0) { $0 + $1.masks.count }
    }
}

private struct DocumentThumbnail: View {
    let document: StudyDocument
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemBackground)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: document.mode.systemImage)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 44, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator), lineWidth: 0.5))
        .task(id: thumbnailKey) {
            await loadThumbnail()
        }
    }

    private var firstPage: DocumentPage? {
        document.sortedPages.first
    }

    private var thumbnailKey: String {
        firstPage?.source.cacheKey ?? ""
    }

    private func loadThumbnail() async {
        guard let page = firstPage else {
            image = nil
            return
        }
        let source = page.source
        let aspectRatio = CGFloat(page.aspectRatio)
        image = await withCheckedContinuation { continuation in
            PageImageLoader.shared.load(source, aspectRatio: aspectRatio, pixelWidth: 512) { loaded in
                continuation.resume(returning: loaded)
            }
        }
    }
}

// MARK: - Move sheet

private struct MoveSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var allFolders: [Folder]
    let item: LibraryItem
    let onMove: (Folder?) -> Void

    var body: some View {
        NavigationStack {
            List {
                Button {
                    onMove(nil)
                    dismiss()
                } label: {
                    Label("ホーム（最上位）", systemImage: "house")
                }
                .disabled(currentParentID == nil)

                ForEach(entries, id: \.folder.persistentModelID) { entry in
                    Button {
                        onMove(entry.folder)
                        dismiss()
                    } label: {
                        Label(entry.folder.name, systemImage: "folder")
                            .padding(.leading, CGFloat(entry.depth) * 18)
                    }
                    .disabled(entry.folder.persistentModelID == currentParentID)
                }
            }
            .navigationTitle("「\(item.name)」の移動先")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
    }

    private var currentParentID: PersistentIdentifier? {
        switch item {
        case .folder(let folder): folder.parent?.persistentModelID
        case .document(let document): document.folder?.persistentModelID
        }
    }

    private var excludedID: PersistentIdentifier? {
        if case .folder(let folder) = item { return folder.persistentModelID }
        return nil
    }

    private var entries: [(folder: Folder, depth: Int)] {
        var result: [(folder: Folder, depth: Int)] = []
        func visit(_ folders: [Folder], depth: Int) {
            for folder in Self.sorted(folders) where folder.persistentModelID != excludedID {
                result.append((folder, depth))
                visit(folder.subfolders, depth: depth + 1)
            }
        }
        visit(allFolders.filter { $0.parent == nil }, depth: 0)
        return result
    }

    private static func sorted(_ folders: [Folder]) -> [Folder] {
        folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
