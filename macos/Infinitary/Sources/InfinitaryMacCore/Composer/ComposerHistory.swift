import Foundation

public struct ComposerSnapshot: Equatable, Sendable {
    public let text: String
    public let start: Int
    public let end: Int

    public init(text: String, start: Int, end: Int) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public enum ComposerEditKind: Equatable, Sendable {
    case type
    case delete
    case line
    case step
}

/// 200-step run-coalescing undo/redo stack matching `src/renderer/src/design/core/composerHistory.ts`.
public final class ComposerHistory {
    public static let maxSteps = 200

    private var undoStack: [ComposerSnapshot] = []
    private var redoStack: [ComposerSnapshot] = []
    private var activeRunKind: ComposerEditKind?
    private var activeRunCaret: Int?

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }

    public func record(before: ComposerSnapshot, after: ComposerSnapshot, kind: ComposerEditKind) {
        guard before.text != after.text else { return }

        let coalesces = (kind == .type || kind == .delete)
            && activeRunKind == kind
            && before.start == before.end
            && activeRunCaret == before.start

        if !coalesces {
            undoStack.append(before)
            if undoStack.count > Self.maxSteps {
                undoStack.removeFirst(undoStack.count - Self.maxSteps)
            }
        }

        redoStack.removeAll()

        if (kind == .type || kind == .delete) && after.start == after.end {
            activeRunKind = kind
            activeRunCaret = after.start
        } else {
            activeRunKind = nil
            activeRunCaret = nil
        }
    }

    public func noteCaret() {
        activeRunKind = nil
        activeRunCaret = nil
    }

    public func undo(current: ComposerSnapshot) -> ComposerSnapshot? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        if redoStack.count > Self.maxSteps {
            redoStack.removeFirst(redoStack.count - Self.maxSteps)
        }
        noteCaret()
        return previous
    }

    public func redo(current: ComposerSnapshot) -> ComposerSnapshot? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        if undoStack.count > Self.maxSteps {
            undoStack.removeFirst(undoStack.count - Self.maxSteps)
        }
        noteCaret()
        return next
    }

    public func reset() {
        undoStack.removeAll()
        redoStack.removeAll()
        noteCaret()
    }
}
