import SwiftData
import SwiftUI
import UIKit

struct DetectionSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let document: StudyDocument

    @AppStorage("detection.colors") private var storedColors = "red,orange,blueMarker"
    @AppStorage("detection.replaceAuto") private var replaceAuto = true
    @State private var isRunning = false
    @State private var progress = 0
    @State private var total = 0
    @State private var resultMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(DetectionColor.allCases) { color in
                        Toggle(isOn: binding(for: color)) {
                            HStack(spacing: 12) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color(uiColor: UIColor(hex: color.swatchHex) ?? .gray))
                                    .frame(width: 24, height: 24)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(uiColor: .separator), lineWidth: 0.5))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(color.title)
                                    Text(color.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("検出する色")
                } footer: {
                    Text("複数選択できます。黒い文字は検出されません。")
                }

                Section("マスクの色") {
                    Picker("新しいマスクの色", selection: maskColorBinding) {
                        ForEach(MaskPalette.colors) { option in
                            Text(option.name).tag(option.hex)
                        }
                    }
                }

                Section {
                    Toggle("前回の自動検出マスクを置き換える", isOn: $replaceAuto)
                } footer: {
                    Text("手動で追加したマスクや、移動・大きさを変更したマスクは残ります。")
                }

                Section {
                    Button {
                        runDetection()
                    } label: {
                        if isRunning {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("検出中… \(progress)/\(total)")
                            }
                        } else {
                            Label("全\(document.pages.count)ページを自動検出", systemImage: "wand.and.stars")
                        }
                    }
                    .disabled(isRunning || selectedColors.isEmpty || document.pages.isEmpty)

                    Button("自動検出したマスクをすべて削除", role: .destructive) {
                        removeAutoMasks()
                    }
                    .disabled(isRunning || autoMaskCount == 0)
                }

                if let resultMessage {
                    Section {
                        Text(resultMessage)
                    }
                }
            }
            .navigationTitle("自動検出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                        .disabled(isRunning)
                }
            }
        }
        .interactiveDismissDisabled(isRunning)
    }

    private var selectedColors: Set<DetectionColor> {
        Set(storedColors.split(separator: ",").compactMap { DetectionColor(rawValue: String($0)) })
    }

    private var autoMaskCount: Int {
        document.pages.reduce(0) { count, page in
            count + page.masks.filter(\.isAuto).count
        }
    }

    private var maskColorBinding: Binding<String> {
        Binding(
            get: { document.maskColorHex },
            set: { newValue in
                document.maskColorHex = newValue
                try? modelContext.save()
            }
        )
    }

    private func binding(for color: DetectionColor) -> Binding<Bool> {
        Binding(
            get: { selectedColors.contains(color) },
            set: { isOn in
                var colors = selectedColors
                if isOn {
                    colors.insert(color)
                } else {
                    colors.remove(color)
                }
                storedColors = DetectionColor.allCases
                    .filter { colors.contains($0) }
                    .map(\.rawValue)
                    .joined(separator: ",")
            }
        )
    }

    private func runDetection() {
        let colors = DetectionColor.allCases.filter { selectedColors.contains($0) }
        guard !colors.isEmpty else { return }
        let jobs = document.sortedPages.map { (id: $0.uuid, source: $0.source) }
        total = jobs.count
        progress = 0
        resultMessage = nil
        isRunning = true

        Task {
            var results: [UUID: [CGRect]] = [:]
            for job in jobs {
                let source = job.source
                let rects = await Task.detached(priority: .userInitiated) {
                    ColorDetector.detect(source: source, colors: colors)
                }.value
                results[job.id] = rects
                progress += 1
            }
            applyResults(results)
            isRunning = false
        }
    }

    private func applyResults(_ results: [UUID: [CGRect]]) {
        let colorHex = document.maskColorHex
        var added = 0
        for page in document.pages {
            guard let rects = results[page.uuid] else { continue }
            if replaceAuto {
                let oldAuto = page.masks.filter(\.isAuto)
                page.masks.removeAll { $0.isAuto }
                for mask in oldAuto {
                    modelContext.delete(mask)
                }
            }
            let existing = page.masks.map(\.normalizedRect)
            for rect in rects where !existing.contains(where: { Self.overlapRatio($0, rect) > 0.5 }) {
                let mask = StudyMask(normalizedRect: rect, colorHex: colorHex, isAuto: true)
                modelContext.insert(mask)
                page.masks.append(mask)
                added += 1
            }
        }
        document.updatedAt = .now
        try? modelContext.save()
        resultMessage = added == 0
            ? "選択した色の文字・マーカーは見つかりませんでした。"
            : "\(added)個のマスクを追加しました。編集画面で移動・大きさ変更・削除ができます。"
    }

    private func removeAutoMasks() {
        var removed = 0
        for page in document.pages {
            let oldAuto = page.masks.filter(\.isAuto)
            page.masks.removeAll { $0.isAuto }
            for mask in oldAuto {
                modelContext.delete(mask)
                removed += 1
            }
        }
        document.updatedAt = .now
        try? modelContext.save()
        resultMessage = "\(removed)個の自動マスクを削除しました。"
    }

    private static func overlapRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let intersection = a.intersection(b)
        guard !intersection.isNull else { return 0 }
        let smallerArea = min(a.width * a.height, b.width * b.height)
        guard smallerArea > 0 else { return 0 }
        return intersection.width * intersection.height / smallerArea
    }
}
