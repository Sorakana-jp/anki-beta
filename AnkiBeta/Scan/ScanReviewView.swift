import SwiftUI
import UIKit

struct ScanReviewEntry: Identifiable, Sendable {
    let id: UUID
    let url: URL
    var adjustment: ImageAdjustment
}

enum ScanReviewTab: Hashable {
    case crop
    case tone
}

/// Correction review for every scanned image; swipe sideways to switch images like the Photos app.
struct ScanReviewView: View {
    @Environment(\.dismiss) private var dismiss
    let entries: [ScanReviewEntry]
    let onSave: ([UUID: ImageAdjustment]) -> Void

    @State private var adjustments: [UUID: ImageAdjustment]
    @State private var selection: UUID
    @State private var tab: ScanReviewTab = .crop
    @State private var detectingID: UUID?
    @State private var messages: [UUID: String] = [:]

    init(entries: [ScanReviewEntry], initialID: UUID?, onSave: @escaping ([UUID: ImageAdjustment]) -> Void) {
        self.entries = entries
        self.onSave = onSave
        var initial: [UUID: ImageAdjustment] = [:]
        for entry in entries {
            initial[entry.id] = entry.adjustment
        }
        _adjustments = State(initialValue: initial)
        let start = initialID.flatMap { id in entries.first(where: { $0.id == id })?.id } ?? entries.first?.id ?? UUID()
        _selection = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("編集", selection: $tab) {
                    Text("トリミング・台形補正").tag(ScanReviewTab.crop)
                    Text("色・回転").tag(ScanReviewTab.tone)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                TabView(selection: $selection) {
                    ForEach(entries) { entry in
                        ScanReviewPage(url: entry.url, adjustment: binding(for: entry.id), tab: tab)
                            .tag(entry.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: entries.count > 1 ? .always : .never))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .secondarySystemBackground))

                controls
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") {
                        onSave(adjustments)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var title: String {
        guard entries.count > 1, let index = entries.firstIndex(where: { $0.id == selection }) else {
            return "画像の補正"
        }
        return "画像の補正（\(index + 1) / \(entries.count)）"
    }

    private func binding(for id: UUID) -> Binding<ImageAdjustment> {
        Binding(
            get: { adjustments[id] ?? ImageAdjustment() },
            set: { adjustments[id] = $0 }
        )
    }

    private var current: Binding<ImageAdjustment> {
        binding(for: selection)
    }

    @ViewBuilder
    private var controls: some View {
        switch tab {
        case .crop:
            VStack(spacing: 10) {
                Text(messages[selection] ?? "四隅の丸をドラッグして紙の輪郭に合わせてください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack {
                    Button {
                        detect()
                    } label: {
                        if detectingID == selection {
                            ProgressView()
                        } else {
                            Label("輪郭を自動検出", systemImage: "viewfinder")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(detectingID != nil)
                    Spacer()
                    Button {
                        current.wrappedValue.quad = .full
                        messages[selection] = nil
                    } label: {
                        Label("全体を使う", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .tone:
            VStack(spacing: 12) {
                Picker("補正", selection: current.filter) {
                    ForEach(ToneFilter.allCases, id: \.self) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                sliderRow("明るさ", value: current.brightness, range: -0.3...0.3)
                sliderRow("コントラスト", value: current.contrast, range: 0.6...1.8)
                HStack {
                    Button {
                        current.wrappedValue.quarterTurns = (current.wrappedValue.quarterTurns + 1) % 4
                    } label: {
                        Label("右に回転", systemImage: "rotate.right")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button("色をリセット") {
                        current.wrappedValue.filter = .original
                        current.wrappedValue.brightness = 0
                        current.wrappedValue.contrast = 1
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .frame(width: 96, alignment: .leading)
            Slider(value: value, in: range)
        }
    }

    private func detect() {
        guard let entry = entries.first(where: { $0.id == selection }) else { return }
        let id = entry.id
        let url = entry.url
        detectingID = id
        messages[id] = nil
        Task {
            let quad = await Task.detached(priority: .userInitiated) {
                ImportThumbnailer.detectQuad(at: url)
            }.value
            detectingID = nil
            if let quad {
                adjustments[id]?.quad = quad
                messages[id] = "輪郭を検出しました。必要に応じて四隅を調整してください。"
            } else {
                messages[id] = "紙の輪郭が見つかりませんでした。四隅を手動で合わせてください。"
            }
        }
    }
}

private struct ScanReviewPage: View {
    private struct PreviewKey: Equatable {
        let adjustment: ImageAdjustment
        let isToneTab: Bool
        let hasBaseImage: Bool
    }

    let url: URL
    @Binding var adjustment: ImageAdjustment
    let tab: ScanReviewTab

    @State private var baseImage: UIImage?
    @State private var previewImage: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let baseImage {
                switch tab {
                case .crop:
                    QuadEditor(image: baseImage, quad: $adjustment.quad)
                        .padding(28)
                case .tone:
                    if let previewImage {
                        Image(uiImage: previewImage)
                            .resizable()
                            .scaledToFit()
                            .padding(16)
                    } else {
                        ProgressView()
                    }
                }
            } else if failed {
                Text("画像を読み込めませんでした。")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 24)
        .task { await loadBaseImage() }
        .task(id: PreviewKey(adjustment: adjustment, isToneTab: tab == .tone, hasBaseImage: baseImage != nil)) {
            await renderPreview()
        }
        .onDisappear {
            baseImage = nil
            previewImage = nil
        }
    }

    private func loadBaseImage() async {
        guard baseImage == nil else { return }
        let source = url
        let image = await Task.detached(priority: .userInitiated) {
            PageImageLoader.downsampledImage(at: source, maxPixelSize: 1600)
        }.value
        baseImage = image
        failed = image == nil
    }

    private func renderPreview() async {
        guard tab == .tone, let cgImage = baseImage?.cgImage else { return }
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        let current = adjustment
        let rendered = await Task.detached(priority: .userInitiated) {
            ImageAdjuster.render(current, image: cgImage)
        }.value
        guard !Task.isCancelled, let rendered else { return }
        previewImage = UIImage(cgImage: rendered)
    }
}

private struct QuadEditor: View {
    let image: UIImage
    @Binding var quad: Quad

    var body: some View {
        GeometryReader { geometry in
            let frame = Self.fittedRect(for: image.size, in: geometry.size)
            let points = (0..<4).map { index in
                CGPoint(
                    x: frame.minX + quad[index].x * frame.width,
                    y: frame.minY + quad[index].y * frame.height
                )
            }
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                Path { path in
                    path.addLines(points)
                    path.closeSubpath()
                }
                .fill(Color.accentColor.opacity(0.16))
                Path { path in
                    path.addLines(points)
                    path.closeSubpath()
                }
                .stroke(Color.accentColor, lineWidth: 2)
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
                        .frame(width: 26, height: 26)
                        .contentShape(Circle().inset(by: -14))
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("quadEditor"))
                                .onChanged { value in
                                    quad[index] = CGPoint(
                                        x: min(max((value.location.x - frame.minX) / max(frame.width, 1), 0), 1),
                                        y: min(max((value.location.y - frame.minY) / max(frame.height, 1), 0), 1)
                                    )
                                }
                        )
                        .position(points[index])
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .coordinateSpace(name: "quadEditor")
        }
    }

    private static func fittedRect(for imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: (container.width - size.width) / 2,
            y: (container.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }
}
