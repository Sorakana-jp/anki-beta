import CoreGraphics
import Foundation
import SwiftData

/// Runs color detection right after import so the study screen opens with targets already covered.
enum AutoMaskDetector {
    struct Job: Sendable {
        let pageID: UUID
        let source: PageSource
    }

    static func detect(_ jobs: [Job]) -> [UUID: [CGRect]] {
        let colorCount = DetectionColor.allCases.count
        var totals = [Int](repeating: 0, count: colorCount)
        var totalPixels = 0
        var selected = Set<DetectionColor>()

        for job in jobs {
            autoreleasepool {
                guard let coverage = ColorDetector.coverage(source: job.source) else { return }
                for index in 0..<min(colorCount, coverage.counts.count) {
                    totals[index] += coverage.counts[index]
                }
                totalPixels += coverage.total
                selected.formUnion(ColorDetector.suggestedColors(counts: coverage.counts, total: coverage.total, strictness: 2))
            }
        }
        selected.formUnion(ColorDetector.suggestedColors(counts: totals, total: totalPixels))

        let colors = DetectionColor.allCases.filter { selected.contains($0) }
        guard !colors.isEmpty else { return [:] }

        var results: [UUID: [CGRect]] = [:]
        for job in jobs {
            autoreleasepool {
                results[job.pageID] = ColorDetector.detect(source: job.source, colors: colors)
            }
        }
        return results
    }

    @MainActor
    @discardableResult
    static func apply(to document: StudyDocument, pages: [DocumentPage], context: ModelContext) async -> Int {
        let jobs = pages.map { Job(pageID: $0.uuid, source: $0.source) }
        guard !jobs.isEmpty else { return 0 }
        let results = await Task.detached(priority: .userInitiated) {
            AutoMaskDetector.detect(jobs)
        }.value

        let colorHex = document.maskColorHex
        var added = 0
        for page in pages {
            guard let rects = results[page.uuid] else { continue }
            for rect in rects {
                let mask = StudyMask(normalizedRect: rect, colorHex: colorHex, isAuto: true)
                context.insert(mask)
                page.masks.append(mask)
                added += 1
            }
        }
        if added > 0 {
            document.updatedAt = .now
        }
        return added
    }
}
