import AppKit
import CoreText
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Compact 1-or-2 round strip mounted above `ComposerView` (`LastTurn.tsx` / `MessageComposer.swift`).
@MainActor
public struct LastTurnStripView: View {
    public let store: HomeConversationStore
    public let session: ReadOnlySession
    public let composerStore: ComposerStore
    public let cardsVisible: Bool
    public let isWindowFocused: Bool
    public let onOpenConversation: (@MainActor (String?) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var now = Date()

    public init(
        store: HomeConversationStore,
        session: ReadOnlySession,
        composerStore: ComposerStore,
        cardsVisible: Bool,
        isWindowFocused: Bool = true,
        onOpenConversation: (@MainActor (String?) -> Void)? = nil
    ) {
        self.store = store
        self.session = session
        self.composerStore = composerStore
        self.cardsVisible = cardsVisible
        self.isWindowFocused = isWindowFocused
        self.onOpenConversation = onOpenConversation
    }

    private var allStripRounds: [PhoneConversationRound] {
        store.stripRounds
    }

    private var displayedRounds: [PhoneConversationRound] {
        store.displayedStripRounds(cardsVisible: cardsVisible)
    }

    private var newestRound: PhoneConversationRound? {
        allStripRounds.first
    }

    private var revertibleAskId: String? {
        _ = now
        guard session.canTakeBack, let newest = newestRound else { return nil }
        return PhoneTakeBack.revertible(newest, now: Date())
    }

    public var body: some View {
        let strip = allStripRounds
        let shown = displayedRounds
        let fadeKey = LastTurnFadeClock.fadeKey(for: strip)
        let readable = !cardsVisible && isWindowFocused && !isHovering && !store.isFirstmateBusy && !store.isConversationOpen
        let hideOlder = store.fadeClock.phase != .shown && fadeKey != nil && fadeKey == store.fadeClock.key

        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            if !store.isConversationOpen, !shown.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.space3) {
                    if shown.count == 2 {
                        roundRow(shown[0], isNewest: false)
                            .opacity(hideOlder ? 0 : 1)
                            .animation(reduceMotion ? nil : .linear(duration: DesignTokens.durSlow), value: hideOlder)
                            .accessibilityHidden(hideOlder)
                            .disabled(hideOlder)
                    }
                    if let newest = shown.last {
                        roundRow(newest, isNewest: true)
                    }
                }
                .font(PhoneFont.subheadline)
                .lineLimit(1)
                .onHover { hovering in
                    isHovering = hovering
                }
                .accessibilityIdentifier("last-turn-strip") // i18n-exempt: accessibility identifier
            }

            if let messageLine = session.messageLine {
                Text(messageLine)
                    .font(PhoneFont.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("connection-refusal") // i18n-exempt: accessibility identifier
            }

            if let error = store.lastTurnError ?? session.changeNotice?.words ?? session.takenBack[PhoneIntent.messagePlace] {
                HStack(spacing: DesignTokens.space2) {
                    Text(error)
                        .font(PhoneFont.caption)
                        .foregroundStyle(PhoneTheme.danger)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if store.lastTurnError != nil {
                        Button(PhoneMessages.phoneCommonClose()) {
                            store.dismissError()
                        }
                        .buttonStyle(.plain)
                        .font(PhoneFont.caption)
                        .foregroundStyle(PhoneTheme.secondary)
                    }
                }
                .accessibilityIdentifier("last-turn-error") // i18n-exempt: accessibility identifier
            }
        }
        .frame(maxWidth: DesignTokens.promptColumnWidth, alignment: .leading)
        .onChange(of: fadeKey, initial: true) { _, nextKey in
            store.fadeClock.sync(key: nextKey, readable: readable, reduceMotion: reduceMotion)
        }
        .onChange(of: readable) { _, isReadable in
            store.fadeClock.sync(key: fadeKey, readable: isReadable, reduceMotion: reduceMotion)
        }
        .task(id: takeBackTimerKey) {
            guard let newest = newestRound,
                  let left = PhoneTakeBack.remaining(newest, now: Date()) else { return }
            try? await Task.sleep(for: left)
            if !Task.isCancelled {
                now = Date()
            }
        }
    }

    private var takeBackTimerKey: String? {
        guard let newest = newestRound,
              PhoneTakeBack.remaining(newest, now: Date()) != nil else { return nil }
        return newest.askId
    }

    @ViewBuilder
    private func roundRow(_ round: PhoneConversationRound, isNewest: Bool) -> some View {
        let id = isNewest ? "last-turn" : "last-turn-older"
        let busy = isNewest && store.isFirstmateBusy && round.sentAsMessage
        let strength = isNewest ? 1.0 : 0.5
        let open = {
            let target = PhoneConversation.heldOnPhone(round) ? nil : round.id
            if let onOpenConversation {
                onOpenConversation(target)
            } else {
                store.openConversation(atRoundId: target)
            }
        }

        VStack(alignment: .leading, spacing: 4) {
            if let card = round.card {
                cardRoundRow(
                    round,
                    card: card,
                    id: id,
                    working: isNewest && store.isFirstmateBusy && !round.sentAsMessage,
                    open: open
                )
                .opacity(strength)
            } else {
                DesktopBubbleColumn {
                    VStack(alignment: .trailing, spacing: 2) {
                        if round.through {
                            Text(PhoneMessages.shellLastTurnFromCommand(command: "infinitary-axi")) // i18n-exempt: command name
                                .font(PhoneFont.micro)
                                .foregroundStyle(PhoneTheme.muted)
                                .accessibilityIdentifier("\(id)-through") // i18n-exempt: accessibility identifier
                        }
                        HStack(spacing: 4) {
                            if isNewest, let ask = revertibleAskId, ask == round.askId {
                                Button {
                                    Task { await store.takeBack(askId: ask, composerStore: composerStore) }
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(PhoneTheme.secondary)
                                        .frame(width: 28, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(PhoneMessages.shellLastTurnRevert())
                                .accessibilityIdentifier("\(id)-revert") // i18n-exempt: accessibility identifier
                            }
                            if round.takenBack {
                                Text(PhoneMessages.shellLastTurnReverted())
                                    .font(PhoneFont.caption)
                                    .foregroundStyle(PhoneTheme.muted)
                                    .fixedSize()
                                    .accessibilityIdentifier("\(id)-reverted") // i18n-exempt: accessibility identifier
                            }
                            bubble(round, id: id, isNewest: isNewest, open: open)
                        }
                    }
                }
                .opacity(strength)
            }

            if round.sentAsMessage && (round.reply != nil || busy || (isNewest && session.messageSending && round.card == nil)) {
                HStack(spacing: 8) {
                    DesktopMateMark(working: busy, still: reduceMotion)
                        .frame(width: 16, height: 16)

                    if let reply = round.reply {
                        Button(action: open) {
                            DesktopWholeWordsLine(words: reply.shown)
                                .foregroundStyle(reply.problem == true ? PhoneTheme.danger : PhoneTheme.secondary)
                                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(PhoneMessages.phoneComposerConversationHint())
                        .accessibilityIdentifier("\(id)-reply") // i18n-exempt: accessibility identifier
                    } else if isNewest && session.messageSending {
                        Text(PhoneMessages.phoneCommonSendingEllipsis())
                            .foregroundStyle(PhoneTheme.muted)
                            .frame(minHeight: 24)
                            .accessibilityIdentifier("last-turn-sending") // i18n-exempt: accessibility identifier
                    } else if let previewText = livePreviewText, !previewText.isEmpty {
                        Button(action: open) {
                            DesktopWholeWordsLine(words: previewText)
                                .foregroundStyle(PhoneTheme.secondary)
                                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("\(id)-streaming") // i18n-exempt: accessibility identifier
                    } else {
                        Text(PhoneMessages.shellLastTurnWorking())
                            .foregroundStyle(PhoneTheme.muted)
                            .frame(minHeight: 24)
                            .accessibilityIdentifier("\(id)-reply") // i18n-exempt: accessibility identifier
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(strength)
            } else if round.card == nil {
                Text(verbatim: " ") // i18n-exempt: spacer placeholder
                    .frame(minHeight: 24)
                    .accessibilityHidden(true)
            }
        }
    }

    private var livePreviewText: String? {
        if !store.streamingText.isEmpty {
            return store.streamingText.replacingOccurrences(of: "\n", with: " ")
        }
        if let tool = store.activeToolName, !tool.isEmpty {
            return "\(PhoneMessages.shellLastTurnWorking()) (\(tool))"
        }
        if !store.streamingThinking.isEmpty {
            return store.streamingThinking.replacingOccurrences(of: "\n", with: " ")
        }
        return nil
    }

    @ViewBuilder
    private func bubble(_ round: PhoneConversationRound, id: String, isNewest: Bool, open: @escaping () -> Void) -> some View {
        let shape = DesktopConversationBubble()
        let choice = round.kind == .choice
        let struck = round.takenBack
        let label = DesktopWholeWordsLine(words: round.cue)
            .strikethrough(struck)
            .foregroundStyle(struck ? PhoneTheme.muted : PhoneTheme.text)
            .padding(.vertical, 4)
            .padding(.horizontal, 12)
            .background(choice ? Color.clear : PhoneTheme.text.opacity(struck ? 0.04 : 0.1), in: shape)
            .overlay {
                if choice {
                    shape.stroke(PhoneTheme.text.opacity(0.3), lineWidth: 1)
                }
            }
            .contentShape(shape)

        if round.card == nil, isNewest, let ask = revertibleAskId, ask == round.askId {
            Button(action: open) { label }
                .buttonStyle(.plain)
                .accessibilityHint(PhoneMessages.phoneComposerConversationHint())
                .accessibilityIdentifier("\(id)-you") // i18n-exempt: accessibility identifier
                .contextMenu {
                    Button {
                        Task { await store.takeBack(askId: ask, composerStore: composerStore) }
                    } label: {
                        Label(PhoneMessages.shellLastTurnRevert(), systemImage: "arrow.uturn.backward")
                    }
                    .accessibilityIdentifier("last-turn-menu-revert") // i18n-exempt: accessibility identifier

                    Button {
                        store.editRound(round, composerStore: composerStore)
                    } label: {
                        Label(PhoneMessages.phoneComposerEditLast(), systemImage: "pencil")
                    }
                    .accessibilityIdentifier("last-turn-menu-edit") // i18n-exempt: accessibility identifier
                }
        } else {
            Button(action: open) { label }
                .buttonStyle(.plain)
                .accessibilityHint(PhoneMessages.phoneComposerConversationHint())
                .accessibilityIdentifier("\(id)-you") // i18n-exempt: accessibility identifier
        }
    }

    private func cardRoundRow(
        _ round: PhoneConversationRound,
        card: PhoneConversationRound.Card,
        id: String,
        working: Bool,
        open: @escaping () -> Void
    ) -> some View {
        ZStack(alignment: .leading) {
            DesktopCardRoundRow {
                Button(action: open) {
                    HStack(spacing: 6) {
                        DesktopCardMark()
                            .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                        DesktopWholeWordsLine(words: card.title)
                    }
                    .foregroundStyle(PhoneTheme.secondary)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(PhoneMessages.phoneComposerConversationHint())
                .accessibilityIdentifier("\(id)-card") // i18n-exempt: accessibility identifier

                bubble(round, id: id, isNewest: id == "last-turn", open: open)
            }
            if working {
                DesktopMateMark(working: true, still: reduceMotion)
                    .frame(width: 16, height: 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(PhoneMessages.shellLastTurnWorking())
                    .accessibilityIdentifier("\(id)-card-working") // i18n-exempt: accessibility identifier
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Shared Strip & Conversation Shapes / Marks

public struct DesktopBubbleColumn: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let bubble = subviews.first?.sizeThatFits(widest(proposal.width)) ?? .zero
        return CGSize(width: proposal.width ?? bubble.width, height: bubble.height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bubble = subviews.first else { return }
        bubble.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: widest(bounds.width))
    }

    private func widest(_ width: CGFloat?) -> ProposedViewSize {
        ProposedViewSize(width: width.map { $0 * 0.75 }, height: nil)
    }
}

private struct DesktopCardRoundRow: Layout {
    static let logoColumn: CGFloat = 24
    static let gap: CGFloat = 8
    static let answerShare: CGFloat = 0.55

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (name, bubble) = sizes(proposal.width, subviews)
        return CGSize(
            width: proposal.width ?? Self.logoColumn + name.width + Self.gap + bubble.width,
            height: max(name.height, bubble.height)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (name, bubble) = sizes(bounds.width, subviews)
        subviews[1].place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY),
            anchor: .trailing,
            proposal: ProposedViewSize(width: bubble.width, height: nil)
        )
        subviews[0].place(
            at: CGPoint(x: bounds.maxX - bubble.width - Self.gap, y: bounds.midY),
            anchor: .trailing,
            proposal: ProposedViewSize(width: name.width, height: nil)
        )
    }

    private func sizes(_ width: CGFloat?, _ subviews: Subviews) -> (name: CGSize, bubble: CGSize) {
        guard subviews.count == 2 else { return (.zero, .zero) }
        let bubble = subviews[1].sizeThatFits(ProposedViewSize(width: width.map { $0 * Self.answerShare }, height: nil))
        let room = width.map { max(0, $0 - Self.logoColumn - Self.gap - bubble.width) }
        let name = subviews[0].sizeThatFits(ProposedViewSize(width: room, height: nil))
        return (CGSize(width: min(name.width, room ?? name.width), height: name.height), bubble)
    }
}

public struct DesktopCardMark: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 12
        let at = { (x: CGFloat, y: CGFloat) in CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path(
            roundedRect: CGRect(origin: at(1.5, 2), size: CGSize(width: 9 * unit, height: 8 * unit)),
            cornerRadius: 1.5 * unit
        )
        path.move(to: at(3.75, 5)); path.addLine(to: at(8.25, 5))
        path.move(to: at(3.75, 7.25)); path.addLine(to: at(6.5, 7.25))
        return path
    }
}

public struct DesktopConversationBubble: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(
            topLeadingRadius: 14,
            bottomLeadingRadius: 14,
            bottomTrailingRadius: 5,
            topTrailingRadius: 14
        ).path(in: rect)
    }
}

/// Single-line text truncated at whole word boundaries via `WholeWords`.
public struct DesktopWholeWordsLine: View {
    public let words: String
    @Environment(\.font) private var font
    @Environment(\.fontResolutionContext) private var fontContext

    public init(words: String) {
        self.words = words
    }

    public var body: some View {
        if #available(macOS 26, *) {
            let resolved = (font ?? PhoneFont.subheadline).resolve(in: fontContext)
            DesktopWholeWordsFit(words: words, font: resolved) {
                Text(words)
            }
        } else {
            DesktopWholeWordsFallbackFit(words: words, fontSize: 15) {
                Text(words)
            }
        }
    }
}

@available(macOS 26, *)
private struct DesktopWholeWordsFit: Layout {
    let words: String
    let font: Font.Resolved

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: offer(proposal))
    }

    private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let room = proposal.width,
              room.isFinite,
              let width = WholeWords.width(for: words, font: font.ctFont, room: room) else {
            return proposal
        }
        return ProposedViewSize(width: width, height: proposal.height)
    }
}

private struct DesktopWholeWordsFallbackFit: Layout {
    let words: String
    let fontSize: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: offer(proposal))
    }

    private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let room = proposal.width, room.isFinite else { return proposal }
        let ctFont = CTFontCreateWithName("SpaceGrotesk-Light" as CFString, fontSize, nil)
        guard let width = WholeWords.width(for: words, font: ctFont, room: room) else {
            return proposal
        }
        return ProposedViewSize(width: width, height: proposal.height)
    }
}

/// First Mate's 16pt hexagon mark: ember (`PhoneTheme.hot`) + 2.0s rotation while `working`, easing to the next 60° on idle.
public struct DesktopMateMark: View {
    public let working: Bool
    public let still: Bool
    public static let turnDuration: Double = 2.0

    @State private var started = Date()
    @State private var resting: Double = 0.0

    public init(working: Bool, still: Bool) {
        self.working = working
        self.still = still
    }

    public var body: some View {
        TimelineView(.animation(paused: !working || still)) { clock in
            ZStack {
                DesktopMarkHexagon(points: [(8, 1.2), (13.9, 4.6), (13.9, 11.4), (8, 14.8), (2.1, 11.4), (2.1, 4.6)])
                DesktopMarkHexagon(points: [(12, 8), (10, 11.46), (6, 11.46), (4, 8), (6, 4.54), (10, 4.54)]).opacity(0.45)
                DesktopMarkDot()
            }
            .foregroundStyle(working ? PhoneTheme.hot : PhoneTheme.accent)
            .rotationEffect(.degrees(working && !still ? angle(at: clock.date) : resting))
        }
        .animation(.linear(duration: working ? 0.16 : 0.36), value: working)
        .onChange(of: working) { was, now in
            if now {
                started = Date()
                resting = 0
                return
            }
            guard was, !still else {
                resting = 0
                return
            }
            let at = angle(at: Date())
            resting = at
            withAnimation(.easeOut(duration: 0.36)) {
                resting = (at / 60).rounded(.up) * 60
            }
        }
        .onAppear { started = Date() }
        .accessibilityHidden(true)
    }

    private func angle(at date: Date) -> Double {
        let turns = date.timeIntervalSince(started) / Self.turnDuration
        return (turns - turns.rounded(.down)) * 360
    }
}

private struct DesktopMarkHexagon: Shape {
    let points: [(CGFloat, CGFloat)]
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 16
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
        path.closeSubpath()
        return path.strokedPath(StrokeStyle(lineWidth: 1.2 * scale))
    }
}

private struct DesktopMarkDot: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 16
        let dot = 1.3 * scale
        return Path(ellipseIn: CGRect(x: rect.midX - dot, y: rect.midY - dot, width: dot * 2, height: dot * 2))
    }
}
