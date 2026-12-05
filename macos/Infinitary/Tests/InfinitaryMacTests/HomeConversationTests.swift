import AppKit
import Foundation
import InfinitaryKit
import InfinitaryUI
import os
import SwiftUI
import Testing
@testable import InfinitaryMacCore

@Suite("F13a Home Conversation & Streaming")
struct HomeConversationTests {
    private func decodeRound(_ json: String) throws -> PhoneConversationRound {
        try JSONDecoder().decode(PhoneConversationRound.self, from: Data(json.utf8))
    }

    @MainActor
    private func startSampleSession() async -> ReadOnlySession {
        let session = ReadOnlySession.sample()
        session.start()
        for _ in 0..<40 {
            if session.contact == "in-reach" { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return session
    }

    @MainActor
    @Test func fadeClockCountsDownPausesResumesAndHonorsReduceMotion() async throws {
        let r1 = try decodeRound("""
        { "id": "r1", "at": 1000, "kind": "message", "you": "first" }
        """)
        let r2 = try decodeRound("""
        { "id": "r2", "at": 2000, "kind": "message", "you": "second" }
        """)

        #expect(LastTurnFadeClock.fadeKey(for: [r1]) == nil)
        #expect(LastTurnFadeClock.fadeKey(for: [r2, r1]) == "r2")

        let clockNow = OSAllocatedUnfairLock<ContinuousClock.Instant>(initialState: ContinuousClock.now)
        let clock = LastTurnFadeClock(
            readingDuration: .seconds(10),
            fadeDuration: .milliseconds(80),
            nowProvider: { clockNow.withLock { $0 } }
        )
        clock.sync(key: "r2", readable: true, reduceMotion: false)
        #expect(clock.phase == .shown)
        #expect(clock.isRunning == true)

        clockNow.withLock { $0 += .milliseconds(9900) }
        clock.sync(key: "r2", readable: false, reduceMotion: false)
        #expect(clock.isRunning == false)
        #expect(clock.phase == .shown)
        #expect(clock.remaining > .zero)
        #expect(clock.remaining == .milliseconds(100))

        let pausedRemaining = clock.remaining
        clockNow.withLock { $0 += .seconds(5) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(clock.phase == .shown)
        #expect(clock.remaining == pausedRemaining)

        clock.sync(key: "r2", readable: true, reduceMotion: false)
        #expect(clock.isRunning == true)
        let fadeDeadline = ContinuousClock.now + .seconds(10)
        while clock.phase != .hidden && ContinuousClock.now < fadeDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(clock.phase == .hidden)
        #expect(clock.opacity == 0)

        // Key change resets countdown from .hidden back to .shown with full readingDuration.
        clock.sync(key: "r3", readable: true, reduceMotion: false)
        #expect(clock.phase == .shown)
        #expect(clock.key == "r3")
        #expect(clock.remaining == .seconds(10))
        #expect(clock.isRunning == true)
        clock.reset()

        // reduceMotion snaps directly to hidden without waiting for fadeDuration.
        let instantClock = LastTurnFadeClock(
            readingDuration: .milliseconds(80),
            fadeDuration: .seconds(60)
        )
        instantClock.sync(key: "r4", readable: true, reduceMotion: true)
        #expect(instantClock.phase == .shown)
        #expect(instantClock.key == "r4")
        let instantDeadline = ContinuousClock.now + .seconds(10)
        while instantClock.phase != .hidden && ContinuousClock.now < instantDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(instantClock.phase == .hidden)
        #expect(instantClock.opacity == 0)
    }

    @MainActor
    @Test func liveStreamingAccumulatesFirstmateEventsAndResetsOnReply() {
        let session = ReadOnlySession.sample()
        let store = HomeConversationStore(session: session)
        let firstmateID = CharacterCatalog.shared.firstmateID

        // Ignored when not busy.
        store.handleLive(
            channel: "inf:event",
            payload: .object([
                "type": .string("assistant_delta"),
                "taskId": .string(firstmateID),
                "text": .string("ignored"),
            ])
        )
        #expect(store.streamingText.isEmpty)

        // Activate busy via firstmate_state push.
        store.handlePush(
            channel: "inf:event",
            payload: .object(["type": .string("firstmate_state"), "busy": .bool(true)]),
            replayed: false
        )
        #expect(store.isFirstmateBusy == true)

        // Crewmate deltas are ignored.
        store.handleLive(
            channel: "inf:event",
            payload: .object([
                "type": .string("assistant_delta"),
                "taskId": .string("crewmate-123"),
                "text": .string("leak"),
            ])
        )
        #expect(store.streamingText.isEmpty)

        // First Mate deltas accumulate cleanly.
        store.handleLive(
            channel: "inf:event",
            payload: .object([
                "type": .string("thinking_delta"),
                "taskId": .string(firstmateID),
                "text": .string("Checking "),
            ])
        )
        store.handleLive(
            channel: "inf:event",
            payload: .object([
                "type": .string("tool_start"),
                "taskId": .string(firstmateID),
                "toolName": .string("read_file"),
            ])
        )
        store.handleLive(
            channel: "inf:event",
            payload: .object([
                "type": .string("assistant_delta"),
                "taskId": .string(firstmateID),
                "text": .string("Hello "),
            ])
        )
        store.handleLive(
            channel: "inf:event",
            payload: .object([
                "type": .string("assistant_delta"),
                "taskId": .string(firstmateID),
                "text": .string("Captain"),
            ])
        )

        #expect(store.streamingThinking == "Checking ")
        #expect(store.activeToolName == "read_file")
        #expect(store.streamingText == "Hello Captain")
        #expect(store.isStreaming == true)

        store.handleLive(
            channel: "inf:event",
            payload: .object([
                "type": .string("tool_end"),
                "taskId": .string(firstmateID),
                "toolName": .string("read_file"),
            ])
        )
        #expect(store.activeToolName == nil)

        // Reset on firstmate_reply and busy == false.
        store.handlePush(
            channel: "inf:event",
            payload: .object(["type": .string("firstmate_reply")]),
            replayed: false
        )
        #expect(store.streamingText.isEmpty)
        #expect(store.streamingThinking.isEmpty)
        #expect(store.isStreaming == false)

        // turn_failed sets error for First Mate only.
        store.handlePush(
            channel: "inf:event",
            payload: .object([
                "type": .string("turn_failed"),
                "taskId": .string("crewmate-123"),
                "error": .string("Crewmate failed"),
            ]),
            replayed: false
        )
        #expect(store.lastTurnError == nil)

        store.handlePush(
            channel: "inf:event",
            payload: .object([
                "type": .string("turn_failed"),
                "taskId": .string(firstmateID),
                "error": .string("Provider timeout"),
            ]),
            replayed: false
        )
        #expect(store.lastTurnError == "Provider timeout")
        #expect(store.isFirstmateBusy == false)
    }

    private func makeTurnRound(
        you: String,
        askId: String?,
        sentAt: Double?,
        takenBack: Bool = false
    ) throws -> PhoneConversationRound {
        var dict: [String: Any] = ["you": you, "takenBack": takenBack]
        if let askId { dict["askId"] = askId }
        if let sentAt { dict["sentAt"] = sentAt }
        let data = try JSONSerialization.data(withJSONObject: dict)
        let turn = try JSONDecoder().decode(PhoneLastTurn.self, from: data)
        return PhoneConversation.strip(turn: turn, page: nil, readAt: nil)[0]
    }

    @Test func takeBackWindowAndWireResultDecodeAccurately() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let recentSentAt = (now.timeIntervalSince1970 * 1000) - 10_000
        let expiredSentAt = (now.timeIntervalSince1970 * 1000) - 65_000

        let recent = try makeTurnRound(you: "Check tests", askId: "ask-1", sentAt: recentSentAt)
        #expect(PhoneTakeBack.revertible(recent, now: now) == "ask-1")
        #expect(PhoneTakeBack.remaining(recent, now: now) != nil)
        #expect(PhoneTakeBack.replaces("ask-1", newest: recent) == "ask-1")

        let expired = try makeTurnRound(you: "Check tests", askId: "ask-1", sentAt: expiredSentAt)
        #expect(PhoneTakeBack.revertible(expired, now: now) == nil)
        #expect(PhoneTakeBack.remaining(expired, now: now) == nil)
        // Once Edit mark is active, replaces outlives the 60s window.
        #expect(PhoneTakeBack.replaces("ask-1", newest: expired) == "ask-1")

        let reverted = try makeTurnRound(you: "Check tests", askId: "ask-1", sentAt: recentSentAt, takenBack: true)
        #expect(PhoneTakeBack.revertible(reverted, now: now) == nil)
        #expect(PhoneTakeBack.replaces("ask-1", newest: reverted) == nil)

        let choiceRound = try decodeRound("""
        {
          "id": "c1",
          "at": 990000000,
          "kind": "choice",
          "label": "Approve",
          "card": { "id": "card-1", "title": "Merge?", "presentation": "decision", "taskKey": "INF-1" }
        }
        """)
        #expect(PhoneTakeBack.revertible(choiceRound, now: now) == nil)

        let withdrawn = try JSONDecoder().decode(PhoneTakeBackResult.self, from: Data(#"{"outcome":"withdrawn"}"#.utf8))
        let already = try JSONDecoder().decode(PhoneTakeBackResult.self, from: Data(#"{"outcome":"refused","reason":"taken-back"}"#.utf8))
        let pastWindow = try JSONDecoder().decode(PhoneTakeBackResult.self, from: Data(#"{"outcome":"refused","reason":"past-window"}"#.utf8))
        #expect(withdrawn.holds == true)
        #expect(already.holds == true)
        #expect(pastWindow.holds == false)
    }

    @MainActor
    @Test func sessionSendFallbackPaginationAndEditSyncAgainstSampleSession() async throws {
        let session = await startSampleSession()
        #expect(session.contact == "in-reach")

        let store = HomeConversationStore(session: session)
        let composer = ComposerStore()

        try await session.change(
            .send(text: "Hello First Mate", before: PhoneTurnMark(session.lastTurn)),
            .converse,
            args: ["Hello First Mate"]
        )
        for _ in 0..<40 {
            if session.lastTurn?.reply != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.lastTurn?.you == "Hello First Mate")
        #expect(session.lastTurn?.reply?.text == PhoneMessages.phoneSampleReply())
        #expect(session.stripRounds.first?.you == "Hello First Mate")

        // Sample home refuses inf:conversation:thread, so loadThread sets partial fallback cleanly.
        await store.loadThread(reset: true)
        #expect(store.hasLoadedThread == true)
        #expect(store.isPartialHistory == true)
        #expect(store.conversationRounds.first?.you == "Hello First Mate")

        // Sample does not advertise take-back-message, so takeBack returns false cleanly without crashing.
        let reverted = await store.takeBack(askId: "ask-nonexistent", composerStore: composer)
        #expect(reverted == false)

        // Edit round puts words in composer and tracks pendingReplacingAskId.
        let round = try makeTurnRound(you: "Draft words", askId: "ask-edit", sentAt: Date().timeIntervalSince1970 * 1000)
        store.editRound(round, composerStore: composer)
        #expect(composer.draft == "Draft words")
        #expect(store.effectiveReplacingAskId(composerStore: composer) == "ask-edit")

        composer.updateDraft("", start: 0, end: 0, kind: .step)
        store.syncComposerFromLastTurn(session.lastTurn, composerStore: composer)
        #expect(store.effectiveReplacingAskId(composerStore: composer) == nil)

        // Even if a paste chip remains, dropReplacing() clears composer.replacingAskId and syncComposerFromLastTurn clears pendingReplacingAskId.
        let pasteRound = try makeTurnRound(you: "With chip", askId: "ask-chip", sentAt: Date().timeIntervalSince1970 * 1000)
        _ = composer.handlePasteText((1...25).map { "line \($0)" }.joined(separator: "\n"))
        store.editRound(pasteRound, composerStore: composer)
        #expect(store.pendingReplacingAskId == "ask-chip")
        composer.dropReplacing()
        store.syncComposerFromLastTurn(session.lastTurn, composerStore: composer)
        #expect(store.pendingReplacingAskId == nil)
        #expect(store.effectiveReplacingAskId(composerStore: composer) == nil)
    }

    @MainActor
    @Test func conversationMergingWaitingAnsweredAndViewsRenderCleanly() async throws {
        let session = await startSampleSession()
        try await session.change(.send(text: "Run check", before: nil), .converse, args: ["Run check"])
        for _ in 0..<40 {
            if session.lastTurn?.reply != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let rOld = try decodeRound("""
        { "id": "r1", "at": 1000, "kind": "message", "you": "Older" }
        """)
        let rNew = try decodeRound("""
        {
          "id": "r2",
          "at": 2000,
          "kind": "choice",
          "label": "Ship it",
          "card": { "id": "card-answered", "title": "Release card", "presentation": "decision", "taskKey": "INF-9" }
        }
        """)
        let merged = PhoneConversation.merged([rOld], [rNew, rOld])
        #expect(merged.map(\.id) == ["r2", "r1"])

        let waiting = PhoneConversation.waiting(session.cards)
        let answered = PhoneConversation.answered(merged, waiting: Set(waiting.map(\.id)))
        #expect(answered.count == 1)
        #expect(answered.first?.card.id == "card-answered")

        let store = HomeConversationStore(session: session)
        let composer = ComposerStore()
        let stripHost = NSHostingView(
            rootView: LastTurnStripView(
                store: store,
                session: session,
                composerStore: composer,
                cardsVisible: false
            )
            .frame(width: 560)
        )
        stripHost.layoutSubtreeIfNeeded()
        #expect(stripHost.fittingSize.height > 0)

        var selectedCard: String?
        let sheetHost = NSHostingView(
            rootView: HomeConversationView(
                store: store,
                session: session,
                onSelectCard: { selectedCard = $0 },
                onDismiss: {}
            )
        )
        sheetHost.layoutSubtreeIfNeeded()
        #expect(sheetHost.fittingSize.width >= 520)
        #expect(sheetHost.fittingSize.height >= 460)
        #expect(selectedCard == nil)
    }
}
