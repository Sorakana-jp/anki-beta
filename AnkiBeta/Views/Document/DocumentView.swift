import SwiftData
import SwiftUI

struct DocumentView: View {
    @Environment(\.modelContext) private var modelContext
    let document: StudyDocument

    @State private var isEditingMasks = false
    @State private var selectedMaskID: UUID?
    @State private var resetZoomToken = 0
    @State private var isShowingDetection = false
    @State private var importRequest: ImportRequest?
    @State private var history = MaskHistory()
    @State private var detectionBaseline: [UUID: MaskState]?
    @State private var isRenaming = false
    @State private var renameText = ""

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
        .alert("名前を変更", isPresented: $isRenaming) {
            TextField("ファイル名", text: $renameText)
            Button("OK") { commitRename() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("「\(document.name)」の新しい名前")
        }
        .sheet(isPresented: $isShowingDetection, onDismiss: finishDetection) {
            DetectionSheet(document: document)
        }
        .sheet(item: $importRequest) { request in
            ImportSheet(
                destination: .existing(document),
                initialSource: request.source,
                initialMode: document.mode
            ) { _ in }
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
                 ? "ノートやプリントをスキャンするか、写真を追加してください。"
                 : "PDFや画像を追加してください。")
        } actions: {
            if allowsCamera {
                Button("カメラで撮影") { startImport(.camera) }
                    .buttonStyle(.borderedProminent)
            }
            Button("写真から追加") { startImport(.photos) }
                .buttonStyle(.bordered)
            Button("ファイルから追加") { startImport(.files) }
                .buttonStyle(.bordered)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Button {
                renameText = document.name
                isRenaming = true
            } label: {
                Text(document.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .accessibilityHint("タップして名前を変更")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isEditingMasks {
                Button {
                    undo()
                } label: {
                    Label("元に戻す", systemImage: "arrow.uturn.backward")
                }
                .disabled(!history.canUndo)
                .keyboardShortcut("z", modifiers: .command)

                Button {
                    redo()
                } label: {
                    Label("やり直す", systemImage: "arrow.uturn.forward")
                }
                .disabled(!history.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
            } else {
                Menu {
                    if allowsCamera {
                        Button {
                            startImport(.camera)
                        } label: {
                            Label("カメラで撮影", systemImage: "camera")
                        }
                    }
                    Button {
                        startImport(.photos)
                    } label: {
                        Label("写真から追加", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        startImport(.files)
                    } label: {
                        Label("ファイルから追加", systemImage: "folder")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }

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
                        openDetection()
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

    // MARK: - Mask actions

    private func findMask(id: UUID) -> StudyMask? {
        for page in document.pages {
            if let mask = page.masks.first(where: { $0.uuid == id }) {
                return mask
            }
        }
        return nil
    }

    private func performEdit(_ edit: () -> Void) {
        let before = MaskStateStore.snapshot(of: document)
        edit()
        history.record(MaskChange(from: before, to: MaskStateStore.snapshot(of: document)))
        saveChanges()
    }

    private func toggleMask(_ id: UUID) {
        guard let target = findMask(id: id) else { return }
        target.isCovered.toggle()
        saveChanges()
    }

    private func addMask(pageID: UUID, rect: CGRect) {
        guard let page = document.pages.first(where: { $0.uuid == pageID }) else { return }
        performEdit {
            let mask = StudyMask(normalizedRect: rect, colorHex: document.maskColorHex)
            modelContext.insert(mask)
            page.masks.append(mask)
            selectedMaskID = mask.uuid
        }
    }

    private func updateMask(_ id: UUID, rect: CGRect) {
        guard let target = findMask(id: id) else { return }
        performEdit {
            target.setNormalizedRect(rect)
            target.isAuto = false
        }
    }

    private func deleteSelectedMask() {
        guard let id = selectedMaskID, let target = findMask(id: id) else { return }
        performEdit {
            target.page?.masks.removeAll { $0.uuid == id }
            modelContext.delete(target)
            selectedMaskID = nil
        }
    }

    private func applyColor(_ hex: String) {
        performEdit {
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
        }
    }

    private func setAllMasks(covered: Bool) {
        for page in document.pages {
            for mask in page.masks where mask.isCovered != covered {
                mask.isCovered = covered
            }
        }
        saveChanges()
    }

    // MARK: - Undo / redo

    private func undo() {
        guard let change = history.takeUndo() else { return }
        MaskStateStore.restore(change.before, ids: change.ids, in: document, context: modelContext)
        finishHistoryStep()
    }

    private func redo() {
        guard let change = history.takeRedo() else { return }
        MaskStateStore.restore(change.after, ids: change.ids, in: document, context: modelContext)
        finishHistoryStep()
    }

    private func finishHistoryStep() {
        if let id = selectedMaskID, findMask(id: id) == nil {
            selectedMaskID = nil
        }
        saveChanges()
    }

    private func openDetection() {
        selectedMaskID = nil
        detectionBaseline = MaskStateStore.snapshot(of: document)
        isShowingDetection = true
    }

    private func finishDetection() {
        guard let before = detectionBaseline else { return }
        detectionBaseline = nil
        history.record(MaskChange(from: before, to: MaskStateStore.snapshot(of: document)))
    }

    // MARK: - Persistence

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

    private var allowsCamera: Bool {
        document.mode == .image && ImportSource.isCameraAvailable
    }

    private func startImport(_ source: ImportSource) {
        importRequest = ImportRequest(source: source, mode: document.mode)
    }

    private func commitRename() {
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != document.name else { return }
        document.name = trimmed
        saveChanges()
    }
}
