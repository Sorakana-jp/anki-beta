import SwiftUI
import UIKit

struct ScanReviewEntry: Identifiable, Sendable {
    let id: UUID
    let url: URL
    var adjustment: ImageAdjustment
}

/// Correction review for every scanned image; swipe sideways to switch images like the Photos app.
struct ScanReviewView: View {
    @Environment(\.dismiss) private var dismiss
    let entries: [ScanReviewEntry]
    let onSave: ([UUID: ImageAdjustment]) -> Void

    @State private var adjustments: [UUID: ImageAdjustment]
    @State private var selection: UUID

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
                TabView(selection: $selection) {
                    ForEach(entries) { entry in
                        ScanReviewPage(url: entry.url, adjustment: binding(for: entry.id))
                            .tag(entry.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: entries.count > 1 ? .always : .never))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .secondarySystemBackground))

                controls
                    .padding(.horizontal)
                    .padding(.vertical, 10)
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

    private var controls: some View {
        VStack(spacing: 10) {
            Picker("補正", selection: current.filter) {
                ForEach(ToneFilter.allCases, id: \.self) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 16) {
                sliderRow("明るさ", value: current.brightness, range: -0.3...0.3)
                sliderRow("コントラスト", value: current.contrast, range: 0.6...1.8)
            }
            HStack(spacing: 8) {
                Button {
                    current.wrappedValue.quarterTurns = (current.wrappedValue.quarterTurns + 1) % 4
                } label: {
                    Label("右に回転", systemImage: "rotate.right")
                }
                Spacer(minLength: 0)
                Button("色をリセット") {
                    current.wrappedValue.filter = .original
                    current.wrappedValue.brightness = 0
                    current.wrappedValue.contrast = 1
                }
                Spacer(minLength: 0)
                Button {
                    current.wrappedValue.quad = .full
                } label: {
                    Label("全体を使う", systemImage: "arrow.up.left.and.arrow.down.right")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .lineLimit(1)
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(value: value, in: range)
                .accessibilityLabel(title)
        }
    }
}

private struct ScanReviewPage: View {
    private struct PreviewKey: Equatable {
        let tone: ImageAdjustment
        let hasBaseImage: Bool
    }

    private struct Preview {
        let image: UIImage
        let quarterTurns: Int
    }

    let url: URL
    @Binding var adjustment: ImageAdjustment

    @State private var baseImage: UIImage?
    @State private var preview: Preview?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let preview {
                CropRectEditor(image: preview.image, quarterTurns: preview.quarterTurns, quad: $adjustment.quad)
                    .padding(28)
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
        .task(id: PreviewKey(tone: toneAdjustment, hasBaseImage: baseImage != nil)) {
            await renderPreview()
        }
        .onDisappear {
            baseImage = nil
            preview = nil
        }
    }

    /// Colour and rotation only; the crop is drawn as an overlay so the whole image stays visible.
    private var toneAdjustment: ImageAdjustment {
        var value = adjustment
        value.quad = .full
        return value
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
        guard let cgImage = baseImage?.cgImage else { return }
        if preview != nil {
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard !Task.isCancelled else { return }
        let current = toneAdjustment
        let rendered = await Task.detached(priority: .userInitiated) {
            ImageAdjuster.render(current, image: cgImage)
        }.value
        guard !Task.isCancelled, let rendered else { return }
        preview = Preview(image: UIImage(cgImage: rendered), quarterTurns: ((current.quarterTurns % 4) + 4) % 4)
    }
}

/// Rectangular trimming frame drawn over the colour/rotation preview. The inside is left unpainted.
private struct CropRectEditor: View {
    let image: UIImage
    let quarterTurns: Int
    @Binding var quad: Quad

    @State private var moveStart: CGRect?

    private static let minimumSize: CGFloat = 0.08
    private static let space = "cropRectEditor"

    var body: some View {
        GeometryReader { geometry in
            let frame = Self.fittedRect(for: image.size, in: geometry.size)
            let rect = displayRect
            let box = CGRect(
                x: frame.minX + rect.minX * frame.width,
                y: frame.minY + rect.minY * frame.height,
                width: rect.width * frame.width,
                height: rect.height * frame.height
            )
            let corners = [
                CGPoint(x: box.minX, y: box.minY),
                CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY),
                CGPoint(x: box.minX, y: box.maxY)
            ]
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                Path { path in
                    path.addRect(frame)
                    path.addRect(box)
                }
                .fill(Color.black.opacity(0.35), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .gesture(moveGesture(frame: frame))
                Rectangle()
                    .stroke(Color.accentColor, lineWidth: 2)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .allowsHitTesting(false)
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
                        .frame(width: 26, height: 26)
                        .contentShape(Circle().inset(by: -14))
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                                .onChanged { value in
                                    let point = CGPoint(
                                        x: min(max((value.location.x - frame.minX) / max(frame.width, 1), 0), 1),
                                        y: min(max((value.location.y - frame.minY) / max(frame.height, 1), 0), 1)
                                    )
                                    setDisplayRect(Self.resized(displayRect, corner: index, to: point))
                                }
                        )
                        .position(corners[index])
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .coordinateSpace(name: Self.space)
        }
    }

    /// Long-press then drag inside the frame to move it, so a plain swipe still switches images.
    private func moveGesture(frame: CGRect) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
            .onChanged { value in
                switch value {
                case .second(true, let drag?):
                    let start = moveStart ?? displayRect
                    if moveStart == nil { moveStart = start }
                    let dx = drag.translation.width / max(frame.width, 1)
                    let dy = drag.translation.height / max(frame.height, 1)
                    let x = min(max(start.minX + dx, 0), 1 - start.width)
                    let y = min(max(start.minY + dy, 0), 1 - start.height)
                    setDisplayRect(CGRect(x: x, y: y, width: start.width, height: start.height))
                case .second(true, nil):
                    moveStart = displayRect
                default:
                    break
                }
            }
            .onEnded { _ in moveStart = nil }
    }

    /// Crop rectangle in the rotated preview's normalized coordinates.
    private var displayRect: CGRect {
        Self.rotated(quad.boundingRect, clockwiseTurns: quarterTurns)
    }

    private func setDisplayRect(_ rect: CGRect) {
        quad = Quad(rect: Self.rotated(rect, clockwiseTurns: (4 - quarterTurns) % 4))
    }

    private static func rotated(_ rect: CGRect, clockwiseTurns: Int) -> CGRect {
        var result = rect
        for _ in 0..<(((clockwiseTurns % 4) + 4) % 4) {
            result = CGRect(x: 1 - result.maxY, y: result.minX, width: result.height, height: result.width)
        }
        return result
    }

    private static func resized(_ rect: CGRect, corner: Int, to point: CGPoint) -> CGRect {
        var minX = rect.minX
        var minY = rect.minY
        var maxX = rect.maxX
        var maxY = rect.maxY
        switch corner {
        case 0:
            minX = min(point.x, maxX - minimumSize)
            minY = min(point.y, maxY - minimumSize)
        case 1:
            maxX = max(point.x, minX + minimumSize)
            minY = min(point.y, maxY - minimumSize)
        case 2:
            maxX = max(point.x, minX + minimumSize)
            maxY = max(point.y, minY + minimumSize)
        default:
            minX = min(point.x, maxX - minimumSize)
            maxY = max(point.y, minY + minimumSize)
        }
        minX = max(minX, 0)
        minY = max(minY, 0)
        maxX = min(maxX, 1)
        maxY = min(maxY, 1)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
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
