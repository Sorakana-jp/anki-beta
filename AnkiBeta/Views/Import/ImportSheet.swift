import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

enum ImportSource: Hashable {
    case camera
    case photos
    case files

    static var isCameraAvailable: Bool {
        VNDocumentCameraViewController.isSupported
    }
}

struct ImportRequest: Identifiable {
    let id = UUID()
    let source: ImportSource?
    let mode: DocumentMode
}

enum ImportDestination {
    case existing(StudyDocument)
    case new(folder: Folder?)
}

enum ImportThumbnailer {
    static func thumbnail(for content: StagedContent, adjustment: ImageAdjustment?) -> UIImage? {
        switch content {
        case .image(let url, _):
            guard let base = PageImageLoader.downsampledImage(at: url, maxPixelSize: 360)?.cgImage else { return nil }
            if let adjustment, !adjustment.isIdentity, let rendered = ImageAdjuster.render(adjustment, image: base) {
                return UIImage(cgImage: rendered)
            }
            return UIImage(cgImage: base)
        case .pdf(let url, let pages):
            guard let first = pages.first,
                  let document = CGPDFDocument(url as CFURL),
                  let page = document.page(at: first.index + 1) else { return nil }
            return PageImageLoader.renderPDFPage(page, pixelWidth: 240)
        }
    }

    static func detectQuad(at url: URL) -> Quad? {
        guard let image = PageImageLoader.downsampledImage(at: url, maxPixelSize: 1200)?.cgImage else { return nil }
        guard let quad = ImageAdjuster.detectQuad(in: image), !quad.isFull else { return nil }
        return quad
    }
}

enum DocumentPageWriter {
    static func append(_ pages: [ImportedPage], to document: StudyDocument, context: ModelContext) {
        guard !pages.isEmpty else { return }
        var nextIndex = (document.pages.map(\.index).max() ?? -1) + 1
        for item in pages {
            let page = DocumentPage(
                index: nextIndex,
                kind: item.kind,
                relativePath: item.relativePath,
                pdfPageIndex: item.pdfPageIndex,
                aspectRatio: item.aspectRatio,
                originalRelativePath: item.originalRelativePath
            )
            context.insert(page)
            document.pages.append(page)
            nextIndex += 1
        }
        document.updatedAt = .now
    }
}

private enum CombineStyle: Hashable {
    case combine
    case separate
}

private struct StagedItem: Identifiable {
    let id = UUID()
    var content: StagedContent
    var adjustment = ImageAdjustment()
    var name: String
    var thumbnail: UIImage?
    var isScan: Bool
    var wasAutoCorrected = false
}

private struct EditorTarget: Identifiable {
    let id: UUID
    let url: URL
    let adjustment: ImageAdjustment
}

private struct ImportJob: Sendable {
    let content: StagedContent
    let adjustment: ImageAdjustment?
    let name: String
}

struct ImportSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let destination: ImportDestination
    let initialSource: ImportSource?
    let onFinish: ([StudyDocument]) -> Void

    @State private var mode: DocumentMode
    @State private var items: [StagedItem] = []
    @State private var sessionID = UUID()
    @State private var combineStyle = CombineStyle.combine
    @State private var combinedName = ""
    @State private var isShowingPhotoPicker = false
    @State private var isShowingFileImporter = false
    @State private var isShowingScanner = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var pendingLoads = 0
    @State private var isCommitting = false
    @State private var editorTarget: EditorTarget?
    @State private var alertMessage: String?
    @State private var finishedDocuments: [StudyDocument]?
    @State private var didOpenInitialSource = false

    init(
        destination: ImportDestination,
        initialSource: ImportSource?,
        initialMode: DocumentMode,
        onFinish: @escaping ([StudyDocument]) -> Void
    ) {
        self.destination = destination
        self.initialSource = initialSource
        self.onFinish = onFinish
        switch destination {
        case .existing(let document):
            _mode = State(initialValue: document.mode)
        case .new:
            _mode = State(initialValue: initialMode)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if isNewDocument {
                    Section {
                        Picker("モード", selection: $mode) {
                            ForEach(DocumentMode.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text(modeFooter)
                    }
                }

                Section("追加") {
                    if ImportSource.isCameraAvailable {
                        Button {
                            isShowingScanner = true
                        } label: {
                            Label("カメラでスキャン", systemImage: "doc.viewfinder")
                        }
                    }
                    Button {
                        isShowingPhotoPicker = true
                    } label: {
                        Label("写真から選ぶ", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        isShowingFileImporter = true
                    } label: {
                        Label(allowsPDF ? "ファイルから選ぶ（PDF・画像）" : "ファイルから選ぶ（画像）", systemImage: "folder")
                    }
                }
                .disabled(isBusy)

                if !items.isEmpty || pendingLoads > 0 {
                    Section {
                        ForEach($items) { $item in
                            row($item)
                        }
                        .onMove { source, offset in
                            items.move(fromOffsets: source, toOffset: offset)
                        }
                        .onDelete(perform: deleteItems)

                        if pendingLoads > 0 {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("読み込み中…（残り\(pendingLoads)件）")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("取り込む項目（\(items.count)件・\(totalPages)ページ）")
                    } footer: {
                        Text(itemsFooter)
                    }
                }

                if isNewDocument && items.count > 1 {
                    Section {
                        Picker("まとめ方", selection: $combineStyle) {
                            Text("1つのファイルに結合").tag(CombineStyle.combine)
                            Text("別々のファイルにする").tag(CombineStyle.separate)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        if combineStyle == .combine {
                            TextField("ファイル名", text: $combinedName, prompt: Text(defaultCombinedName))
                        }
                    } header: {
                        Text("まとめ方")
                    } footer: {
                        Text(combineStyle == .combine
                             ? "選んだ順番で1つのファイルになります。"
                             : "項目ごとにファイルを作成します。名前は各項目で変更できます。")
                    }
                } else if isNewDocument && items.count == 1 {
                    Section("ファイル名") {
                        TextField("ファイル名", text: $combinedName, prompt: Text(defaultCombinedName))
                    }
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        ImportProcessor.removeStaging(for: sessionID)
                        dismiss()
                    }
                    .disabled(isCommitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle) { commit() }
                        .fontWeight(.semibold)
                        .disabled(items.isEmpty || isBusy)
                }
                ToolbarItem(placement: .bottomBar) {
                    if items.count > 1 {
                        EditButton()
                    }
                }
            }
            .overlay {
                if isCommitting {
                    ProgressView("保存中…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .interactiveDismissDisabled(!items.isEmpty || isBusy)
        .photosPicker(
            isPresented: $isShowingPhotoPicker,
            selection: $photoItems,
            maxSelectionCount: nil,
            selectionBehavior: .ordered,
            matching: .images
        )
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: allowsPDF ? [.pdf, .image] : [.image],
            allowsMultipleSelection: true,
            onCompletion: stageFiles
        )
        .onChange(of: photoItems) { _, selection in
            stagePhotos(selection)
        }
        .onChange(of: hasPDF) { _, containsPDF in
            if containsPDF && mode == .image && isNewDocument {
                mode = .material
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .image && hasPDF {
                mode = .material
                alertMessage = "PDFを含むため画像モードにはできません。"
                return
            }
            if newMode == .image {
                autoCorrectUnadjusted()
            }
            refreshAllThumbnails()
        }
        .fullScreenCover(isPresented: $isShowingScanner) {
            DocumentScannerView(
                onFinish: { scan in
                    isShowingScanner = false
                    stageScan(scan)
                },
                onCancel: { isShowingScanner = false },
                onError: { error in
                    isShowingScanner = false
                    alertMessage = error.localizedDescription
                }
            )
            .ignoresSafeArea()
        }
        .sheet(item: $editorTarget) { target in
            ScanEditorView(sourceURL: target.url, initialAdjustment: target.adjustment, autoDetect: false) { adjustment in
                updateAdjustment(target.id, adjustment)
            }
        }
        .alert("取り込み", isPresented: isShowingAlert) {
            Button("OK", role: .cancel) {
                if let documents = finishedDocuments {
                    finishedDocuments = nil
                    finish(documents)
                }
            }
        } message: {
            Text(alertMessage ?? "")
        }
        .task {
            guard !didOpenInitialSource, let source = initialSource else { return }
            didOpenInitialSource = true
            try? await Task.sleep(for: .milliseconds(350))
            switch source {
            case .camera:
                if ImportSource.isCameraAvailable { isShowingScanner = true }
            case .photos:
                isShowingPhotoPicker = true
            case .files:
                isShowingFileImporter = true
            }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ item: Binding<StagedItem>) -> some View {
        let value = item.wrappedValue
        HStack(spacing: 12) {
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                if let thumbnail = value.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .frame(width: 48, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator), lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 4) {
                if showsNameFields {
                    TextField("ファイル名", text: item.name)
                } else {
                    Text(value.name)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(value.content.isImage ? (value.isScan ? "スキャン" : "画像") : "PDF・\(value.content.pageCount)ページ")
                    if mode == .image && value.content.isImage && !value.adjustment.isIdentity {
                        Text(value.wasAutoCorrected ? "自動補正" : "補正済み")
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if mode == .image && value.content.isImage {
                Button("補正") { openEditor(value) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
            }
        }
    }

    // MARK: - Derived state

    private var isNewDocument: Bool {
        if case .new = destination { return true }
        return false
    }

    private var allowsPDF: Bool {
        isNewDocument || mode == .material
    }

    private var hasPDF: Bool {
        items.contains { !$0.content.isImage }
    }

    private var isBusy: Bool {
        pendingLoads > 0 || isCommitting
    }

    private var totalPages: Int {
        items.reduce(0) { $0 + $1.content.pageCount }
    }

    private var showsNameFields: Bool {
        isNewDocument && items.count > 1 && combineStyle == .separate
    }

    private var defaultCombinedName: String {
        items.first?.name ?? "新規ファイル"
    }

    private var resolvedCombinedName: String {
        let trimmed = combinedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultCombinedName : trimmed
    }

    private var navigationTitle: String {
        switch destination {
        case .existing(let document): "「\(document.name)」に追加"
        case .new: "取り込み"
        }
    }

    private var confirmTitle: String {
        if !isNewDocument { return "追加" }
        if items.count > 1 && combineStyle == .separate { return "\(items.count)件作成" }
        return "作成"
    }

    private var modeFooter: String {
        switch mode {
        case .image:
            "紙の輪郭を自動検出して台形補正します。元の画像も保存されます。"
        case .material:
            "PDFと画像を混在できます。スキャン補正は行いません。"
        }
    }

    private var itemsFooter: String {
        var parts = ["左にスワイプで削除できます。"]
        if items.count > 1 { parts.append("「編集」で順番を入れ替えられます。") }
        if mode == .image && items.contains(where: \.content.isImage) {
            parts.append("「補正」でトリミング・台形補正・明るさなどを調整できます。")
        }
        return parts.joined(separator: "")
    }

    private var isShowingAlert: Binding<Bool> {
        Binding(
            get: { alertMessage != nil },
            set: { isPresented in
                if !isPresented { alertMessage = nil }
            }
        )
    }

    // MARK: - Staging

    private func stagePhotos(_ selection: [PhotosPickerItem]) {
        guard !selection.isEmpty else { return }
        photoItems = []
        let session = sessionID
        pendingLoads += selection.count

        Task {
            var failures = 0
            for pickerItem in selection {
                do {
                    if let data = try await pickerItem.loadTransferable(type: Data.self) {
                        let content = try await Task.detached(priority: .userInitiated) {
                            try ImportProcessor.stageImageData(data, sessionID: session)
                        }.value
                        await appendStaged(content, name: "写真 \(items.count + 1)", isScan: false)
                    } else {
                        failures += 1
                    }
                } catch {
                    failures += 1
                }
                pendingLoads -= 1
            }
            if failures > 0 {
                alertMessage = "\(failures)件の写真を読み込めませんでした。"
            }
        }
    }

    private func stageFiles(_ result: Result<[URL], Error>) {
        let urls: [URL]
        switch result {
        case .success(let selected):
            urls = selected
        case .failure(let error):
            alertMessage = error.localizedDescription
            return
        }
        guard !urls.isEmpty else { return }
        let session = sessionID
        pendingLoads += urls.count

        Task {
            var failures = 0
            var lastError: Error?
            for url in urls {
                do {
                    let content = try await Task.detached(priority: .userInitiated) {
                        try ImportProcessor.stageFile(at: url, sessionID: session)
                    }.value
                    await appendStaged(content, name: url.deletingPathExtension().lastPathComponent, isScan: false)
                } catch {
                    failures += 1
                    lastError = error
                }
                pendingLoads -= 1
            }
            if failures > 0 {
                let detail = lastError?.localizedDescription ?? ""
                alertMessage = "\(failures)件を読み込めませんでした。\n\(detail)"
            }
        }
    }

    private func stageScan(_ scan: VNDocumentCameraScan) {
        let count = scan.pageCount
        guard count > 0 else { return }
        let session = sessionID
        pendingLoads += count

        Task {
            var failures = 0
            for index in 0..<count {
                if let image = Self.uprightImage(scan.imageOfPage(at: index)) {
                    do {
                        let content = try await Task.detached(priority: .userInitiated) {
                            try ImportProcessor.stageScannedImage(image, sessionID: session)
                        }.value
                        await appendStaged(content, name: "スキャン \(items.count + 1)", isScan: true)
                    } catch {
                        failures += 1
                    }
                } else {
                    failures += 1
                }
                pendingLoads -= 1
            }
            if failures > 0 {
                alertMessage = "\(failures)ページを読み込めませんでした。"
            }
        }
    }

    private static func uprightImage(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cgImage = image.cgImage {
            return cgImage
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    private func appendStaged(_ content: StagedContent, name: String, isScan: Bool) async {
        let shouldDetect = mode == .image && content.isImage && !isScan
        let result = await Task.detached(priority: .userInitiated) { () -> (Quad?, UIImage?) in
            var adjustment = ImageAdjustment()
            var detected: Quad?
            if shouldDetect, case .image(let url, _) = content {
                detected = ImportThumbnailer.detectQuad(at: url)
                if let detected { adjustment.quad = detected }
            }
            return (detected, ImportThumbnailer.thumbnail(for: content, adjustment: adjustment))
        }.value

        var item = StagedItem(content: content, name: name, isScan: isScan)
        if let quad = result.0 {
            item.adjustment.quad = quad
            item.wasAutoCorrected = true
        }
        item.thumbnail = result.1
        items.append(item)
    }

    private func deleteItems(at offsets: IndexSet) {
        for index in offsets {
            try? FileManager.default.removeItem(at: items[index].content.fileURL)
        }
        items.remove(atOffsets: offsets)
    }

    // MARK: - Correction

    private func openEditor(_ item: StagedItem) {
        guard case .image(let url, _) = item.content else { return }
        editorTarget = EditorTarget(id: item.id, url: url, adjustment: item.adjustment)
    }

    private func updateAdjustment(_ id: UUID, _ adjustment: ImageAdjustment) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].adjustment = adjustment
        items[index].wasAutoCorrected = false
        refreshThumbnail(id)
    }

    private func refreshThumbnail(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let content = item.content
        let adjustment: ImageAdjustment? = mode == .image ? item.adjustment : nil
        Task {
            let thumbnail = await Task.detached(priority: .userInitiated) {
                ImportThumbnailer.thumbnail(for: content, adjustment: adjustment)
            }.value
            if let index = items.firstIndex(where: { $0.id == id }) {
                items[index].thumbnail = thumbnail
            }
        }
    }

    private func refreshAllThumbnails() {
        for item in items where item.content.isImage {
            refreshThumbnail(item.id)
        }
    }

    private func autoCorrectUnadjusted() {
        let targets = items.filter { $0.content.isImage && !$0.isScan && $0.adjustment.isIdentity }
        for target in targets {
            guard case .image(let url, _) = target.content else { continue }
            let id = target.id
            Task {
                let quad = await Task.detached(priority: .userInitiated) {
                    ImportThumbnailer.detectQuad(at: url)
                }.value
                guard let quad, let index = items.firstIndex(where: { $0.id == id }),
                      items[index].adjustment.isIdentity else { return }
                items[index].adjustment.quad = quad
                items[index].wasAutoCorrected = true
                refreshThumbnail(id)
            }
        }
    }

    // MARK: - Commit

    private func commit() {
        guard !items.isEmpty, !isBusy else { return }
        let applyCorrection = mode == .image
        let jobs = items.map { item in
            let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return ImportJob(
                content: item.content,
                adjustment: applyCorrection && item.content.isImage ? item.adjustment : nil,
                name: trimmed.isEmpty ? "無題" : trimmed
            )
        }
        let finalMode = mode
        let combinedTitle = resolvedCombinedName
        let separate = isNewDocument && jobs.count > 1 && combineStyle == .separate
        isCommitting = true

        Task {
            var failures = 0
            var lastError: Error?
            var created: [StudyDocument] = []

            switch destination {
            case .existing(let document):
                var pages: [ImportedPage] = []
                for job in jobs {
                    switch await Self.commitJob(job, documentID: document.uuid) {
                    case .success(let result): pages.append(contentsOf: result)
                    case .failure(let error):
                        failures += 1
                        lastError = error
                    }
                }
                DocumentPageWriter.append(pages, to: document, context: modelContext)

            case .new(let folder):
                if separate {
                    for job in jobs {
                        let documentID = UUID()
                        switch await Self.commitJob(job, documentID: documentID) {
                        case .success(let pages):
                            if !pages.isEmpty {
                                created.append(makeDocument(id: documentID, name: job.name, mode: finalMode, folder: folder, pages: pages))
                            }
                        case .failure(let error):
                            failures += 1
                            lastError = error
                        }
                    }
                } else {
                    let documentID = UUID()
                    var pages: [ImportedPage] = []
                    for job in jobs {
                        switch await Self.commitJob(job, documentID: documentID) {
                        case .success(let result): pages.append(contentsOf: result)
                        case .failure(let error):
                            failures += 1
                            lastError = error
                        }
                    }
                    if !pages.isEmpty {
                        created.append(makeDocument(id: documentID, name: combinedTitle, mode: finalMode, folder: folder, pages: pages))
                    }
                }
            }

            try? modelContext.save()
            ImportProcessor.removeStaging(for: sessionID)
            items = []
            isCommitting = false

            if failures > 0 {
                finishedDocuments = created
                let detail = lastError?.localizedDescription ?? ""
                alertMessage = "\(failures)件を取り込めませんでした。\n\(detail)"
            } else {
                finish(created)
            }
        }
    }

    private static func commitJob(_ job: ImportJob, documentID: UUID) async -> Result<[ImportedPage], Error> {
        await Task.detached(priority: .userInitiated) {
            do {
                return .success(try ImportProcessor.commit(job.content, adjustment: job.adjustment, documentID: documentID))
            } catch {
                return .failure(error)
            }
        }.value
    }

    private func makeDocument(id: UUID, name: String, mode: DocumentMode, folder: Folder?, pages: [ImportedPage]) -> StudyDocument {
        let document = StudyDocument(name: name, mode: mode)
        document.uuid = id
        modelContext.insert(document)
        document.folder = folder
        DocumentPageWriter.append(pages, to: document, context: modelContext)
        return document
    }

    private func finish(_ documents: [StudyDocument]) {
        onFinish(documents)
        dismiss()
    }
}
