import CoreGraphics
import Foundation
import SwiftData

struct MaskState: Equatable, Sendable {
    let id: UUID
    let pageID: UUID
    let rect: CGRect
    let colorHex: String
    let isCovered: Bool
    let isAuto: Bool
    let createdAt: Date

    init(mask: StudyMask, pageID: UUID) {
        id = mask.uuid
        self.pageID = pageID
        rect = mask.normalizedRect
        colorHex = mask.colorHex
        isCovered = mask.isCovered
        isAuto = mask.isAuto
        createdAt = mask.createdAt
    }

    func hasSameEdit(as other: MaskState) -> Bool {
        pageID == other.pageID && rect == other.rect && colorHex == other.colorHex && isAuto == other.isAuto
    }
}

struct MaskChange: Sendable {
    let before: [UUID: MaskState]
    let after: [UUID: MaskState]

    var ids: Set<UUID> { Set(before.keys).union(after.keys) }
    var isEmpty: Bool { before.isEmpty && after.isEmpty }

    init(from oldStates: [UUID: MaskState], to newStates: [UUID: MaskState]) {
        var changedBefore: [UUID: MaskState] = [:]
        var changedAfter: [UUID: MaskState] = [:]
        for id in Set(oldStates.keys).union(newStates.keys) {
            switch (oldStates[id], newStates[id]) {
            case let (old?, new?):
                if !old.hasSameEdit(as: new) {
                    changedBefore[id] = old
                    changedAfter[id] = new
                }
            case let (old?, nil):
                changedBefore[id] = old
            case let (nil, new?):
                changedAfter[id] = new
            case (nil, nil):
                break
            }
        }
        before = changedBefore
        after = changedAfter
    }
}

struct MaskHistory {
    static let limit = 50

    private(set) var undoStack: [MaskChange] = []
    private(set) var redoStack: [MaskChange] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func record(_ change: MaskChange) {
        guard !change.isEmpty else { return }
        undoStack.append(change)
        if undoStack.count > Self.limit {
            undoStack.removeFirst(undoStack.count - Self.limit)
        }
        redoStack.removeAll()
    }

    mutating func takeUndo() -> MaskChange? {
        guard let change = undoStack.popLast() else { return nil }
        redoStack.append(change)
        return change
    }

    mutating func takeRedo() -> MaskChange? {
        guard let change = redoStack.popLast() else { return nil }
        undoStack.append(change)
        return change
    }
}

enum MaskStateStore {
    static func snapshot(of document: StudyDocument) -> [UUID: MaskState] {
        var result: [UUID: MaskState] = [:]
        for page in document.pages {
            for mask in page.masks {
                result[mask.uuid] = MaskState(mask: mask, pageID: page.uuid)
            }
        }
        return result
    }

    static func restore(_ states: [UUID: MaskState], ids: Set<UUID>, in document: StudyDocument, context: ModelContext) {
        var existing: [UUID: StudyMask] = [:]
        for page in document.pages {
            for mask in page.masks where ids.contains(mask.uuid) {
                existing[mask.uuid] = mask
            }
        }

        for id in ids {
            if let state = states[id] {
                if let mask = existing[id] {
                    mask.setNormalizedRect(state.rect)
                    mask.colorHex = state.colorHex
                    mask.isAuto = state.isAuto
                } else if let page = document.pages.first(where: { $0.uuid == state.pageID }) {
                    let mask = StudyMask(normalizedRect: state.rect, colorHex: state.colorHex, isAuto: state.isAuto)
                    mask.uuid = state.id
                    mask.createdAt = state.createdAt
                    mask.isCovered = state.isCovered
                    context.insert(mask)
                    page.masks.append(mask)
                }
            } else if let mask = existing[id] {
                mask.page?.masks.removeAll { $0.uuid == id }
                context.delete(mask)
            }
        }
    }
}
