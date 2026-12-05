import AppKit
import Darwin
import InfinitaryKit
import InfinitaryMacCore
import InfinitaryUI
import SwiftUI

@main
@MainActor
final class InfinitaryMacAppDelegate: NSObject, NSApplicationDelegate {
    private let launchConfig = AppLaunchConfig.fromEnvironment()
    private var appearance: PhoneAppearance!
    private let sidecar = SidecarSupervisor()
    private var localDoor: LocalDoorController!
    private var gateStore: FirstRunGateStore!
    private var composerStore: ComposerStore!
    private var conversationStore: HomeConversationStore!
    private var voiceController: VoiceController!
    private let cardSlotModel = DesktopCardStackModel()
    private let messageContext = PhoneMessageContext()
    private let focusRouter = FocusRouter()
    private let dispatcher = CommandDispatcher()

    private var mainWindowController: MainWindowController?
    private var overlayController = OverlayPanelController()
    private var menuBuilder: AppMenuBuilder?
    private var keyboardMonitor: WindowKeyboardMonitor?
    private var dictationMonitor: AppKitDictationKeyMonitor?
    private var signalCoordinator: SignalTerminationCoordinator?
    private var didTeardown = false
    private var isTearingDown = false
    private var hasPendingTerminateReply = false
    private var teardownTask: Task<Void, Never>?
    private var sidecarStartTask: Task<Void, Never>?

    static func main() {
        let app = NSApplication.shared
        let delegate = InfinitaryMacAppDelegate()
        app.delegate = delegate
        delegate.installSignalCoordinator()
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = FontRegistrar.registerBundledFonts()

        let defaults = launchConfig.makeUserDefaults()
        appearance = PhoneAppearance(defaults: defaults)
        localDoor = LocalDoorController(localDoorDirectory: launchConfig.localDoorDirectory)
        let gateTransport = LocalDoorFirstRunTransport(controller: localDoor)
        gateStore = FirstRunGateStore(transport: gateTransport)

        let composerTransport = LocalDoorComposerTransport(session: localDoor.session)
        composerStore = ComposerStore(transport: composerTransport)
        conversationStore = HomeConversationStore(session: localDoor.session)
        voiceController = VoiceController.makeDefault(config: launchConfig)

        localDoor.onReachedRefresh = { [weak self] in
            guard let self else { return }
            self.appearance.heard(self.localDoor.session.ownThemes, from: "local-door")
            await self.gateStore.refresh()
            await self.voiceController.refreshModelReadiness()
            await self.conversationStore.refreshStrip()
        }
        localDoor.onDictationSettingsChanged = { [weak self] settings in
            self?.voiceController.dictationEnabled = settings.enabled
            if let keyName = settings.key, let key = DictationKey(rawValue: keyName) {
                self?.voiceController.keyStateMachine.targetKey = key
            }
        }
        localDoor.addPushObserver { [weak self] channel, payload, replayed in
            self?.gateStore.handlePush(channel: channel, payload: payload)
            self?.conversationStore.handlePush(channel: channel, payload: payload, replayed: replayed)
        }
        localDoor.onLiveEvent = { [weak self] channel, payload in
            self?.conversationStore.handleLive(channel: channel, payload: payload)
        }

        let crewSlot = DesktopCrewOrbitSlot(
            onSelectCard: { [weak self] cardID in
                guard let self else { return }
                self.cardSlotModel.openPastCard(id: cardID, session: self.localDoor.session)
            }
        )
        let cardSlot = DesktopCardStackSlot(
            voiceController: voiceController,
            focusRouter: focusRouter,
            onOpenTask: { [weak self] taskKey in
                self?.openTaskFromCard(taskKey)
            },
            onDraft: { [weak self] text in
                guard let self else { return }
                let utf16Len = text.utf16.count
                self.composerStore.updateDraft(text, start: utf16Len, end: utf16Len, kind: .step)
                self.focusRouter.activateRegion(.composer)
            },
            model: cardSlotModel
        )

        let shellView = HomeShellView(
            appearance: appearance,
            localDoor: localDoor,
            sidecar: sidecar,
            gateStore: gateStore,
            composerStore: composerStore,
            voiceController: voiceController,
            focusRouter: focusRouter,
            dispatcher: dispatcher,
            conversationStore: conversationStore,
            cardSlotModel: cardSlotModel,
            launchConfig: launchConfig,
            messageContext: messageContext,
            onRestartSidecar: { [weak self] in
                await self?.restartSidecar()
            },
            crewSlot: crewSlot,
            cardSlot: cardSlot
        )

        let controller = MainWindowController(appearance: appearance, contentView: shellView)
        controller.onWindowFocusChanged = { [weak self] focused in
            self?.localDoor.setWindowFocused(focused)
        }
        mainWindowController = controller

        localDoor.onWindowFrontRequested = { [weak controller] in
            controller?.bringToFront()
        }

        setupMenus()
        setupKeyboardAndOverlay()

        if launchConfig.startInOverlay {
            toggleOverlay()
        } else {
            controller.showWindow(nil)
            controller.bringToFront()
        }

        guard !didTeardown, !isTearingDown else { return }

        if !launchConfig.noSidecar {
            let config = launchConfig
            let door = localDoor!
            let supervisor = sidecar
            sidecarStartTask = Task { @MainActor [weak self] in
                guard let self, !self.didTeardown, !self.isTearingDown, !Task.isCancelled else { return }
                do {
                    try await supervisor.start(config: config) { [weak self] _ in
                        guard let self, !self.didTeardown, !self.isTearingDown else { return }
                        door.startSession()
                    }
                    if self.didTeardown || self.isTearingDown || Task.isCancelled {
                        await supervisor.stop()
                    }
                } catch {
                    if !self.didTeardown, !self.isTearingDown, !Task.isCancelled {
                        door.startSession()
                    }
                }
                self.sidecarStartTask = nil
            }
        } else {
            localDoor.startSession()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if didTeardown {
            return .terminateNow
        }
        if !hasPendingTerminateReply {
            hasPendingTerminateReply = true
            Task { @MainActor [weak self] in
                await self?.performTeardownAsync()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        sidecarStartTask?.cancel()
        sidecarStartTask = nil

        if didTeardown {
            keyboardMonitor?.stop()
            dictationMonitor?.stop()
            localDoor?.stopSession()
            signalCoordinator?.uninstall()
            signalCoordinator = nil
            return
        }

        isTearingDown = true
        didTeardown = true
        keyboardMonitor?.stop()
        dictationMonitor?.stop()
        localDoor?.stopSession()
        signalCoordinator?.uninstall()
        signalCoordinator = nil

        if let pid = activeSidecarPIDForSynchronousTeardown() {
            let lockFileURL = launchConfig.userDataDirectory.appendingPathComponent("running.lock", isDirectory: false)
            SignalTerminationCoordinator.terminateProcessSynchronously(
                pid: pid,
                gracePeriodSeconds: 2.5,
                lockFileURL: lockFileURL
            )
        }
        isTearingDown = false
    }

    private func activeSidecarPIDForSynchronousTeardown() -> Int32? {
        switch sidecar.state {
        case .running(let pid):
            return pid > 0 ? pid : nil
        case .stopping:
            if let runPID = sidecar.lastDoorConfig?.run?.pid, runPID > 0 {
                return Int32(runPID)
            }
            if !launchConfig.noSidecar {
                let lockURL = launchConfig.userDataDirectory.appendingPathComponent("running.lock", isDirectory: false)
                if let raw = try? String(contentsOf: lockURL, encoding: .utf8),
                   let parsed = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                   parsed > 0 {
                    return parsed
                }
            }
            return nil
        case .idle, .starting, .stopped, .crashed, .failed:
            return nil
        }
    }

    private func installSignalCoordinator() {
        let coordinator = SignalTerminationCoordinator(
            signals: [SIGTERM, SIGINT],
            fallbackTimeout: 5.0,
            onFallbackTimeout: {
                Darwin.exit(0)
            },
            onTerminate: { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else {
                        Darwin.exit(0)
                    }
                    await self.performTeardownAsync()
                    if !NSApp.isRunning {
                        Darwin.exit(0)
                    }
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .seconds(2)) {
                        Darwin.exit(0)
                    }
                    NSApp.terminate(nil)
                }
            }
        )
        coordinator.install()
        signalCoordinator = coordinator
    }

    @MainActor
    private func performTeardownAsync() async {
        if didTeardown {
            return
        }
        if let existing = teardownTask {
            await existing.value
            return
        }
        isTearingDown = true
        sidecarStartTask?.cancel()
        sidecarStartTask = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.keyboardMonitor?.stop()
            self.dictationMonitor?.stop()
            self.localDoor?.stopSession()
            await self.sidecar.stop()
            self.signalCoordinator?.uninstall()
            self.signalCoordinator = nil
            self.didTeardown = true
            self.isTearingDown = false
            self.teardownTask = nil
        }
        teardownTask = task
        await task.value
    }

    private func setupMenus() {
        let handlers = AppMenuBuilder.Handlers(
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.dispatcher.dispatch(.settingsOpen, focusRouter: self.focusRouter)
            },
            onOpenCommandSearch: { [weak self] in
                guard let self else { return }
                self.dispatcher.dispatch(.commandsSearch, focusRouter: self.focusRouter)
            },
            onZoomIn: { [weak self] in
                guard let self else { return }
                self.dispatcher.dispatch(.sizeLarger, focusRouter: self.focusRouter)
            },
            onZoomOut: { [weak self] in
                guard let self else { return }
                self.dispatcher.dispatch(.sizeSmaller, focusRouter: self.focusRouter)
            },
            onZoomReset: { [weak self] in
                guard let self else { return }
                self.dispatcher.dispatch(.sizeReset, focusRouter: self.focusRouter)
            },
            onToggleOverlay: { [weak self] in
                self?.toggleOverlay()
            },
            onOpenFeedback: { [weak self] in
                self?.composerStore.draft = "/feedback " // i18n-exempt: slash command
                self?.focusRouter.activateRegion(.composer)
            },
            onShowMainWindow: { [weak self] in
                self?.mainWindowController?.bringToFront()
            }
        )
        let builder = AppMenuBuilder(handlers: handlers)
        menuBuilder = builder
        NSApp.mainMenu = builder.buildMainMenu()
    }

    private func setupKeyboardAndOverlay() {
        dispatcher.onToggleOverlay = { [weak self] in
            self?.toggleOverlay()
        }
        focusRouter.closeOverlayAction = { [weak self] in
            self?.overlayController.close()
            self?.focusRouter.isOverlayOpen = false
        }

        let kb = WindowKeyboardMonitor(dispatcher: dispatcher, focusRouter: focusRouter)
        kb.start()
        keyboardMonitor = kb

        let dict = AppKitDictationKeyMonitor(stateMachine: voiceController.keyStateMachine)
        dict.start()
        dictationMonitor = dict

        overlayController.configureHotKey { [weak self] in
            self?.toggleOverlay()
        }
    }

    private func toggleOverlay() {
        overlayController.toggle {
            DesktopCardStackSlot(
                voiceController: voiceController,
                focusRouter: focusRouter,
                onOpenTask: { [weak self] taskKey in
                    self?.openTaskFromCard(taskKey)
                },
                onDraft: { [weak self] text in
                    guard let self else { return }
                    let utf16Len = text.utf16.count
                    self.composerStore.updateDraft(text, start: utf16Len, end: utf16Len, kind: .step)
                    self.focusRouter.activateRegion(.composer)
                },
                model: cardSlotModel,
                isOverlaySurface: true
            ).makeCardStackView(
                session: localDoor.session,
                dispatcher: dispatcher,
                onActiveCardChanged: { [weak self] card in
                    self?.focusRouter.setActiveCardPresent(card != nil)
                }
            )
            .padding(DesignTokens.space4)
            .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                    .strokeBorder(PhoneTheme.lineStrong)
            }
            .environment(messageContext)
            .environment(appearance)
            .environment(\.phoneColorTheme, appearance.look.traitValue)
        }
        focusRouter.isOverlayOpen = overlayController.isOpen
    }

    private func openTaskFromCard(_ taskKey: String) {
        messageContext.openTask = taskKey
        mainWindowController?.bringToFront()
    }

    private func restartSidecar() async {
        guard !didTeardown, !isTearingDown else { return }
        guard !launchConfig.noSidecar else {
            localDoor.startSession()
            return
        }
        sidecarStartTask?.cancel()
        sidecarStartTask = nil
        do {
            try await localDoor.restartSidecar(supervisor: sidecar, config: launchConfig)
            if didTeardown || isTearingDown {
                await sidecar.stop()
            }
        } catch {
            if !didTeardown, !isTearingDown {
                localDoor.startSession()
            }
        }
    }
}
