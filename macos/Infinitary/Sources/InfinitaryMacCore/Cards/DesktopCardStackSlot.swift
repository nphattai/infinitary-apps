import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

// MARK: - Desktop Card & Thread Geometry (`cardGeometry.ts` & `threadGeometry.ts`)

public enum DesktopCardWidth: String, Sendable, Equatable {
    case regular
    case wide
    case full
}

public struct DesktopThreadPlacement: Equatable, Sendable {
    public enum Home: String, Sendable, Equatable {
        case beside
        case inPlace = "in-place"
    }

    public let home: Home
    public let folded: Bool
    public let card: CGFloat
    public let thread: CGFloat

    public init(home: Home, folded: Bool, card: CGFloat, thread: CGFloat) {
        self.home = home
        self.folded = folded
        self.card = card
        self.thread = thread
    }
}

public struct DesktopCardPlacement: Equatable, Sendable {
    public let folded: Bool
    public let card: CGFloat

    public init(folded: Bool, card: CGFloat) {
        self.folded = folded
        self.card = card
    }
}

public struct DesktopMaximizedPlacement: Equatable, Sendable {
    public enum Home: String, Sendable, Equatable {
        case none
        case beside
        case inPlace = "in-place"
    }

    public let home: Home
    public let card: CGFloat
    public let thread: CGFloat

    public init(home: Home, card: CGFloat, thread: CGFloat) {
        self.home = home
        self.card = card
        self.thread = thread
    }
}

public enum DesktopCardGeometry {
    public static let cardSizes: [DesktopCardWidth: CGFloat] = [
        .regular: 560,
        .wide: 800,
        .full: 1_040,
    ]
    public static let threadCardMax: CGFloat = 560
    public static let threadStageMargin: CGFloat = 32
    public static let threadMin: CGFloat = 288
    public static let threadMax: CGFloat = 360
    public static let cardMin: CGFloat = 400
    public static let cardDragMin: CGFloat = 480
    public static let wideCardRoom: CGFloat = 720

    public static func cardWidth(stage: CGFloat, cardMax: CGFloat = threadCardMax) -> CGFloat {
        min(cardMax, max(0, stage - threadStageMargin))
    }

    public static func threadColumnWidth(stage: CGFloat) -> CGFloat {
        min(threadMax, max(threadMin, (0.4 * stage).rounded()))
    }

    public static func requestedCardWidth(width: DesktopCardWidth?, dragged: CGFloat? = nil) -> CGFloat {
        if let dragged {
            let full = cardSizes[.full] ?? 1_040
            return min(full, max(cardDragMin, dragged)).rounded()
        }
        return cardSizes[width ?? .wide] ?? 800
    }

    private static func pairIn(stage: CGFloat, cardMax: CGFloat) -> (card: CGFloat, thread: CGFloat, fits: Bool) {
        let thread = threadColumnWidth(stage: stage)
        let card = min(cardMax, stage - threadStageMargin - thread)
        return (card, thread, card >= cardMin)
    }

    public static func threadPlacement(
        windowWidth: CGFloat,
        railsWidth: CGFloat = 0,
        cardMax: CGFloat = threadCardMax
    ) -> DesktopThreadPlacement {
        let stage = windowWidth - railsWidth
        let docked = pairIn(stage: stage, cardMax: cardMax)
        if docked.fits {
            return DesktopThreadPlacement(home: .beside, folded: false, card: docked.card, thread: docked.thread)
        }
        if railsWidth > 0 {
            let whole = pairIn(stage: windowWidth, cardMax: cardMax)
            if whole.fits {
                return DesktopThreadPlacement(home: .beside, folded: true, card: whole.card, thread: whole.thread)
            }
            return DesktopThreadPlacement(
                home: .inPlace,
                folded: true,
                card: cardWidth(stage: windowWidth, cardMax: cardMax),
                thread: 0
            )
        }
        return DesktopThreadPlacement(
            home: .inPlace,
            folded: false,
            card: cardWidth(stage: stage, cardMax: cardMax),
            thread: 0
        )
    }

    public static func cardPlacement(
        windowWidth: CGFloat,
        railsWidth: CGFloat = 0,
        width: DesktopCardWidth? = nil,
        dragged: CGFloat? = nil
    ) -> DesktopCardPlacement {
        let requested = requestedCardWidth(width: width, dragged: dragged)
        let stage = windowWidth - railsWidth
        let room = stage - threadStageMargin
        let isWideOrFull = width == .wide || width == .full || dragged != nil
        if railsWidth > 0,
           (requested <= threadCardMax && room < requested)
            || (width == nil && dragged == nil && room < (cardSizes[.regular] ?? 560))
            || (isWideOrFull && requested > threadCardMax && room < min(requested, wideCardRoom)) {
            return DesktopCardPlacement(folded: true, card: cardWidth(stage: windowWidth, cardMax: requested))
        }
        return DesktopCardPlacement(folded: false, card: cardWidth(stage: stage, cardMax: requested))
    }

    public static func maximizedPlacement(windowWidth: CGFloat, threadOpen: Bool) -> DesktopMaximizedPlacement {
        guard threadOpen else {
            return DesktopMaximizedPlacement(
                home: .none,
                card: cardWidth(stage: windowWidth, cardMax: .infinity),
                thread: 0
            )
        }
        let placed = threadPlacement(windowWidth: windowWidth, railsWidth: 0, cardMax: .infinity)
        return DesktopMaximizedPlacement(
            home: placed.home == .beside ? .beside : .inPlace,
            card: placed.card,
            thread: placed.thread
        )
    }

    public static func shownCardSize(width: CGFloat) -> DesktopCardWidth {
        if width <= (cardSizes[.regular] ?? 560) { return .regular }
        if width <= (cardSizes[.wide] ?? 800) { return .wide }
        return .full
    }

    public static func footerOrder(for actions: [PhoneJSON]) -> [PhoneJSON] {
        let quiet = actions.filter { $0["variant"].text == "ghost" }
        let choices = actions.filter { $0["variant"].text != "ghost" }
        return quiet + choices.filter { !$0["default"].flag } + choices.filter { $0["default"].flag }
    }

    /// Maps shortcut index `1...4` (`⌘1`–`⌘4`) to `footerOrder` counting leftward from the trailing/default edge.
    public static func shortcutAction(for number: Int, in actions: [PhoneJSON]) -> PhoneJSON? {
        guard (1...4).contains(number) else { return nil }
        let ordered = footerOrder(for: actions)
        let reversed = Array(ordered.reversed())
        let idx = number - 1
        return reversed.indices.contains(idx) ? reversed[idx] : nil
    }

    public static func dynamicTypeSize(for zoomDelta: CGFloat) -> DynamicTypeSize {
        let step = Int(zoomDelta.rounded())
        switch step {
        case ...(-3): return .xSmall
        case -2: return .small
        case -1: return .medium
        case 0: return .large
        case 1: return .xLarge
        case 2: return .xxLarge
        default: return .xxxLarge
        }
    }

    public static func zoomScale(for zoomDelta: CGFloat) -> Double {
        let step = Int(zoomDelta.rounded())
        switch step {
        case ...(-4): return 10.0 / 14.0
        case -3: return 11.0 / 14.0
        case -2: return 12.0 / 14.0
        case -1: return 13.0 / 14.0
        case 0: return 1.0
        case 1: return 15.0 / 14.0
        case 2: return 17.0 / 14.0
        case 3: return 19.0 / 14.0
        case 4: return 21.0 / 14.0
        case 5: return 23.0 / 14.0
        default: return 25.0 / 14.0
        }
    }
}

// MARK: - `CardWebHost` Desktop Pool

/// Pool of `CardWebHost(desktopMode: true)` instances keyed by `"\(card.id):\(card.offerID ?? card.body):\(card.isPast)"`.
@MainActor @Observable
public final class DesktopCardHostPool {
    @ObservationIgnored private nonisolated(unsafe) var hosts: [String: CardWebHost] = [:]
    @ObservationIgnored private nonisolated(unsafe) var factsHosts: [String: CardWebHost] = [:]
    public private(set) var revision = 0

    public init() {}

    public static func key(_ card: PhoneCard) -> String {
        "\(card.id):\(card.offerID ?? card.body):\(card.isPast)"
    }

    public func existingHost(for card: PhoneCard) -> CardWebHost? {
        _ = revision
        return hosts[Self.key(card)]
    }

    public func host(
        for card: PhoneCard,
        session: ReadOnlySession,
        fill: PhoneJSON,
        bodyInset: CGSize? = nil
    ) -> CardWebHost {
        _ = revision
        let key = Self.key(card)
        if let existing = hosts[key], existing.failure == nil {
            return existing
        }
        hosts[key]?.close()
        let keys = (session.board?.tasks ?? []).map(\.key)
        let created = CardWebHost(
            card: card,
            session: session,
            fill: fill,
            part: .body,
            keys: keys,
            desktopMode: true,
            bodyInset: bodyInset
        )
        created.kept = true
        if !card.isPast {
            created.onReading = { session.cardDrafts.read(card.id, answers: $0["answers"]) }
            created.detachDraft = session.cardDrafts.attach(card.id) { [weak created] in
                created?.fill($0) ?? false
            }
        }
        hosts[key] = created
        return created
    }

    public func replace(
        _ card: PhoneCard,
        session: ReadOnlySession,
        fill: PhoneJSON,
        bodyInset: CGSize? = nil
    ) -> CardWebHost {
        let key = Self.key(card)
        hosts[key]?.close()
        hosts[key] = nil
        let next = host(for: card, session: session, fill: fill, bodyInset: bodyInset)
        revision &+= 1
        return next
    }

    public func factsHost(for card: PhoneCard, facts: String, session: ReadOnlySession) -> CardWebHost? {
        _ = revision
        let key = Self.key(card)
        if let existing = factsHosts[key], existing.failure == nil {
            return existing
        }
        guard let strip = card.factsStrip(facts) else { return nil }
        factsHosts[key]?.close()
        let created = CardWebHost(
            card: strip,
            session: session,
            fill: .array([]),
            part: .facts,
            desktopMode: true
        )
        created.kept = true
        factsHosts[key] = created
        return created
    }

    public func declare(_ cards: [PhoneCard]) {
        for card in cards {
            hosts[Self.key(card)]?.declare(card)
        }
    }

    public func keep(only cards: [PhoneCard], past: PhoneCard?) {
        var keepKeys = Set(cards.map(Self.key))
        if let past { keepKeys.insert(Self.key(past)) }
        var removed = false
        for (key, host) in hosts where !keepKeys.contains(key) {
            hosts[key] = nil
            host.close()
            removed = true
        }
        for (key, host) in factsHosts where !keepKeys.contains(key) {
            factsHosts[key] = nil
            host.close()
            removed = true
        }
        if removed {
            revision &+= 1
        }
    }

    public var count: Int {
        _ = revision
        return hosts.count
    }

    deinit {
        let allHosts = HostBox(hosts: Array(hosts.values) + Array(factsHosts.values))
        Task { @MainActor in
            for host in allHosts.hosts {
                host.close()
            }
        }
    }

    private struct HostBox: @unchecked Sendable {
        let hosts: [CardWebHost]
    }
}

// MARK: - Shared Desktop Card Stack State Model

@MainActor @Observable
public final class DesktopCardStackModel {
    public var selectedCardID: String?
    public var activePastCard: PhoneCard?
    public var loadingPastCardID: String?
    public var unreadablePastCardID: String?
    public var maximized = false
    public var threadOpenByCard: [String: Bool] = [:]
    public var pointAtByCard: [String: Bool] = [:]
    public var fieldPhotos: [String: [PhonePhoto]] = [:]
    public var fieldFiles: [String: [PastedTextItem]] = [:]
    public private(set) var scrollCardSeq = 0
    public private(set) var scrollCardDelta = 0

    public private(set) var newShown: [String] = []
    public private(set) var newRead: Set<String> = []
    public private(set) var newReturned: Set<String> = []
    @ObservationIgnored private var previousIDs: [String] = []
    @ObservationIgnored private var heldIDs: Set<String> = []

    public init() {}

    public func activeCard(in session: ReadOnlySession) -> PhoneCard? {
        if let activePastCard { return activePastCard }
        let stack = session.stack
        if let selectedCardID, let match = stack.first(where: { $0.id == selectedCardID }) {
            return match
        }
        return stack.first
    }

    public func activeIndex(in stack: [PhoneCard]) -> Int {
        guard !stack.isEmpty else { return 0 }
        if let selectedCardID, let idx = stack.firstIndex(where: { $0.id == selectedCardID }) {
            return idx
        }
        return 0
    }

    public func isThreadOpen(for card: PhoneCard, messages: [PhoneJSON]) -> Bool {
        if let explicit = threadOpenByCard[card.id] {
            return explicit
        }
        return !messages.isEmpty
    }

    public func setThreadOpen(_ open: Bool, for card: PhoneCard) {
        threadOpenByCard[card.id] = open
    }

    public func toggleThread(for card: PhoneCard, messages: [PhoneJSON]) {
        let current = isThreadOpen(for: card, messages: messages)
        threadOpenByCard[card.id] = !current
    }

    public func isPointAtActive(for cardID: String) -> Bool {
        pointAtByCard[cardID] ?? false
    }

    public func setPointAt(_ active: Bool, for cardID: String) {
        pointAtByCard[cardID] = active
    }

    public func togglePointAt(for cardID: String) {
        pointAtByCard[cardID] = !(pointAtByCard[cardID] ?? false)
    }

    public func openPastCard(id: String, session: ReadOnlySession) {
        session.pointAt(id)
        if session.stack.contains(where: { $0.id == id }) {
            selectedCardID = id
            activePastCard = nil
            loadingPastCardID = nil
            unreadablePastCardID = nil
            return
        }
        if let past = session.pastCards.first(where: { $0.id == id }) {
            activePastCard = past
            loadingPastCardID = nil
            unreadablePastCardID = nil
            return
        }
        loadingPastCardID = id
        unreadablePastCardID = nil
        Task { @MainActor [weak self] in
            try? await session.readPast(id)
            guard let self, self.loadingPastCardID == id else { return }
            self.loadingPastCardID = nil
            if let fetched = session.pastCards.first(where: { $0.id == id }) {
                self.activePastCard = fetched
                self.unreadablePastCardID = nil
            } else {
                self.unreadablePastCardID = id
            }
        }
    }

    public func closePastCard() {
        activePastCard = nil
        loadingPastCardID = nil
        unreadablePastCardID = nil
    }

    public func requestScroll(delta: Int) {
        scrollCardDelta = delta
        scrollCardSeq += 1
    }

    public func reconcileStack(session: ReadOnlySession, isTypingInBodyOrReply: Bool) {
        let stack = session.stack
        let ids = stack.map(\.id)

        if !isTypingInBodyOrReply,
           let marked = stack.first(where: {
               !previousIDs.contains($0.id) && !heldIDs.contains($0.id) && $0.value["holdsPlace"].flag
           }) {
            selectedCardID = marked.id
            activePastCard = nil
        } else if selectedCardID == nil || !ids.contains(selectedCardID!) {
            let unread = Set(stack.filter { !session.hasSeen($0) }.map(\.id))
            selectedCardID = PhoneCardDeparture.comesUp(
                after: selectedCardID,
                previous: previousIDs,
                ids: ids,
                unread: unread.contains
            )
        }

        previousIDs = ids
        heldIDs = Set(session.openStack.map(\.id)).subtracting(ids)
        fieldPhotos = fieldPhotos.filter { ids.contains($0.key) || !$0.value.isEmpty }
        fieldFiles = fieldFiles.filter { ids.contains($0.key) || !$0.value.isEmpty }
        if let activePastCard, ids.contains(activePastCard.id) {
            self.activePastCard = nil
        }
    }

    public func page(delta: Int, in stack: [PhoneCard]) {
        guard activePastCard == nil, stack.count > 1 else { return }
        let idx = activeIndex(in: stack)
        let next = PhoneCardRing.index(idx + delta, count: stack.count)
        selectedCardID = stack[next].id
        activePastCard = nil
    }

    public static func newKey(_ card: PhoneCard) -> String {
        card.id + "\u{1F}" + (card.currentUpdateID ?? card.offerID ?? "")
    }

    public func markRead(_ card: PhoneCard) {
        newRead.insert(Self.newKey(card))
    }

    public func freshCards(in session: ReadOnlySession) -> [PhoneCard] {
        let currentID = activeCard(in: session)?.id
        return session.stack.filter { $0.id != currentID && !session.hasSeen($0) }
    }

    public func unshownNewCards(in session: ReadOnlySession) -> [PhoneCard] {
        let fresh = freshCards(in: session)
        let first = fresh.filter { !newShown.contains(Self.newKey($0)) }
        if !first.isEmpty { return first }
        return fresh.filter { !newRead.contains(Self.newKey($0)) && !newReturned.contains(Self.newKey($0)) }
    }

    public func showNextNew(in session: ReadOnlySession) {
        let candidates = unshownNewCards(in: session)
        guard let next = candidates.first else { return }
        let still = Set(session.stack.filter { !session.hasSeen($0) }.map(Self.newKey))
        var passed = newShown.filter { still.contains($0) }
        if passed.contains(Self.newKey(next)) {
            newReturned.insert(Self.newKey(next))
        }
        let current = activeCard(in: session)
        for key in [current.map(Self.newKey), Self.newKey(next)].compactMap({ $0 }) where !passed.contains(key) {
            passed.append(key)
        }
        newShown = passed
        newRead.formIntersection(still)
        newReturned.formIntersection(still)
        selectedCardID = next.id
        activePastCard = nil
    }
}

// MARK: - `DesktopCardStackSlot` (`CardStackSlotProviding`)

/// Desktop M4B Card Stack conforming to `CardStackSlotProviding` (`Slots.swift`),
/// wired with optional `VoiceController`, `FocusRouter`, `onOpenTask`, and `onDraft` hooks.
@MainActor
public struct DesktopCardStackSlot: CardStackSlotProviding {
    public let voiceController: VoiceController?
    public let focusRouter: FocusRouter?
    public let onOpenTask: @MainActor (String) -> Void
    public let onDraft: @MainActor (String) -> Void
    public let model: DesktopCardStackModel
    public let isOverlaySurface: Bool

    public init(
        voiceController: VoiceController? = nil,
        focusRouter: FocusRouter? = nil,
        onOpenTask: @escaping @MainActor (String) -> Void = { _ in },
        onDraft: @escaping @MainActor (String) -> Void = { _ in },
        model: DesktopCardStackModel = DesktopCardStackModel(),
        isOverlaySurface: Bool = false
    ) {
        self.voiceController = voiceController
        self.focusRouter = focusRouter
        self.onOpenTask = onOpenTask
        self.onDraft = onDraft
        self.model = model
        self.isOverlaySurface = isOverlaySurface
    }

    public func makeCardStackView(
        session: ReadOnlySession,
        dispatcher: CommandDispatcher,
        onActiveCardChanged: @escaping @MainActor (PhoneCard?) -> Void
    ) -> some View {
        DesktopCardStackContainerView(
            session: session,
            dispatcher: dispatcher,
            voiceController: voiceController,
            focusRouter: focusRouter,
            model: model,
            isOverlaySurface: isOverlaySurface,
            onOpenTask: onOpenTask,
            onDraft: onDraft,
            onActiveCardChanged: onActiveCardChanged
        )
    }

    static func sendableAnswers(_ answers: [PhoneJSON], homeReadsSkips: Bool) -> [PhoneJSON] {
        guard !homeReadsSkips else { return answers }
        return answers.map { answer in
            guard case .object(var fields) = answer else { return answer }
            fields.removeValue(forKey: "skipped")
            return .object(fields)
        }
    }

    static func performShortcutChoice(
        number: Int,
        card: PhoneCard,
        host: CardWebHost,
        session: ReadOnlySession,
        model: DesktopCardStackModel,
        readingOverride: (value: PhoneJSON, fresh: Bool)? = nil,
        assumeRevealed: Bool = false
    ) async {
        guard !host.changing, session.canChange, host.revealed || assumeRevealed else { return }
        let replyBinding = Binding<String>(
            get: { session.cardDrafts.words[card.id] ?? "" },
            set: { session.cardDrafts.type(card.id, words: $0) }
        )
        let photosBinding = Binding<[PhonePhoto]>(
            get: { model.fieldPhotos[card.id] ?? [] },
            set: { model.fieldPhotos[card.id] = $0 }
        )
        let notesBinding = Binding<[PhoneJSON]>(
            get: { session.cardDrafts.notes[card.id] ?? [] },
            set: { session.cardDrafts.note(card.id, notes: $0) }
        )
        let carry = PhoneChoiceCarry.reading(
            photos: photosBinding.wrappedValue.count,
            notes: notesBinding.wrappedValue.count,
            homeTakes: session.homeTakesChoiceAttachments
        )
        guard !carry.holds else { return }

        if card.actions.isEmpty, number == 1, card.value["noteDone"]["label"].text != nil {
            guard host.beginChange() else { return }
            defer { host.busy = false }
            let words = replyBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let held = PhoneCardHeld(photos: photosBinding.wrappedValue, notes: notesBinding.wrappedValue)
            var args: [PhoneJSON] = [.string(card.id), card.submission()]
            if !words.isEmpty || !held.isEmpty {
                args.append(.object(held.value(answers: words.isEmpty ? [] : [PhoneCardHeld.written(words)])))
            }
            if replyBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) == words {
                replyBinding.wrappedValue = ""
            }
            held.take(from: photosBinding, notesBinding)
            if (try? await session.change(
                .close(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID),
                .noteDone,
                args,
                restore: held.restoring(words: words, replyBinding, photosBinding, notesBinding)
            )) != nil {
                host.chosen = true
            }
            return
        }

        guard let action = DesktopCardGeometry.shortcutAction(for: number, in: card.actions) else { return }
        if PhoneSecretAsk.isKeep(action) || PhoneSecretBring.isBring(action) { return }
        guard host.beginChange() else { return }
        defer { host.busy = false }
        let resolvedSnapshot: (value: PhoneJSON, fresh: Bool)?
        if let readingOverride {
            resolvedSnapshot = readingOverride
        } else {
            resolvedSnapshot = try? await host.submissionReading()
        }
        guard let snapshot = resolvedSnapshot else { return }
        let reading = snapshot.value
        if action["default"].flag && reading["answered"] != reading["of"] {
            let step = await host.question(step: 1, unpicked: true, keyboard: true)
            if case .moved(let top, let height) = step {
                host.showQuestion(top: top, height: height, animated: true)
            }
            return
        }
        let words = replyBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var answers = sendableAnswers(
            reading["answers"].list.filter { $0["name"].text != PhoneCardCopy.anythingElse },
            homeReadsSkips: session.homeReadsSkips
        )
        if !words.isEmpty { answers.append(PhoneCardHeld.written(words)) }
        let held = PhoneCardHeld(photos: photosBinding.wrappedValue, notes: notesBinding.wrappedValue)
        if replyBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) == words {
            replyBinding.wrappedValue = ""
        }
        held.take(from: photosBinding, notesBinding)
        if (try? await session.change(
            .choose(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID),
            .act,
            [.string(card.id), action["id"], .string("chrome"), .object(held.value(answers: answers)),
             card.submission(reading: reading, fresh: snapshot.fresh)],
            restore: held.restoring(words: words, replyBinding, photosBinding, notesBinding)
        )) != nil {
            host.chosen = true
        }
    }
}

private struct DesktopCardStackContainerView: View {
    let session: ReadOnlySession
    let dispatcher: CommandDispatcher
    let voiceController: VoiceController?
    let focusRouter: FocusRouter?
    @Bindable var model: DesktopCardStackModel
    let isOverlaySurface: Bool
    let onOpenTask: @MainActor (String) -> Void
    let onDraft: @MainActor (String) -> Void
    let onActiveCardChanged: @MainActor (PhoneCard?) -> Void

    @State private var hostPool = DesktopCardHostPool()
    @State private var findController = CardFindController()
    @State private var commandToken: UUID?
    @State private var replyFocusRequestSeq = 0
    @State private var bodyFocusRequestSeq = 0

    private var activeCard: PhoneCard? {
        model.activeCard(in: session)
    }

    private var showingPastUnreadable: Bool {
        model.activePastCard == nil && (model.loadingPastCardID != nil || model.unreadablePastCardID != nil)
    }

    var body: some View {
        GeometryReader { proxy in
            let availableWidth = max(DesktopCardGeometry.cardMin + DesktopCardGeometry.threadStageMargin, proxy.size.width)

            VStack(spacing: DesignTokens.space3) {
                if let past = model.activePastCard {
                    let riskInset = past.value["risk"]["declared"] != .null ? RiskRadarGeometry.compute().bodyInset : nil
                    let host = hostPool.host(for: past, session: session, fill: past.value["answers"], bodyInset: riskInset)
                    PastCardView(
                        card: past,
                        session: session,
                        host: host,
                        availableWidth: availableWidth,
                        textZoomDelta: dispatcher.textZoomDelta,
                        maximized: model.maximized,
                        focusRouter: focusRouter,
                        findController: findController,
                        onOpenTask: onOpenTask,
                        onToggleMaximize: {
                            model.maximized.toggle()
                            focusRouter?.isCardMaximized = model.maximized
                        },
                        onClose: { model.closePastCard() }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else if showingPastUnreadable {
                    PastCardUnreadableView(
                        isLoading: model.loadingPastCardID != nil,
                        onClose: { model.closePastCard() }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else if let card = activeCard {
                    let riskInset = card.value["risk"]["declared"] != .null ? RiskRadarGeometry.compute().bodyInset : nil
                    let fill = session.cardDrafts.fill(card.id)
                    let host = hostPool.host(for: card, session: session, fill: fill, bodyInset: riskInset)

                    DesktopCardPaneView(
                        card: card,
                        session: session,
                        host: host,
                        hostPool: hostPool,
                        model: model,
                        availableWidth: availableWidth,
                        textZoomDelta: dispatcher.textZoomDelta,
                        voiceController: voiceController,
                        focusRouter: focusRouter,
                        findController: findController,
                        replyFocusRequestSeq: replyFocusRequestSeq,
                        bodyFocusRequestSeq: bodyFocusRequestSeq,
                        isOverlaySurface: isOverlaySurface,
                        onOpenTask: onOpenTask,
                        onDraft: onDraft,
                        onOpenEntry: { entryID in
                            model.openPastCard(id: entryID, session: session)
                        },
                        onSentChoice: {}
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }

                if !session.stack.isEmpty && model.activePastCard == nil && !showingPastUnreadable {
                    pagerBar
                }
            }
            .padding(.horizontal, DesignTokens.space4)
            .padding(.top, DesignTokens.space2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .accessibilityIdentifier("card-stack-slot")
        .onAppear {
            model.reconcileStack(session: session, isTypingInBodyOrReply: false)
            hostPool.keep(only: session.stack, past: model.activePastCard)
            syncFocusRouter()
            registerCommands()
        }
        .onDisappear {
            if let token = commandToken {
                dispatcher.unregisterCardHandler(token)
                commandToken = nil
            }
            if !isOverlaySurface || !(focusRouter?.activeCardPresent ?? false) {
                focusRouter?.isCardFindOpen = false
                focusRouter?.isCardMaximized = false
                focusRouter?.isCardBodyFocused = false
            }
        }
        .onChange(of: session.stack.map(\.id)) { _, _ in
            let typing = focusRouter?.isCardBodyFocused == true
            model.reconcileStack(session: session, isTypingInBodyOrReply: typing)
            hostPool.keep(only: session.stack, past: model.activePastCard)
            syncFocusRouter()
        }
        .onChange(of: session.stack.map { CardWebHost.liveReads($0, part: .body) }) { _, _ in
            hostPool.declare(session.stack)
        }
        .onChange(of: session.showCardID, initial: true) { _, id in
            guard let id else { return }
            model.openPastCard(id: id, session: session)
            session.showCardID = nil
        }
        .onChange(of: activeCard?.id, initial: true) { _, _ in
            syncFocusRouter()
            if findController.isOpen {
                let host = activeCard.flatMap { hostPool.existingHost(for: $0) }
                findController.close(host: host)
            }
        }
        .onChange(of: findController.isOpen) { _, open in
            if focusRouter == nil || isOverlaySurface == focusRouter?.isOverlayOpen {
                focusRouter?.isCardFindOpen = open
            }
        }
        .onChange(of: model.maximized) { _, maximized in
            if focusRouter == nil || isOverlaySurface == focusRouter?.isOverlayOpen {
                focusRouter?.isCardMaximized = maximized
            }
        }
        .onChange(of: focusRouter?.isOverlayOpen) { _, _ in
            syncFocusRouter()
        }
    }

    private var pagerBar: some View {
        let stack = session.stack
        let index = model.activeIndex(in: stack)
        let canPage = stack.count > 1
        let unshown = model.unshownNewCards(in: session)
        let fresh = model.freshCards(in: session)
        let label = PhoneMessages.phoneCardsPagerPosition(position: "\(index + 1)", total: "\(stack.count)")

        return HStack(spacing: DesignTokens.space2) {
            Button {
                model.page(delta: -1, in: stack)
            } label: {
                Label(PhoneMessages.uiCardStackPrevious(), systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        if stack.prefix(index).contains(where: { !session.hasSeen($0) }) {
                            Circle().fill(PhoneTheme.accent).frame(width: 6, height: 6)
                        }
                    }
            }
            .buttonStyle(.plain)
            .disabled(!canPage)
            .help(PhoneMessages.uiCardStackPrevious())
            .accessibilityIdentifier("card-pager-previous")

            PhoneCardPagerButton(
                items: stack.map { .init(id: $0.id, title: $0.title) },
                label: label
            ) { id in
                model.selectedCardID = id
                model.activePastCard = nil
            }

            Button {
                model.page(delta: 1, in: stack)
            } label: {
                Label(PhoneMessages.uiCardStackNext(), systemImage: "chevron.right")
                    .labelStyle(.iconOnly)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        if stack.dropFirst(index + 1).contains(where: { !session.hasSeen($0) }) {
                            Circle().fill(PhoneTheme.accent).frame(width: 6, height: 6)
                        }
                    }
            }
            .buttonStyle(.plain)
            .disabled(!canPage)
            .help(PhoneMessages.uiCardStackNext())
            .accessibilityIdentifier("card-pager-next")

            if !unshown.isEmpty {
                Button {
                    model.showNextNew(in: session)
                } label: {
                    Text(PhoneMessages.uiCardStackNew(count: fresh.count))
                        .textCase(.uppercase)
                        .font(PhoneFont.micro)
                        .fontWeight(.medium)
                        .tracking(PhoneFont.labelTracking)
                        .foregroundStyle(PhoneTheme.accent)
                        .padding(.horizontal, DesignTokens.space2)
                        .padding(.vertical, 4)
                        .background(PhoneTheme.accentDim, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("card-pager-new")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("card-pager-bar")
    }

    private func syncFocusRouter() {
        guard focusRouter == nil || isOverlaySurface == focusRouter?.isOverlayOpen else {
            return
        }
        let current = activeCard
        onActiveCardChanged(current)
        focusRouter?.setActiveCardPresent(current != nil || showingPastUnreadable)
        focusRouter?.isCardMaximized = model.maximized
        focusRouter?.isCardFindOpen = findController.isOpen
        focusRouter?.scrollActiveCardAction = { [weak model] delta in
            model?.requestScroll(delta: delta)
        }
        focusRouter?.closeCardFindAction = { [weak findController, weak hostPool, weak focusRouter] in
            let host = activeCard.flatMap { hostPool?.existingHost(for: $0) }
            findController?.close(host: host)
            focusRouter?.isCardFindOpen = false
        }
        focusRouter?.restoreMaximizedCardAction = { [weak model, weak focusRouter] in
            model?.maximized = false
            focusRouter?.isCardMaximized = false
        }
        focusRouter?.blurCardBodyAction = { [weak focusRouter] in
            focusRouter?.isCardBodyFocused = false
            NSApp?.keyWindow?.makeFirstResponder(nil)
        }
        focusRouter?.requestCardReplyFocus = {
            if let card = activeCard, !card.isPast {
                replyFocusRequestSeq += 1
            }
        }
        focusRouter?.requestCardBodyFocus = {
            bodyFocusRequestSeq += 1
        }
    }

    private func registerCommands() {
        guard commandToken == nil else { return }
        commandToken = dispatcher.registerCardHandler { command in
            if let focusRouter, isOverlaySurface != focusRouter.isOverlayOpen {
                return
            }
            handleCommand(command)
        }
    }

    private func handleCommand(_ command: KeyboardCommandID) {
        let stack = session.stack
        switch command {
        case .cardsPrevious:
            model.page(delta: -1, in: stack)
        case .cardsNext:
            model.page(delta: 1, in: stack)
        case .cardsNextNew:
            model.showNextNew(in: session)
        case .cardsMinimize:
            if model.activePastCard != nil || showingPastUnreadable {
                model.closePastCard()
            } else if let card = activeCard {
                Task { @MainActor in
                    _ = try? await session.change(
                        .putAside(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID),
                        .minimize,
                        [.string(card.id), .bool(true)]
                    )
                }
            }
        case .cardsMinimizeAll:
            model.closePastCard()
            Task { @MainActor in
                for card in stack {
                    _ = try? await session.change(
                        .putAside(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID),
                        .minimize,
                        [.string(card.id), .bool(true)]
                    )
                }
            }
        case .cardsFind:
            guard activeCard != nil else { return }
            findController.open()
            if focusRouter == nil || isOverlaySurface == focusRouter?.isOverlayOpen {
                focusRouter?.isCardFindOpen = true
            }
            if let card = activeCard {
                let host = hostPool.existingHost(for: card)
                let threadWords = (card.isPast
                    ? card.value["messages"].list
                    : session.threads[card.id]?["messages"].list ?? []).map(PhoneSentLine.words)
                Task { @MainActor in
                    await findController.refresh(
                        title: card.title,
                        host: host,
                        factsText: card.isPast ? nil : host?.facts,
                        threadMessages: threadWords
                    )
                }
            }
        case .cardsFindNext:
            guard let card = activeCard else { return }
            let host = hostPool.existingHost(for: card)
            let threadWords = (card.isPast
                ? card.value["messages"].list
                : session.threads[card.id]?["messages"].list ?? []).map(PhoneSentLine.words)
            Task { @MainActor in
                await findController.step(
                    1,
                    title: card.title,
                    host: host,
                    factsText: card.isPast ? nil : host?.facts,
                    threadMessages: threadWords
                )
            }
        case .cardsFindPrevious:
            guard let card = activeCard else { return }
            let host = hostPool.existingHost(for: card)
            let threadWords = (card.isPast
                ? card.value["messages"].list
                : session.threads[card.id]?["messages"].list ?? []).map(PhoneSentLine.words)
            Task { @MainActor in
                await findController.step(
                    -1,
                    title: card.title,
                    host: host,
                    factsText: card.isPast ? nil : host?.facts,
                    threadMessages: threadWords
                )
            }
        case .cardsThread:
            guard let card = activeCard, !card.isPast else { return }
            let wasReplyFocused = voiceController?.fieldRegistry.focusedField == .cardReply(card.id)
            let msgs = session.threads[card.id]?["messages"].list ?? []
            model.toggleThread(for: card, messages: msgs)
            if wasReplyFocused {
                Task { @MainActor in
                    replyFocusRequestSeq += 1
                }
            }
        case .cardsPointAt:
            guard let card = activeCard, !card.isPast, card.takesReplies, session.cardNotes else { return }
            model.togglePointAt(for: card.id)
        case .cardsNextQuestion:
            guard let card = activeCard, !card.isPast, let host = hostPool.existingHost(for: card) else { return }
            Task { @MainActor in
                let step = await host.question(step: 1, unpicked: false, keyboard: true)
                if case .moved(let top, let height) = step {
                    host.showQuestion(top: top, height: height, animated: true)
                }
            }
        case .cardsPreviousQuestion:
            guard let card = activeCard, !card.isPast, let host = hostPool.existingHost(for: card) else { return }
            Task { @MainActor in
                let step = await host.question(step: -1, unpicked: false, keyboard: true)
                if case .moved(let top, let height) = step {
                    host.showQuestion(top: top, height: height, animated: true)
                }
            }
        case .cardsChoice1, .cardsChoice2, .cardsChoice3, .cardsChoice4:
            let number: Int = switch command {
            case .cardsChoice1: 1
            case .cardsChoice2: 2
            case .cardsChoice3: 3
            default: 4
            }
            guard let card = activeCard, !card.isPast, let host = hostPool.existingHost(for: card) else { return }
            triggerShortcutChoice(number: number, card: card, host: host)
        default:
            break
        }
    }

    private func triggerShortcutChoice(number: Int, card: PhoneCard, host: CardWebHost) {
        Task { @MainActor in
            await DesktopCardStackSlot.performShortcutChoice(
                number: number,
                card: card,
                host: host,
                session: session,
                model: model
            )
        }
    }
}
