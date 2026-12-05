import InfinitaryKit
import SwiftUI

/// Card UI labels that originate from `PhoneCardWords` outside the 9-language `PhoneMessages` catalog.
public struct PhoneCardLabels: Sendable, Equatable {
    public let chat: String
    public let filesFirst: String

    public init(chat: String = "", filesFirst: String = "") {
        self.chat = chat
        self.filesFirst = filesFirst
    }
}

public struct PhoneCardLogViewBuilder: @unchecked Sendable, Equatable {
    private let id: Int
    private let build: @MainActor (PhoneJSON, ReadOnlySession) -> AnyView

    public init(id: Int = 0, _ build: @escaping @MainActor (PhoneJSON, ReadOnlySession) -> AnyView) {
        self.id = id
        self.build = build
    }

    @MainActor public func callAsFunction(_ presentation: PhoneJSON, _ session: ReadOnlySession) -> AnyView {
        build(presentation, session)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

public struct PhoneOneRowBarApplier: @unchecked Sendable, Equatable {
    private let id: Int
    private let apply: @MainActor (AnyView) -> AnyView

    public init(id: Int = 0, _ apply: @escaping @MainActor (AnyView) -> AnyView) {
        self.id = id
        self.apply = apply
    }

    @MainActor public func callAsFunction(_ view: AnyView) -> AnyView {
        apply(view)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

public struct PhoneCardMenuHooks: @unchecked Sendable, Equatable {
    private let id: Int
    public let built: @MainActor () -> Void
    public let picked: @MainActor () -> Void

    public init(id: Int = 0, built: @escaping @MainActor () -> Void, picked: @escaping @MainActor () -> Void) {
        self.id = id
        self.built = built
        self.picked = picked
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

public struct PhoneHideKeyboardModifier: @unchecked Sendable, Equatable {
    private let id: Int
    private let apply: @MainActor (AnyView, Bool, CGFloat?, CGFloat) -> AnyView

    public init(id: Int = 0, _ apply: @escaping @MainActor (AnyView, Bool, CGFloat?, CGFloat) -> AnyView) {
        self.id = id
        self.apply = apply
    }

    @MainActor public func callAsFunction(_ view: AnyView, _ shows: Bool, _ diameter: CGFloat?, _ height: CGFloat) -> AnyView {
        apply(view, shows, diameter, height)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension EnvironmentValues {
    @Entry public var phoneCardLabels = PhoneCardLabels()
    @Entry public var phoneCardLogView: PhoneCardLogViewBuilder? = nil
    @Entry public var phoneOneRowBarApply: PhoneOneRowBarApplier? = nil
    @Entry public var phoneCardMenuHooks: PhoneCardMenuHooks? = nil
    @Entry public var phoneHideKeyboardBefore: PhoneHideKeyboardModifier? = nil
}

struct PhoneCardHideKeyboardBefore: ViewModifier {
    let shows: Bool
    let diameter: CGFloat?
    let height: CGFloat
    @Environment(\.phoneHideKeyboardBefore) private var apply

    func body(content: Content) -> some View {
        if let apply {
            apply(AnyView(content), shows, diameter, height)
        } else {
            content
        }
    }
}

extension View {
    func phoneCardHideKeyboardBefore(_ shows: Bool, diameter: CGFloat? = nil, height: CGFloat = 44) -> some View {
        modifier(PhoneCardHideKeyboardBefore(shows: shows, diameter: diameter, height: height))
    }
}

/// Cross-platform card UI copy backed by `PhoneMessages` (all 9 translations).
public enum PhoneCardCopy {
    public static let anythingElse = "anything_else"
    public static var replyHint: String { PhoneMessages.`cardReplyHint`() }
    public static var sentWithChoice: String { PhoneMessages.`cardPastSentLead`() }
    public static var reviewFinding: String { PhoneMessages.`cardReviewFinding`() }
    public static var panelLeave: String { PhoneMessages.`cardLeaveHide`() }
    public static var panelLeaveRest: String { PhoneMessages.`cardLeaveHidePanelRest`() }
    public static var recordLeave: String { PhoneMessages.`cardLeaveHide`() }
    public static var recordLeaveRest: String { PhoneMessages.`cardLeaveHideRest`() }
    public static var done: String { PhoneMessages.`cardAnswerDone`() }
    public static func doneRest(_ taskKey: String) -> String {
        PhoneMessages.`cardAnswerDoneRest`(key: taskKey)
    }
    public static var decline: String { PhoneMessages.`cardDecline`() }
    public static var putAside: String { PhoneMessages.`cardLeaveAside`() }
    public static var putAsideRest: String { PhoneMessages.`cardLeaveAsideRest`() }
    public static var requiredActionsLead: String { PhoneMessages.`cardRequiredActionsLead`() }
    public static var captainStepsLead: String { PhoneMessages.`cardCaptainStepsLead`() }
    public static var afterMergeLead: String { PhoneMessages.`cardAfterMergeLead`() }
    public static var afterMergeDoer: [String: String] {
        ["crewmate": PhoneMessages.`cardAfterMergeDoerCrewmate`(), "firstmate": PhoneMessages.`cardAfterMergeDoerFirstmate`()]
    }
    public static var threadWho: [String: String] {
        [
            "captain": PhoneMessages.`cardThreadWhoCaptain`(),
            "crewmate": PhoneMessages.`cardThreadWhoCrewmate`(),
            "firstmate": PhoneMessages.`cardThreadWhoFirstmate`(),
            "host": PhoneMessages.`cardThreadWhoHost`(),
        ]
    }
    public static var threadWorking: String { PhoneMessages.`cardThreadWorking`() }
    public static var threadCard: String { PhoneWords.sentence(PhoneMessages.`cardThreadCard`()) }
    public static var threadCardUpdated: String { PhoneMessages.`cardThreadCardUpdated`() }
    public static var driverWords: [String: String] {
        [
            "crewmate": PhoneMessages.`taskBrowserDriverCrewmate`(),
            "nobody": PhoneMessages.`taskBrowserDriverNobody`(),
            "waiting": PhoneMessages.`taskBrowserDriverWaiting`(),
            "taking": PhoneMessages.`taskBrowserDriverTaking`(),
            "captain": PhoneMessages.`taskBrowserDriverCaptain`(),
        ]
    }
    public static var stopLineWords: [String: String] {
        [
            "captain": PhoneMessages.`taskBrowserStoppedCaptain`(),
            "crewmate": PhoneMessages.`taskBrowserStoppedCrewmate`(),
            "idle": PhoneMessages.`taskBrowserStoppedIdle`(),
            "gone": PhoneMessages.`taskBrowserStoppedGone`(),
            "task-closed": PhoneMessages.`taskBrowserStoppedTaskClosed`(),
        ]
    }
    public static var staleBrowser: String { PhoneMessages.`taskBrowserStaleAttachment`() }
    public static var pointAt: String { PhoneMessages.`cardNotePointAt`() }
    public static var pointedAt: String { PhoneMessages.`cardNotePointedAt`() }
    public static var annotate: String { PhoneMessages.`cardNoteAnnotate`() }
    public static var queueNote: String { PhoneMessages.`cardNoteQueue`() }
    public static var noteCommentLabel: String { PhoneMessages.`cardNoteCommentLabel`() }
    public static var noteCancel: String { PhoneMessages.`cardNoteCancel`() }
    public static var noteEdit: String { PhoneMessages.`cardNoteEdit`() }
    public static var noteRemove: String { PhoneMessages.`cardNoteRemove`() }
    public static var notePlaceholder: String { PhoneMessages.`cardNotePlaceholder`() }
    public static var noteDiscardHint: String { PhoneMessages.`cardNoteDiscardHint`() }
    public static var staleNote: String { PhoneMessages.`cardNoteStale`() }
    public static var unavailableNote: String { PhoneMessages.`cardNoteUnavailable`() }
    public static var emptyNote: String { PhoneMessages.`cardNoteEmpty`() }
    public static func queuedNotes(_ count: Int) -> String {
        PhoneMessages.`cardNoteQueued`(count: count)
    }
    public static func noteLabel(kind: String, excerpt: String) -> String {
        PhoneMessages.`cardNoteLabel`(excerpt: excerpt, kind: kind)
    }
    public static func afterMergeWait(_ keys: [String]) -> String {
        PhoneMessages.`cardAfterMergeWait`(count: keys.count, keys: PhoneFormats.list(keys))
    }
    public static func settingsCount(_ count: Int) -> String {
        PhoneMessages.`cardThreadSettingsCount`(count: count)
    }
    public static func messageCount(_ count: Int) -> String {
        PhoneMessages.`cardThreadMessageCount`(count: count)
    }
    public static func newCount(_ count: Int) -> String { PhoneMessages.`cardThreadNewCount`(count: "\(count)") }
    public static func threadCount(_ count: Int) -> String { PhoneMessages.`cardThreadCount`(count: "\(count)") }
    public static func threadJump(_ count: Int) -> String {
        count == 0 ? "↓" : "↓ \(PhoneMessages.`cardThreadNewCount`(count: "\(count)"))"
    }
    public static func contributor(host: Bool, label: String?, clarification: Bool) -> String {
        switch (host, label, clarification) {
        case (true, let label?, false): PhoneMessages.`cardThreadRevisedBy`(label: label)
        case (true, let label?, true): PhoneMessages.`cardThreadRevisedByAfterClose`(label: label)
        case (false, let label?, false): PhoneMessages.`cardThreadWrittenBy`(label: label)
        case (false, let label?, true): PhoneMessages.`cardThreadWrittenByAfterClose`(label: label)
        case (_, nil, true): PhoneMessages.`cardThreadWrittenAfterClose`()
        default: ""
        }
    }
    public static func answersLine(answered: Int, of: Int, changed: Int, toAnswer: Int, defaults: Int, preview: Bool) -> String {
        switch (preview, toAnswer > 0, defaults > 0, changed > 0) {
        case (false, false, false, false): PhoneMessages.`cardAnswersPicked`(answered: "\(answered)", total: "\(of)")
        case (false, false, false, true): PhoneMessages.`cardAnswersChanged`(changed: "\(changed)", counted: PhoneMessages.`cardAnswersPicked`(answered: "\(answered)", total: "\(of)"))
        case (false, false, true, false): PhoneMessages.`cardAnswersDefaults`(count: defaults, counted: PhoneMessages.`cardAnswersPicked`(answered: "\(answered)", total: "\(of)"))
        case (false, false, true, true): PhoneMessages.`cardAnswersChanged`(changed: "\(changed)", counted: PhoneMessages.`cardAnswersDefaults`(count: defaults, counted: PhoneMessages.`cardAnswersPicked`(answered: "\(answered)", total: "\(of)")))
        case (false, true, false, false): PhoneMessages.`cardAnswersToAnswer`(count: toAnswer)
        case (false, true, false, true): PhoneMessages.`cardAnswersChanged`(changed: "\(changed)", counted: PhoneMessages.`cardAnswersToAnswer`(count: toAnswer))
        case (false, true, true, false): PhoneMessages.`cardAnswersDefaults`(count: defaults, counted: PhoneMessages.`cardAnswersToAnswer`(count: toAnswer))
        case (false, true, true, true): PhoneMessages.`cardAnswersChanged`(changed: "\(changed)", counted: PhoneMessages.`cardAnswersDefaults`(count: defaults, counted: PhoneMessages.`cardAnswersToAnswer`(count: toAnswer)))
        case (true, _, _, false): PhoneMessages.`cardAnswersAnswered`(answered: "\(answered)", total: "\(of)")
        case (true, _, _, true): PhoneMessages.`cardAnswersChanged`(changed: "\(changed)", counted: PhoneMessages.`cardAnswersAnswered`(answered: "\(answered)", total: "\(of)"))
        }
    }
    public static func revisedLine(time: String, added: Int, removed: Int, rewritten: Bool) -> String {
        if rewritten { return PhoneMessages.`cardRevisedRewritten`(time: time) }
        return switch (min(added, 2) == 2 ? -1 : added, min(removed, 2) == 2 ? -1 : removed) {
        case (0, 0): PhoneMessages.`cardRevisedRevised`(time: time)
        case (0, 1): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsRemoved`(count: 1))"
        case (0, -1): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsRemoved`(count: removed))"
        case (1, 0): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsNew`(count: 1))"
        case (1, 1): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsNew`(count: 1)) · \(PhoneMessages.`cardRevisedRemoved`(count: "1"))"
        case (1, -1): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsNew`(count: 1)) · \(PhoneMessages.`cardRevisedRemoved`(count: "\(removed)"))"
        case (-1, 0): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsNew`(count: added))"
        case (-1, 1): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsNew`(count: added)) · \(PhoneMessages.`cardRevisedRemoved`(count: "1"))"
        case (-1, -1): "\(PhoneMessages.`cardRevisedRevised`(time: time)) · \(PhoneMessages.`cardRevisedPartsNew`(count: added)) · \(PhoneMessages.`cardRevisedRemoved`(count: "\(removed)"))"
        default: ""
        }
    }

    public struct Dimension: Sendable {
        public let id: String
        public let label: String
        public let levels: [String: String]
        public init(id: String, label: String, levels: [String: String]) {
            self.id = id; self.label = label; self.levels = levels
        }
    }
    public static var riskDimensions: [Dimension] {
        [
            Dimension(id: "blast", label: PhoneMessages.`riskBlast`(), levels: ["low": PhoneMessages.`riskBlastLow`(), "medium": PhoneMessages.`riskBlastMedium`(), "high": PhoneMessages.`riskBlastHigh`()]),
            Dimension(id: "behavior", label: PhoneMessages.`riskBehavior`(), levels: ["low": PhoneMessages.`riskBehaviorLow`(), "medium": PhoneMessages.`riskBehaviorMedium`(), "high": PhoneMessages.`riskBehaviorHigh`()]),
            Dimension(id: "undo", label: PhoneMessages.`riskUndo`(), levels: ["low": PhoneMessages.`riskUndoLow`(), "medium": PhoneMessages.`riskUndoMedium`(), "high": PhoneMessages.`riskUndoHigh`()]),
            Dimension(id: "evidence", label: PhoneMessages.`riskEvidence`(), levels: ["low": PhoneMessages.`riskEvidenceLow`(), "medium": PhoneMessages.`riskEvidenceMedium`(), "high": PhoneMessages.`riskEvidenceHigh`()]),
            Dimension(id: "sensitivity", label: PhoneMessages.`riskSensitivity`(), levels: ["low": PhoneMessages.`riskSensitivityLow`(), "medium": PhoneMessages.`riskSensitivityMedium`(), "high": PhoneMessages.`riskSensitivityHigh`()]),
            Dimension(id: "novelty", label: PhoneMessages.`riskNovelty`(), levels: ["low": PhoneMessages.`riskNoveltyLow`(), "medium": PhoneMessages.`riskNoveltyMedium`(), "high": PhoneMessages.`riskNoveltyHigh`()]),
            Dimension(id: "deps", label: PhoneMessages.`riskDeps`(), levels: ["low": PhoneMessages.`riskDepsLow`(), "medium": PhoneMessages.`riskDepsMedium`(), "high": PhoneMessages.`riskDepsHigh`()]),
        ]
    }
    public static let riskTone: [String: String] = ["low": "ok", "medium": "warn", "high": "danger"]
}

/// A log cut into blocks that each draw: whole lines while they fit, and a line longer than a block cut at the block's
/// length. Both caps keep one block's wrapped text well under the tallest layer the phone draws: the characters for
/// long lines, the lines for many short or blank ones.
public enum PhoneLogBlocks {
    public static let blockLength = 2_000
    public static let blockLines = 80
    public static func split(_ text: String) -> [String] {
        var blocks: [String] = []
        var lines: [Substring] = []
        var length = 0
        func close() { if !lines.isEmpty { blocks.append(lines.joined(separator: "\n")); lines = []; length = 0 } }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = line
            // Each cut walks only the characters it takes, so a one-line log is cut in one pass.
            while let cut = rest.index(rest.startIndex, offsetBy: blockLength, limitedBy: rest.endIndex), cut < rest.endIndex {
                close()
                blocks.append(String(rest[..<cut]))
                rest = rest[cut...]
            }
            let count = rest.count
            if !lines.isEmpty && (length + count + 1 > blockLength || lines.count >= blockLines) { close() }
            lines.append(rest)
            length += count + 1
        }
        close()
        return blocks
    }
}

/// A log's size as the card's line says it, "24 KB" or "1.5 MB" (`fileSizeWords`, src/shared/attachments.ts).
public enum PhoneLogSize {
    public static func words(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB" }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}
