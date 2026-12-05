import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Root Home workflow view hosting `CrewOrbitSlot`, `FirstRunGateView`, `CardStackSlot`, `LastTurnStripView`,
/// `HomeConversationView`, `ComposerView`, `CommandSearchSheet`, and sidecar crash-recovery UI.
public struct HomeShellView<CrewSlot: CrewOrbitSlotProviding, CardSlot: CardStackSlotProviding>: View {
    public let appearance: PhoneAppearance
    public let localDoor: LocalDoorController
    public let sidecar: SidecarSupervisor
    public let gateStore: FirstRunGateStore
    public let composerStore: ComposerStore
    public let voiceController: VoiceController
    public let focusRouter: FocusRouter
    public let dispatcher: CommandDispatcher
    public let conversationStore: HomeConversationStore
    public let cardSlotModel: DesktopCardStackModel
    public let launchConfig: AppLaunchConfig
    public let messageContext: PhoneMessageContext
    public let onRestartSidecar: (@MainActor () async -> Void)?
    public let crewSlot: CrewSlot
    public let cardSlot: CardSlot

    @State private var isCommandSearchOpen = false
    @State private var isSettingsOpen = false
    @State private var responderMemory = ShellResponderMemory()
    @State private var activeCard: PhoneCard?
    @State private var stagePan = PanReading()
    @State private var isBrowsingStage = false
    @State private var selectedTaskSheet: PhoneTask?
    @State private var isRestartingSidecar = false
    @State private var sidecarRestartError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        appearance: PhoneAppearance,
        localDoor: LocalDoorController,
        sidecar: SidecarSupervisor,
        gateStore: FirstRunGateStore,
        composerStore: ComposerStore,
        voiceController: VoiceController,
        focusRouter: FocusRouter,
        dispatcher: CommandDispatcher,
        conversationStore: HomeConversationStore? = nil,
        cardSlotModel: DesktopCardStackModel? = nil,
        launchConfig: AppLaunchConfig = .fromEnvironment(),
        messageContext: PhoneMessageContext = PhoneMessageContext(),
        onRestartSidecar: (@MainActor () async -> Void)? = nil,
        crewSlot: CrewSlot,
        cardSlot: CardSlot
    ) {
        self.appearance = appearance
        self.localDoor = localDoor
        self.sidecar = sidecar
        self.gateStore = gateStore
        self.composerStore = composerStore
        self.voiceController = voiceController
        self.focusRouter = focusRouter
        self.dispatcher = dispatcher
        self.conversationStore = conversationStore ?? HomeConversationStore(session: localDoor.session)
        self.cardSlotModel = cardSlotModel ?? DesktopCardStackModel()
        self.launchConfig = launchConfig
        self.messageContext = messageContext
        self.onRestartSidecar = onRestartSidecar
        self.crewSlot = crewSlot
        self.cardSlot = cardSlot
    }

    private var showCards: Bool {
        !localDoor.session.stack.isEmpty
            || cardSlotModel.activePastCard != nil
            || cardSlotModel.loadingPastCardID != nil
            || cardSlotModel.unreadablePastCardID != nil
            || localDoor.session.showCardID != nil
    }

    private var isListening: Bool {
        voiceController.isRecording || !composerStore.draft.isEmpty || composerStore.hasChips
    }

    private var screenLabel: String {
        if showCards { return "Working" }      // i18n-exempt: HomeScreen stage label
        if isListening { return "Listening" }  // i18n-exempt: HomeScreen stage label
        return "Null state"                    // i18n-exempt: HomeScreen stage label
    }

    public var body: some View {
        ZStack {
            PhoneWindowLook(look: appearance.look, ownThemes: appearance.ownThemes)
                .frame(width: 0, height: 0)
            ShellWindowObserver(memory: responderMemory)
                .frame(width: 0, height: 0)

            VStack(spacing: 0) {
                topBar

                if let crashMessage = sidecarRecoveryMessage {
                    sidecarRecoveryBanner(message: crashMessage)
                        .padding(.horizontal, DesignTokens.space4)
                        .padding(.bottom, DesignTokens.space2)
                }

                GeometryReader { geo in
                    let gateActive = !showCards && gateStore.shown
                    let gateStageHeight = min(max(geo.size.height * 0.40, 210), 290)

                    ZStack(alignment: .top) {
                        crewStageView
                            .frame(
                                maxWidth: .infinity,
                                maxHeight: gateActive ? gateStageHeight : .infinity
                            )
                            .opacity(showCards ? 0 : 1)
                            .allowsHitTesting(!gateActive && !showCards)
                            .animation(reduceMotion ? nil : .easeOut(duration: DesignTokens.durSlow), value: showCards)
                            .animation(reduceMotion ? nil : .easeOut(duration: DesignTokens.durSlow), value: gateActive)

                        if gateActive {
                            VStack(spacing: 0) {
                                Color.clear
                                    .frame(height: gateStageHeight)
                                    .allowsHitTesting(false)
                                ScrollView {
                                    FirstRunGateView(store: gateStore)
                                        .padding(.bottom, DesignTokens.space4)
                                }
                                .scrollIndicators(.hidden)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        }

                        if showCards {
                            cardSlot.makeCardStackView(
                                session: localDoor.session,
                                dispatcher: dispatcher,
                                onActiveCardChanged: { card in
                                    activeCard = card
                                    syncComposerAndFocus()
                                }
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !conversationStore.isConversationOpen && !gateStore.shown {
                    LastTurnStripView(
                        store: conversationStore,
                        session: localDoor.session,
                        composerStore: composerStore,
                        cardsVisible: showCards,
                        isWindowFocused: localDoor.isWindowKey,
                        onOpenConversation: { roundId in
                            conversationStore.openConversation(atRoundId: roundId)
                        }
                    )
                    .padding(.horizontal, DesignTokens.space4)
                    .padding(.bottom, DesignTokens.space2)
                }

                ComposerView(
                    store: composerStore,
                    voiceController: voiceController,
                    focusRouter: focusRouter,
                    dictationKeyLabel: voiceController.keyStateMachine.targetKey.displayLabel,
                    onScrollCard: { delta in
                        focusRouter.scrollActiveCardAction?(delta)
                    }
                )
                .padding(.bottom, DesignTokens.space6)
                .padding(.horizontal, DesignTokens.space4)
            }

            if isCommandSearchOpen {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture { closeCommandSearch(restoreFocus: true) }
                CommandSearchSheet(
                    isPresented: commandSearchBinding,
                    dispatcher: dispatcher,
                    focusRouter: focusRouter
                )
            }
        }
        .phoneSceneBackdrop()
        .font(PhoneFont.body)
        .environment(messageContext)
        .environment(appearance)
        .environment(\.phoneColorTheme, appearance.look.traitValue)
        .accessibilityIdentifier("screen-label-\(screenLabel)")
        .sheet(isPresented: $isSettingsOpen) {
            MacSettingsSheetView(
                appearance: appearance,
                localDoor: localDoor,
                gateStore: gateStore,
                voiceController: voiceController,
                dispatcher: dispatcher,
                focusRouter: focusRouter,
                launchConfig: launchConfig,
                onClose: {
                    isSettingsOpen = false
                }
            )
            .environment(\.phoneColorTheme, appearance.look.traitValue)
        }
        .sheet(isPresented: Binding(
            get: { conversationStore.isConversationOpen },
            set: { if !$0 { conversationStore.closeConversation() } }
        )) {
            HomeConversationView(
                store: conversationStore,
                session: localDoor.session,
                onSelectCard: { cardID in
                    conversationStore.closeConversation()
                    cardSlotModel.openPastCard(id: cardID, session: localDoor.session)
                },
                onDismiss: {
                    conversationStore.closeConversation()
                }
            )
            .environment(\.phoneColorTheme, appearance.look.traitValue)
        }
        .sheet(item: $selectedTaskSheet) { task in
            TaskRecordSheetView(
                task: task,
                session: localDoor.session,
                onClose: { selectedTaskSheet = nil },
                onSelectCard: { cardID in
                    selectedTaskSheet = nil
                    cardSlotModel.openPastCard(id: cardID, session: localDoor.session)
                }
            )
            .environment(\.phoneColorTheme, appearance.look.traitValue)
        }
        .onAppear {
            syncComposerAndFocus()
            appearance.heard(localDoor.session.ownThemes, from: "local-door")
            dispatcher.onToggleCommandSearch = {
                toggleCommandSearch()
            }
            dispatcher.onOpenSettings = {
                isSettingsOpen = true
            }
            dispatcher.onOpenConversation = {
                conversationStore.openConversation()
            }
            dispatcher.onTakeBackLast = {
                guard localDoor.session.canTakeBack,
                      let newest = conversationStore.stripRounds.first,
                      let askId = PhoneTakeBack.revertible(newest) else {
                    return
                }
                Task { @MainActor in
                    _ = await conversationStore.takeBack(askId: askId, composerStore: composerStore)
                }
            }
            dispatcher.onAbandonVoiceRecording = {
                if voiceController.isRecording {
                    voiceController.abandonRecording()
                    return true
                }
                return false
            }
            focusRouter.closeCommandSearchAction = {
                closeCommandSearch(restoreFocus: true)
            }
            focusRouter.closeModalAction = {
                conversationStore.closeConversation()
                isSettingsOpen = false
            }
        }
        .onChange(of: gateStore.firstRun) { _, _ in
            syncComposerAndFocus()
        }
        .onChange(of: gateStore.shown) { wasShown, nowShown in
            if wasShown && !nowShown {
                CharacterCues.greetOnNextSight()
            }
            syncComposerAndFocus()
        }
        .onChange(of: showCards) { wasShowing, nowShowing in
            if wasShowing && !nowShowing {
                CharacterCues.fidgetOnNextSight()
            }
            syncComposerAndFocus()
        }
        .onChange(of: localDoor.session.stack.count) { _, _ in
            syncComposerAndFocus()
        }
        .onChange(of: localDoor.session.lastTurn?.askId) { _, _ in
            conversationStore.syncComposerFromLastTurn(localDoor.session.lastTurn, composerStore: composerStore)
        }
        .onChange(of: localDoor.session.lastTurn?.takenBack) { _, _ in
            conversationStore.syncComposerFromLastTurn(localDoor.session.lastTurn, composerStore: composerStore)
        }
        .onChange(of: composerStore.replacingAskId) { _, next in
            if next == nil {
                conversationStore.syncComposerFromLastTurn(localDoor.session.lastTurn, composerStore: composerStore)
            }
        }
        .onChange(of: localDoor.session.ownThemes) { _, themes in
            appearance.heard(themes, from: "local-door")
        }
        .onChange(of: conversationStore.isConversationOpen) { _, open in
            focusRouter.isModalOpen = open || isSettingsOpen
        }
        .onChange(of: isSettingsOpen) { _, open in
            focusRouter.isModalOpen = conversationStore.isConversationOpen || open
        }
        .onChange(of: messageContext.draft) { _, incoming in
            guard let incoming, !incoming.isEmpty else { return }
            let utf16Len = incoming.utf16.count
            composerStore.updateDraft(incoming, start: utf16Len, end: utf16Len, kind: .step)
            messageContext.draft = nil
            focusRouter.activateRegion(.composer)
        }
        .onChange(of: messageContext.pastCard) { _, cardID in
            guard let cardID, !cardID.isEmpty else { return }
            cardSlotModel.openPastCard(id: cardID, session: localDoor.session)
            messageContext.pastCard = nil
        }
        .onChange(of: messageContext.openTask) { _, taskKey in
            guard let taskKey, !taskKey.isEmpty else { return }
            openTaskByKey(taskKey)
            messageContext.openTask = nil
        }
        .onChange(of: sidecar.state) { _, nextState in
            if case .running = nextState {
                sidecarRestartError = nil
            }
        }
    }

    @ViewBuilder
    private var crewStageView: some View {
        if let desktopCrew = crewSlot as? DesktopCrewOrbitSlot {
            desktopCrew.makeCrewOrbitView(
                session: localDoor.session,
                cardsVisible: showCards,
                isListening: isListening,
                pan: stagePan,
                browsing: $isBrowsingStage,
                onSelectTask: { taskKey in openTaskByKey(taskKey) },
                onOpenTask: { task in selectedTaskSheet = task },
                onSelectCard: { cardID in cardSlotModel.openPastCard(id: cardID, session: localDoor.session) },
                onDismissKeyboard: { NSApp?.keyWindow?.makeFirstResponder(nil) }
            )
        } else {
            crewSlot.makeCrewOrbitView(
                session: localDoor.session,
                cardsVisible: showCards,
                onSelectTask: { taskKey in openTaskByKey(taskKey) }
            )
        }
    }

    private var sidecarRecoveryMessage: String? {
        switch sidecar.state {
        case .crashed(let status):
            let base = "Core process exited unexpectedly (status \(status))." // i18n-exempt: internal sidecar diagnostic
            if let sidecarRestartError { return "\(base) \(sidecarRestartError)" }
            return base
        case .failed(let message):
            return sidecarRestartError ?? message
        default:
            return sidecarRestartError
        }
    }

    private func sidecarRecoveryBanner(message: String) -> some View {
        HStack(spacing: DesignTokens.space3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(PhoneTheme.danger)
            Text(message)
                .font(DesignTokens.caption)
                .foregroundStyle(PhoneTheme.text)
                .lineLimit(2)
            Spacer(minLength: 0)
            let restartTitle = isRestartingSidecar ? "Restarting…" : "Restart Core" // i18n-exempt: pending M4B catalog pass
            let restartAction: @MainActor () -> Void = {
                guard !isRestartingSidecar else { return }
                isRestartingSidecar = true
                sidecarRestartError = nil
                Task { @MainActor in
                    defer { isRestartingSidecar = false }
                    if let onRestartSidecar {
                        await onRestartSidecar()
                    } else {
                        do {
                            try await localDoor.restartSidecar(supervisor: sidecar, config: launchConfig)
                        } catch {
                            sidecarRestartError = error.localizedDescription
                        }
                    }
                }
            }
            Button(action: restartAction) {
                Text(restartTitle)
                    .font(DesignTokens.caption)
            }
            .buttonStyle(PhoneChoiceStyle(.secondary))
            .disabled(isRestartingSidecar)
            .phoneAppKitButton(
                identifier: "sidecar-restart-button",
                title: restartTitle,
                action: restartAction
            ) // i18n-exempt: accessibility identifier
        }
        .padding(.horizontal, DesignTokens.space3)
        .padding(.vertical, DesignTokens.space2)
        .frame(maxWidth: DesignTokens.promptColumnWidth)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                .strokeBorder(PhoneTheme.danger.opacity(0.6))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidecar-recovery-banner") // i18n-exempt: accessibility identifier
    }

    private func openTaskByKey(_ taskKey: String) {
        if let found = localDoor.session.board?.tasks.first(where: { $0.key == taskKey || $0.id == taskKey }) {
            selectedTaskSheet = found
        }
    }

    private var topBar: some View {
        HStack(spacing: DesignTokens.space3) {
            Spacer()
            Text(localDoor.session.reach)
                .font(DesignTokens.micro)
                .foregroundStyle(localDoor.session.contact == "in-reach" ? PhoneTheme.ok : PhoneTheme.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(PhoneTheme.panel, in: Capsule())
                .overlay { Capsule().strokeBorder(PhoneTheme.line) }
                .accessibilityIdentifier("connection-reach-pill")

            Button {
                isSettingsOpen = true
            } label: {
                Image(systemName: "gearshape")
                    .font(DesignTokens.micro)
                    .foregroundStyle(PhoneTheme.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(PhoneTheme.line)
                    }
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel(PhoneMessages.commandSettingsOpen())
            .accessibilityIdentifier("open-settings-button") // i18n-exempt: accessibility identifier

            Button {
                toggleCommandSearch()
            } label: {
                Text("⌘K") // i18n-exempt: shortcut badge
                    .font(DesignTokens.micro)
                    .foregroundStyle(PhoneTheme.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(PhoneTheme.line)
                    }
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel(PhoneMessages.commandCommandsSearch())
        }
        .padding(.top, DesignTokens.space3)
        .padding(.horizontal, DesignTokens.space4)
        .frame(height: 40)
    }

    private var commandSearchBinding: Binding<Bool> {
        Binding(
            get: { isCommandSearchOpen },
            set: { next in
                if next {
                    openCommandSearch()
                } else {
                    closeCommandSearch(restoreFocus: true)
                }
            }
        )
    }

    private func toggleCommandSearch() {
        if isCommandSearchOpen {
            closeCommandSearch(restoreFocus: true)
        } else {
            openCommandSearch()
        }
    }

    private func openCommandSearch() {
        guard !isCommandSearchOpen else { return }
        let window = responderMemory.hostWindow ?? NSApp?.keyWindow
        let current = window?.firstResponder
        responderMemory.previousResponder = current
        responderMemory.wasComposerFocused = (current is InfinitaryNSTextView) || (focusRouter.activeRegion == .composer && !showCards)
        isCommandSearchOpen = true
        focusRouter.isCommandSearchOpen = true
    }

    private func closeCommandSearch(restoreFocus: Bool) {
        guard isCommandSearchOpen else { return }
        isCommandSearchOpen = false
        focusRouter.isCommandSearchOpen = false
        guard restoreFocus else {
            responderMemory.previousResponder = nil
            responderMemory.wasComposerFocused = false
            return
        }
        let targetWindow = responderMemory.hostWindow ?? NSApp?.keyWindow
        let saved = responderMemory.previousResponder
        let wasComposer = responderMemory.wasComposerFocused
        responderMemory.previousResponder = nil
        responderMemory.wasComposerFocused = false

        if let targetWindow, let saved, saved !== targetWindow {
            if let view = saved as? NSView {
                if view.window === targetWindow, targetWindow.makeFirstResponder(view) {
                    return
                }
            } else if targetWindow.makeFirstResponder(saved) {
                return
            }
        }
        if wasComposer {
            focusRouter.requestMainComposerFocus?()
        }
    }

    private func syncComposerAndFocus() {
        composerStore.isFirstRunGateOpen = gateStore.firstRun.gateOpen
        composerStore.hasFreshCheck = gateStore.firstRun.freshCheck != nil
        composerStore.isFirstRunHint = gateStore.firstRun.isFirstRunHint
        let resolvedActive = activeCard ?? (showCards ? cardSlotModel.activeCard(in: localDoor.session) : nil)
        let isPast = resolvedActive?.isPast == true
        composerStore.contextHints = ConverseContextHints(
            visibleCardId: isPast ? nil : resolvedActive?.id,
            taskId: resolvedActive?.taskID,
            pastCardId: isPast ? resolvedActive?.id : nil,
            focusedProjectId: localDoor.session.projectFocus
        )
        messageContext.cardsVisible = showCards
        messageContext.cardShown = showCards
        messageContext.card = resolvedActive.map { $0.isPast ? .past($0.id) : .current($0.id) }
        messageContext.projectFocus = localDoor.session.projectFocus
        focusRouter.setActiveCardPresent(showCards)
        focusRouter.setGateOpen(gateStore.firstRun.gateOpen)
    }
}

extension HomeShellView where CrewSlot == M4ACrewOrbitPlaceholder, CardSlot == M4ACardStackPlaceholder {
    public init(
        appearance: PhoneAppearance,
        localDoor: LocalDoorController,
        sidecar: SidecarSupervisor,
        gateStore: FirstRunGateStore,
        composerStore: ComposerStore,
        voiceController: VoiceController,
        focusRouter: FocusRouter,
        dispatcher: CommandDispatcher
    ) {
        self.init(
            appearance: appearance,
            localDoor: localDoor,
            sidecar: sidecar,
            gateStore: gateStore,
            composerStore: composerStore,
            voiceController: voiceController,
            focusRouter: focusRouter,
            dispatcher: dispatcher,
            conversationStore: nil,
            cardSlotModel: nil,
            launchConfig: .fromEnvironment(),
            onRestartSidecar: nil,
            crewSlot: M4ACrewOrbitPlaceholder(),
            cardSlot: M4ACardStackPlaceholder()
        )
    }
}

@MainActor
private final class ShellResponderMemory {
    weak var hostWindow: NSWindow?
    weak var previousResponder: NSResponder?
    var wasComposerFocused = false
}

private struct ShellWindowObserver: NSViewRepresentable {
    let memory: ShellResponderMemory

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.memory = memory
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.memory = memory
        if let window = nsView.window {
            memory.hostWindow = window
        }
    }

    final class ObserverView: NSView {
        weak var memory: ShellResponderMemory?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                memory?.hostWindow = window
            }
        }
    }
}
