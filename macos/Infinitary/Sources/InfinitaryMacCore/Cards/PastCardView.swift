import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Pure formatting helpers for read-only Past Cards (`PastCard.tsx`).
public enum PastCardFormatter {
    public static func timeString(_ timestampMs: Double) -> String {
        let date = Date(timeIntervalSince1970: timestampMs / 1000)
        return PhoneFormats.dateTime(date)
    }

    public static func stripLine(for card: PhoneCard) -> String {
        let ending = card.endingForWords
        let words = PhonePastEnding.words(ending)
        let time = ending["at"].numeric.map(timeString)
        return [card.taskID.flatMap { _ in card.meta }, words, time]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " · ")
    }

    public static func stripLine(for card: PhoneCard, taskKey: String?) -> String {
        let ending = card.endingForWords
        let words = PhonePastEnding.words(ending)
        let time = ending["at"].numeric.map(timeString)
        return [taskKey, words, time]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " · ")
    }

    public static func chosenActionID(for card: PhoneCard) -> PhoneJSON? {
        guard card.isPast, card.value["ending"]["how"].text != "closed" else { return nil }
        return card.value["ending"]["actionId"]
    }

    public static func footerOrder(for actions: [PhoneJSON]) -> [PhoneJSON] {
        let quiet = actions.filter { $0["variant"].text == "ghost" }
        let choices = actions.filter { $0["variant"].text != "ghost" }
        return quiet + choices.filter { !$0["default"].flag } + choices.filter { $0["default"].flag }
    }
}

/// Read-only desktop Past Card view (`PastCard.tsx`):
/// - `PAST` accent strip + `taskKey · endingWords · time`
/// - `RiskChartView` when present (updating `CardWebHost.updateInset(...)`)
/// - `CardWebHost(..., fill: past.answers, desktopMode: true)` (`readOnly: true` enforced by `CardWebHost` when `card.isPast`)
/// - `PhoneAfterMerge`, `PhonePastCarried`, inert disabled actions with chosen `✓` highlight
/// - Read-only `DesktopCardThreadView` beside it (or segmented `in-place` toggle when narrow), with no reply row and no collapse button.
public struct PastCardView: View {
    public let card: PhoneCard
    public let session: ReadOnlySession
    public let host: CardWebHost
    public let availableWidth: CGFloat
    public let textZoomDelta: CGFloat
    public let maximized: Bool
    public let focusRouter: FocusRouter?
    public let dispatcher: CommandDispatcher?
    public let onOpenTask: @MainActor (String) -> Void
    public let onToggleMaximize: @MainActor () -> Void
    public let onClose: @MainActor () -> Void

    private let externalFindController: CardFindController?
    @State private var ownedFindController = CardFindController()
    @State private var commandToken: UUID?
    @State private var inPlaceTab: DesktopCardThreadTab = .card
    @State private var scrollDismissToken = 0
    @State private var picturePresentation: PhoneJSON?
    @State private var askedOpen = false
    @Environment(\.openURL) private var openURL

    private var activeFindController: CardFindController {
        externalFindController ?? ownedFindController
    }

    public init(
        card: PhoneCard,
        session: ReadOnlySession,
        host: CardWebHost,
        availableWidth: CGFloat,
        textZoomDelta: CGFloat = 0,
        maximized: Bool = false,
        focusRouter: FocusRouter? = nil,
        findController: CardFindController? = nil,
        dispatcher: CommandDispatcher? = nil,
        onOpenTask: @escaping @MainActor (String) -> Void = { _ in },
        onToggleMaximize: @escaping @MainActor () -> Void = {},
        onClose: @escaping @MainActor () -> Void
    ) {
        self.card = card
        self.session = session
        self.host = host
        self.availableWidth = availableWidth
        self.textZoomDelta = textZoomDelta
        self.maximized = maximized
        self.focusRouter = focusRouter
        self.externalFindController = findController
        self.dispatcher = dispatcher
        self.onOpenTask = onOpenTask
        self.onToggleMaximize = onToggleMaximize
        self.onClose = onClose
    }

    private var messages: [PhoneJSON] {
        card.value["messages"].list
    }

    private var hasMessages: Bool {
        !messages.isEmpty
    }

    private var taskKey: String? {
        guard !card.isFirstmateOwn, let id = card.taskID ?? card.reviewTaskId else { return nil }
        return session.board?.tasks.first(where: { $0.id == id })?.key
    }

    private var hasRisk: Bool {
        card.value["risk"]["declared"] != .null
    }

    private var stripText: String {
        PastCardFormatter.stripLine(for: card, taskKey: taskKey)
    }

    private var sentWords: String? {
        let words = card.value["answers"].list.first { $0["name"].text == PhoneCardCopy.anythingElse }?["written"].text
        return words?.isEmpty == false ? words : nil
    }

    private var cardWidthKind: DesktopCardWidth {
        DesktopCardWidth(rawValue: card.value["width"].text ?? "") ?? .wide
    }

    private var placement: DesktopThreadPlacement {
        let requested = DesktopCardGeometry.requestedCardWidth(width: cardWidthKind)
        if !hasMessages {
            let width = maximized
                ? DesktopCardGeometry.cardWidth(stage: availableWidth, cardMax: .infinity)
                : DesktopCardGeometry.cardWidth(stage: availableWidth, cardMax: requested)
            return DesktopThreadPlacement(home: .inPlace, folded: false, card: width, thread: 0)
        }
        if maximized {
            let maxPlacement = DesktopCardGeometry.maximizedPlacement(windowWidth: availableWidth, threadOpen: true)
            return DesktopThreadPlacement(
                home: maxPlacement.home == .beside ? .beside : .inPlace,
                folded: false,
                card: maxPlacement.card,
                thread: maxPlacement.thread
            )
        }
        return DesktopCardGeometry.threadPlacement(windowWidth: availableWidth, railsWidth: 0, cardMax: requested)
    }

    public var body: some View {
        let currentPlacement = placement
        let totalWidth = currentPlacement.home == .beside
            ? currentPlacement.card + currentPlacement.thread
            : currentPlacement.card
        let shape = RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)

        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                headStrip(placement: currentPlacement)

                if currentPlacement.home == .inPlace && inPlaceTab == .thread && hasMessages {
                    DesktopCardThreadView(
                        card: card,
                        session: session,
                        messages: messages,
                        working: false,
                        isPast: true,
                        placement: .inPlace,
                        takesReply: false,
                        takesNotes: false,
                        isSecretAsk: false,
                        reply: .constant(""),
                        notes: .constant([]),
                        photos: .constant([]),
                        files: .constant([]),
                        pointAt: .constant(false),
                        noteFailures: [:],
                        canSendReply: false,
                        changing: false,
                        hostDrawn: host.drawn,
                        problem: nil,
                        voiceController: nil,
                        focusRouter: focusRouter,
                        replyFocusRequestSeq: 0,
                        onCollapse: {},
                        onRevealNote: nil,
                        onEditNote: { _ in },
                        onRemoveNote: { _ in },
                        onSendReply: {}
                    ) { EmptyView() }
                } else {
                    cardColumnBody
                }
            }
            .frame(width: currentPlacement.card)

            if currentPlacement.home == .beside && hasMessages {
                DesktopCardThreadView(
                    card: card,
                    session: session,
                    messages: messages,
                    working: false,
                    isPast: true,
                    placement: .beside,
                    takesReply: false,
                    takesNotes: false,
                    isSecretAsk: false,
                    reply: .constant(""),
                    notes: .constant([]),
                    photos: .constant([]),
                    files: .constant([]),
                    pointAt: .constant(false),
                    noteFailures: [:],
                    canSendReply: false,
                    changing: false,
                    hostDrawn: host.drawn,
                    problem: nil,
                    voiceController: nil,
                    focusRouter: focusRouter,
                    replyFocusRequestSeq: 0,
                    onCollapse: {},
                    onRevealNote: nil,
                    onEditNote: { _ in },
                    onRemoveNote: { _ in },
                    onSendReply: {}
                ) { EmptyView() }
                .frame(width: currentPlacement.thread)
            }
        }
        .frame(width: max(DesktopCardGeometry.cardMin, totalWidth), alignment: .topLeading)
        .clipShape(shape)
        .phoneCardSurface()
        .onAppear {
            wireHostCallbacks()
            if externalFindController == nil {
                let owned = ownedFindController
                let hostRef = host
                let router = focusRouter
                let cardTitle = card.title
                let threadWords = messages.map(PhoneSentLine.words)
                router?.setActiveCardPresent(true)
                router?.isCardFindOpen = owned.isOpen
                router?.closeCardFindAction = { [weak owned, weak hostRef, weak router] in
                    owned?.close(host: hostRef)
                    router?.isCardFindOpen = false
                }
                if let dispatcher, commandToken == nil {
                    commandToken = dispatcher.registerCardHandler { command in
                        switch command {
                        case .cardsFind:
                            owned.open()
                            router?.isCardFindOpen = true
                            Task { @MainActor in
                                await owned.refresh(
                                    title: cardTitle,
                                    host: hostRef,
                                    factsText: nil,
                                    threadMessages: threadWords
                                )
                            }
                        case .cardsFindNext:
                            Task { @MainActor in
                                await owned.step(
                                    1,
                                    title: cardTitle,
                                    host: hostRef,
                                    factsText: nil,
                                    threadMessages: threadWords
                                )
                            }
                        case .cardsFindPrevious:
                            Task { @MainActor in
                                await owned.step(
                                    -1,
                                    title: cardTitle,
                                    host: hostRef,
                                    factsText: nil,
                                    threadMessages: threadWords
                                )
                            }
                        case .cardsMinimize:
                            onClose()
                        default:
                            break
                        }
                    }
                }
            }
        }
        .onDisappear {
            if let token = commandToken {
                dispatcher?.unregisterCardHandler(token)
                commandToken = nil
            }
            if externalFindController == nil {
                focusRouter?.isCardFindOpen = false
                focusRouter?.closeCardFindAction = nil
                focusRouter?.setActiveCardPresent(false)
            }
        }
        .onChange(of: activeFindController.isOpen) { _, open in
            if externalFindController == nil {
                focusRouter?.isCardFindOpen = open
            }
        }
        .onChange(of: activeFindController.query) { _, _ in
            refreshFind()
        }
        .sheet(isPresented: Binding(
            get: { picturePresentation != nil },
            set: { if !$0 { picturePresentation = nil } }
        )) {
            if let presentation = picturePresentation {
                DesktopPictureViewer(
                    presentation: presentation,
                    session: session,
                    cardID: card.id,
                    takesNotes: false,
                    focusRouter: focusRouter,
                    onDismiss: { picturePresentation = nil }
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("past-card-\(card.id)")
    }

    private func headStrip(placement: DesktopThreadPlacement) -> some View {
        HStack(spacing: DesignTokens.space2) {
            Text(PhoneMessages.cardPastMark().uppercased())
                .font(PhoneFont.micro)
                .tracking(PhoneFont.labelTracking)
                .foregroundStyle(PhoneTheme.accent)
                .fixedSize()
                .accessibilityIdentifier("past-card-mark")

            if activeFindController.isOpen {
                CardFindBar(
                    controller: activeFindController,
                    onStep: { delta in
                        Task { @MainActor in
                            await activeFindController.step(
                                delta,
                                title: card.title,
                                host: host,
                                factsText: nil,
                                threadMessages: messages.map(PhoneSentLine.words)
                            )
                        }
                    },
                    onClose: {
                        activeFindController.close(host: host)
                    }
                )
            } else {
                Text(stripText)
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("past-card-ending")
            }

            if placement.home == .inPlace && hasMessages {
                DesktopInPlaceThreadToggle(tab: $inPlaceTab, messageCount: messages.count)
            }

            Button {
                if activeFindController.isOpen {
                    activeFindController.close(host: host)
                } else {
                    activeFindController.open()
                    refreshFind()
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(activeFindController.isOpen ? PhoneTheme.accent : PhoneTheme.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(PhoneMessages.uiCardFind())
            .accessibilityLabel(PhoneMessages.uiCardFind())
            .accessibilityIdentifier("past-card-find-toggle")

            Button(action: onToggleMaximize) {
                Image(systemName: maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PhoneTheme.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(maximized ? PhoneMessages.uiCardRestore() : PhoneMessages.uiCardMaximize())
            .accessibilityLabel(maximized ? PhoneMessages.uiCardRestore() : PhoneMessages.uiCardMaximize())
            .accessibilityIdentifier("past-card-size")

            Button(action: onClose) {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PhoneTheme.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(PhoneCardCopy.panelLeave)
            .accessibilityLabel(PhoneCardCopy.panelLeave)
            .accessibilityIdentifier("past-card-close")
        }
        .padding(.leading, DesignTokens.space4)
        .padding(.trailing, DesignTokens.space2)
        .padding(.top, DesignTokens.space3)
    }

    private var cardColumnBody: some View {
        let riskGeometry = RiskRadarGeometry.compute()
        let merges = card.value["risk"] != .null || card.actions.contains { action in
            let kind = action["effect"]["kind"].text
            return kind == "merge" || kind == "request_merge"
                || (kind == "settle" && action["effect"]["mode"].text == "merge")
        }
        let afterMerge = PhoneAfterMerge(
            actions: card.captainSteps(merges: merges),
            steps: card.value["afterMerge"].list,
            merges: merges
        )

        return VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.space3) {
                        Color.clear.frame(height: 0).id("past-card-top")

                        ZStack(alignment: .topTrailing) {
                            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                                Text(card.title)
                                    .font(.custom("SpaceGrotesk-Light", size: 20, relativeTo: .title3).weight(.medium))
                                    .foregroundStyle(PhoneTheme.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.trailing, hasRisk ? riskGeometry.width + DesignTokens.space4 : 0)
                                    .accessibilityIdentifier("past-card-title")

                                if let asked = card.asked {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(asked.label())
                                            .font(PhoneFont.micro)
                                            .foregroundStyle(PhoneTheme.muted)
                                        if asked.inBubble {
                                            PhoneQuestionBubble(text: asked.shown, open: $askedOpen, identifier: "past-card-asked")
                                        } else if !asked.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            Text(asked.text)
                                                .font(PhoneFont.caption)
                                                .foregroundStyle(PhoneTheme.secondary)
                                        }
                                    }
                                }
                            }

                            if hasRisk {
                                RiskChartView(
                                    declared: card.value["risk"]["declared"],
                                    scrollDismissToken: scrollDismissToken,
                                    onDotFocused: {
                                        scroller.scrollTo("past-card-top", anchor: .top)
                                    },
                                    onSizeChange: { measured in
                                        host.updateInset(RiskRadarGeometry.bodyInset(for: measured))
                                    }
                                )
                            }
                        }

                        if !merges {
                            afterMerge
                        }

                        CardWebView(host: host)
                            .frame(height: host.height)
                            .environment(\.dynamicTypeSize, DesktopCardGeometry.dynamicTypeSize(for: textZoomDelta))
                            .id(ObjectIdentifier(host))

                        if merges {
                            afterMerge
                        }

                        if card.value["attachment"] != .null {
                            PhoneBrowserStrip(attachment: card.value["attachment"], session: session) {}
                        }
                    }
                    .padding(.horizontal, DesignTokens.space4)
                    .padding(.top, DesignTokens.space2)
                    .padding(.bottom, DesignTokens.space4)
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting {
                        scrollDismissToken += 1
                    }
                }
            }

            if sentWords != nil || card.value["carried"] != .null || !card.actions.isEmpty {
                pastFooter
            }
        }
    }

    private var pastFooter: some View {
        let chosenID = PastCardFormatter.chosenActionID(for: card)
        let ordered = PastCardFormatter.footerOrder(for: card.actions)

        return VStack(alignment: .leading, spacing: DesignTokens.space2) {
            if sentWords != nil || card.value["carried"] != .null {
                PhonePastCarried(words: sentWords, carried: card.value["carried"])
            }

            if !ordered.isEmpty {
                PhoneChoiceRow {
                    ForEach(Array(ordered.enumerated()), id: \.offset) { _, action in
                        let isChosen = chosenID != nil && chosenID == action["id"]
                        let label = card.label(of: action) ?? PhoneMessages.phoneCardsChooseFallback()
                        Button(isChosen ? "✓ \(label)" : label) {}
                            .buttonStyle(PhoneChoiceStyle(.secondary, chosen: isChosen))
                            .disabled(true)
                            .accessibilityValue(isChosen ? PhoneMessages.phoneCardsChosen() : "")
                            .accessibilityIdentifier("past-action-\(action["id"].text ?? "")")
                    }
                }
            }
        }
        .padding(.horizontal, DesignTokens.space4)
        .padding(.vertical, DesignTokens.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle().fill(PhoneTheme.line).frame(height: 1)
        }
    }

    private func wireHostCallbacks() {
        host.onLink = { url in openURL(url) }
        host.onImage = { payload in picturePresentation = payload }
        host.onEscape = {
            if activeFindController.isOpen {
                activeFindController.close(host: host)
            }
        }
        host.onTask = onOpenTask
    }

    private func refreshFind() {
        Task { @MainActor in
            await activeFindController.refresh(
                title: card.title,
                host: host,
                factsText: nil,
                threadMessages: messages.map(PhoneSentLine.words)
            )
        }
    }
}

/// Fallback view when a Past Card is loading or unreadable (`PastCardUnreadable`).
public struct PastCardUnreadableView: View {
    public let isLoading: Bool
    public let onClose: @MainActor () -> Void

    public init(isLoading: Bool, onClose: @escaping @MainActor () -> Void) {
        self.isLoading = isLoading
        self.onClose = onClose
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: DesignTokens.space3) {
            HStack {
                Text(PhoneMessages.cardPastMeta())
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.muted)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PhoneTheme.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(PhoneCardCopy.panelLeave)
                .accessibilityLabel(PhoneCardCopy.panelLeave)
                .accessibilityIdentifier("past-card-unreadable-close")
            }

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 64)
            } else {
                Text(PhoneMessages.cardPastUnreadable())
                    .font(DesignTokens.headline)
                    .foregroundStyle(PhoneTheme.text)
                    .accessibilityIdentifier("past-card-unreadable-title")
            }
        }
        .padding(DesignTokens.space4)
        .frame(width: DesktopCardGeometry.threadCardMax, alignment: .leading)
        .clipShape(shape)
        .phoneCardSurface()
    }
}
