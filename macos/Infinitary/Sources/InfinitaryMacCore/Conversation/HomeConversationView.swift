import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Desktop Conversation modal/sheet with `Everything` and `Cards` tabs, day/minute dividers,
/// infinite scroll (`readConversation(before:limit:)`), `Edited` disclosures, and `PhoneSentRows`.
@MainActor
public struct HomeConversationView: View {
    public let store: HomeConversationStore
    public let session: ReadOnlySession
    public let onSelectCard: @MainActor (String) -> Void
    public let onDismiss: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: String?
    @State private var pendingLanding: String?

    public init(
        store: HomeConversationStore,
        session: ReadOnlySession,
        onSelectCard: @escaping @MainActor (String) -> Void,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.store = store
        self.session = session
        self.onSelectCard = onSelectCard
        self.onDismiss = onDismiss
    }

    public var body: some View {
        @Bindable var bindableStore = store
        VStack(spacing: 0) {
            header(tab: $bindableStore.conversationTab)
            Rectangle().fill(PhoneTheme.line).frame(height: 1)

            switch store.conversationTab {
            case .everything:
                everythingView
            case .cards:
                cardsView
            }
        }
        .font(PhoneFont.body)
        .foregroundStyle(PhoneTheme.text)
        .background(PhoneTheme.panel)
        .tint(PhoneTheme.accent)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 680)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-conversation-view") // i18n-exempt: accessibility identifier
        .onAppear {
            pendingLanding = store.landingRoundId
            position = store.landingRoundId ?? store.scrollPlaceId ?? store.conversationRounds.first?.id
        }
        .onDisappear {
            store.scrollPlaceId = position
        }
        .task(id: ConversationReadKey(revision: session.conversationRevision, inReach: session.contact == "in-reach")) {
            await store.loadThread(reset: false)
            if let pendingLanding {
                await store.reach(roundId: pendingLanding)
            }
        }
    }

    private struct ConversationReadKey: Equatable {
        let revision: Int
        let inReach: Bool
    }

    private func header(tab: Binding<HomeConversationTab>) -> some View {
        HStack(spacing: DesignTokens.space3) {
            Text(PhoneMessages.shellConversationHeading())
                .font(PhoneFont.headline)
                .foregroundStyle(PhoneTheme.text)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)

            Picker(PhoneMessages.shellConversationShow(), selection: tab) {
                Text(PhoneMessages.shellConversationEverything()).tag(HomeConversationTab.everything)
                Text(PhoneMessages.shellConversationCards()).tag(HomeConversationTab.cards)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)
            .accessibilityIdentifier("conversation-show") // i18n-exempt: accessibility identifier

            Button(PhoneMessages.phoneCommonDone(), action: onDismiss)
                .buttonStyle(PhoneChoiceStyle(.secondary))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("close-conversation") // i18n-exempt: accessibility identifier
        }
        .padding(.horizontal, DesignTokens.space5)
        .padding(.vertical, DesignTokens.space3)
    }

    private var everythingView: some View {
        let rounds = store.conversationRounds
        let newestMessage = rounds.first(where: \.sentAsMessage)?.id
        let oldestFirst = Array(rounds.reversed())

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: PhoneTheme.space4) {
                if store.isPartialHistory {
                    Text(PhoneMessages.shellConversationPartial())
                        .font(PhoneFont.caption)
                        .foregroundStyle(PhoneTheme.muted)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("conversation-partial") // i18n-exempt: accessibility identifier
                }

                if store.moreAvailable {
                    Text(PhoneMessages.shellConversationReadingEarlier())
                        .font(PhoneFont.caption)
                        .foregroundStyle(PhoneTheme.muted)
                        .frame(maxWidth: .infinity)
                        .onAppear {
                            Task { await store.loadEarlier() }
                        }
                        .accessibilityIdentifier("conversation-reading-earlier") // i18n-exempt: accessibility identifier
                }

                if rounds.isEmpty && (store.hasLoadedThread || session.lastTurn == nil) {
                    Text(PhoneMessages.shellConversationEmpty())
                        .font(PhoneFont.callout)
                        .foregroundStyle(PhoneTheme.muted)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .padding(.top, PhoneTheme.space5)
                        .accessibilityIdentifier("conversation-empty") // i18n-exempt: accessibility identifier
                }

                ForEach(Array(oldestFirst.enumerated()), id: \.element.id) { index, round in
                    let before = index > 0 ? oldestFirst[index - 1] : nil
                    DesktopConversationRoundView(
                        round: round,
                        before: before,
                        working: store.isFirstmateBusy && round.id == newestMessage,
                        still: reduceMotion,
                        streamingText: round.id == newestMessage ? store.streamingText : "",
                        streamingThinking: round.id == newestMessage ? store.streamingThinking : "",
                        activeToolName: round.id == newestMessage ? store.activeToolName : nil,
                        session: session,
                        openCard: onSelectCard
                    )
                    .id(round.id)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, PhoneTheme.space5)
            .padding(.vertical, PhoneTheme.space4)
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition(id: $position, anchor: .center)
        .onChange(of: rounds.map(\.id)) { _, ids in
            guard let pendingLanding, ids.contains(pendingLanding) else { return }
            position = pendingLanding
            self.pendingLanding = nil
        }
        .accessibilityIdentifier("conversation-scroll") // i18n-exempt: accessibility identifier
    }

    private var cardsView: some View {
        let waiting = PhoneConversation.waiting(session.cards)
        let answered = PhoneConversation.answered(store.conversationRounds, waiting: Set(waiting.map(\.id)))

        return ScrollView {
            VStack(alignment: .leading, spacing: PhoneTheme.space5) {
                if waiting.isEmpty && answered.isEmpty {
                    Text(PhoneMessages.shellConversationNoCards())
                        .font(PhoneFont.callout)
                        .foregroundStyle(PhoneTheme.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.top, PhoneTheme.space5)
                        .accessibilityIdentifier("conversation-no-cards") // i18n-exempt: accessibility identifier
                }

                if !waiting.isEmpty {
                    section(PhoneMessages.shellConversationWaitingOnYou(), id: "waiting") {
                        ForEach(waiting) { card in
                            DesktopConversationTile(
                                id: card.id,
                                title: card.title,
                                presentation: PhoneConversation.presentation(card),
                                taskKey: nil,
                                open: onSelectCard
                            )
                            Text(DesktopConversationTime.when(card.value["createdAt"].numeric ?? 0))
                                .font(PhoneFont.caption)
                                .foregroundStyle(PhoneTheme.muted)
                        }
                    }
                }

                if !answered.isEmpty {
                    section(PhoneMessages.shellConversationAnswered(), id: "answered") {
                        ForEach(answered, id: \.card.id) { item in
                            DesktopConversationTile(
                                id: item.card.id,
                                title: item.card.title,
                                presentation: item.card.presentation,
                                taskKey: item.card.taskKey,
                                open: onSelectCard
                            )
                            let summary = item.round.kind == .choice
                                ? PhoneMessages.shellConversationYouChose(label: item.round.you)
                                : PhoneMessages.shellConversationYouReplied(words: item.round.cue)
                            Text("\(summary) · \(DesktopConversationTime.when(item.at))")
                                .font(PhoneFont.caption)
                                .foregroundStyle(PhoneTheme.muted)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .padding(.horizontal, PhoneTheme.space5)
            .padding(.vertical, PhoneTheme.space4)
        }
        .accessibilityIdentifier("conversation-cards") // i18n-exempt: accessibility identifier
    }

    private func section<Rows: View>(_ title: String, id: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: PhoneTheme.space2) {
            Text(title.uppercased())
                .font(PhoneFont.label)
                .tracking(PhoneFont.labelTracking)
                .foregroundStyle(PhoneTheme.muted)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-section-\(id)") // i18n-exempt: accessibility identifier
    }
}

public enum DesktopConversationTime {
    public static func day(_ at: Double) -> String {
        let date = Date(timeIntervalSince1970: at / 1000)
        if Calendar.current.isDateInToday(date) { return PhoneMessages.shellConversationToday() }
        if Calendar.current.isDateInYesterday(date) { return PhoneMessages.shellConversationYesterday() }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day().locale(PhoneFormats.locale))
    }

    public static func time(_ at: Double) -> String {
        PhoneFormats.time(Date(timeIntervalSince1970: at / 1000))
    }

    public static func sameDay(_ a: Double, _ b: Double) -> Bool {
        Calendar.current.isDate(
            Date(timeIntervalSince1970: a / 1000),
            inSameDayAs: Date(timeIntervalSince1970: b / 1000)
        )
    }

    public static func when(_ at: Double) -> String {
        Calendar.current.isDateInToday(Date(timeIntervalSince1970: at / 1000))
            ? time(at)
            : "\(day(at)) \(time(at))"
    }
}

private struct DesktopConversationRoundView: View {
    let round: PhoneConversationRound
    let before: PhoneConversationRound?
    let working: Bool
    let still: Bool
    let streamingText: String
    let streamingThinking: String
    let activeToolName: String?
    let session: ReadOnlySession
    let openCard: @MainActor (String) -> Void

    @State private var showsReplaced = false

    var body: some View {
        let newDay = round.at > 0 && (before.map { !DesktopConversationTime.sameDay($0.at, round.at) } ?? true)
        let newTime = round.at > 0 && (newDay || DesktopConversationTime.time(before?.at ?? 0) != DesktopConversationTime.time(round.at))

        VStack(alignment: .leading, spacing: PhoneTheme.space2) {
            if newDay {
                HStack(spacing: PhoneTheme.space3) {
                    Rectangle().fill(PhoneTheme.line).frame(height: 1)
                    Text(DesktopConversationTime.day(round.at))
                        .font(PhoneFont.mono)
                        .foregroundStyle(PhoneTheme.muted)
                        .fixedSize()
                    Rectangle().fill(PhoneTheme.line).frame(height: 1)
                }
                .padding(.vertical, PhoneTheme.space2)
                .accessibilityAddTraits(.isHeader)
            }

            if newTime {
                Text(DesktopConversationTime.time(round.at))
                    .font(PhoneFont.micro)
                    .foregroundStyle(PhoneTheme.muted)
                    .frame(maxWidth: .infinity)
            }

            if let card = round.card {
                DesktopConversationTile(
                    id: card.id,
                    title: card.title,
                    presentation: card.presentation,
                    taskKey: card.taskKey,
                    open: openCard
                )
            }

            youSection

            if let answer = round.answer {
                mateRow(answer.text, problem: false, crewmate: answer.who == "crewmate")
            } else if let reply = round.reply {
                mateRow(reply.whole, problem: reply.problem == true, crewmate: false)
            } else if working {
                mateRow(liveBody, problem: false, crewmate: false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-round-\(round.id)") // i18n-exempt: accessibility identifier
    }

    private var liveBody: String? {
        if !streamingText.isEmpty { return streamingText }
        if let activeToolName, !activeToolName.isEmpty {
            return "\(PhoneMessages.shellLastTurnWorking()) (\(activeToolName))"
        }
        if !streamingThinking.isEmpty { return streamingThinking }
        return nil
    }

    private var youSection: some View {
        let rowsOnly = round.kind != .choice
            && round.shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (round.sent != nil || !round.files.isEmpty)
        let words = round.kind == .choice
            ? PhoneMessages.shellConversationChose(label: round.you)
            : round.cue

        return DesktopBubbleColumn {
            VStack(alignment: .trailing, spacing: 4) {
                if round.through {
                    Text(PhoneMessages.shellLastTurnFromCommand(command: "infinitary-axi")) // i18n-exempt: command name
                        .font(PhoneFont.micro)
                        .foregroundStyle(PhoneTheme.muted)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if round.takenBack {
                        Text(PhoneMessages.shellLastTurnReverted())
                            .font(PhoneFont.caption)
                            .foregroundStyle(PhoneTheme.muted)
                            .fixedSize()
                            .accessibilityIdentifier("conversation-reverted") // i18n-exempt: accessibility identifier
                    }
                    if !rowsOnly {
                        Text(words)
                            .font(PhoneFont.callout)
                            .strikethrough(round.takenBack)
                            .foregroundStyle(round.takenBack ? PhoneTheme.muted : PhoneTheme.text)
                            .textSelection(.enabled)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 12)
                            .background(PhoneTheme.text.opacity(round.takenBack ? 0.04 : 0.1), in: DesktopConversationBubble())
                            .accessibilityIdentifier("conversation-you") // i18n-exempt: accessibility identifier
                    }
                }

                PhoneSentRows(sent: round.sent, files: round.files)
                    .environment(\.phoneSentSession, session)

                if let replaced = round.replaces {
                    Button { showsReplaced.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(PhoneMessages.shellConversationEdited()).font(PhoneFont.micro)
                            Image(systemName: showsReplaced ? "chevron.up" : "chevron.down").font(PhoneFont.micro)
                        }
                        .foregroundStyle(PhoneTheme.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("conversation-edited") // i18n-exempt: accessibility identifier

                    if showsReplaced {
                        let replacedShown = replaced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? PhoneMessages.phoneComposerPictureOnly()
                            : replaced
                        Text(replacedShown)
                            .font(PhoneFont.caption)
                            .foregroundStyle(PhoneTheme.secondary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("conversation-replaced") // i18n-exempt: accessibility identifier
                    }
                }
            }
        }
    }

    private func mateRow(_ words: String?, problem: Bool, crewmate: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PhoneTheme.space2) {
            if crewmate {
                Text(PhoneMessages.shellConversationCrewmate())
                    .font(PhoneFont.mono)
                    .foregroundStyle(PhoneTheme.muted)
            } else {
                DesktopMateMark(working: working, still: still)
                    .frame(width: 16, height: 16)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            }

            Text(words ?? PhoneMessages.shellLastTurnWorking())
                .font(PhoneFont.callout)
                .foregroundStyle(words == nil ? PhoneTheme.muted : problem ? PhoneTheme.danger : PhoneTheme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("conversation-words") // i18n-exempt: accessibility identifier
        }
    }
}

public struct DesktopConversationTile: View {
    public let id: String
    public let title: String
    public let presentation: String
    public let taskKey: String?
    public let open: @MainActor (String) -> Void

    public init(
        id: String,
        title: String,
        presentation: String,
        taskKey: String?,
        open: @escaping @MainActor (String) -> Void
    ) {
        self.id = id
        self.title = title
        self.presentation = presentation
        self.taskKey = taskKey
        self.open = open
    }

    public var body: some View {
        Button { open(id) } label: {
            HStack(spacing: PhoneTheme.space2) {
                chip
                Text(title)
                    .font(PhoneFont.callout)
                    .foregroundStyle(PhoneTheme.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let taskKey {
                    Text(taskKey)
                        .font(PhoneFont.mono)
                        .foregroundStyle(PhoneTheme.muted)
                }
            }
            .padding(.horizontal, PhoneTheme.space3)
            .padding(.vertical, PhoneTheme.space2)
            .frame(minHeight: 40)
            .overlay {
                RoundedRectangle(cornerRadius: PhoneTheme.controlRadius, style: .continuous)
                    .strokeBorder(PhoneTheme.line)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("conversation-tile-\(id)") // i18n-exempt: accessibility identifier
    }

    private var chip: some View {
        let tone = presentation == "decision" ? PhoneTheme.accent : presentation == "attention" ? PhoneTheme.danger : PhoneTheme.muted
        let words = presentation == "decision"
            ? PhoneMessages.uiCardKindDecision()
            : presentation == "attention" ? PhoneMessages.uiCardKindAttention() : PhoneMessages.uiCardKindNote()
        return HStack(spacing: 4) {
            Circle().fill(tone).frame(width: 6, height: 6)
            Text(words).font(PhoneFont.micro).foregroundStyle(tone)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .overlay { Capsule().strokeBorder(tone.opacity(0.4)) }
        .fixedSize()
    }
}
