import SwiftUI
import UIKit

struct ScanEditorView: View {
    private enum EditorTab: Hashable {
        case crop
        case tone
    }

    private struct PreviewKey: Equatable {
        let adjustment: ImageAdjustment
        let isToneTab: Bool
        let hasBaseImage: Bool
    }

    @Environment(\.dismiss) private var dismiss
    let sourceURL: URL
    let autoDetect: Bool
    let onSave: (ImageAdjustment) -> Void

    @State private var adjustment: ImageAdjustment
    @State private var baseImage: UIImage?
    @State private var previewImage: UIImage?
    @State private var tab: EditorTab = .crop
    @State private var isDetecting = false
    @State private var message: String?

    init(sourceURL: URL, initialAdjustment: ImageAdjustment, autoDetect: Bool, onSave: @escaping (ImageAdjustment) -> Void) {
        self.sourceURL = sourceURL
        self.autoDetect = autoDetect
        self.onSave = onSave
        _adjustment = State(initialValue: initialAdjustment)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("編集", selection: $tab) {
                    Text("トリミング・台形補正").tag(EditorTab.crop)
                    Text("色・回転").tag(EditorTab.tone)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                canvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground))

                controls
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .navigationTitle("画像の補正")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") {
                        onSave(adjustment)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(baseImage == nil)
                }
            }
            .task { await loadBaseImage() }
            .task(id: PreviewKey(adjustment: adjustment, isToneTab: tab == .tone, hasBaseImage: baseImage != nil)) {
                await renderPreview()
            }
        }
    }

    @ViewBuilder
    private var canvas: some View {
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
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch tab {
        case .crop:
            VStack(spacing: 10) {
                Text(message ?? "四隅の丸をドラッグして紙の輪郭に合わせてください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack {
                    Button {
                        detect()
                    } label: {
                        if isDetecting {
                            ProgressView()
                        } else {
                            Label("輪郭を自動検出", systemImage: "viewfinder")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isDetecting || baseImage == nil)
                    Spacer()
                    Button {
                        adjustment.quad = .full
                        message = nil
                    } label: {
                        Label("全体を使う", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .tone:
            VStack(spacing: 12) {
                Picker("補正", selection: $adjustment.filter) {
                    ForEach(ToneFilter.allCases, id: \.self) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                sliderRow("明るさ", value: $adjustment.brightness, range: -0.3...0.3)
                sliderRow("コントラスト", value: $adjustment.contrast, range: 0.6...1.8)
                HStack {
                    Button {
                        adjustment.quarterTurns = (adjustment.quarterTurns + 1) % 4
                    } label: {
                        Label("右に回転", systemImage: "rotate.right")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button("色をリセット") {
                        adjustment.filter = .original
                        adjustment.brightness = 0
                        adjustment.contrast = 1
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

    private func loadBaseImage() async {
        guard baseImage == nil else { return }
        let url = sourceURL
        let image = await Task.detached(priority: .userInitiated) {
            PageImageLoader.downsampledImage(at: url, maxPixelSize: 1600)
        }.value
        baseImage = image
        if image == nil {
            message = "画像を読み込めませんでした。"
        } else if autoDetect && adjustment.quad.isFull {
            detect()
        }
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

    private func detect() {
        guard let cgImage = baseImage?.cgImage else { return }
        isDetecting = true
        message = nil
        Task {
            let quad = await Task.detached(priority: .userInitiated) {
                ImageAdjuster.detectQuad(in: cgImage)
            }.value
            isDetecting = false
            if let quad {
                adjustment.quad = quad
                message = "輪郭を検出しました。必要に応じて四隅を調整してください。"
            } else {
                message = "紙の輪郭が見つかりませんでした。四隅を手動で合わせてください。"
            }
        }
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
                        .gesture(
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
