import CoreGraphics
import Foundation
import ImageIO
import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf
    case image
    case cameraRoll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pdf: "PDF"
        case .image: "画像"
        case .cameraRoll: "カメラロール"
        }
    }
}

enum ExportError: LocalizedError {
    case noPages
    case renderFailed
    case photoLibraryDenied

    var errorDescription: String? {
        switch self {
        case .noPages: "保存するページがありません。"
        case .renderFailed: "書き出しに失敗しました。"
        case .photoLibraryDenied: "写真ライブラリへのアクセスが許可されていません。設定から許可してください。"
        }
    }
}

private struct ExportMask: Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let colorHex: String
    let isCovered: Bool
}

private struct ExportPage: Sendable {
    let source: PageSource
    let masks: [ExportMask]
}

private struct ExportPackage: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let document: StudyDocument

    @State private var fileName: String
    @State private var format: ExportFormat = .pdf
    @State private var selectedPageIDs: Set<UUID>
    @State private var applyMasks = false
    @State private var isExporting = false
    @State private var exportPackage: ExportPackage?
    @State private var alertMessage: String?
    @State private var didFinish = false

    init(document: StudyDocument) {
        self.document = document
        _fileName = State(initialValue: document.name)
        _selectedPageIDs = State(initialValue: Set(document.pages.map(\.uuid)))
    }

    private var pages: [DocumentPage] { document.sortedPages }

    var body: some View {
        NavigationStack {
            Form {
                if format != .cameraRoll {
                    Section("ファイル名") {
                        TextField("ファイル名", text: $fileName)
                    }
                }

                Section("保存方法") {
                    Picker("保存方法", selection: $format) {
                        ForEach(ExportFormat.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Section {
                    Button(isAllSelected ? "すべて解除" : "すべて選択") {
                        toggleSelectAll()
                    }
                    ForEach(pages) { page in
                        pageRow(page)
                    }
                } header: {
                    Text("保存するページ（\(selectedPageIDs.count)/\(pages.count)）")
                }

                Section {
                    Toggle("マスクを適用して保存", isOn: $applyMasks)
                } footer: {
                    Text("オンにすると、隠している部分を塗りつぶした状態で保存します。オフの場合は元の状態で保存します。")
                }

                Section {
                    Button {
                        startExport()
                    } label: {
                        if isExporting {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("書き出し中…")
                            }
                        } else {
                            Text("保存")
                        }
                    }
                    .disabled(isExporting || selectedPageIDs.isEmpty)
                }
            }
            .navigationTitle("ファイルを保存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                        .disabled(isExporting)
                }
            }
        }
        .interactiveDismissDisabled(isExporting)
        .sheet(item: $exportPackage, onDismiss: handleExportSheetDismiss) { package in
            DocumentExporterView(urls: package.urls) { finished in
                didFinish = finished
            }
        }
        .alert("保存エラー", isPresented: isShowingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func pageRow(_ page: DocumentPage) -> some View {
        Button {
            toggle(page)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selectedPageIDs.contains(page.uuid) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectedPageIDs.contains(page.uuid) ? Color.accentColor : Color.secondary)
                ExportPageThumbnail(page: page)
                Text("ページ\(page.index + 1)")
                Spacer()
            }
        }
        .buttonStyle(.plain)
    }

    private var isAllSelected: Bool {
        !pages.isEmpty && selectedPageIDs.count == pages.count
    }

    private func toggleSelectAll() {
        selectedPageIDs = isAllSelected ? [] : Set(pages.map(\.uuid))
    }

    private func toggle(_ page: DocumentPage) {
        if selectedPageIDs.contains(page.uuid) {
            selectedPageIDs.remove(page.uuid)
        } else {
            selectedPageIDs.insert(page.uuid)
        }
    }

    private var isShowingAlert: Binding<Bool> {
        Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })
    }

    private func handleExportSheetDismiss() {
        exportPackage = nil
        if didFinish {
            didFinish = false
            dismiss()
        }
    }

    // MARK: - Export

    private func startExport() {
        let selectedPages = pages.filter { selectedPageIDs.contains($0.uuid) }
        guard !selectedPages.isEmpty else { return }
        let exportPages = selectedPages.map { page in
            ExportPage(
                source: page.source,
                masks: page.masks.map { mask in
                    ExportMask(
                        x: mask.x,
                        y: mask.y,
                        width: mask.width,
                        height: mask.height,
                        colorHex: mask.colorHex,
                        isCovered: mask.isCovered
                    )
                }
            )
        }
        let targetFormat = format
        let bakeInMasks = applyMasks
        let baseName = ExportNaming.sanitizedFileName(fileName, documentName: document.name)
        isExporting = true

        Task {
            do {
                switch targetFormat {
                case .pdf:
                    let url = try await DocumentExporter.exportPDF(pages: exportPages, applyMasks: bakeInMasks, fileName: baseName)
                    isExporting = false
                    exportPackage = ExportPackage(urls: [url])
                case .image:
                    let urls = try await DocumentExporter.exportImages(pages: exportPages, applyMasks: bakeInMasks, baseName: baseName)
                    isExporting = false
                    exportPackage = ExportPackage(urls: urls)
                case .cameraRoll:
                    try await DocumentExporter.saveToCameraRoll(pages: exportPages, applyMasks: bakeInMasks)
                    isExporting = false
                    didFinish = true
                    dismiss()
                }
            } catch {
                isExporting = false
                alertMessage = error.localizedDescription
            }
        }
    }
}

private struct ExportPageThumbnail: View {
    let page: DocumentPage
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemBackground)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: 34, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(uiColor: .separator), lineWidth: 0.5))
        .task(id: page.source.cacheKey) {
            image = await withCheckedContinuation { continuation in
                PageImageLoader.shared.load(page.source, aspectRatio: CGFloat(page.aspectRatio), pixelWidth: 256) { loaded in
                    continuation.resume(returning: loaded)
                }
            }
        }
    }
}

// MARK: - File naming

enum ExportNaming {
    static func sanitizedFileName(_ input: String, documentName: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? documentName : trimmed
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = base.components(separatedBy: invalid).joined(separator: "_")
        return cleaned.isEmpty ? "無題" : cleaned
    }
}

// MARK: - Rendering + export

private enum DocumentExporter {
    static let renderPixelWidth: CGFloat = 2200

    static func exportPDF(pages: [ExportPage], applyMasks: Bool, fileName: String) async throws -> URL {
        let images = try await renderedImages(pages: pages, applyMasks: applyMasks)
        guard !images.isEmpty else { throw ExportError.noPages }
        let directory = stagingDirectory()
        let url = directory.appending(path: "\(fileName).pdf", directoryHint: .notDirectory)
        try writePDF(images, to: url)
        return url
    }

    static func exportImages(pages: [ExportPage], applyMasks: Bool, baseName: String) async throws -> [URL] {
        let images = try await renderedImages(pages: pages, applyMasks: applyMasks)
        guard !images.isEmpty else { throw ExportError.noPages }
        let directory = stagingDirectory()
        var urls: [URL] = []
        for (index, image) in images.enumerated() {
            let name = images.count > 1 ? "\(baseName)_\(index + 1).jpg" : "\(baseName).jpg"
            let url = directory.appending(path: name, directoryHint: .notDirectory)
            try ImportProcessor.writeJPEG(image, to: url, quality: 0.95)
            urls.append(url)
        }
        return urls
    }

    static func saveToCameraRoll(pages: [ExportPage], applyMasks: Bool) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.photoLibraryDenied
        }
        let images = try await renderedImages(pages: pages, applyMasks: applyMasks)
        guard !images.isEmpty else { throw ExportError.noPages }
        try await PHPhotoLibrary.shared().performChanges {
            for image in images {
                PHAssetChangeRequest.creationRequestForAsset(from: UIImage(cgImage: image))
            }
        }
    }

    private static func stagingDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Export", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func renderedImages(pages: [ExportPage], applyMasks: Bool) async throws -> [CGImage] {
        await Task.detached(priority: .userInitiated) {
            var results: [CGImage] = []
            for page in pages {
                guard let image = renderPage(page, applyMasks: applyMasks) else { continue }
                results.append(image)
            }
            return results
        }.value
    }

    private static func renderPage(_ page: ExportPage, applyMasks: Bool) -> CGImage? {
        guard let base = fullResolutionImage(for: page.source) else { return nil }
        guard applyMasks, !page.masks.isEmpty else { return base }
        return burnMasks(page.masks, into: base)
    }

    private static func fullResolutionImage(for source: PageSource) -> CGImage? {
        switch source {
        case .image(let url):
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
            return CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
        case .pdf(let url, let pageIndex):
            guard let document = CGPDFDocument(url as CFURL), let pdfPage = document.page(at: pageIndex + 1) else { return nil }
            return PageImageLoader.renderPDFPage(pdfPage, pixelWidth: renderPixelWidth)?.cgImage
        }
    }

    private static func burnMasks(_ masks: [ExportMask], into image: CGImage) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        for mask in masks where mask.isCovered {
            guard let color = UIColor(hex: mask.colorHex)?.cgColor else { continue }
            let rect = CGRect(
                x: mask.x * Double(image.width),
                y: (1 - mask.y - mask.height) * Double(image.height),
                width: mask.width * Double(image.width),
                height: mask.height * Double(image.height)
            )
            context.setFillColor(color)
            context.fill(rect)
        }
        return context.makeImage()
    }

    private static func writePDF(_ images: [CGImage], to url: URL) throws {
        guard let firstImage = images.first else { throw ExportError.noPages }
        guard let consumer = CGDataConsumer(url: url as CFURL) else { throw ExportError.renderFailed }
        var mediaBox = CGRect(x: 0, y: 0, width: firstImage.width, height: firstImage.height)
        guard let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw ExportError.renderFailed
        }
        for image in images {
            var box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            pdfContext.beginPage(mediaBox: &box)
            pdfContext.draw(image, in: box)
            pdfContext.endPage()
        }
        pdfContext.closePDF()
    }
}

// MARK: - Document picker (export to Files)

private struct DocumentExporterView: UIViewControllerRepresentable {
    let urls: [URL]
    let onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: (Bool) -> Void

        init(onFinish: @escaping (Bool) -> Void) {
            self.onFinish = onFinish
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(true)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish(false)
        }
    }
}
