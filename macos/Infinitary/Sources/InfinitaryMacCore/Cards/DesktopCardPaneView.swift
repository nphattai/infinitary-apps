import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Renders one live desktop card inside a unified container (`1` surface, `1` border, `1` radius, `1` shadow)
/// with optional side-by-side `DesktopCardThreadView` (`⌘\`), inline `CardFindBar` (`⌘F`), `RiskChartView`,
/// split settle facts (`CardFactsFrame`), diff bars (`marks`), `QuestionStepper` (`⌘J`/`⇧⌘J`),
/// `PhoneAfterMerge`, `PhoneBrowserStrip`, `CardSoundStrip`, `PhoneCardFileRows`, `SecretAskFields`,
/// `SecretBringPicks`, `DesktopPictureViewer` (`onImage`), and `footerGroups` (`⌘1`–`⌘4`).
public struct DesktopCardPaneView: View {
    public let card: PhoneCard
    public let session: ReadOnlySession
    public let host: CardWebHost
    public let hostPool: DesktopCardHostPool
    @Bindable public var model: DesktopCardStackModel
    public let availableWidth: CGFloat
    public let textZoomDelta: CGFloat
    public let voiceController: VoiceController?
    public let focusRouter: FocusRouter?
    public let findController: CardFindController
    public let replyFocusRequestSeq: Int
    public let bodyFocusRequestSeq: Int
    public let isOverlaySurface: Bool
    public let onOpenTask: @MainActor (String) -> Void
    public let onDraft: @MainActor (String) -> Void
    public let onOpenEntry: @MainActor (String) -> Void
    public let onSentChoice: @MainActor () -> Void

    @State private var factsHost: CardWebHost?
    @State private var inPlaceTab: DesktopCardThreadTab = .card
    @State private var scrollDismissToken = 0
    @State private var askedOpen = false
    @State private var pendingActionID: String?
    @State private var problem: String?
    @State private var activePick: PhoneNotePick?
    @State private var noteFailures: [String: String] = [:]
    @State private var revealedNote: (top: CGFloat, height: CGFloat, seq: Int)?
    @State private var secretValues: [String: String] = [:]
    @State private var bringTicked: [String: Set<String>] = [:]
    @State private var picturePresentation: PhoneJSON?
    @State private var mediaPresentation: PhoneJSON?
    @State private var logPresentation: PhoneJSON?
    @State private var retryCount = 0
    @State private var cardScrollPosition = ScrollPosition(edge: .top)
    @State private var cardScrollOffsetY: CGFloat = 0
    @State private var cardScrollViewportHeight: CGFloat = 400
    @State private var cardScrollContentHeight: CGFloat = 0

    @FocusState private var secretFocus: String?
    @FocusState private var noteFocus: Bool
    @State private var noteDictationTarget: DesktopCardDictationTarget?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    public init(
        card: PhoneCard,
        session: ReadOnlySession,
        host: CardWebHost,
        hostPool: DesktopCardHostPool,
        model: DesktopCardStackModel,
        availableWidth: CGFloat,
        textZoomDelta: CGFloat,
        voiceController: VoiceController?,
        focusRouter: FocusRouter?,
        findController: CardFindController,
        replyFocusRequestSeq: Int,
        bodyFocusRequestSeq: Int,
        isOverlaySurface: Bool = false,
        onOpenTask: @escaping @MainActor (String) -> Void,
        onDraft: @escaping @MainActor (String) -> Void,
        onOpenEntry: @escaping @MainActor (String) -> Void,
        onSentChoice: @escaping @MainActor () -> Void
    ) {
        self.card = card
        self.session = session
        self.host = host
        self.hostPool = hostPool
        self.model = model
        self.availableWidth = availableWidth
        self.textZoomDelta = textZoomDelta
        self.voiceController = voiceController
        self.focusRouter = focusRouter
        self.findController = findController
        self.replyFocusRequestSeq = replyFocusRequestSeq
        self.bodyFocusRequestSeq = bodyFocusRequestSeq
        self.isOverlaySurface = isOverlaySurface
        self.onOpenTask = onOpenTask
        self.onDraft = onDraft
        self.onOpenEntry = onOpenEntry
        self.onSentChoice = onSentChoice
    }

    // MARK: - Derived Card State

    private var messages: [PhoneJSON] {
        let thread = session.threads[card.id]?["messages"].list ?? []
        guard let line = card.value["ended"]["line"].text else { return thread }
        let at = card.value["ended"]["at"]
        let split = thread.firstIndex { ($0["at"].numeric ?? 0) > (at.numeric ?? .infinity) } ?? thread.count
        return Array(thread[..<split]) + [.object(["who": .string("host"), "text": .string(line), "at": at])]
            + Array(thread[split...])
    }

    private var task: PhoneTask? {
        guard !card.isFirstmateOwn, let id = card.taskID ?? card.reviewTaskId else { return nil }
        return session.board?.tasks.first { $0.id == id }
    }

    private var working: Bool {
        card.working(firstmateBusy: session.firstmateBusy, taskActivity: task?.activity)
    }

    private var takesReply: Bool {
        card.takesReplies && !card.isPast
    }

    private var takesNotes: Bool {
        takesReply && session.cardNotes && host.failure == nil
    }

    private var isSecretAsk: Bool {
        PhoneSecretAsk.of(card) != nil
    }

    private var asking: Bool {
        (host.reading["of"].numeric ?? 0) > 0
    }

    private var unanswered: Bool {
        asking && (host.reading["answered"].numeric ?? 0) < (host.reading["of"].numeric ?? 0)
    }

    private var hasRisk: Bool {
        card.value["risk"]["declared"] != .null
    }

    private var threadOpen: Bool {
        model.isThreadOpen(for: card, messages: messages)
    }

    private var cardWidthKind: DesktopCardWidth {
        DesktopCardWidth(rawValue: card.value["width"].text ?? "") ?? .wide
    }

    private var placement: DesktopThreadPlacement {
        let requested = DesktopCardGeometry.requestedCardWidth(width: cardWidthKind)
        if !threadOpen {
            let width = model.maximized
                ? DesktopCardGeometry.cardWidth(stage: availableWidth, cardMax: .infinity)
                : DesktopCardGeometry.cardWidth(stage: availableWidth, cardMax: requested)
            return DesktopThreadPlacement(home: .inPlace, folded: false, card: width, thread: 0)
        }
        if model.maximized {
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

    private var pointAtBinding: Binding<Bool> {
        Binding(
            get: { model.isPointAtActive(for: card.id) },
            set: { model.setPointAt($0, for: card.id) }
        )
    }

    private var replyBinding: Binding<String> {
        Binding(
            get: { session.cardDrafts.words[card.id] ?? "" },
            set: { session.cardDrafts.type(card.id, words: $0) }
        )
    }

    private var notesBinding: Binding<[PhoneJSON]> {
        Binding(
            get: { session.cardDrafts.notes[card.id] ?? [] },
            set: { session.cardDrafts.note(card.id, notes: $0) }
        )
    }

    private var photosBinding: Binding<[PhonePhoto]> {
        Binding(
            get: { model.fieldPhotos[card.id] ?? [] },
            set: { model.fieldPhotos[card.id] = $0 }
        )
    }

    private var filesBinding: Binding<[PastedTextItem]> {
        Binding(
            get: { model.fieldFiles[card.id] ?? [] },
            set: { model.fieldFiles[card.id] = $0 }
        )
    }

    private var replyWords: String {
        replyBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var replyFits: Bool {
        let raw = replyBinding.wrappedValue
        let hasAttachments = !photosBinding.wrappedValue.isEmpty || !notesBinding.wrappedValue.isEmpty || !filesBinding.wrappedValue.isEmpty
        return raw.utf16.count <= PhoneLimits.reply && (!replyWords.isEmpty || hasAttachments)
    }

    private var canSendReply: Bool {
        !host.changing && session.canChange && host.drawn && replyFits
    }

    private var carry: PhoneChoiceCarry {
        .reading(
            photos: photosBinding.wrappedValue.count,
            notes: notesBinding.wrappedValue.count,
            homeTakes: session.homeTakesChoiceAttachments
        )
    }

    private var footerOrder: [PhoneJSON] {
        DesktopCardGeometry.footerOrder(for: card.actions)
    }

    private var revisedLine: String? {
        let changes = card.value["changes"]
        guard changes != .null, let at = changes["at"].numeric else { return nil }
        let date = Date(timeIntervalSince1970: at / 1000)
        let time = Calendar.current.isDateInToday(date) ? PhoneFormats.time(date) : PhoneFormats.dateTime(date)
        return PhoneCardCopy.revisedLine(
            time: time,
            added: Int(changes["added"].numeric ?? 0),
            removed: Int(changes["removed"].numeric ?? 0),
            rewritten: changes["rewritten"].flag
        )
    }

    // MARK: - Body

    public var body: some View {
        let currentPlacement = placement
        let showsBesideThread = threadOpen && currentPlacement.home == .beside
        let totalWidth = showsBesideThread
            ? currentPlacement.card + currentPlacement.thread
            : currentPlacement.card
        let shape = RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)

        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                cardHead(placement: currentPlacement)

                if threadOpen && currentPlacement.home == .inPlace && inPlaceTab == .thread {
                    threadView(placement: .inPlace)
                } else {
                    cardScrollColumn
                    if !showsBesideThread || isSecretAsk {
                        cardFooter(inThreadColumn: false)
                    }
                }
            }
            .frame(width: currentPlacement.card)

            if showsBesideThread {
                threadView(placement: .beside)
                    .frame(width: currentPlacement.thread)
            }
        }
        .frame(width: max(DesktopCardGeometry.cardMin, totalWidth), alignment: .topLeading)
        .clipShape(shape)
        .phoneCardSurface()
        .infinitaryFocusRing(focused: focusRouter?.activeRegion == .card && focusRouter?.isCardBodyFocused == true, cornerRadius: DesignTokens.cardRadius)
        .onAppear {
            connectHost()
            readThread()
            if let facts = host.facts { showFacts(facts) }
            markSeen()
            syncZoom()
        }
        .onDisappear {
            CardSound.shared.stop(card: card.id)
            unregisterNoteDictationTarget(for: card.id)
            if !isOverlaySurface || !(focusRouter?.activeCardPresent ?? false) {
                focusRouter?.isCardBodyFocused = false
            }
        }
        .onChange(of: card.id) { oldID, _ in
            unregisterNoteDictationTarget(for: oldID)
            factsHost = nil
            problem = nil
            model.setPointAt(false, for: card.id)
            activePick = nil
            inPlaceTab = .card
            connectHost()
            readThread()
            if let facts = host.facts { showFacts(facts) }
            markSeen()
            syncZoom()
        }
        .onChange(of: ObjectIdentifier(host)) { _, _ in
            connectHost()
            syncZoom()
        }
        .onChange(of: host.facts) { _, facts in
            if let facts { showFacts(facts) }
        }
        .onChange(of: session.contact) { _, contact in
            if contact == "in-reach" {
                readThread()
                markSeen()
            }
        }
        .onChange(of: card.currentUpdateID) { _, _ in
            connectHost()
            markSeen()
        }
        .onChange(of: textZoomDelta) { _, _ in
            syncZoom()
        }
        .onChange(of: bodyFocusRequestSeq) { _, _ in
            Task { @MainActor in
                _ = await host.question(step: 1, unpicked: false, keyboard: true)
                focusRouter?.isCardBodyFocused = true
            }
        }
        .onChange(of: findController.query) { _, _ in
            refreshFind()
        }
        .onChange(of: activePick != nil) { _, open in
            if open {
                registerNoteDictationTarget()
            } else {
                unregisterNoteDictationTarget(for: card.id)
            }
        }
        .onChange(of: model.isPointAtActive(for: card.id)) { _, _ in syncNotes() }
        .onChange(of: notesBinding.wrappedValue) { _, _ in syncNotes() }
        .onChange(of: activePick?.note) { _, _ in syncNotes() }
        .sheet(isPresented: Binding(
            get: { picturePresentation != nil },
            set: { if !$0 { picturePresentation = nil } }
        )) {
            if let presentation = picturePresentation {
                DesktopPictureViewer(
                    presentation: presentation,
                    session: session,
                    cardID: card.id,
                    takesNotes: takesNotes,
                    queuedNotes: notesBinding.wrappedValue,
                    focusRouter: focusRouter,
                    onQueueNote: { note in
                        notesBinding.wrappedValue = PhoneCardNotes.queuing(note, in: notesBinding.wrappedValue)
                    },
                    onDismiss: { picturePresentation = nil }
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { mediaPresentation != nil },
            set: { if !$0 { mediaPresentation = nil } }
        )) {
            if let presentation = mediaPresentation {
                CardMediaView(presentation: presentation, session: session)
            }
        }
        .sheet(isPresented: Binding(
            get: { host.expansion != nil },
            set: { if !$0 { host.expansion = nil } }
        )) {
            if let request = host.expansion {
                CardDiagramCover(host: host, request: request, session: session)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-card-pane-\(card.id)")
    }

    // MARK: - Head

    private func cardHead(placement: DesktopThreadPlacement) -> some View {
        HStack(alignment: .center, spacing: DesignTokens.space2) {
            kindBadge

            if findController.isOpen {
                CardFindBar(
                    controller: findController,
                    onStep: { delta in
                        Task { @MainActor in
                            await findController.step(
                                delta,
                                title: card.title,
                                host: host,
                                factsText: host.facts,
                                threadMessages: messages.map(PhoneSentLine.words)
                            )
                        }
                    },
                    onClose: {
                        findController.close(host: host)
                    }
                )
            } else {
                headMetadata
            }

            if threadOpen && placement.home == .inPlace {
                DesktopInPlaceThreadToggle(tab: $inPlaceTab, messageCount: messages.count)
            }

            headCornerButtons
        }
        .frame(minHeight: 40)
        .padding(.leading, DesignTokens.space4)
        .padding(.trailing, DesignTokens.space2)
        .padding(.top, DesignTokens.space2)
    }

    private var kindBadge: some View {
        let attention = card.author == "host"
        let ended = card.value["ended"] != .null
        let label = ended
            ? PhoneMessages.phoneCardsKindEnded()
            : attention
                ? PhoneMessages.uiCardKindAttention()
                : card.actions.isEmpty
                    ? PhoneMessages.uiCardKindNote()
                    : PhoneMessages.uiCardKindDecision()
        let color = attention
            ? PhoneTheme.danger
            : card.actions.isEmpty ? PhoneTheme.secondary : PhoneTheme.accent

        return Text(label)
            .font(.custom("JetBrainsMono-Regular", size: 11, relativeTo: .caption2))
            .foregroundStyle(color)
            .padding(.horizontal, DesignTokens.space2)
            .padding(.vertical, 3)
            .background(PhoneTheme.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize()
            .accessibilityIdentifier("card-kind")
    }

    private var headMetadata: some View {
        HStack(spacing: DesignTokens.space2) {
            if card.reviewTaskId != nil {
                Text(PhoneCardCopy.reviewFinding)
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.warning)
                    .lineLimit(1)
                    .fixedSize()
            }

            if card.value["quick"].flag {
                Text(PhoneMessages.cardQuickAnswer())
                    .font(DesignTokens.micro)
                    .foregroundStyle(PhoneTheme.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay { Capsule().strokeBorder(PhoneTheme.line) }
                    .fixedSize()
            }

            if let task {
                Button(task.key) { onOpenTask(task.key) }
                    .buttonStyle(.plain)
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("card-task-key")
            }

            if let place = card.value["place"].text, !place.isEmpty {
                Text(place)
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("card-place")
            }

            if let modelName = card.value["model"].text, !modelName.isEmpty {
                Text(modelName)
                    .font(DesignTokens.micro)
                    .foregroundStyle(PhoneTheme.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay { Capsule().strokeBorder(PhoneTheme.line) }
                    .lineLimit(1)
                    .accessibilityIdentifier("card-model")
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headCornerButtons: some View {
        HStack(spacing: 2) {
            Button {
                if findController.isOpen {
                    findController.close(host: host)
                } else {
                    findController.open()
                    refreshFind()
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(findController.isOpen ? PhoneTheme.accent : PhoneTheme.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(PhoneMessages.uiCardFind())
            .accessibilityLabel(PhoneMessages.uiCardFind())
            .accessibilityIdentifier("card-find-toggle")

            Button {
                model.maximized.toggle()
                focusRouter?.isCardMaximized = model.maximized
            } label: {
                Image(systemName: model.maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PhoneTheme.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.maximized ? PhoneMessages.uiCardRestore() : PhoneMessages.uiCardMaximize())
            .accessibilityLabel(model.maximized ? PhoneMessages.uiCardRestore() : PhoneMessages.uiCardMaximize())
            .accessibilityIdentifier("card-size-toggle")

            Button(action: putAside) {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PhoneTheme.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(host.changing || !session.canChange)
            .help(card.value["corner"]["label"].text ?? PhoneCardCopy.putAside)
            .accessibilityLabel(card.value["corner"]["label"].text ?? PhoneCardCopy.putAside)
            .accessibilityIdentifier("card-minimize")
        }
    }

    // MARK: - Scroll Body

    private var cardScrollColumn: some View {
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

        return ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.space3) {
                    Color.clear.frame(height: 0).id("card-scroll-top")

                    ZStack(alignment: .topTrailing) {
                        VStack(alignment: .leading, spacing: DesignTokens.space2) {
                            if card.author == "firstmate", let meta = card.meta, meta != "firstmate" {
                                Text(meta)
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.secondary)
                            }

                            Text(card.title)
                                .font(.custom("SpaceGrotesk-Light", size: 20, relativeTo: .title3).weight(.medium))
                                .foregroundStyle(PhoneTheme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.trailing, hasRisk ? riskGeometry.width + DesignTokens.space4 : 0)
                                .accessibilityIdentifier("card-title")

                            if let revisedLine {
                                Text(revisedLine)
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.secondary)
                                    .accessibilityIdentifier("card-revised")
                            }

                            if let asked = card.asked {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(asked.label())
                                        .font(PhoneFont.micro)
                                        .foregroundStyle(PhoneTheme.muted)
                                    if asked.inBubble {
                                        PhoneQuestionBubble(text: asked.shown, open: $askedOpen, identifier: "card-asked-toggle")
                                    } else if !asked.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text(asked.text)
                                            .font(PhoneFont.caption)
                                            .foregroundStyle(PhoneTheme.secondary)
                                    }
                                }
                            }

                            if card.value["unsafeData"].flag {
                                Text(PhoneMessages.cardReaderUnsafeData())
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.secondary)
                                    .accessibilityIdentifier("card-unsafe-data")
                            }
                        }

                        if hasRisk {
                            RiskChartView(
                                declared: card.value["risk"]["declared"],
                                scrollDismissToken: scrollDismissToken,
                                onDotFocused: {
                                    scroller.scrollTo("card-scroll-top", anchor: .top)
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

                    if let failure = host.failure {
                        VStack(alignment: .leading, spacing: DesignTokens.space2) {
                            Text(failure)
                                .font(DesignTokens.body)
                                .foregroundStyle(PhoneTheme.secondary)
                            if host.reading["of"].numeric != nil {
                                Text(PhoneMessages.phoneCardsRetryNote())
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.secondary)
                            }
                            let retryAction: @MainActor () -> Void = {
                                let fill = session.cardDrafts.fill(card.id)
                                let nextHost = hostPool.replace(card, session: session, fill: fill, bodyInset: hasRisk ? riskGeometry.bodyInset : nil)
                                connectHost(nextHost)
                                retryCount += 1
                            }
                            Button(PhoneMessages.phoneCommonRetry(), action: retryAction)
                                .buttonStyle(PhoneChoiceStyle(.secondary))
                                .disabled(host.changing)
                                .phoneAppKitButton(
                                    identifier: "card-retry",
                                    title: PhoneMessages.phoneCommonRetry(),
                                    action: retryAction
                                )
                        }
                    } else {
                        ZStack(alignment: .top) {
                            CardWebView(host: host)
                                .frame(height: host.height)
                                .environment(\.dynamicTypeSize, DesktopCardGeometry.dynamicTypeSize(for: textZoomDelta))
                                .id("\(ObjectIdentifier(host))-\(retryCount)")
                                .overlay(alignment: .top) {
                                    if let revealRect = findController.revealBodyRect {
                                        Color.clear
                                            .frame(height: max(1, revealRect.height))
                                            .padding(.top, revealRect.minY)
                                            .id("card-find-reveal")
                                            .allowsHitTesting(false)
                                    }
                                    if let revealedNote {
                                        Color.clear
                                            .frame(height: max(1, revealedNote.height))
                                            .padding(.top, revealedNote.top)
                                            .id("card-note-reveal")
                                            .allowsHitTesting(false)
                                    }
                                    if let pick = activePick {
                                        Color.clear
                                            .frame(height: max(1, pick.box.height))
                                            .padding(.top, pick.box.minY)
                                            .id("card-note-part")
                                            .allowsHitTesting(false)
                                    }
                                }

                            if let pick = activePick {
                                PhoneNoteEditor(
                                    pick: $activePick,
                                    focused: $noteFocus,
                                    compact: false,
                                    onQueue: { send in queueNote(send: send, pick: pick) }
                                )
                                .padding(.top, pick.box.maxY + DesignTokens.space2)
                            }
                        }
                    }

                    if merges {
                        afterMerge
                    }

                    if let notice = host.notice {
                        Text(notice)
                            .font(DesignTokens.caption)
                            .foregroundStyle(PhoneTheme.warning)
                            .phoneAppKitStaticText(identifier: "card-notice", value: notice)
                    }

                    if card.value["attachment"] != .null {
                        PhoneBrowserStrip(attachment: card.value["attachment"], session: session) {
                            Task { @MainActor in
                                _ = try? await session.request(.cardsOpenPage, args: [card.id])
                            }
                        }
                    }

                    if CardSound.shared.clip?.cardID == card.id {
                        CardSoundStrip(sound: CardSound.shared)
                    }

                    let files = PhoneCardFile.list(card.value["files"])
                    if !files.isEmpty {
                        PhoneCardFileRows(cardID: card.id, files: files, session: session)
                    }
                }
                .padding(.horizontal, DesignTokens.space4)
                .padding(.top, DesignTokens.space2)
                .padding(.bottom, DesignTokens.space4)
            }
            .scrollPosition($cardScrollPosition)
            .onScrollGeometryChange(for: ScrollSnapshot.self) { geo in
                ScrollSnapshot(
                    offsetY: geo.contentOffset.y,
                    viewportHeight: geo.containerSize.height,
                    contentHeight: geo.contentSize.height
                )
            } action: { _, snap in
                cardScrollOffsetY = snap.offsetY
                cardScrollViewportHeight = snap.viewportHeight
                cardScrollContentHeight = snap.contentHeight
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting {
                    scrollDismissToken += 1
                }
            }
            .onChange(of: model.scrollCardSeq) { _, _ in
                let step = max(160, cardScrollViewportHeight * 0.85) * CGFloat(model.scrollCardDelta)
                let maxOffset = max(0, cardScrollContentHeight - cardScrollViewportHeight)
                let targetY = min(max(0, cardScrollOffsetY + step), maxOffset)
                withAnimation(reduceMotion ? nil : PhoneTheme.surfaceMove) {
                    cardScrollPosition.scrollTo(y: targetY)
                }
            }
            .onChange(of: findController.revealSeq) { _, _ in
                if findController.revealBodyRect != nil {
                    withAnimation(reduceMotion ? nil : PhoneTheme.surfaceMove) {
                        scroller.scrollTo("card-find-reveal", anchor: .center)
                    }
                }
            }
            .onChange(of: revealedNote?.seq) { _, _ in
                withAnimation(reduceMotion ? nil : PhoneTheme.surfaceMove) {
                    scroller.scrollTo("card-note-reveal", anchor: .center)
                }
            }
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private func cardFooter(inThreadColumn: Bool) -> some View {
        let ask = PhoneSecretAsk.of(card)
        let bring = PhoneSecretBring.of(card)
        let showReplyInCard = !threadOpen && takesReply && ask == nil

        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            if let factsHost, factsHost.failure == nil {
                CardWebView(host: factsHost)
                    .frame(height: factsHost.height)
                    .environment(\.dynamicTypeSize, DesktopCardGeometry.dynamicTypeSize(for: textZoomDelta))
                    .accessibilityIdentifier("card-facts-frame")
            }

            if let problem {
                Text(problem)
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.warning)
                    .phoneAppKitStaticText(identifier: "card-error", value: problem)
            }

            if !threadOpen && !messages.isEmpty {
                collapsedThreadCue
            }

            if let bring {
                secretBringView(bring)
            }

            if let ask {
                secretAskView(ask)
            }

            if showReplyInCard {
                DesktopInlineReplyBar(
                    card: card,
                    session: session,
                    reply: replyBinding,
                    notes: notesBinding,
                    photos: photosBinding,
                    files: filesBinding,
                    pointAt: pointAtBinding,
                    noteFailures: noteFailures,
                    takesNotes: takesNotes,
                    canSendReply: canSendReply,
                    changing: host.changing,
                    hostDrawn: host.drawn,
                    voiceController: voiceController,
                    replyFocusRequestSeq: replyFocusRequestSeq,
                    onEditNote: editNote,
                    onRemoveNote: { note in
                        notesBinding.wrappedValue.removeAll { PhoneCardNotes.same($0, note) }
                    },
                    onSendReply: sendReply
                )
            }

            PhoneCarryLine(carry: carry)

            choiceButtonsView(ask: ask, bring: bring)
        }
        .padding(.horizontal, inThreadColumn ? 0 : DesignTokens.space4)
        .padding(.top, DesignTokens.space2)
        .padding(.bottom, inThreadColumn ? 0 : DesignTokens.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            if !inThreadColumn {
                Rectangle().fill(PhoneTheme.line).frame(height: 1)
            }
        }
    }

    private var collapsedThreadCue: some View {
        let last = messages.last
        let who = last?["who"].text ?? "host"
        let state = working ? PhoneCardCopy.threadWorking : PhoneCardCopy.messageCount(messages.count)

        return Button {
            model.setThreadOpen(true, for: card)
        } label: {
            HStack(spacing: DesignTokens.space2) {
                Text(PhoneCardCopy.threadWho[who] ?? who)
                    .font(PhoneFont.mono)
                    .foregroundStyle(PhoneCardThread.color(who))
                Text(last.map(PhoneSentLine.cue) ?? "")
                    .font(PhoneFont.caption)
                    .foregroundStyle(who == "host" ? PhoneTheme.muted : PhoneTheme.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(state)
                    .font(PhoneFont.mono)
                    .foregroundStyle(PhoneTheme.muted)
                if working {
                    ProgressView().controlSize(.mini)
                }
                Image(systemName: "chevron.forward")
                    .font(PhoneFont.mono)
                    .foregroundStyle(PhoneTheme.muted)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PhoneCardCopy.threadCount(messages.count))
        .accessibilityIdentifier("card-thread-cue")
    }

    @ViewBuilder
    private func choiceButtonsView(ask: PhoneSecretAsk?, bring: PhoneSecretBring?) -> some View {
        if card.actions.isEmpty, let label = card.value["noteDone"]["label"].text {
            PhoneChoiceRow {
                Button { pressNote() } label: {
                    HStack(spacing: 6) {
                        Text(label)
                        if pendingActionID == "note-done" {
                            ProgressView().controlSize(.mini)
                        }
                    }
                }
                .buttonStyle(PhoneChoiceStyle(.primary))
                .disabled(host.changing || !session.canChange || carry.holds)
                .accessibilityIdentifier("note-done")
            }
        } else if !card.actions.isEmpty {
            PhoneChoiceRow {
                if takesReply && !threadOpen && ask != nil {
                    Button(PhoneCardCopy.threadCard) {
                        model.setThreadOpen(true, for: card)
                        focusRouter?.requestCardReplyFocus?()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                    .layoutValue(key: PhoneChoiceRow.Leading.self, value: true)
                    .accessibilityIdentifier("card-open-thread-chat")
                }

                if asking, let count = host.reading["of"].numeric {
                    questionStepper(total: Int(count))
                        .layoutValue(key: PhoneChoiceRow.Leading.self, value: true)
                }

                ForEach(Array(footerOrder.enumerated()), id: \.offset) { _, action in
                    let actionID = action["id"].text ?? ""
                    let bringsEmpty = bring.map { PhoneSecretBring.isBring(action) && bringTicks($0).isEmpty } ?? false
                    let title = card.label(of: action) ?? PhoneMessages.phoneCardsChooseFallback()
                    Button {
                        choose(action)
                    } label: {
                        HStack(spacing: 6) {
                            Text(title)
                            if pendingActionID != nil && pendingActionID == actionID {
                                ProgressView().controlSize(.mini)
                            }
                        }
                    }
                    .buttonStyle(PhoneChoiceStyle(footerKind(action)))
                    .disabled(host.changing || !session.canChange || !host.revealed || carry.holds || bringsEmpty)
                    .phoneAppKitButton(identifier: "card-action-\(actionID)", title: title) {
                        choose(action)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func questionStepper(total: Int) -> some View {
        let answered = Int(host.reading["answered"].numeric ?? 0)
        let picked = host.reading["answers"].list.filter {
            !$0["skipped"].flag && (!$0["values"].list.isEmpty || $0["written"].text != nil)
        }.count
        let words = PhoneCardCopy.answersLine(
            answered: host.preview ? answered : picked,
            of: total,
            changed: Int(host.reading["changed"].numeric ?? 0),
            toAnswer: max(0, total - answered),
            defaults: Int(host.reading["defaults"].numeric ?? 0),
            preview: host.preview
        )

        if host.preview {
            Text(words)
                .font(PhoneFont.mono)
                .foregroundStyle(PhoneTheme.secondary)
        } else {
            HStack(spacing: 2) {
                if total > 1 {
                    Button {
                        stepQuestion(-1, unpicked: false, keyboard: false)
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PhoneTheme.secondary)
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(PhoneMessages.uiCardPreviousQuestion())
                    .accessibilityIdentifier("card-question-previous")
                }

                Button {
                    stepQuestion(1, unpicked: true, keyboard: false)
                } label: {
                    Text(words)
                        .font(PhoneFont.mono)
                        .foregroundStyle(PhoneTheme.secondary)
                        .padding(.horizontal, 4)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("card-question-count")

                if total > 1 {
                    Button {
                        stepQuestion(1, unpicked: false, keyboard: false)
                    } label: {
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PhoneTheme.secondary)
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(PhoneMessages.uiCardNextQuestion())
                    .accessibilityIdentifier("card-question-next")
                }
            }
            .disabled(!host.revealed)
        }
    }

    private func secretAskView(_ ask: PhoneSecretAsk) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            ForEach(Array(ask.fields.enumerated()), id: \.element.id) { index, field in
                VStack(alignment: .leading, spacing: 4) {
                    Text(field.name)
                        .font(DesignTokens.callout.weight(.medium))
                        .foregroundStyle(PhoneTheme.text)
                    ForEach(field.details, id: \.self) { detail in
                        Text(detail)
                            .font(DesignTokens.caption)
                            .foregroundStyle(PhoneTheme.secondary)
                    }
                    SecureField(
                        PhoneMessages.phoneSecretsAskPlaceholder(),
                        text: Binding(
                            get: { secretValues[field.id] ?? "" },
                            set: { secretValues[field.id] = $0 }
                        )
                    )
                    .textFieldStyle(.phone)
                    .focused($secretFocus, equals: field.id)
                    .onSubmit {
                        if index + 1 < ask.fields.count {
                            secretFocus = ask.fields[index + 1].id
                        } else {
                            keepSecrets(ask)
                        }
                    }
                    .disabled(host.changing || !session.canChange)
                    .accessibilityIdentifier("secret-ask-\(field.id)")
                }
            }
            Text(ask.fields.count > 1 ? PhoneMessages.phoneSecretsAskNoteMany() : PhoneMessages.phoneSecretsAskNoteOne())
                .font(DesignTokens.caption)
                .foregroundStyle(PhoneTheme.secondary)
        }
        .onDisappear { secretValues.removeAll() }
    }

    private func secretBringView(_ bring: PhoneSecretBring) -> some View {
        let ticks = bringTicks(bring)
        return VStack(alignment: .leading, spacing: DesignTokens.space2) {
            PhoneSectionLabel(PhoneMessages.secretsBringPicks())
            ForEach(bring.rows) { row in
                let isOn = ticks.contains(row.id)
                Button {
                    toggleBring(row, of: bring)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space2) {
                        Image(systemName: isOn ? "checkmark.square.fill" : "square")
                            .font(DesignTokens.body)
                            .foregroundStyle(isOn ? PhoneTheme.accent : PhoneTheme.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 0) {
                                Text(row.name)
                                    .font(DesignTokens.mono)
                                    .foregroundStyle(row.cannot == nil ? PhoneTheme.text : PhoneTheme.secondary)
                                if let place = row.place {
                                    Text(" · \(place)") // i18n-exempt: separator between name and place
                                        .font(DesignTokens.callout)
                                        .foregroundStyle(PhoneTheme.secondary)
                                }
                            }
                            if let note = row.note {
                                Text(note)
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(row.cannot != nil || host.changing || !session.canChange)
                .accessibilityIdentifier("secret-bring-\(row.id)")
            }
            Text(PhoneMessages.secretsBringNote())
                .font(DesignTokens.caption)
                .foregroundStyle(PhoneTheme.secondary)
        }
    }

    private func threadView(placement: DesktopThreadPlacement.Home) -> some View {
        DesktopCardThreadView(
            card: card,
            session: session,
            messages: messages,
            working: working,
            isPast: false,
            placement: placement,
            takesReply: takesReply,
            takesNotes: takesNotes,
            isSecretAsk: isSecretAsk,
            reply: replyBinding,
            notes: notesBinding,
            photos: photosBinding,
            files: filesBinding,
            pointAt: pointAtBinding,
            noteFailures: noteFailures,
            canSendReply: canSendReply,
            changing: host.changing,
            hostDrawn: host.drawn,
            problem: problem,
            voiceController: voiceController,
            focusRouter: focusRouter,
            replyFocusRequestSeq: replyFocusRequestSeq,
            onCollapse: { model.setThreadOpen(false, for: card) },
            onRevealNote: revealNote,
            onEditNote: editNote,
            onRemoveNote: { note in
                notesBinding.wrappedValue.removeAll { PhoneCardNotes.same($0, note) }
            },
            onSendReply: sendReply
        ) {
            cardFooter(inThreadColumn: true)
        }
    }

    // MARK: - Actions & Bridge

    private func footerKind(_ action: PhoneJSON) -> PhoneChoiceStyle.Kind {
        if unanswered && action["default"].flag { return .muted }
        switch action["variant"].text {
        case "primary": return .primary
        case "danger": return .danger
        case "secondary", "ghost": return action["danger"].flag ? .danger : .secondary
        default: return action["danger"].flag ? .danger : action["default"].flag ? .primary : .secondary
        }
    }

    private func bringTicks(_ bring: PhoneSecretBring) -> Set<String> {
        bringTicked[bring.pass] ?? bring.ticked
    }

    private func toggleBring(_ row: PhoneSecretBring.Row, of bring: PhoneSecretBring) {
        guard row.cannot == nil else { return }
        var ticks = bringTicks(bring)
        if !ticks.insert(row.id).inserted { ticks.remove(row.id) }
        bringTicked = [bring.pass: ticks]
    }

    private func keepSecrets(_ ask: PhoneSecretAsk) {
        let values = secretValues
        perform {
            pendingActionID = ask.pass
            defer { pendingActionID = nil }
            switch try await ask.keep(values, home: session) {
            case .kept:
                secretValues.removeAll()
                secretFocus = nil
                host.chosen = true
                onSentChoice()
            case .refused(let words):
                problem = words
            }
        }
    }

    private func bringSecrets(_ bring: PhoneSecretBring) {
        let picked = bringTicks(bring)
        guard !picked.isEmpty else { return }
        perform {
            pendingActionID = bring.pass
            defer { pendingActionID = nil }
            switch try await bring.bring(picked, decision: nil, home: session) {
            case .brought:
                host.chosen = true
                onSentChoice()
            case .refused(let words):
                problem = words
            }
        }
    }

    public func choose(_ action: PhoneJSON) {
        if PhoneSecretAsk.isKeep(action) {
            if let ask = PhoneSecretAsk.of(card) { keepSecrets(ask) }
            return
        }
        if PhoneSecretBring.isBring(action) {
            if let bring = PhoneSecretBring.of(card) { bringSecrets(bring) }
            return
        }
        let id = action["id"].text
        perform {
            pendingActionID = id
            defer { pendingActionID = nil }
            let snapshot = try await host.submissionReading()
            let reading = snapshot.value
            guard !action["default"].flag || reading["answered"] == reading["of"] else {
                throw PhoneRequestError(PhoneMessages.phoneCardsAnswerRequiredFirst())
            }
            let words = replyWords
            var answers = sendable(reading["answers"].list.filter { $0["name"].text != PhoneCardCopy.anythingElse })
            if !words.isEmpty { answers.append(PhoneCardHeld.written(words)) }
            let held = carry.holds ? PhoneCardHeld() : PhoneCardHeld(photos: photosBinding.wrappedValue, notes: notesBinding.wrappedValue)
            if replyWords == words { replyBinding.wrappedValue = "" }
            held.take(from: photosBinding, notesBinding)
            let sent = try await submitChange(
                .choose(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID),
                .act,
                [.string(card.id), action["id"], .string("chrome"), .object(held.value(answers: answers)),
                 card.submission(reading: reading, fresh: snapshot.fresh)],
                restore: held.restoring(words: words, replyBinding, photosBinding, notesBinding)
            )
            if sent {
                host.chosen = true
                onSentChoice()
            }
        }
    }

    public func pressNote() {
        perform {
            pendingActionID = "note-done"
            defer { pendingActionID = nil }
            let words = replyWords
            let held = carry.holds ? PhoneCardHeld() : PhoneCardHeld(photos: photosBinding.wrappedValue, notes: notesBinding.wrappedValue)
            var args: [PhoneJSON] = [.string(card.id), card.submission()]
            if !words.isEmpty || !held.isEmpty {
                args.append(.object(held.value(answers: words.isEmpty ? [] : [PhoneCardHeld.written(words)])))
            }
            if replyWords == words { replyBinding.wrappedValue = "" }
            held.take(from: photosBinding, notesBinding)
            let sent = try await submitChange(
                .close(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID),
                .noteDone,
                args,
                restore: held.restoring(words: words, replyBinding, photosBinding, notesBinding)
            )
            if sent {
                host.chosen = true
                onSentChoice()
            }
        }
    }

    public func sendReply() {
        perform {
            let text = replyBinding.wrappedValue
            let held = PhoneCardHeld(photos: photosBinding.wrappedValue, notes: notesBinding.wrappedValue)
            let attachedFiles = filesBinding.wrappedValue
            guard replyFits else { return }
            let snapshot = try await host.submissionReading()
            let reading = snapshot.value
            var payload: [String: PhoneJSON] = [
                "text": .string(text),
                "answers": .array(sendable(reading["answers"].list)),
            ]
            if let focus = session.projectFocus {
                payload["focusedProjectId"] = .string(focus)
            }
            if !attachedFiles.isEmpty {
                payload["files"] = .array(Self.serializedReplyFiles(attachedFiles))
            }
            held.add(to: &payload)
            if replyBinding.wrappedValue == text { replyBinding.wrappedValue = "" }
            held.take(from: photosBinding, notesBinding)
            filesBinding.wrappedValue = []
            model.setPointAt(false, for: card.id)
            let before = PhoneIntentLedger.captainMessages(session.threads[card.id])
            let replyLeaves = !card.value["holdsPlace"].flag && session.stack.count > 1
            let delivered = try await submitChange(
                .reply(card: card.id, text: PhoneCardNotes.sendingText(text, held.notes), before: before),
                .reply,
                [.string(card.id), .object(payload), card.submission(reading: reading, fresh: snapshot.fresh), .bool(replyLeaves)],
                restore: {
                    held.restoring(words: text, replyBinding, photosBinding, notesBinding)()
                    if filesBinding.wrappedValue.isEmpty {
                        filesBinding.wrappedValue = attachedFiles
                    }
                }
            )
            if delivered { onSentChoice() }
        }
    }

    public func putAside() {
        if card.value["ended"] != .null && (!replyWords.isEmpty || (carry != .nothing && !carry.holds)) {
            pressNote()
            return
        }
        perform {
            let sent: Bool
            if card.value["corner"] == .null {
                sent = try await submitChange(
                    .putAside(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID),
                    .minimize,
                    [.string(card.id), .bool(true)]
                )
            } else {
                let kind: PhoneIntent.Kind = card.value["corner"]["operation"] == .string("read")
                    ? .close(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID)
                    : .putAside(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID)
                sent = try await submitChange(kind, .close, [.string(card.id), card.submission()])
            }
            if sent { host.chosen = true }
        }
    }

    private func sendable(_ answers: [PhoneJSON]) -> [PhoneJSON] {
        guard !session.homeReadsSkips else { return answers }
        return answers.map { answer in
            guard case .object(var fields) = answer else { return answer }
            fields.removeValue(forKey: "skipped")
            return .object(fields)
        }
    }

    private func submitChange(
        _ kind: PhoneIntent.Kind,
        _ channel: PhoneCardRequest,
        _ args: [PhoneJSON],
        restore: (@MainActor () -> Void)? = nil
    ) async throws -> Bool {
        do {
            try await session.change(kind, channel, args, restore: restore)
            return true
        } catch {
            return false
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        let activeHost = host
        guard activeHost.beginChange() else { return }
        problem = nil
        Task { @MainActor in
            defer { activeHost.busy = false }
            do { try await operation() }
            catch { problem = error.localizedDescription }
        }
    }

    private func connectHost(_ target: CardWebHost? = nil) {
        let active = target ?? host
        active.aside = false
        factsHost?.aside = false
        active.onDrawn = {
            markSeen()
            syncNotes()
        }
        active.annotates = takesNotes
        active.onAnnotate = { note, box in
            guard takesNotes, !active.changing else { syncNotes(); return }
            if let activePick, !activePick.comment.isEmpty { syncNotes(); return }
            model.setPointAt(false, for: card.id)
            activePick = PhoneNotePick(note: note, box: box, queued: notesBinding.wrappedValue)
        }
        active.onAnnotationIdle = { syncNotes() }
        active.onPointExit = { model.setPointAt(false, for: card.id) }
        active.onLink = { url in openURL(url) }
        active.onDraft = onDraft
        active.onTask = onOpenTask
        active.onEntry = onOpenEntry
        active.onImage = { payload in picturePresentation = payload }
        active.onDemo = { payload in mediaPresentation = payload }
        active.onLog = { payload in logPresentation = payload }
        active.onEscape = {
            if findController.isOpen {
                findController.close(host: active)
            } else if model.maximized {
                model.maximized = false
                focusRouter?.isCardMaximized = false
            } else {
                focusRouter?.blurCardBodyAction?()
            }
        }
        active.onSound = { payload in
            if !card.isPast {
                CardSound.shared.play(card: card.id, payload: payload, session: session)
            }
        }
        active.onQuestioned = { step in
            if case .moved(let top, let height) = step {
                active.showQuestion(top: top, height: height, animated: !reduceMotion)
            }
        }
        syncNotes()
    }

    private func syncNotes() {
        guard takesNotes else {
            if host.drawn { host.annotate(mode: false, queued: [], current: nil) }
            return
        }
        host.annotate(mode: model.isPointAtActive(for: card.id) && activePick == nil, queued: notesBinding.wrappedValue, current: activePick?.note)
    }

    private func queueNote(send: Bool, pick: PhoneNotePick) {
        guard !host.changing else { return }
        let queue = PhoneCardNotes.queuing(pick.written, in: notesBinding.wrappedValue)
        notesBinding.wrappedValue = queue
        noteFailures[PhoneQueuedNotes.id(pick.note)] = nil
        activePick = nil
        if pick.note["span"] != .null {
            host.annotate(mode: model.isPointAtActive(for: card.id), queued: queue, current: nil, clearsSelection: true)
        }
        if send { sendReply() }
    }

    private func editNote(_ note: PhoneJSON) {
        Task { @MainActor in
            let result = await revealNote(note)
            switch result {
            case .revealed(let top, let height):
                noteFailures[PhoneQueuedNotes.id(note)] = nil
                activePick = PhoneNotePick(
                    note: note,
                    box: CGRect(x: 0, y: top, width: host.width, height: max(1, height)),
                    queued: notesBinding.wrappedValue
                )
            case .missing:
                noteFailures[PhoneQueuedNotes.id(note)] = PhoneCardCopy.staleNote
            case .unavailable:
                noteFailures[PhoneQueuedNotes.id(note)] = PhoneCardCopy.unavailableNote
            }
        }
    }

    private func revealNote(_ note: PhoneJSON) async -> CardWebHost.NoteReveal {
        let result = await host.reveal(note)
        if case .revealed(let top, let height) = result {
            revealedNote = (top, height, (revealedNote?.seq ?? 0) + 1)
        }
        return result
    }

    private func showFacts(_ facts: String) {
        guard factsHost == nil else { return }
        guard let strip = hostPool.factsHost(for: card, facts: facts, session: session) else { return }
        strip.onLink = { url in openURL(url) }
        strip.aside = false
        self.factsHost = strip
    }

    private func markSeen() {
        guard !card.isPast, host.drawn else { return }
        model.markRead(card)
        guard session.contact == "in-reach" else { return }
        session.markSeen(card)
    }

    private func readThread() {
        guard !card.isPast, session.contact == "in-reach" else { return }
        Task { @MainActor in
            try? await session.readThread(card.id)
        }
    }

    private func stepQuestion(_ step: Int, unpicked: Bool, keyboard: Bool) {
        Task { @MainActor in
            let res = await host.question(step: step, unpicked: unpicked, keyboard: keyboard)
            if case .moved(let top, let height) = res {
                host.showQuestion(top: top, height: height, animated: !reduceMotion)
            }
        }
    }

    private func syncZoom() {
        let scale = DesktopCardGeometry.zoomScale(for: textZoomDelta)
        host.updateTextScale(scale)
        factsHost?.updateTextScale(scale)
    }

    private func refreshFind() {
        Task { @MainActor in
            await findController.refresh(
                title: card.title,
                host: host,
                factsText: host.facts,
                threadMessages: messages.map(PhoneSentLine.words)
            )
        }
    }

    public static func serializedReplyFiles(_ files: [PastedTextItem]) -> [PhoneJSON] {
        files.map { item in
            .object([
                "name": .string(ComposerConstants.truncateUTF16(item.title, maxUnits: ComposerConstants.pasteFileNameMaxChars)),
                "text": .string(item.text),
            ])
        }
    }

    private func registerNoteDictationTarget() {
        guard let voiceController else { return }
        unregisterNoteDictationTarget(for: card.id)
        let target = DesktopCardDictationTarget(
            fieldID: .noteComment(card.id),
            onInsert: { [self] transcript in
                let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, var current = activePick else { return }
                current.comment = current.comment.isEmpty ? trimmed : "\(current.comment) \(trimmed)"
                activePick = current
            },
            onSubmit: { [self] in
                if let current = activePick {
                    queueNote(send: false, pick: current)
                }
            }
        )
        noteDictationTarget = target
        voiceController.fieldRegistry.register(target)
        voiceController.fieldRegistry.focusedField = .noteComment(card.id)
    }

    private func unregisterNoteDictationTarget(for cardID: String) {
        guard let target = noteDictationTarget else { return }
        voiceController?.fieldRegistry.unregister(.noteComment(cardID), target: target)
        noteDictationTarget = nil
    }
}

/// Inline reply bar shown in the card footer when the thread is collapsed (not open beside the card).
struct DesktopInlineReplyBar: View {
    let card: PhoneCard
    let session: ReadOnlySession
    @Binding var reply: String
    @Binding var notes: [PhoneJSON]
    @Binding var photos: [PhonePhoto]
    @Binding var files: [PastedTextItem]
    @Binding var pointAt: Bool
    let noteFailures: [String: String]
    let takesNotes: Bool
    let canSendReply: Bool
    let changing: Bool
    let hostDrawn: Bool
    let voiceController: VoiceController?
    let replyFocusRequestSeq: Int
    let onEditNote: @MainActor (PhoneJSON) -> Void
    let onRemoveNote: @MainActor (PhoneJSON) -> Void
    let onSendReply: @MainActor () -> Void

    @FocusState private var isFocused: Bool
    @State private var dictationTarget: DesktopCardDictationTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            if !notes.isEmpty {
                PhoneQueuedNotes(
                    notes: notes,
                    disabled: changing,
                    onEdit: onEditNote,
                    onRemove: onRemoveNote,
                    failures: noteFailures
                )
            }

            if !photos.isEmpty {
                PhonePhotoChips(photos: $photos, identifier: "inline-reply-photo-chip")
            }

            HStack(alignment: .bottom, spacing: DesignTokens.space1) {
                if takesNotes {
                    Button {
                        pointAt.toggle()
                        if pointAt { isFocused = false }
                    } label: {
                        PhoneSymbol.pointer.image
                            .resizable()
                            .frame(width: 16, height: 16)
                            .foregroundStyle(pointAt ? PhoneTheme.accent : PhoneTheme.secondary)
                            .frame(width: 28, height: 28)
                            .background { if pointAt { Circle().fill(PhoneTheme.accentDim) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(PhoneCardCopy.pointAt)
                    .accessibilityLabel(PhoneCardCopy.pointAt)
                    .accessibilityIdentifier("card-point-at")
                    .disabled(changing || !hostDrawn)
                }

                TextField(PhoneCardCopy.replyHint, text: $reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(DesignTokens.body)
                    .foregroundStyle(PhoneTheme.text)
                    .lineLimit(1...5)
                    .padding(.vertical, 6)
                    .padding(.leading, DesignTokens.space2)
                    .focused($isFocused)
                    .accessibilityLabel(PhoneMessages.cardThreadReplyField())
                    .accessibilityIdentifier("card-reply-field")
                    .onKeyPress(keys: [.return]) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        if canSendReply { onSendReply() }
                        return .handled
                    }

                Button(action: onSendReply) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PhoneTheme.onAccent)
                        .frame(width: 28, height: 28)
                        .background(canSendReply ? PhoneTheme.accent : PhoneTheme.muted, in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSendReply)
                .help(PhoneMessages.phoneCardsSendReply())
                .accessibilityLabel(PhoneMessages.phoneCardsSendReply())
                .accessibilityIdentifier("card-send-reply")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .phoneInput()
            .infinitaryFocusRing(focused: isFocused, cornerRadius: 22)
        }
        .onAppear {
            registerDictationTarget()
        }
        .onDisappear {
            session.cardDrafts.typing(card.id, false)
            if let target = dictationTarget {
                voiceController?.fieldRegistry.unregister(.cardReply(card.id), target: target)
                dictationTarget = nil
            }
        }
        .onChange(of: card.id) { oldID, newID in
            session.cardDrafts.typing(oldID, false)
            if let target = dictationTarget {
                voiceController?.fieldRegistry.unregister(.cardReply(oldID), target: target)
                dictationTarget = nil
            }
            registerDictationTarget()
            if isFocused {
                session.cardDrafts.typing(newID, true)
                voiceController?.fieldRegistry.focusedField = .cardReply(newID)
            }
        }
        .onChange(of: isFocused) { _, focused in
            session.cardDrafts.typing(card.id, focused)
            if focused {
                voiceController?.fieldRegistry.focusedField = .cardReply(card.id)
            } else if let target = dictationTarget,
                      voiceController?.fieldRegistry.isTopTarget(target, for: .cardReply(card.id)) == true,
                      voiceController?.fieldRegistry.focusedField == .cardReply(card.id) {
                voiceController?.fieldRegistry.focusedField = .main
            }
        }
        .onChange(of: replyFocusRequestSeq) { _, _ in
            isFocused = true
        }
    }

    private func registerDictationTarget() {
        guard let voiceController else { return }
        if let existing = dictationTarget {
            voiceController.fieldRegistry.unregister(existing.fieldID, target: existing)
            dictationTarget = nil
        }
        let cardID = card.id
        let target = DesktopCardDictationTarget(
            fieldID: .cardReply(cardID),
            onInsert: { transcript in
                let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                reply = reply.isEmpty ? trimmed : "\(reply) \(trimmed)"
            },
            onSubmit: {
                if canSendReply { onSendReply() }
            }
        )
        dictationTarget = target
        voiceController.fieldRegistry.register(target)
        if isFocused {
            session.cardDrafts.typing(cardID, true)
            voiceController.fieldRegistry.focusedField = .cardReply(cardID)
        }
    }
}

private struct ScrollSnapshot: Equatable {
    let offsetY: CGFloat
    let viewportHeight: CGFloat
    let contentHeight: CGFloat
}
