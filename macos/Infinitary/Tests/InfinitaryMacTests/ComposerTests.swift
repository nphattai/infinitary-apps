import Foundation
import InfinitaryKit
import Testing
@testable import InfinitaryMacCore

@MainActor
private final class MockComposerTransport: ComposerTransport {
    var sentPayloads: [[Any]] = []
    var shouldFail = false
    var offeredFolders: [String] = []
    var offerFolderResult: FolderOfferOutcome = .already(name: "infinitary-apps")
    var takenBackIds: [String] = []

    func sendConverse(args: [Any]) async throws {
        if shouldFail {
            throw NSError(domain: "MockComposer", code: 500)
        }
        sentPayloads.append(args)
    }

    func takeBack(askId: String) async throws -> Bool {
        takenBackIds.append(askId)
        return true
    }

    func offerFolder(path: String) async throws -> FolderOfferOutcome {
        offeredFolders.append(path)
        return offerFolderResult
    }
}

private final class BlockingFileInspector: FileInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    var result: FileIntakeResult

    init(result: FileIntakeResult) {
        self.result = result
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { cont in
            lock.lock()
            if started {
                lock.unlock()
                cont.resume()
            } else {
                startWaiters.append(cont)
                lock.unlock()
            }
        }
    }

    func resume() {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }

    func inspect(url: URL, allowFolderOffer: Bool) async -> FileIntakeResult {
        await withCheckedContinuation { cont in
            lock.lock()
            started = true
            let waiters = startWaiters
            startWaiters.removeAll()
            continuation = cont
            lock.unlock()
            for w in waiters { w.resume() }
        }
        return result
    }
}

@Suite("F14 Composer")
struct ComposerTests {
    @Test func composeTurnTextAndLimitBands() {
        let draft = "  \n\t\n  hello\n\nworld  \n  "
        #expect(ComposerHelpers.composeTurnText(draft) == "  hello\n\nworld")

        #expect(ComposerHelpers.limitBand(count: 15_999, max: 20_000) == .none)
        #expect(ComposerHelpers.limitBand(count: 16_000, max: 20_000) == .near(count: 16_000, max: 20_000))
        #expect(ComposerHelpers.limitBand(count: 20_001, max: 20_000) == .over(count: 20_001, max: 20_000))
    }

    @Test func enterActionAndFenceDetection() {
        #expect(
            ComposerKeys.enterAction(
                composing: true, recording: false, meta: false, ctrl: false, shift: false, alt: false,
                isRepeat: false, text: "hi", caret: 2
            ) == .ignore
        )
        #expect(
            ComposerKeys.enterAction(
                composing: false, recording: true, meta: true, ctrl: false, shift: false, alt: false,
                isRepeat: false, text: "hi", caret: 2
            ) == .ignore
        )
        #expect(
            ComposerKeys.enterAction(
                composing: false, recording: false, meta: false, ctrl: false, shift: true, alt: false,
                isRepeat: true, text: "hi", caret: 2
            ) == .newline
        )
        #expect(
            ComposerKeys.enterAction(
                composing: false, recording: false, meta: false, ctrl: false, shift: false, alt: false,
                isRepeat: true, text: "hi", caret: 2
            ) == .ignore
        )
        #expect(
            ComposerKeys.enterAction(
                composing: false, recording: false, meta: false, ctrl: false, shift: false, alt: false,
                isRepeat: false, text: "```swift\nlet x = 1", caret: 18
            ) == .newline
        )
        #expect(
            ComposerKeys.enterAction(
                composing: false, recording: false, meta: false, ctrl: false, shift: false, alt: false,
                isRepeat: false, text: "```swift\nlet x = 1\n```", caret: 22
            ) == .send
        )
    }

    @Test func slashCommandAndKillJoinChords() {
        #expect(ComposerKeys.typingSlashCommand("/"))
        #expect(ComposerKeys.typingSlashCommand("  /fe"))
        #expect(ComposerKeys.typingSlashCommand("/feedback"))
        #expect(!ComposerKeys.typingSlashCommand("/other"))

        let killAfter = ComposerKeys.killRange(text: "alpha beta", selection: 5..<5, direction: .lineAfter)
        #expect(killAfter?.newText == "alpha")
        #expect(killAfter?.killedText == " beta")

        let killWord = ComposerKeys.killRange(text: "one two   ", selection: 10..<10, direction: .wordBefore)
        #expect(killWord?.newText == "one ")
        #expect(killWord?.killedText == "two   ")

        #expect(ComposerKeys.joinKill(existing: "one", incoming: " two", direction: .lineAfter) == "one two")
        #expect(ComposerKeys.joinKill(existing: "two", incoming: "one ", direction: .wordBefore) == "one two")
    }

    @Test func composerHistoryCoalescesRunsAndRespects200Cap() {
        let history = ComposerHistory()
        history.record(
            before: ComposerSnapshot(text: "", start: 0, end: 0),
            after: ComposerSnapshot(text: "a", start: 1, end: 1),
            kind: .type
        )
        history.record(
            before: ComposerSnapshot(text: "a", start: 1, end: 1),
            after: ComposerSnapshot(text: "ab", start: 2, end: 2),
            kind: .type
        )
        #expect(history.undoCount == 1)

        let undone = history.undo(current: ComposerSnapshot(text: "ab", start: 2, end: 2))
        #expect(undone?.text == "")
        let redone = history.redo(current: ComposerSnapshot(text: "", start: 0, end: 0))
        #expect(redone?.text == "ab")

        history.reset()
        for i in 0..<250 {
            history.record(
                before: ComposerSnapshot(text: "s\(i)", start: 0, end: 0),
                after: ComposerSnapshot(text: "s\(i + 1)", start: 0, end: 0),
                kind: .step
            )
        }
        #expect(history.undoCount == 200)
    }

    @MainActor
    @Test func longPasteAutoChipsAndRecallRestoresWithReplacingWindow() async {
        let now = Date(timeIntervalSince1970: 1_000)
        let transport = MockComposerTransport()
        let store = ComposerStore(transport: transport, clock: { now })

        let twentyOneLines = (1...21).map { "line \($0)" }.joined(separator: "\n")
        #expect(store.handlePasteText(twentyOneLines))
        #expect(store.pastes.count == 1)
        #expect(store.draft.isEmpty)

        store.updateDraft("check this paste", start: 16, end: 16, kind: .step)
        let sent = await store.submit(askIdGenerator: { "ask-123" })
        #expect(sent == true)
        #expect(store.draft.isEmpty)
        #expect(store.pastes.isEmpty)

        let recalled = store.recallLastSent(now: now.addingTimeInterval(15))
        #expect(recalled == true)
        #expect(store.draft == "check this paste")
        #expect(store.pastes.count == 1)
        #expect(store.replacingAskId == "ask-123")

        store.dropReplacing()
        #expect(store.replacingAskId == nil)

        // Resubmit, recall again, and verify clearing all draft/chips automatically clears replacingAskId
        #expect(await store.submit(askIdGenerator: { "ask-456" }) == true)
        #expect(store.recallLastSent(now: now.addingTimeInterval(15)) == true)
        #expect(store.replacingAskId == "ask-456")
        store.updateDraft("", start: 0, end: 0, kind: .step)
        #expect(store.replacingAskId == "ask-456") // paste chip still present
        if let pasteId = store.pastes.first?.id {
            store.removePaste(id: pasteId)
        }
        #expect(store.replacingAskId == nil)
    }

    @MainActor
    @Test func failedSubmitRestoresDraftWhenStillEmpty() async {
        let transport = MockComposerTransport()
        transport.shouldFail = true
        let store = ComposerStore(transport: transport)
        store.updateDraft("keep my message", start: 15, end: 15, kind: .step)

        let ok = await store.submit()
        #expect(ok == false)
        #expect(store.draft == "keep my message")
        #expect(store.notice == .notSent)
    }

    @Test func utf16EmojiKillRangeAndFenceDetectionAvoidCrash() {
        let emojiFoo = "🥳🥳🥳 foo"
        let killAt6 = ComposerKeys.killRange(text: emojiFoo, selection: 6..<6, direction: .wordBefore)
        #expect(killAt6?.newText == " foo")
        #expect(killAt6?.newCaret == 0)
        #expect(killAt6?.killedText == "🥳🥳🥳")

        let killAt10 = ComposerKeys.killRange(text: emojiFoo, selection: 10..<10, direction: .wordBefore)
        #expect(killAt10?.newText == "🥳🥳🥳 ")
        #expect(killAt10?.newCaret == 7)
        #expect(killAt10?.killedText == "foo")

        #expect(ComposerKeys.killRange(text: emojiFoo, selection: 0..<0, direction: .wordBefore) == nil)

        let lineAfter = ComposerKeys.killRange(text: "🥳\nfoo", selection: 2..<2, direction: .lineAfter)
        #expect(lineAfter?.newText == "🥳foo")
        #expect(lineAfter?.newCaret == 2)

        let fenced = "🥳🥳🥳\n```"
        #expect(ComposerKeys.isInsideOpenFence(text: fenced, caret: 7) == false)
        #expect(ComposerKeys.isInsideOpenFence(text: fenced, caret: 10) == true)

        let crlfOpen = "🥳🥳🥳\r\n```\r\nhello"
        #expect(ComposerKeys.isInsideOpenFence(text: crlfOpen, caret: 6) == false)
        #expect(ComposerKeys.isInsideOpenFence(text: crlfOpen, caret: 18) == true)

        let crlfClosed = "🥳🥳🥳\r\n```\r\nhello\r\n```"
        #expect(ComposerKeys.isInsideOpenFence(text: crlfClosed, caret: 23) == false)

        let bareCrOpen = "🥳🥳🥳\r```\rhello"
        #expect(ComposerKeys.isInsideOpenFence(text: bareCrOpen, caret: 16) == true)
        #expect(ComposerKeys.isInsideOpenFence(text: "\(bareCrOpen)\r```", caret: 20) == false)

        let killCrlfBefore = ComposerKeys.killRange(text: "abc\r\n", selection: 5..<5, direction: .lineBefore)
        #expect(killCrlfBefore?.newText == "abc")
        #expect(killCrlfBefore?.newCaret == 3)
        #expect(killCrlfBefore?.killedText == "\r\n")

        let killCrlfAfter = ComposerKeys.killRange(text: "abc\r\ndef", selection: 3..<3, direction: .lineAfter)
        #expect(killCrlfAfter?.newText == "abcdef")
        #expect(killCrlfAfter?.newCaret == 3)
        #expect(killCrlfAfter?.killedText == "\r\n")
    }

    @MainActor
    @Test func recallAndFailedSubmitUseUtf16SelectionOffsets() async {
        let transport = MockComposerTransport()
        transport.shouldFail = true
        let store = ComposerStore(transport: transport)
        let emojiText = "🥳🥳🥳 hi" // 9 UTF-16 units vs 6 Characters
        store.updateDraft(emojiText, start: (emojiText as NSString).length, end: (emojiText as NSString).length, kind: .step)

        #expect(await store.submit() == false)
        #expect(store.selectionStart == 9)
        #expect(store.selectionEnd == 9)

        transport.shouldFail = false
        #expect(await store.submit(askIdGenerator: { "ask-emoji" }) == true)
        #expect(store.recallLastSent() == true)
        #expect(store.selectionStart == 9)
        #expect(store.selectionEnd == 9)
    }

    @Test func localDoorTransportParsesTakeBackAndFolderOfferSchemas() throws {
        let withdrawn = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"withdrawn"}"#.utf8))
        let stopping = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"stopping"}"#.utf8))
        let undoing = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"undoing"}"#.utf8))
        let refused = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"refused","reason":"past-window"}"#.utf8))

        #expect(LocalDoorComposerTransport.isTakeBackAccepted(withdrawn) == true)
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(stopping) == true)
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(undoing) == true)
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(refused) == false)

        let cardOffer = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"kind":"card","cardId":"card-42"}"#.utf8))
        let alreadyOffer = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"kind":"already","name":"repo"}"#.utf8))
        #expect(LocalDoorComposerTransport.parseFolderOffer(cardOffer) == .card(cardId: "card-42"))
        #expect(LocalDoorComposerTransport.parseFolderOffer(alreadyOffer) == .already(name: "repo"))
    }

    @MainActor
    @Test func folderOfferNoticeAndCancelPendingFileDiscardInFlightResult() async {
        let transport = MockComposerTransport()
        let inspector = BlockingFileInspector(result: .pastedText(PastedTextItem(text: "should not attach", name: "slow.txt")))
        let store = ComposerStore(fileInspector: inspector, transport: transport)

        let ingestTask = Task {
            await store.ingestFiles([URL(fileURLWithPath: "/tmp/slow.txt")], allowFolderOffer: false)
        }
        await inspector.waitUntilStarted()
        #expect(store.pendingFiles.count == 1)
        let pendingId = store.pendingFiles[0].id
        store.cancelPendingFile(id: pendingId)
        #expect(store.pendingFiles.isEmpty)

        inspector.resume()
        await ingestTask.value
        #expect(store.pastes.isEmpty)
        #expect(store.images.isEmpty)
        #expect(store.draft.isEmpty)

        // Verify FolderOffer card vs already notice semantics
        let folderInspector = StubFileInspector(result: .folder("/tmp/my-repo"))
        let folderStore = ComposerStore(fileInspector: folderInspector, transport: transport)
        transport.offerFolderResult = .card(cardId: "setup-1")
        await folderStore.ingestFiles([URL(fileURLWithPath: "/tmp/my-repo")], allowFolderOffer: true)
        #expect(folderStore.notice == nil)

        transport.offerFolderResult = .already(name: "my-repo")
        await folderStore.ingestFiles([URL(fileURLWithPath: "/tmp/my-repo")], allowFolderOffer: true)
        #expect(folderStore.notice == .folderProject)

        transport.offerFolderResult = .refused
        await folderStore.ingestFiles([URL(fileURLWithPath: "/tmp/my-repo")], allowFolderOffer: true)
        #expect(folderStore.notice == .folderNotProject)
    }

    @Test func buildConverseArgsTruncatesFileNameTo120Chars() throws {
        let longName = String(repeating: "a", count: 145) + ".txt"
        let paste = PastedTextItem(text: "file body", name: longName)
        let args = ComposerHelpers.buildConverseArgs(
            draft: "Check attached file",
            pastes: [paste],
            images: [],
            hints: ConverseContextHints(),
            replaces: nil
        )
        let payload = try #require(args.first as? [String: Any])
        let files = try #require(payload["files"] as? [[String: Any]])
        let serializedName = try #require(files.first?["name"] as? String)
        #expect(serializedName.count == 120)
        #expect(serializedName == String(longName.prefix(120)))
    }

    @Test func truncateUTF16AndBuildConverseArgsCapNfdAndZwjFilenames() throws {
        let nfdName = String(repeating: "e\u{0301}", count: 100) + ".txt"
        let zwjName = String(repeating: "👨‍👩‍👧‍👦", count: 20) + ".txt"
        let singleHugeCluster = "e" + String(repeating: "\u{0301}", count: 300)

        let truncNfd = ComposerConstants.truncateUTF16(nfdName, maxUnits: 120)
        #expect(truncNfd.utf16.count == 120)
        #expect(truncNfd.unicodeScalars.count == 120)

        let truncZwj = ComposerConstants.truncateUTF16(zwjName, maxUnits: 120)
        #expect(truncZwj.utf16.count <= 120)
        #expect(truncZwj.unicodeScalars.count <= 120)
        #expect(truncZwj.count == 10) // 10 * 11 UTF-16 units = 110 <= 120

        let truncHuge = ComposerConstants.truncateUTF16(singleHugeCluster, maxUnits: 120)
        #expect(truncHuge.utf16.count == 120)
        #expect(truncHuge.unicodeScalars.count == 120)

        let args = ComposerHelpers.buildConverseArgs(
            draft: "Check NFD and ZWJ files",
            pastes: [
                PastedTextItem(text: "nfd body", name: nfdName),
                PastedTextItem(text: "zwj body", name: zwjName),
            ],
            images: [
                ImageAttachmentItem(mimeType: "image/png", data: Data([0x89, 0x50]), name: nfdName),
            ],
            hints: ConverseContextHints(),
            replaces: nil
        )
        let payload = try #require(args.first as? [String: Any])
        let files = try #require(payload["files"] as? [[String: Any]])
        let file0 = try #require(files[0]["name"] as? String)
        let file1 = try #require(files[1]["name"] as? String)
        #expect(file0.utf16.count == 120)
        #expect(file0.unicodeScalars.count == 120)
        #expect(file1.utf16.count <= 120)
        #expect(file1.unicodeScalars.count <= 120)

        let images = try #require(payload["images"] as? [[String: Any]])
        let image0 = try #require(images[0]["name"] as? String)
        #expect(image0.utf16.count == 120)
        #expect(image0.unicodeScalars.count == 120)
    }
}

private struct StubFileInspector: FileInspecting {
    let result: FileIntakeResult
    func inspect(url: URL, allowFolderOffer: Bool) async -> FileIntakeResult { result }
}
