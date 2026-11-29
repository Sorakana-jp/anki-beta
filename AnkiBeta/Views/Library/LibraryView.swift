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
    case newFolder
    case rename(LibraryItem)

    var title: String {
        switch self {
        case .newFolder: "新規フォルダ"
        case .rename: "名前を変更"
        }
    }

    var message: String {
        switch self {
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

private struct MoveRequest: Identifiable {
    let id = UUID()
    let items: [LibraryItem]
    let isBulk: Bool
}

private enum LibrarySortOption: String, CaseIterable, Identifiable {
    case standard
    case nameAscending
    case nameDescending
    case updatedDescending
    case updatedAscending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "標準"
        case .nameAscending: "名前（A→Z）"
        case .nameDescending: "名前（Z→A）"
        case .updatedDescending: "更新日時が新しい順"
        case .updatedAscending: "更新日時が古い順"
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
    @State private var moveTarget: MoveRequest?
    @State private var deleteTarget: LibraryItem?
    @State private var exportTarget: StudyDocument?
    @State private var importRequest: ImportRequest?
    @State private var pendingOpenDocument: StudyDocument?
    @State private var isSelecting = false
    @State private var selectedIDs: Set<PersistentIdentifier> = []
    @State private var isConfirmingBulkDelete = false
    @State private var searchText = ""
    @State private var sortOption: LibrarySortOption = .standard

    var body: some View {
        Group {
            if subfolders.isEmpty && documents.isEmpty {
                if !searchText.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ContentUnavailableView(
                        folder == nil ? "ファイルがありません" : "このフォルダは空です",
                        systemImage: folder == nil ? "tray" : "folder",
                        description: Text("右上の + からファイルやフォルダを作成できます。")
                    )
                }
            } else {
                List {
                    if !subfolders.isEmpty {
                        Section("フォルダ") {
                            ForEach(subfolders) { subfolder in
                                libraryRow(.folder(subfolder), route: .folder(subfolder)) {
                                    FolderRow(folder: subfolder)
                                }
                            }
                        }
                    }
                    if !documents.isEmpty {
                        Section("ファイル") {
                            ForEach(documents) { document in
                                libraryRow(.document(document), route: .document(document)) {
                                    DocumentRow(document: document)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(isSelecting ? "\(selectedIDs.count)件選択" : (folder?.name ?? "暗記ノート"))
        .navigationBarBackButtonHidden(isSelecting)
        .searchable(text: $searchText, prompt: "名前で検索")
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isAllSelected ? "選択解除" : "すべて選択") { toggleSelectAll() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") { endSelection() }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        moveTarget = MoveRequest(items: selectedItems, isBulk: true)
                    } label: {
                        Label("移動", systemImage: "folder")
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(selectedIDs.isEmpty)
                    Spacer()
                    Button(role: .destructive) {
                        isConfirmingBulkDelete = true
                    } label: {
                        Label("削除", systemImage: "trash")
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(selectedIDs.isEmpty)
                }
            } else {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("並び替え", selection: $sortOption) {
                        ForEach(LibrarySortOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Label("並び替え", systemImage: "arrow.up.arrow.down")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(DocumentMode.allCases, id: \.self) { mode in
                        Button {
                            importRequest = ImportRequest(source: nil, mode: mode)
                        } label: {
                            Label("\(mode.title)で新規作成", systemImage: mode.systemImage)
                        }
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
        .confirmationDialog(
            "\(selectedItems.count)件の項目を削除しますか？",
            isPresented: $isConfirmingBulkDelete,
            titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) { performBulkDelete() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(bulkDeleteMessage)
        }
        .sheet(item: $moveTarget) { request in
            MoveSheet(items: request.items) { destination in
                move(request.items, to: destination)
                if request.isBulk { endSelection() }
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
        .sheet(item: $exportTarget) { document in
            ExportSheet(document: document)
        }
    }

    private func openPendingDocument() {
        guard let document = pendingOpenDocument else { return }
        pendingOpenDocument = nil
        path.append(.document(document))
    }

    // MARK: - Data

    private var subfolders: [Folder] {
        var result = allFolders.filter { $0.parent?.persistentModelID == folder?.persistentModelID }
        if !searchText.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        // Folders have no updatedAt, so date-based sort options leave them in their usual
        // name order instead of claiming an update time they don't track.
        switch sortOption {
        case .nameDescending:
            return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        default:
            return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private var documents: [StudyDocument] {
        var result = allDocuments.filter { $0.folder?.persistentModelID == folder?.persistentModelID }
        if !searchText.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        switch sortOption {
        case .standard:
            return result
        case .nameAscending:
            return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .nameDescending:
            return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        case .updatedDescending:
            return result.sorted { $0.updatedAt > $1.updatedAt }
        case .updatedAscending:
            return result.sorted { $0.updatedAt < $1.updatedAt }
        }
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
    private func libraryRow<Content: View>(
        _ item: LibraryItem,
        route: LibraryRoute,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if isSelecting {
            let isSelected = selectedIDs.contains(item.id)
            Button {
                toggleSelection(item)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    content()
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: route) {
                content()
            }
            .contextMenu { itemActions(item) }
            .swipeActions(edge: .trailing) { swipeActions(item) }
        }
    }

    @ViewBuilder
    private func itemActions(_ item: LibraryItem) -> some View {
        Button {
            beginSelection(with: item)
        } label: {
            Label("選択", systemImage: "checkmark.circle")
        }
        Button {
            showPrompt(.rename(item), text: item.name)
        } label: {
            Label("名前を変更", systemImage: "pencil")
        }
        if case .document(let document) = item {
            Button {
                exportTarget = document
            } label: {
                Label("保存", systemImage: "square.and.arrow.up")
            }
        }
        Button {
            moveTarget = MoveRequest(items: [item], isBulk: false)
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
            moveTarget = MoveRequest(items: [item], isBulk: false)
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

    private func move(_ items: [LibraryItem], to destination: Folder?) {
        for item in items {
            switch item {
            case .folder(let target):
                target.parent = destination
            case .document(let target):
                target.folder = destination
            }
        }
        try? modelContext.save()
    }

    private func performDelete() {
        guard let item = deleteTarget else { return }
        delete(item)
        try? modelContext.save()
        deleteTarget = nil
    }

    private func delete(_ item: LibraryItem) {
        switch item {
        case .folder(let target):
            deleteFolderRecursively(target)
        case .document(let target):
            FileStore.deleteFiles(for: target.uuid)
            modelContext.delete(target)
        }
    }

    // MARK: - Multiple selection

    private var allItems: [LibraryItem] {
        subfolders.map { LibraryItem.folder($0) } + documents.map { LibraryItem.document($0) }
    }

    private var selectedItems: [LibraryItem] {
        allItems.filter { selectedIDs.contains($0.id) }
    }

    private var isAllSelected: Bool {
        !allItems.isEmpty && selectedItems.count == allItems.count
    }

    private func beginSelection(with item: LibraryItem) {
        selectedIDs = [item.id]
        isSelecting = true
    }

    private func endSelection() {
        isSelecting = false
        selectedIDs = []
    }

    private func toggleSelection(_ item: LibraryItem) {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    private func toggleSelectAll() {
        selectedIDs = isAllSelected ? [] : Set(allItems.map(\.id))
    }

    private var bulkDeleteMessage: String {
        var fileCount = 0
        var hasFolder = false
        for item in selectedItems {
            switch item {
            case .folder(let target):
                hasFolder = true
                fileCount += Self.documentCount(in: target)
            case .document:
                fileCount += 1
            }
        }
        return hasFolder
            ? "選択したフォルダ内も含め、ファイル\(fileCount)件が削除されます。この操作は取り消せません。"
            : "マスクや学習状態も削除されます。この操作は取り消せません。"
    }

    private func performBulkDelete() {
        for item in selectedItems {
            delete(item)
        }
        try? modelContext.save()
        endSelection()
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
    let items: [LibraryItem]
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
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
    }

    private var title: String {
        if items.count == 1, let item = items.first {
            return "「\(item.name)」の移動先"
        }
        return "\(items.count)件の移動先"
    }

    private var currentParentID: PersistentIdentifier? {
        guard let item = items.first else { return nil }
        switch item {
        case .folder(let folder): return folder.parent?.persistentModelID
        case .document(let document): return document.folder?.persistentModelID
        }
    }

    /// Selected folders (and, by skipping their subtrees, everything inside them) can't be destinations.
    private var excludedIDs: Set<PersistentIdentifier> {
        Set(items.compactMap { item in
            if case .folder(let folder) = item { return folder.persistentModelID }
            return nil
        })
    }

    private var entries: [(folder: Folder, depth: Int)] {
        var result: [(folder: Folder, depth: Int)] = []
        func visit(_ folders: [Folder], depth: Int) {
            for folder in Self.sorted(folders) where !excludedIDs.contains(folder.persistentModelID) {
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
