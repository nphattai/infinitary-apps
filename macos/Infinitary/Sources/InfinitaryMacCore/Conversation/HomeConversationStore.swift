import Foundation
import InfinitaryKit
import InfinitaryUI
import Observation

/// Tab selection in `HomeConversationView`.
public enum HomeConversationTab: String, CaseIterable, Hashable, Sendable {
    case everything
    case cards
}

/// Reading clock for the older round in `LastTurnStripView` (`src/renderer/src/app/lastTurnFade.ts`).
/// Counts down `readingDuration` (15s default) once a second round arrives, pauses when `!readable`,
/// and dissolves over `fadeDuration` (0.7s linear, or instant under `reduceMotion`) while keeping slot height reserved.
@MainActor @Observable
public final class LastTurnFadeClock {
    public enum FadePhase: Equatable, Sendable {
        case shown
        case fading
        case hidden
    }

    public static let defaultReadingDuration: Duration = .seconds(15)
    public static let defaultFadeDuration: Duration = .seconds(0.7)

    public let readingDuration: Duration
    public let fadeDuration: Duration

    public private(set) var key: String?
    public private(set) var phase: FadePhase = .shown
    public private(set) var remaining: Duration
    public private(set) var isRunning = false

    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var startedAt: ContinuousClock.Instant?
    @ObservationIgnored private let nowProvider: @Sendable () -> ContinuousClock.Instant

    public init(
        readingDuration: Duration = LastTurnFadeClock.defaultReadingDuration,
        fadeDuration: Duration = LastTurnFadeClock.defaultFadeDuration,
        nowProvider: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.readingDuration = readingDuration
        self.fadeDuration = fadeDuration
        self.remaining = readingDuration
        self.nowProvider = nowProvider
    }

    deinit {
        timerTask?.cancel()
    }

    /// Key for the older round's reading clock: the newest round's id when 2+ rounds are in the strip.
    public static func fadeKey(for strip: [PhoneConversationRound]) -> String? {
        strip.count > 1 ? strip.first?.id : nil
    }

    public var isHidden: Bool {
        phase == .hidden
    }

    public var opacity: Double {
        phase == .shown ? 1.0 : 0.0
    }

    public func sync(key nextKey: String?, readable: Bool, reduceMotion: Bool = false) {
        if nextKey != key {
            cancelTimer()
            key = nextKey
            phase = .shown
            remaining = readingDuration
            if nextKey != nil && readable {
                arm(reduceMotion: reduceMotion)
            }
            return
        }
        guard key != nil, phase == .shown else { return }
        if readable && !isRunning {
            arm(reduceMotion: reduceMotion)
        } else if !readable && isRunning {
            pause()
        }
    }

    public func reset() {
        cancelTimer()
        key = nil
        phase = .shown
        remaining = readingDuration
    }

    private func arm(reduceMotion: Bool) {
        cancelTimer()
        if remaining <= .zero {
            beginFade(reduceMotion: reduceMotion)
            return
        }
        isRunning = true
        startedAt = nowProvider()
        let wait = remaining
        timerTask = Task { [weak self] in
            do {
                try await Task.sleep(for: wait)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.remaining = .zero
            self.isRunning = false
            self.startedAt = nil
            self.beginFade(reduceMotion: reduceMotion)
        }
    }

    private func pause() {
        guard isRunning else { return }
        if let startedAt {
            let elapsed = nowProvider() - startedAt
            remaining = max(.zero, remaining - elapsed)
        }
        cancelTimer()
    }

    private func beginFade(reduceMotion: Bool) {
        cancelTimer()
        if reduceMotion || fadeDuration <= .zero {
            phase = .hidden
            return
        }
        phase = .fading
        let duration = fadeDuration
        timerTask = Task { [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.phase == .fading else { return }
            self.phase = .hidden
            self.timerTask = nil
        }
    }

    private func cancelTimer() {
        timerTask?.cancel()
        timerTask = nil
        isRunning = false
        startedAt = nil
    }
}

/// Manages Home conversation strip, thread pagination, live First Mate streaming deltas, take-back, and Edit sync.
@MainActor @Observable
public final class HomeConversationStore {
    public static let pageSize = 30

    public let session: ReadOnlySession
    public let fadeClock: LastTurnFadeClock

    public private(set) var rounds: [PhoneConversationRound] = []
    public private(set) var moreAvailable = false
    public private(set) var hasLoadedThread = false
    public private(set) var isPartialHistory = false
    public private(set) var isLoadingThread = false
    public private(set) var isLoadingEarlier = false

    public private(set) var streamingText = ""
    public private(set) var streamingThinking = ""
    public private(set) var activeToolName: String?
    public private(set) var isStreaming = false
    public private(set) var lastTurnError: String?

    public private(set) var isConversationOpen = false
    public var conversationTab: HomeConversationTab = .everything
    public private(set) var landingRoundId: String?
    public var scrollPlaceId: String?

    /// Tracks the askId queued for Edit when `ComposerStore.replacingAskId` cannot be mutated directly.
    public private(set) var pendingReplacingAskId: String?

    @ObservationIgnored private var threadPages: [PhoneConversationRound] = []
    @ObservationIgnored private var threadReadAt: PhoneLastTurn?
    @ObservationIgnored private var pushObservedBusy: Bool?

    public init(
        session: ReadOnlySession,
        fadeClock: LastTurnFadeClock = LastTurnFadeClock()
    ) {
        self.session = session
        self.fadeClock = fadeClock
        self.rounds = session.stripRounds
    }

    /// True while the First Mate is busy either via `session.firstmateBusy` or a `firstmate_state` push.
    public var isFirstmateBusy: Bool {
        session.firstmateBusy || (pushObservedBusy ?? false)
    }

    /// Strip rounds newest-first from `ReadOnlySession`.
    public var stripRounds: [PhoneConversationRound] {
        session.stripRounds
    }

    /// Strip rounds ordered oldest-on-top, newest-on-bottom (`1` round when `cardsVisible`, up to `2` at rest).
    public func displayedStripRounds(cardsVisible: Bool) -> [PhoneConversationRound] {
        let limit = cardsVisible ? 1 : PhoneConversation.roundsAtRest
        let newestFirst = Array(session.stripRounds.prefix(limit))
        return Array(newestFirst.reversed())
    }

    /// Conversation rounds newest-first for `HomeConversationView`.
    public var conversationRounds: [PhoneConversationRound] {
        PhoneConversation.strip(
            turn: session.lastTurn,
            page: hasLoadedThread && !isPartialHistory ? threadPages : nil,
            readAt: threadReadAt,
            count: .max
        )
    }

    /// Handles numbered `inf:event` / conversation pushes from `LocalDoorController` / `ReadOnlySession.onPush`.
    public func handlePush(channel: String, payload: PhoneJSON, replayed: Bool) {
        guard channel == "inf:event" else { return }
        guard let type = payload["type"].text else { return }

        switch type {
        case "firstmate_state":
            let busy = payload["busy"].flag
            pushObservedBusy = busy
            if !busy {
                resetStreaming()
            }
        case "user_turn":
            lastTurnError = nil
            resetStreaming()
            if !replayed, isConversationOpen {
                Task { [weak self] in await self?.loadThread(reset: false) }
            }
        case "firstmate_reply":
            resetStreaming()
            if !replayed, isConversationOpen {
                Task { [weak self] in await self?.loadThread(reset: false) }
            }
        case "turn_failed":
            let firstmateID = CharacterCatalog.shared.firstmateID
            let taskId = payload["taskId"].text
            if taskId == nil || taskId == firstmateID {
                lastTurnError = payload["error"].text ?? PhoneMessages.phoneSessionChangeFailed()
                pushObservedBusy = false
                resetStreaming()
            }
        default:
            break
        }
        rounds = conversationRounds
    }

    /// Handles unnumbered `inf:event` live frames (`assistant_delta`, `thinking_delta`, `tool_start`, `tool_end`)
    /// filtered to First Mate (`CharacterCatalog.shared.firstmateID`) while `isFirstmateBusy`.
    public func handleLive(channel: String, payload: PhoneJSON) {
        guard channel == "inf:event" else { return }
        guard isFirstmateBusy else { return }
        let firstmateID = CharacterCatalog.shared.firstmateID
        guard payload["taskId"].text == firstmateID else { return }

        switch payload["type"].text {
        case "assistant_delta":
            if let chunk = payload["text"].text, !chunk.isEmpty {
                streamingText += chunk
                isStreaming = true
                lastTurnError = nil
            }
        case "thinking_delta":
            if let chunk = payload["text"].text, !chunk.isEmpty {
                streamingThinking += chunk
                isStreaming = true
            }
        case "tool_start":
            if let tool = payload["toolName"].text, !tool.isEmpty {
                activeToolName = tool
                isStreaming = true
            }
        case "tool_end":
            activeToolName = nil
        default:
            break
        }
    }

    public func resetStreaming() {
        streamingText = ""
        streamingThinking = ""
        activeToolName = nil
        isStreaming = false
    }

    public func dismissError() {
        lastTurnError = nil
    }

    /// Refreshes strip & open conversation state from `session`.
    public func refreshStrip() async {
        rounds = conversationRounds
        if isConversationOpen || hasLoadedThread {
            await loadThread(reset: false)
        }
    }

    /// Loads the newest page (`limit: 30`) from `session.readConversation(before:limit:)`, falling back cleanly on refusal.
    public func loadThread(reset: Bool = false) async {
        if reset {
            threadPages = []
            threadReadAt = nil
            moreAvailable = false
            hasLoadedThread = false
            isPartialHistory = false
        }
        guard !isLoadingThread else { return }
        isLoadingThread = true
        defer { isLoadingThread = false }

        let turnSnapshot = session.lastTurn
        do {
            let page = try await session.readConversation(before: nil, limit: Self.pageSize)
            guard PhoneConversation.sentSince(turnSnapshot, session.lastTurn) == 0 else {
                rounds = conversationRounds
                return
            }
            threadReadAt = session.lastTurn
            let hadDeeper = hasLoadedThread && !isPartialHistory && threadPages.count > page.rounds.count
            threadPages = (hasLoadedThread && !isPartialHistory)
                ? PhoneConversation.merged(threadPages, page.rounds)
                : page.rounds
            if !hadDeeper {
                moreAvailable = page.more
            }
            hasLoadedThread = true
            isPartialHistory = false
            rounds = conversationRounds
        } catch PhoneError.refused, PhoneError.invalidReply {
            if !hasLoadedThread || isPartialHistory {
                hasLoadedThread = true
                isPartialHistory = true
                threadPages = []
                moreAvailable = false
                rounds = conversationRounds
            }
        } catch {
            if !hasLoadedThread {
                rounds = conversationRounds
            }
        }
    }

    /// Loads the next older page of conversation rounds before the oldest loaded round.
    public func loadEarlier() async {
        guard hasLoadedThread, !isPartialHistory, moreAvailable, !isLoadingEarlier, let oldest = threadPages.last else {
            return
        }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        guard let page = try? await session.readConversation(before: oldest, limit: Self.pageSize) else { return }
        threadPages = PhoneConversation.merged(threadPages, page.rounds)
        moreAvailable = page.more
        rounds = conversationRounds
    }

    /// Pages backward until `roundId` is present or no earlier pages remain.
    public func reach(roundId: String) async {
        while hasLoadedThread, !isPartialHistory, moreAvailable, !threadPages.contains(where: { $0.id == roundId }) {
            let countBefore = threadPages.count
            await loadEarlier()
            if threadPages.count == countBefore { return }
        }
    }

    public func openConversation(atRoundId: String? = nil) {
        landingRoundId = atRoundId
        isConversationOpen = true
        Task { [weak self] in
            guard let self else { return }
            await self.loadThread(reset: false)
            if let atRoundId {
                await self.reach(roundId: atRoundId)
            }
        }
    }

    public func closeConversation() {
        isConversationOpen = false
    }

    /// Takes back the newest message via `session.takeBack(ask:)` (`[["askId": ask]]` -> `PhoneTakeBackResult`).
    @discardableResult
    public func takeBack(askId: String) async -> Bool {
        guard session.canTakeBack else { return false }
        let previousNotice = session.changeNotice
        await session.takeBack(ask: askId)
        rounds = conversationRounds
        if pendingReplacingAskId == askId {
            pendingReplacingAskId = nil
        }
        if let newest = session.stripRounds.first, newest.askId == askId {
            return newest.takenBack
        }
        if let notice = session.changeNotice, notice != previousNotice {
            return false
        }
        return session.lastTurn?.askId == askId ? (session.lastTurn?.takenBack == true) : (session.changeNotice == nil)
    }

    /// Takes back the newest message and clears matching replacement state on `composerStore`.
    @discardableResult
    public func takeBack(askId: String, composerStore: ComposerStore) async -> Bool {
        let accepted = await takeBack(askId: askId)
        if accepted, composerStore.replacingAskId == askId {
            composerStore.dropReplacing()
        }
        return accepted
    }

    /// Restores a round's words into `composerStore` for editing/replacing.
    public func editRound(_ round: PhoneConversationRound, composerStore: ComposerStore) {
        let next = composerStore.draft.isEmpty ? round.shown : round.shown + "\n" + composerStore.draft
        let utf16Length = next.utf16.count
        composerStore.updateDraft(next, start: utf16Length, end: utf16Length, kind: .step)
        pendingReplacingAskId = round.askId
        composerStore.setReplacingAskId(round.askId)
    }

    /// Effective askId being replaced across `ComposerStore` and `HomeConversationStore`.
    public func effectiveReplacingAskId(composerStore: ComposerStore) -> String? {
        composerStore.replacingAskId ?? pendingReplacingAskId
    }

    /// Drops pending replacement state.
    public func dropReplacing(composerStore: ComposerStore) {
        pendingReplacingAskId = nil
        composerStore.dropReplacing()
    }

    /// Synchronizes replacement/turn metadata when `session.lastTurn` updates.
    public func syncComposerFromLastTurn(_ turn: PhoneLastTurn?, composerStore: ComposerStore) {
        composerStore.syncLastSentMetadata(from: turn)
        if let turn, turn.takenBack == true, turn.askId == pendingReplacingAskId {
            pendingReplacingAskId = nil
        }
        if let turn, turn.takenBack == true, turn.askId == composerStore.replacingAskId {
            composerStore.dropReplacing()
        }
        if composerStore.replacingAskId == nil {
            pendingReplacingAskId = nil
        }
        if composerStore.draft.isEmpty && !composerStore.hasChips {
            pendingReplacingAskId = nil
            if composerStore.replacingAskId != nil {
                composerStore.dropReplacing()
            }
        }
        rounds = conversationRounds
    }
}
