import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct DocumentView: View {
    @Environment(\.modelContext) private var modelContext
    let document: StudyDocument

    @State private var isEditingMasks = false
    @State private var selectedMaskID: UUID?
    @State private var resetZoomToken = 0
    @State private var isShowingPhotoPicker = false
    @State private var isShowingFileImporter = false
    @State private var isShowingDetection = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var importMessage: String?

    var body: some View {
        Group {
            if document.pages.isEmpty {
                emptyState
            } else {
                StudyCanvas(
                    pages: pageSnapshots,
                    isEditing: isEditingMasks,
                    selectedMaskID: selectedMaskID,
                    resetZoomToken: resetZoomToken,
                    initialViewport: savedViewport,
                    onToggleMask: toggleMask,
                    onSelectMask: { selectedMaskID = $0 },
                    onAddMask: addMask,
                    onUpdateMask: updateMask,
                    onViewportChange: saveViewport
                )
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isEditingMasks && !document.pages.isEmpty {
                Text(editHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 12)
                    .background(.bar)
            }
        }
        .navigationTitle(document.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .photosPicker(
            isPresented: $isShowingPhotoPicker,
            selection: $photoItems,
            maxSelectionCount: nil,
            selectionBehavior: .ordered,
            matching: .images
        )
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: allowedFileTypes,
            allowsMultipleSelection: true,
            onCompletion: importFiles
        )
        .onChange(of: photoItems) { _, items in
            importPhotos(items)
        }
        .sheet(isPresented: $isShowingDetection) {
            DetectionSheet(document: document)
        }
        .overlay {
            if isImporting {
                ProgressView("取り込み中…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .alert("取り込み", isPresented: isShowingImportMessage) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? "")
        }
        .onAppear {
            document.lastOpenedAt = .now
            try? modelContext.save()
        }
    }

    // MARK: - Subviews

    private var editHint: String {
        if selectedMaskID == nil {
            return "1本指でなぞってマスクを追加・タップで選択・2本指でスクロール"
        }
        return "ドラッグで移動・角の丸をドラッグで大きさ変更・空白をタップで選択解除"
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("ページがありません", systemImage: document.mode.systemImage)
        } description: {
            Text(document.mode == .image
                 ? "ノートやプリントの写真を追加してください。"
                 : "PDFや画像を追加してください。")
        } actions: {
            Button("写真から追加") { isShowingPhotoPicker = true }
                .buttonStyle(.borderedProminent)
            Button("ファイルから追加") { isShowingFileImporter = true }
                .buttonStyle(.bordered)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Button {
                    isShowingPhotoPicker = true
                } label: {
                    Label("写真から追加", systemImage: "photo.on.rectangle")
                }
                Button {
                    isShowingFileImporter = true
                } label: {
                    Label("ファイルから追加", systemImage: "folder")
                }
            } label: {
                Image(systemName: "plus")
            }
            .disabled(isEditingMasks || isImporting)

            if !document.pages.isEmpty {
                Button(isEditingMasks ? "完了" : "編集") {
                    isEditingMasks.toggle()
                    selectedMaskID = nil
                }
            }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            if !document.pages.isEmpty {
                if isEditingMasks {
                    Button {
                        selectedMaskID = nil
                        isShowingDetection = true
                    } label: {
                        Label("自動検出", systemImage: "wand.and.stars")
                    }
                    Spacer()
                    colorMenu
                    Spacer()
                    Button(role: .destructive) {
                        deleteSelectedMask()
                    } label: {
                        Label("削除", systemImage: "trash")
                    }
                    .disabled(selectedMaskID == nil)
                } else {
                    Button("すべて隠す") { setAllMasks(covered: true) }
                    Spacer()
                    Button("全体表示") { resetZoomToken += 1 }
                    Spacer()
                    Button("すべて表示") { setAllMasks(covered: false) }
                }
            }
        }
    }

    private var colorMenu: some View {
        Menu {
            Section(selectedMaskID == nil ? "すべてのマスクの色" : "選択中のマスクの色") {
                ForEach(MaskPalette.colors) { option in
                    Button {
                        applyColor(option.hex)
                    } label: {
                        if currentColorHex == option.hex {
                            Label(option.name, systemImage: "checkmark")
                        } else {
                            Text(option.name)
                        }
                    }
                }
            }
        } label: {
            Label("色", systemImage: "paintpalette")
        }
    }

    // MARK: - Snapshots

    private var pageSnapshots: [PageSnapshot] {
        document.sortedPages.map { page in
            PageSnapshot(
                id: page.uuid,
                source: page.source,
                aspectRatio: CGFloat(page.aspectRatio),
                masks: page.masks
                    .sorted { $0.createdAt < $1.createdAt }
                    .map { mask in
                        MaskSnapshot(
                            id: mask.uuid,
                            rect: mask.normalizedRect,
                            isCovered: mask.isCovered,
                            colorHex: mask.colorHex
                        )
                    }
            )
        }
    }

    private var savedViewport: CanvasViewport {
        CanvasViewport(
            zoomScale: CGFloat(document.lastZoomScale),
            offsetFractionX: CGFloat(document.lastOffsetX),
            offsetFractionY: CGFloat(document.lastOffsetY)
        )
    }

    private var currentColorHex: String {
        if let id = selectedMaskID, let mask = findMask(id: id) {
            return mask.colorHex
        }
        return document.maskColorHex
    }

    private var allowedFileTypes: [UTType] {
        document.mode == .image ? [.image] : [.pdf, .image]
    }

    private var isShowingImportMessage: Binding<Bool> {
        Binding(
            get: { importMessage != nil },
            set: { isPresented in
                if !isPresented { importMessage = nil }
            }
        )
    }

    // MARK: - Mask actions

    private func findMask(id: UUID) -> StudyMask? {
        for page in document.pages {
            if let mask = page.masks.first(where: { $0.uuid == id }) {
                return mask
            }
        }
        return nil
    }

    private func toggleMask(_ id: UUID) {
        guard let target = findMask(id: id) else { return }
        target.isCovered.toggle()
        saveChanges()
    }

    private func addMask(pageID: UUID, rect: CGRect) {
        guard let page = document.pages.first(where: { $0.uuid == pageID }) else { return }
        let mask = StudyMask(normalizedRect: rect, colorHex: document.maskColorHex)
        modelContext.insert(mask)
        page.masks.append(mask)
        selectedMaskID = mask.uuid
        saveChanges()
    }

    private func updateMask(_ id: UUID, rect: CGRect) {
        guard let target = findMask(id: id) else { return }
        target.setNormalizedRect(rect)
        target.isAuto = false
        saveChanges()
    }

    private func deleteSelectedMask() {
        guard let id = selectedMaskID, let target = findMask(id: id) else { return }
        target.page?.masks.removeAll { $0.uuid == id }
        modelContext.delete(target)
        selectedMaskID = nil
        saveChanges()
    }

    private func applyColor(_ hex: String) {
        if let id = selectedMaskID, let target = findMask(id: id) {
            target.colorHex = hex
        } else {
            document.maskColorHex = hex
            for page in document.pages {
                for mask in page.masks {
                    mask.colorHex = hex
                }
            }
        }
        saveChanges()
    }

    private func setAllMasks(covered: Bool) {
        for page in document.pages {
            for mask in page.masks where mask.isCovered != covered {
                mask.isCovered = covered
            }
        }
        saveChanges()
    }

    private func saveViewport(_ viewport: CanvasViewport) {
        document.lastZoomScale = Double(viewport.zoomScale)
        document.lastOffsetX = Double(viewport.offsetFractionX)
        document.lastOffsetY = Double(viewport.offsetFractionY)
        try? modelContext.save()
    }

    private func saveChanges() {
        document.updatedAt = .now
        try? modelContext.save()
    }

    // MARK: - Import

    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photoItems = []
        let documentID = document.uuid
        isImporting = true

        Task {
            var imported: [ImportedPage] = []
            var failureCount = 0
            for item in items {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        failureCount += 1
                        continue
                    }
                    let page = try await Task.detached(priority: .userInitiated) {
                        try ImportProcessor.processImageData(data, documentID: documentID)
                    }.value
                    imported.append(page)
                } catch {
                    failureCount += 1
                }
            }
            finishImport(imported, failureCount: failureCount, lastError: nil)
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        let urls: [URL]
        switch result {
        case .success(let selected):
            urls = selected
        case .failure(let error):
            importMessage = error.localizedDescription
            return
        }
        guard !urls.isEmpty else { return }
        let documentID = document.uuid
        isImporting = true

        Task {
            var imported: [ImportedPage] = []
            var failureCount = 0
            var lastError: Error?
            for url in urls {
                do {
                    let pages = try await Task.detached(priority: .userInitiated) {
                        try ImportProcessor.processFile(at: url, documentID: documentID)
                    }.value
                    imported.append(contentsOf: pages)
                } catch {
                    failureCount += 1
                    lastError = error
                }
            }
            finishImport(imported, failureCount: failureCount, lastError: lastError)
        }
    }

    private func finishImport(_ imported: [ImportedPage], failureCount: Int, lastError: Error?) {
        var nextIndex = (document.pages.map(\.index).max() ?? -1) + 1
        for item in imported {
            let page = DocumentPage(
                index: nextIndex,
                kind: item.kind,
                relativePath: item.relativePath,
                pdfPageIndex: item.pdfPageIndex,
                aspectRatio: item.aspectRatio
            )
            modelContext.insert(page)
            document.pages.append(page)
            nextIndex += 1
        }
        if !imported.isEmpty {
            saveChanges()
        }
        isImporting = false

        if failureCount > 0 {
            let detail = lastError?.localizedDescription ?? "読み込めない項目がありました。"
            importMessage = "\(failureCount)件を取り込めませんでした。\n\(detail)"
        }
    }
}
