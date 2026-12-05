import Foundation
import InfinitaryKit

public enum FolderOfferOutcome: Equatable, Sendable {
    case card(cardId: String)
    case already(name: String)
    case refused
}

@MainActor
public protocol ComposerTransport: AnyObject {
    func sendConverse(args: [Any]) async throws
    func sendConverse(
        text: String,
        args: [Any],
        replaces: String?,
        restore: (@MainActor () -> Void)?
    ) async throws
    func takeBack(askId: String) async throws -> Bool
    func offerFolder(path: String) async throws -> FolderOfferOutcome
}

extension ComposerTransport {
    public func sendConverse(
        text: String,
        args: [Any],
        replaces: String?,
        restore: (@MainActor () -> Void)?
    ) async throws {
        try await sendConverse(args: args)
    }
}

@MainActor
public final class LocalDoorComposerTransport: ComposerTransport {
    private let session: ReadOnlySession

    public init(session: ReadOnlySession) {
        self.session = session
    }

    public func sendConverse(args: [Any]) async throws {
        let payload = args.first as? [String: Any]
        let text = (args.first as? String) ?? (payload?["text"] as? String) ?? ""
        let replaces = payload?["replaces"] as? String
        try await sendConverse(text: text, args: args, replaces: replaces, restore: nil)
    }

    public func sendConverse(
        text: String,
        args: [Any],
        replaces: String?,
        restore: (@MainActor () -> Void)?
    ) async throws {
        let mark = PhoneTurnMark(session.lastTurn)
        let displayWords = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? PhoneMessages.phoneComposerPictureOnly()
            : text
        let kind: PhoneIntent.Kind = .send(text: displayWords, before: mark)
        if let replaces, !replaces.isEmpty {
            try await session.replace(replaces, with: kind, args: args, restore: restore)
        } else {
            try await session.change(kind, .converse, args: args, restore: restore)
        }
    }

    public func takeBack(askId: String) async throws -> Bool {
        if session.canTakeBack {
            let previousNotice = session.changeNotice
            await session.takeBack(ask: askId)
            if let newest = session.stripRounds.first, newest.askId == askId {
                return newest.takenBack
            }
            if let notice = session.changeNotice, notice != previousNotice {
                return false
            }
            return session.lastTurn?.askId == askId ? (session.lastTurn?.takenBack == true) : (session.changeNotice == nil)
        }
        let result: PhoneTakeBackResult = try await session.request(.takeBack, args: [["askId": askId]], as: PhoneTakeBackResult.self)
        return result.holds
    }

    public func offerFolder(path: String) async throws -> FolderOfferOutcome {
        let json = try await session.homeRequest(.reposOfferFolder, args: [path])
        return Self.parseFolderOffer(json)
    }

    nonisolated public static func isTakeBackAccepted(_ json: PhoneJSON) -> Bool {
        let outcome = json["outcome"].text
        if outcome == "withdrawn" || outcome == "stopping" || outcome == "undoing" {
            return true
        }
        return outcome == "refused" && json["reason"].text == "taken-back"
    }

    nonisolated public static func parseFolderOffer(_ json: PhoneJSON) -> FolderOfferOutcome {
        switch json["kind"].text {
        case "card":
            return .card(cardId: json["cardId"].text ?? "")
        case "already":
            return .already(name: json["name"].text ?? "")
        default:
            return .refused
        }
    }
}

/// Shared in-memory kill buffer between main composer and card reply (never touches `NSPasteboard`).
@MainActor
public final class ComposerKillBuffer {
    public private(set) var text: String = ""
    private var lastKillDirection: KillDirection?
    private var lastKillCaret: Int?

    public init() {}

    public func recordKill(_ chunk: String, direction: KillDirection, caretAfter: Int, isConsecutive: Bool) {
        if isConsecutive, lastKillCaret != nil {
            text = ComposerKeys.joinKill(existing: text, incoming: chunk, direction: direction)
        } else {
            text = chunk
        }
        lastKillDirection = direction
        lastKillCaret = caretAfter
    }

    public func breakChain() {
        lastKillCaret = nil
        lastKillDirection = nil
    }
}

/// Observable state and actions for the desktop Composer (`HomePrompt` / `VoiceInput` parity).
@MainActor @Observable
public final class ComposerStore {
    public var draft: String = "" {
        didSet { clearReplacingIfEmpty() }
    }
    public var selectionStart: Int = 0
    public var selectionEnd: Int = 0

    public private(set) var pastes: [PastedTextItem] = [] {
        didSet { clearReplacingIfEmpty() }
    }
    public private(set) var images: [ImageAttachmentItem] = [] {
        didSet { clearReplacingIfEmpty() }
    }
    public private(set) var pendingFiles: [PendingFileItem] = []
    public private(set) var lastSent: LastSentTurn?
    public private(set) var replacingAskId: String?
    public private(set) var notice: ComposerNoticeKind?
    public private(set) var isSending = false
    public private(set) var submittedCount = 0

    public var isFirstRunGateOpen = false
    public var hasFreshCheck = false
    public var isFirstRunHint = false
    public var pictureSetsEnabled = true
    public var contextHints = ConverseContextHints()
    public var maxChars: Int = ComposerConstants.converseTextMaxChars

    public let history = ComposerHistory()
    public let killBuffer: ComposerKillBuffer
    private let fileInspector: any FileInspecting
    private let filePicker: any FilePicking
    private let transport: (any ComposerTransport)?
    private let clock: @Sendable () -> Date

    private var preparationTasks: [String: Task<FileIntakeResult?, Never>] = [:]
    private var cancelledPendingFileIds: Set<String> = []
    @ObservationIgnored private var restoringEdit = false

    public init(
        killBuffer: ComposerKillBuffer = ComposerKillBuffer(),
        fileInspector: any FileInspecting = LocalFileInspector(),
        filePicker: any FilePicking = SystemFilePicker(),
        transport: (any ComposerTransport)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.killBuffer = killBuffer
        self.fileInspector = fileInspector
        self.filePicker = filePicker
        self.transport = transport
        self.clock = clock
    }

    public var trimmedText: String {
        ComposerHelpers.composeTurnText(draft)
    }

    public var limitBand: ComposerLimitBand {
        ComposerHelpers.limitBand(count: trimmedText.count, max: maxChars)
    }

    public var isOverLimit: Bool {
        if case .over = limitBand { return true }
        return false
    }

    public var sendable: Bool {
        !isFirstRunGateOpen
            && !isOverLimit
            && (!trimmedText.isEmpty || !pastes.isEmpty || !images.isEmpty)
    }

    public var isMultiLine: Bool {
        draft.contains("\n")
    }

    public var isSlashCommand: Bool {
        ComposerKeys.typingSlashCommand(draft)
    }

    public var hasChips: Bool {
        !pastes.isEmpty || !images.isEmpty || !pendingFiles.isEmpty
    }

    public func placeholder(
        transcribing: Bool,
        dictationEnabled: Bool,
        dictationKeyLabel: String = "right ⌥",
        composerFocused: Bool = true
    ) -> String {
        if transcribing {
            return PhoneMessages.shellPromptTranscribing()
        }
        if isFirstRunGateOpen {
            return hasFreshCheck ? "check your connection first" : "connect a subscription first" // i18n-exempt: pending M4B catalog pass
        }
        if !composerFocused {
            return PhoneMessages.shellPromptReturnToMessage(key: "⌘L")
        }
        if !dictationEnabled {
            return PhoneMessages.shellPromptMessageFirstMate()
        }
        if isFirstRunHint {
            return "give your first mate a task, or press/hold \(dictationKeyLabel) to talk" // i18n-exempt: pending M4B catalog pass
        }
        return "type, or press/hold \(dictationKeyLabel) to talk" // i18n-exempt: pending M4B catalog pass
    }

    public func updateDraft(_ next: String, start: Int, end: Int, kind: ComposerEditKind) {
        let before = ComposerSnapshot(text: draft, start: selectionStart, end: selectionEnd)
        let after = ComposerSnapshot(text: next, start: start, end: end)
        history.record(before: before, after: after, kind: kind)
        killBuffer.breakChain()
        draft = next
        selectionStart = start
        selectionEnd = end
    }

    public func noteCaret(start: Int, end: Int) {
        if start != selectionStart || end != selectionEnd {
            history.noteCaret()
            killBuffer.breakChain()
        }
        selectionStart = start
        selectionEnd = end
    }

    public func undo() -> Bool {
        let current = ComposerSnapshot(text: draft, start: selectionStart, end: selectionEnd)
        guard let prev = history.undo(current: current) else { return false }
        draft = prev.text
        selectionStart = prev.start
        selectionEnd = prev.end
        return true
    }

    public func redo() -> Bool {
        let current = ComposerSnapshot(text: draft, start: selectionStart, end: selectionEnd)
        guard let next = history.redo(current: current) else { return false }
        draft = next.text
        selectionStart = next.start
        selectionEnd = next.end
        return true
    }

    public func performKill(_ direction: KillDirection, consecutive: Bool = false) -> Bool {
        let range = min(selectionStart, selectionEnd)..<max(selectionStart, selectionEnd)
        guard let result = ComposerKeys.killRange(text: draft, selection: range, direction: direction) else {
            return false
        }
        let before = ComposerSnapshot(text: draft, start: selectionStart, end: selectionEnd)
        let after = ComposerSnapshot(text: result.newText, start: result.newCaret, end: result.newCaret)
        history.record(before: before, after: after, kind: .step)
        draft = result.newText
        selectionStart = result.newCaret
        selectionEnd = result.newCaret
        killBuffer.recordKill(result.killedText, direction: direction, caretAfter: result.newCaret, isConsecutive: consecutive)
        return true
    }

    public func performYank() -> Bool {
        let yanked = killBuffer.text
        guard !yanked.isEmpty else { return false }
        insertText(yanked, kind: .step)
        return true
    }

    public func insertText(_ inserted: String, kind: ComposerEditKind) {
        let ns = draft as NSString
        let start = max(0, min(selectionStart, ns.length))
        let end = max(start, min(selectionEnd, ns.length))
        let before = ComposerSnapshot(text: draft, start: start, end: end)
        let next = ns.replacingCharacters(in: NSRange(location: start, length: end - start), with: inserted)
        let newCaret = start + (inserted as NSString).length
        let after = ComposerSnapshot(text: next, start: newCaret, end: newCaret)
        history.record(before: before, after: after, kind: kind)
        killBuffer.breakChain()
        draft = next
        selectionStart = newCaret
        selectionEnd = newCaret
    }

    @discardableResult
    public func handlePasteText(_ rawText: String) -> Bool {
        if ComposerHelpers.shouldChipPaste(rawText) {
            let item = PastedTextItem(text: rawText, name: nil)
            return addPastedTextItem(item)
        }
        let normalized = ComposerHelpers.normalizeNewlines(rawText)
        insertText(normalized, kind: .step)
        return true
    }

    @discardableResult
    public func addPastedTextItem(_ item: PastedTextItem) -> Bool {
        if item.byteCount > ComposerConstants.pasteFileMaxBytes {
            notice = .fileTooBig
            return false
        }
        if pastes.count >= ComposerConstants.pasteFilesMax {
            notice = .filesMax
            return false
        }
        pastes.append(item)
        notice = nil
        return true
    }

    @discardableResult
    public func addImageAttachment(_ item: ImageAttachmentItem) -> Bool {
        if item.data.count > ComposerConstants.turnImageMaxBytes {
            notice = .pictureTooBig
            return false
        }
        if pictureSetsEnabled {
            let currentBytes = images.reduce(0) { $0 + $1.data.count }
            if currentBytes + item.data.count > ComposerConstants.messagePicturesMaxBytes {
                notice = .picturesBudget
                return false
            }
        } else if images.count >= ComposerConstants.turnImagesMax {
            notice = .picturesMax
            return false
        }
        images.append(item)
        notice = nil
        return true
    }

    public func removePaste(id: String) {
        pastes.removeAll { $0.id == id }
    }

    public func removeImage(id: String) {
        images.removeAll { $0.id == id }
    }

    public func cancelPendingFile(id: String) {
        cancelledPendingFileIds.insert(id)
        preparationTasks[id]?.cancel()
        preparationTasks[id] = nil
        pendingFiles.removeAll { $0.id == id }
    }

    public func pickAndAttachFiles() async {
        let urls = await filePicker.pickFiles(maxSelection: ComposerConstants.chosenFilesMax)
        await ingestFiles(urls, allowFolderOffer: false)
    }

    public func ingestFiles(_ urls: [URL], allowFolderOffer: Bool = true) async {
        let batch = Array(urls.prefix(ComposerConstants.chosenFilesMax))
        var pathInsertions: [String] = []

        for url in batch {
            let pending = PendingFileItem(name: url.lastPathComponent)
            pendingFiles.append(pending)
            let inspector = self.fileInspector
            let itemTask = Task<FileIntakeResult?, Never> {
                let inspected = await inspector.inspect(url: url, allowFolderOffer: allowFolderOffer)
                return Task.isCancelled ? nil : inspected
            }
            preparationTasks[pending.id] = itemTask
            let result = await itemTask.value
            preparationTasks[pending.id] = nil
            pendingFiles.removeAll { $0.id == pending.id }

            let wasCancelled = cancelledPendingFileIds.remove(pending.id) != nil || itemTask.isCancelled
            if wasCancelled {
                continue
            }
            guard let result else { continue }

            switch result {
            case .pastedText(let item):
                _ = addPastedTextItem(item)
            case .image(let img):
                _ = addImageAttachment(img)
            case .pathInsertion(let path):
                pathInsertions.append(path)
            case .folder(let path):
                if let transport {
                    do {
                        let outcome = try await transport.offerFolder(path: path)
                        switch outcome {
                        case .already:
                            notice = .folderProject
                        case .card:
                            notice = nil
                        case .refused:
                            notice = .folderNotProject
                        }
                    } catch {
                        notice = .folderNotProject
                    }
                }
            case .refused(let kind):
                notice = kind
            }
        }

        if !pathInsertions.isEmpty {
            let res = LocalFileInspector.pathInsertion(current: draft, caret: selectionStart, paths: pathInsertions)
            let before = ComposerSnapshot(text: draft, start: selectionStart, end: selectionEnd)
            let after = ComposerSnapshot(text: res.text, start: res.caret, end: res.caret)
            history.record(before: before, after: after, kind: .step)
            draft = res.text
            selectionStart = res.caret
            selectionEnd = res.caret
        }
    }

    @discardableResult
    public func recallLastSent(now: Date? = nil) -> Bool {
        guard !isFirstRunGateOpen,
              draft.isEmpty,
              pastes.isEmpty,
              images.isEmpty,
              let last = lastSent
        else { return false }

        restoringEdit = true
        defer { restoringEdit = false }
        draft = last.text
        pastes = last.pastes
        images = last.images
        let utf16Len = draft.utf16.count
        selectionStart = utf16Len
        selectionEnd = utf16Len
        history.reset()

        if let askId = last.askId, let sentAtMs = last.sentAtMs {
            let currentMs = (now ?? clock()).timeIntervalSince1970 * 1000.0
            if currentMs - sentAtMs <= ComposerConstants.takeBackWindowMs {
                replacingAskId = askId
            }
        }
        return true
    }

    public func setReplacingAskId(_ askId: String?) {
        replacingAskId = askId
        clearReplacingIfEmpty()
    }

    public func syncLastSentMetadata(from turn: PhoneLastTurn?) {
        guard let turn else { return }
        if turn.takenBack == true, let askId = turn.askId, askId == replacingAskId {
            replacingAskId = nil
        }
        guard let current = lastSent,
              let serverAskId = turn.askId,
              !serverAskId.isEmpty else {
            return
        }
        let normalizedTurnYou = ComposerHelpers.composeTurnText(turn.you)
        let normalizedSentText = ComposerHelpers.composeTurnText(current.text)
        let matchesWords = normalizedTurnYou == normalizedSentText
            || (normalizedSentText.isEmpty && (!current.pastes.isEmpty || !current.images.isEmpty))
        guard matchesWords else { return }
        lastSent = LastSentTurn(
            text: current.text,
            pastes: current.pastes,
            images: current.images,
            askId: serverAskId,
            sentAtMs: turn.sentAt ?? current.sentAtMs
        )
    }

    public func dropReplacing() {
        replacingAskId = nil
    }

    private func clearReplacingIfEmpty() {
        if !restoringEdit && replacingAskId != nil && draft.isEmpty && pastes.isEmpty && images.isEmpty {
            replacingAskId = nil
        }
    }

    public func applyDictatedTranscript(_ transcript: String) {
        let result = VoiceTranscriptFilter.insertVoiceTranscript(
            current: draft,
            caret: selectionStart,
            transcript: transcript
        )
        draft = result.text
        selectionStart = result.caret
        selectionEnd = result.caret
        history.reset()
    }

    public func dismissNotice() {
        notice = nil
    }

    @discardableResult
    public func submit(askIdGenerator: () -> String = { UUID().uuidString }) async -> Bool {
        if !pendingFiles.isEmpty {
            notice = .filesPreparing
            return false
        }
        if isOverLimit {
            notice = .tooLong
            return false
        }
        guard sendable else { return false }

        let savedDraft = draft
        let savedPastes = pastes
        let savedImages = images
        let savedReplaces = replacingAskId
        let args = ComposerHelpers.buildConverseArgs(
            draft: savedDraft,
            pastes: savedPastes,
            images: savedImages,
            hints: contextHints,
            replaces: savedReplaces
        )

        draft = ""
        pastes = []
        images = []
        selectionStart = 0
        selectionEnd = 0
        replacingAskId = nil
        history.reset()
        notice = nil
        submittedCount += 1

        let sentMs = clock().timeIntervalSince1970 * 1000.0
        let sentRecord = LastSentTurn(
            text: savedDraft,
            pastes: savedPastes,
            images: savedImages,
            askId: askIdGenerator(),
            sentAtMs: sentMs
        )
        lastSent = sentRecord

        guard let transport else { return true }
        isSending = true
        defer { isSending = false }
        do {
            try await transport.sendConverse(text: savedDraft, args: args, replaces: savedReplaces, restore: nil)
            return true
        } catch {
            if draft.isEmpty && pastes.isEmpty && images.isEmpty {
                restoringEdit = true
                draft = savedDraft
                pastes = savedPastes
                images = savedImages
                let utf16Len = savedDraft.utf16.count
                selectionStart = utf16Len
                selectionEnd = utf16Len
                replacingAskId = savedReplaces
                restoringEdit = false
            }
            notice = .notSent
            return false
        }
    }

    @discardableResult
    public func takeBackLastTurn(askId: String) async -> Bool {
        guard let transport else { return false }
        return (try? await transport.takeBack(askId: askId)) ?? false
    }
}
