import ImageIO
import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ImportSource: Hashable {
    case camera
    case photos
    case files

    static var isCameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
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

enum ImportNaming {
    static func captureName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MMdd HH:mm"
        return formatter.string(from: date)
    }

    static func fileName(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "無題" : stem
    }

    static func photoName(fileName: String?, source: CGImageSource?) -> String {
        if let fileName {
            let stem = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            if isMeaningful(stem) { return stem }
        }
        let date = source.flatMap { captureDate(from: $0) } ?? .now
        return captureName(for: date)
    }

    private static func isMeaningful(_ stem: String) -> Bool {
        guard !stem.isEmpty, UUID(uuidString: stem) == nil else { return false }
        let generic: Set<String> = ["image", "photo", "picture", "file", "fullsizerender", "public.jpeg", "public.heic"]
        return !generic.contains(stem.lowercased())
    }

    private static func captureDate(from source: CGImageSource) -> Date? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let raw = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
        guard let raw else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: raw)
    }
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
    @discardableResult
    static func append(_ pages: [ImportedPage], to document: StudyDocument, context: ModelContext) -> [DocumentPage] {
        guard !pages.isEmpty else { return [] }
        var nextIndex = (document.pages.map(\.index).max() ?? -1) + 1
        var created: [DocumentPage] = []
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
            created.append(page)
            nextIndex += 1
        }
        document.updatedAt = .now
        return created
    }
}

private struct PickedPhotoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "PickedPhotos", directoryHint: .isDirectory)
                .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appending(path: received.file.lastPathComponent, directoryHint: .notDirectory)
            try FileManager.default.copyItem(at: received.file, to: destination)
            return PickedPhotoFile(url: destination)
        }
    }
}

private enum CombineStyle: Hashable {
    case combine
    case separate
}

private struct StagedPiece: Sendable {
    let content: StagedContent
    let name: String
    var groupID = UUID()
    var pageLabel: String?
    var allowsAutoTrim = true
}

private struct StagedItem: Identifiable {
    let id = UUID()
    var content: StagedContent
    var adjustment = ImageAdjustment()
    var name: String
    var groupID: UUID
    var pageLabel: String?
    var thumbnail: UIImage?
    var wasAutoCorrected = false
}

private struct ReviewSession: Identifiable {
    let id = UUID()
    let entries: [ScanReviewEntry]
    let initialID: UUID?
}

private struct ImportJob: Sendable {
    let content: StagedContent
    let adjustment: ImageAdjustment?
    let name: String
    let groupID: UUID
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
    @State private var isShowingPhotoPicker = false
    @State private var isShowingFileImporter = false
    @State private var isShowingCamera = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var pendingLoads = 0
    @State private var commitStatus: String?
    @State private var reviewSession: ReviewSession?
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
                        .disabled(!items.isEmpty || isBusy)
                    } footer: {
                        Text(modeFooter)
                    }
                }

                Section("追加") {
                    if allowsCamera {
                        Button {
                            isShowingCamera = true
                        } label: {
                            Label("カメラで撮影", systemImage: "camera")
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
                        Label("ファイルから選ぶ", systemImage: "folder")
                    }
                }
                .disabled(isBusy)

                if !items.isEmpty || pendingLoads > 0 {
                    Section {
                        ForEach(items) { item in
                            row(item)
                        }
                        .onMove { source, offset in
                            items.move(fromOffsets: source, toOffset: offset)
                        }
                        .onDelete(perform: deleteItems)

                        if pendingLoads > 0 {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(mode == .image ? "読み込み・補正中…（残り\(pendingLoads)件）" : "読み込み中…（残り\(pendingLoads)件）")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("取り込む項目（\(groupCount)件・\(totalPages)ページ）")
                    } footer: {
                        Text(itemsFooter)
                    }
                }

                if isNewDocument && groupCount > 1 {
                    Section {
                        Picker("まとめ方", selection: $combineStyle) {
                            Text("1つのファイルに結合").tag(CombineStyle.combine)
                            Text("別々のファイルにする").tag(CombineStyle.separate)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: {
                        Text("まとめ方")
                    } footer: {
                        Text(combineStyle == .combine
                             ? "選んだ順番で1つのファイル「\(defaultCombinedName)」になります。"
                             : "項目ごとにファイルを作成します。名前は元のファイル名になります。")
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
                if let commitStatus {
                    ProgressView(commitStatus)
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
            allowedContentTypes: [.pdf, .image],
            allowsMultipleSelection: true,
            onCompletion: stageFiles
        )
        .onChange(of: photoItems) { _, selection in
            stagePhotos(selection)
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraCaptureView(
                onFinish: { shots in
                    isShowingCamera = false
                    stageShots(shots)
                },
                onCancel: { isShowingCamera = false }
            )
        }
        .sheet(item: $reviewSession) { session in
            ScanReviewView(entries: session.entries, initialID: session.initialID) { adjustments in
                applyReview(adjustments)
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
                if allowsCamera { isShowingCamera = true }
            case .photos:
                isShowingPhotoPicker = true
            case .files:
                isShowingFileImporter = true
            }
        }
    }

    // MARK: - Rows

    private func row(_ value: StagedItem) -> some View {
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
                Text(value.name)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(kindLabel(value))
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
                Button("補正") { openReview(startingAt: value.id) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
            }
        }
    }

    private func kindLabel(_ item: StagedItem) -> String {
        switch item.content {
        case .image: item.pageLabel ?? "画像"
        case .pdf(_, let pages): "PDF・\(pages.count)ページ"
        }
    }

    // MARK: - Derived state

    private var isNewDocument: Bool {
        if case .new = destination { return true }
        return false
    }

    private var allowsCamera: Bool {
        mode == .image && ImportSource.isCameraAvailable
    }

    private var isCommitting: Bool {
        commitStatus != nil
    }

    private var isBusy: Bool {
        pendingLoads > 0 || isCommitting
    }

    private var totalPages: Int {
        items.reduce(0) { $0 + $1.content.pageCount }
    }

    private var groupCount: Int {
        Set(items.map(\.groupID)).count
    }

    private var defaultCombinedName: String {
        items.first?.name ?? "新規ファイル"
    }

    private var navigationTitle: String {
        switch destination {
        case .existing(let document): "「\(document.name)」に追加"
        case .new: mode.title
        }
    }

    private var confirmTitle: String {
        if !isNewDocument { return "追加" }
        if groupCount > 1 && combineStyle == .separate { return "\(groupCount)件作成" }
        return "作成"
    }

    private var modeFooter: String {
        switch mode {
        case .image:
            "取り込んだ画像を自動でトリミング・読みやすく補正し、補正画面で確認できます。PDFは画像として取り込みます。"
        case .material:
            "画像やPDFを補正せず、そのまま取り込みます。"
        }
    }

    private var itemsFooter: String {
        var parts = ["左にスワイプで削除できます。"]
        if items.count > 1 { parts.append("「編集」で順番を入れ替えられます。") }
        if mode == .image && items.contains(where: \.content.isImage) {
            parts.append("「補正」でトリミング・台形補正・色・回転を確認できます。")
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
            var newIDs: [UUID] = []
            for pickerItem in selection {
                do {
                    let piece = try await Self.loadPhoto(pickerItem, sessionID: session)
                    newIDs += await appendStaged([piece])
                } catch {
                    failures += 1
                }
                pendingLoads -= 1
            }
            if failures > 0 {
                alertMessage = "\(failures)件の写真を読み込めませんでした。"
            }
            await presentReview(for: newIDs)
        }
    }

    private static func loadPhoto(_ pickerItem: PhotosPickerItem, sessionID: UUID) async throws -> StagedPiece {
        if let picked = try? await pickerItem.loadTransferable(type: PickedPhotoFile.self) {
            let url = picked.url
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            let result = try await Task.detached(priority: .userInitiated) { () throws -> (StagedContent, String) in
                let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
                let name = ImportNaming.photoName(fileName: url.lastPathComponent, source: source)
                guard let content = try ImportProcessor.stageFile(at: url, sessionID: sessionID, rasterizePDF: false).first else {
                    throw ImportError.unreadableImage
                }
                return (content, name)
            }.value
            return StagedPiece(content: result.0, name: result.1)
        }

        guard let data = try await pickerItem.loadTransferable(type: Data.self) else {
            throw ImportError.unreadableImage
        }
        let result = try await Task.detached(priority: .userInitiated) { () throws -> (StagedContent, String) in
            let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            let name = ImportNaming.photoName(fileName: nil, source: source)
            return (try ImportProcessor.stageImageData(data, sessionID: sessionID), name)
        }.value
        return StagedPiece(content: result.0, name: result.1)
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
        let rasterize = mode == .image
        pendingLoads += urls.count

        Task {
            var failures = 0
            var lastError: Error?
            var newIDs: [UUID] = []
            for url in urls {
                do {
                    let contents = try await Task.detached(priority: .userInitiated) {
                        try ImportProcessor.stageFile(at: url, sessionID: session, rasterizePDF: rasterize)
                    }.value
                    let name = ImportNaming.fileName(for: url)
                    let groupID = UUID()
                    let isPDF = url.pathExtension.lowercased() == "pdf"
                    let pieces = contents.enumerated().map { index, content in
                        StagedPiece(
                            content: content,
                            name: name,
                            groupID: groupID,
                            pageLabel: contents.count > 1 ? "\(index + 1)ページ目" : nil,
                            allowsAutoTrim: !isPDF
                        )
                    }
                    newIDs += await appendStaged(pieces)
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
            await presentReview(for: newIDs)
        }
    }

    private func stageShots(_ shots: [CapturedShot]) {
        guard !shots.isEmpty else { return }
        let session = sessionID
        pendingLoads += shots.count

        Task {
            var failures = 0
            var newIDs: [UUID] = []
            for shot in shots {
                let data = shot.data
                do {
                    let content = try await Task.detached(priority: .userInitiated) {
                        try ImportProcessor.stageImageData(data, sessionID: session)
                    }.value
                    let piece = StagedPiece(content: content, name: ImportNaming.captureName(for: shot.date))
                    newIDs += await appendStaged([piece])
                } catch {
                    failures += 1
                }
                pendingLoads -= 1
            }
            if failures > 0 {
                alertMessage = "\(failures)枚の写真を読み込めませんでした。"
            }
            await presentReview(for: newIDs)
        }
    }

    private func appendStaged(_ pieces: [StagedPiece]) async -> [UUID] {
        let autoCorrect = mode == .image
        var ids: [UUID] = []
        for piece in pieces {
            let content = piece.content
            let allowsTrim = piece.allowsAutoTrim
            let result = await Task.detached(priority: .userInitiated) { () -> (ImageAdjustment, UIImage?) in
                var adjustment = ImageAdjustment()
                if autoCorrect, case .image(let url, _) = content {
                    adjustment = ImageAdjuster.autoAdjustment(at: url, trims: allowsTrim)
                }
                return (adjustment, ImportThumbnailer.thumbnail(for: content, adjustment: autoCorrect ? adjustment : nil))
            }.value

            var item = StagedItem(content: content, name: piece.name, groupID: piece.groupID, pageLabel: piece.pageLabel)
            item.adjustment = result.0
            item.wasAutoCorrected = !result.0.isIdentity
            item.thumbnail = result.1
            items.append(item)
            ids.append(item.id)
        }
        return ids
    }

    private func deleteItems(at offsets: IndexSet) {
        for index in offsets {
            try? FileManager.default.removeItem(at: items[index].content.fileURL)
        }
        items.remove(atOffsets: offsets)
    }

    // MARK: - Correction

    private func presentReview(for newIDs: [UUID]) async {
        guard mode == .image else { return }
        let firstImage = newIDs.first { id in
            items.contains { $0.id == id && $0.content.isImage }
        }
        guard let firstImage else { return }
        try? await Task.sleep(for: .milliseconds(450))
        guard reviewSession == nil, !isBusy else { return }
        openReview(startingAt: firstImage)
    }

    private func openReview(startingAt id: UUID) {
        let entries = items.compactMap { item -> ScanReviewEntry? in
            guard case .image(let url, _) = item.content else { return nil }
            return ScanReviewEntry(id: item.id, url: url, adjustment: item.adjustment)
        }
        guard !entries.isEmpty else { return }
        reviewSession = ReviewSession(entries: entries, initialID: id)
    }

    private func applyReview(_ adjustments: [UUID: ImageAdjustment]) {
        for (id, adjustment) in adjustments {
            guard let index = items.firstIndex(where: { $0.id == id }),
                  items[index].adjustment != adjustment else { continue }
            items[index].adjustment = adjustment
            items[index].wasAutoCorrected = false
            refreshThumbnail(id)
        }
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

    // MARK: - Commit

    private func commit() {
        guard !items.isEmpty, !isBusy else { return }
        let applyCorrection = mode == .image
        let jobs = items.map { item in
            ImportJob(
                content: item.content,
                adjustment: applyCorrection && item.content.isImage ? item.adjustment : nil,
                name: item.name,
                groupID: item.groupID
            )
        }
        let finalMode = mode
        let separate = isNewDocument && groupCount > 1 && combineStyle == .separate
        commitStatus = "保存中…"

        Task {
            var failures = 0
            var lastError: Error?
            var created: [StudyDocument] = []
            var detectionTargets: [(StudyDocument, [DocumentPage])] = []

            switch destination {
            case .existing(let document):
                let result = await Self.commitJobs(jobs, documentID: document.uuid)
                failures += result.failures
                lastError = result.lastError ?? lastError
                let newPages = DocumentPageWriter.append(result.pages, to: document, context: modelContext)
                detectionTargets.append((document, newPages))

            case .new(let folder):
                let groups = separate ? Self.grouped(jobs) : [jobs]
                for group in groups {
                    guard let first = group.first else { continue }
                    let documentID = UUID()
                    let result = await Self.commitJobs(group, documentID: documentID)
                    failures += result.failures
                    lastError = result.lastError ?? lastError
                    guard !result.pages.isEmpty else { continue }
                    let document = makeDocument(id: documentID, name: first.name, mode: finalMode, folder: folder, pages: result.pages)
                    created.append(document)
                    detectionTargets.append((document, document.sortedPages))
                }
            }

            try? modelContext.save()
            ImportProcessor.removeStaging(for: sessionID)
            items = []

            if detectionTargets.contains(where: { !$0.1.isEmpty }) {
                commitStatus = "暗記箇所を自動検出中…"
                for (document, pages) in detectionTargets where !pages.isEmpty {
                    await AutoMaskDetector.apply(to: document, pages: pages, context: modelContext)
                }
                try? modelContext.save()
            }
            commitStatus = nil

            if failures > 0 {
                finishedDocuments = created
                let detail = lastError?.localizedDescription ?? ""
                alertMessage = "\(failures)件を取り込めませんでした。\n\(detail)"
            } else {
                finish(created)
            }
        }
    }

    private static func grouped(_ jobs: [ImportJob]) -> [[ImportJob]] {
        var order: [UUID] = []
        var groups: [UUID: [ImportJob]] = [:]
        for job in jobs {
            if groups[job.groupID] == nil { order.append(job.groupID) }
            groups[job.groupID, default: []].append(job)
        }
        return order.compactMap { groups[$0] }
    }

    private static func commitJobs(_ jobs: [ImportJob], documentID: UUID) async -> (pages: [ImportedPage], failures: Int, lastError: Error?) {
        var pages: [ImportedPage] = []
        var failures = 0
        var lastError: Error?
        for job in jobs {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[ImportedPage], Error> in
                do {
                    return .success(try ImportProcessor.commit(job.content, adjustment: job.adjustment, documentID: documentID))
                } catch {
                    return .failure(error)
                }
            }.value
            switch result {
            case .success(let committed): pages.append(contentsOf: committed)
            case .failure(let error):
                failures += 1
                lastError = error
            }
        }
        return (pages, failures, lastError)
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
