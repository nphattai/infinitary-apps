import AppKit
import Carbon
import InfinitaryKit
import InfinitaryUI
import SwiftUI
import Testing
@testable import InfinitaryMacCore

@Suite("F11 Shell & Keyboard")
struct ShellAndKeyboardTests {
    @Test func designTokensResolveDarkLightAndColorThemes() {
        let darkPalette = DesignTokens.palette(for: .dark, systemIsDark: false)
        let lightPalette = DesignTokens.palette(for: .light, systemIsDark: true)
        let rosePalette = DesignTokens.palette(for: .theme(.rosePine), systemIsDark: false)

        #expect(darkPalette.background != lightPalette.background)
        #expect(rosePalette.background == PhonePalette.rosePine.background)
        #expect(DesignTokens.overlayMinWidth == 608)
        #expect(DesignTokens.promptHeight == 52)
        #expect(DesignTokens.promptRadius == 26)
    }

    @Test func launchConfigHonorsIsolatedArgsAndEnv() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("inf-mac-launch-\(UUID().uuidString)", isDirectory: true)
        let cfg = AppLaunchConfig.fromEnvironment(
            arguments: ["InfinitaryMac", "--user-data-dir", tmp.path, "--beside-door", "--no-sidecar", "--overlay"],
            environment: ["HOME": tmp.path, "CFFIXED_USER_HOME": tmp.path]
        )

        #expect(cfg.userDataDirectory == tmp.standardizedFileURL)
        #expect(cfg.localDoorDirectory == tmp.standardizedFileURL.appendingPathComponent("local-door", isDirectory: true))
        #expect(cfg.besideDoor == true)
        #expect(cfg.noSidecar == true)
        #expect(cfg.startInOverlay == true)
        #expect(cfg.isolated == true)
        #expect(cfg.defaultsSuiteName != nil)
    }

    @Test func bundledFontsRegisterCleanly() {
        _ = FontRegistrar.registerBundledFonts()
        let spaceGrotesk = Bundle.module.url(forResource: "SpaceGrotesk", withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.module.url(forResource: "SpaceGrotesk", withExtension: "ttf")
        let jetBrains = Bundle.module.url(forResource: "JetBrainsMono", withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.module.url(forResource: "JetBrainsMono", withExtension: "ttf")
        #expect(spaceGrotesk != nil)
        #expect(jetBrains != nil)
    }

    @Test func keyboardCatalogHasNoDuplicateChordsInSameContext() {
        var seen: [KeyContext: Set<KeyChord>] = [:]
        for spec in KeyboardCommandCatalog.all {
            for chord in spec.defaultChords {
                let inserted = seen[spec.context, default: []].insert(chord).inserted
                #expect(inserted, "Duplicate default chord \(chord.label) in context \(spec.context)")
            }
        }
    }

    @Test func imeCompositionSuppressesAllWindowShortcuts() {
        let matched = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_K),
            modifiers: [.command],
            isRepeat: false,
            isComposing: true
        )
        #expect(matched == nil)
    }

    @Test func nonRepeatingCommandsIgnoreKeyRepeatWhileZoomRepeats() {
        let nonRepeat = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_K),
            modifiers: [.command],
            isRepeat: true,
            isComposing: false
        )
        #expect(nonRepeat == nil)

        let repeatZoom = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_Equal),
            modifiers: [.command],
            isRepeat: true,
            isComposing: false
        )
        #expect(repeatZoom?.id == .sizeLarger)
    }

    @Test func escapePriorityChainFollowsExactOrder() {
        #expect(
            KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: true,
                modalOpen: true,
                cardFindOpen: true,
                cardMaximized: true,
                cardFocused: true,
                overlayOpen: true
            ) == .closeCommandSearch
        )
        #expect(
            KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: false,
                modalOpen: true,
                cardFindOpen: true,
                cardMaximized: true,
                cardFocused: true,
                overlayOpen: true
            ) == .closeModal
        )
        #expect(
            KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: false,
                modalOpen: false,
                cardFindOpen: true,
                cardMaximized: true,
                cardFocused: true,
                overlayOpen: true
            ) == .closeCardFind
        )
        #expect(
            KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: false,
                modalOpen: false,
                cardFindOpen: false,
                cardMaximized: true,
                cardFocused: true,
                overlayOpen: true
            ) == .restoreMaximizedCard
        )
        #expect(
            KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: false,
                modalOpen: false,
                cardFindOpen: false,
                cardMaximized: false,
                cardFocused: true,
                overlayOpen: true
            ) == .blurCardBody
        )
        #expect(
            KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: false,
                modalOpen: false,
                cardFindOpen: false,
                cardMaximized: false,
                cardFocused: false,
                overlayOpen: true
            ) == .closeOverlay
        )
        #expect(
            KeyboardCommandCatalog.resolveEscapePriority(
                commandSearchOpen: false,
                modalOpen: false,
                cardFindOpen: false,
                cardMaximized: false,
                cardFocused: false,
                overlayOpen: false
            ) == .none
        )
    }

    @MainActor
    @Test func focusRegionCyclingAndCardRefusal() {
        let router = FocusRouter()
        router.gateOpen = true
        router.activeCardPresent = false
        #expect(router.availableRegions == [.stage, .gate])

        router.activeRegion = .stage
        router.cycleNext()
        #expect(router.activeRegion == .gate)
        router.cycleNext()
        #expect(router.activeRegion == .stage)
        router.cyclePrevious()
        #expect(router.activeRegion == .gate)

        let dispatcher = CommandDispatcher()
        dispatcher.dispatch(.focusMainMessage, focusRouter: router)
        #expect(dispatcher.lastNotice != nil)

        router.setGateOpen(false)
        #expect(router.availableRegions == [.stage, .composer])

        router.setActiveCardPresent(true)
        #expect(router.availableRegions == [.stage, .card, .composer])
        router.activateRegion(.card)
        #expect(router.activeRegion == .card)
        router.setActiveCardPresent(false)
        #expect(router.activeRegion == .composer)

        dispatcher.dispatch(.cardsFind, focusRouter: router)
        #expect(dispatcher.lastNotice != nil)
    }

    @MainActor
    @Test func newHomeConversationAndTakeBackCommandsAreRegisteredAndDispatched() {
        let replySpec = KeyboardCommandCatalog.spec(for: .firstmateReply)
        #expect(replySpec?.id.rawValue == "firstmate.reply")
        #expect(replySpec?.defaultChords.isEmpty == true)

        let takeBackSpec = KeyboardCommandCatalog.spec(for: .messageTakeBack)
        #expect(takeBackSpec?.id.rawValue == "message.take-back")
        #expect(takeBackSpec?.defaultChords.isEmpty == true)

        let router = FocusRouter()
        let dispatcher = CommandDispatcher()
        var openedConversation = false
        var tookBack = false
        dispatcher.onOpenConversation = { openedConversation = true }
        dispatcher.onTakeBackLast = { tookBack = true }

        dispatcher.dispatch(.firstmateReply, focusRouter: router)
        dispatcher.dispatch(.messageTakeBack, focusRouter: router)
        #expect(openedConversation == true)
        #expect(tookBack == true)
    }

    @MainActor
    @Test func slotsRenderWithSampleSession() {
        let session = ReadOnlySession.sample()
        let dispatcher = CommandDispatcher()
        let crewView = M4ACrewOrbitPlaceholder().makeCrewOrbitView(session: session, cardsVisible: false, onSelectTask: { _ in })
        let crewHost = NSHostingView(rootView: crewView)
        crewHost.layoutSubtreeIfNeeded()
        #expect(crewHost.fittingSize.width >= DesignTokens.mateFrame)
        #expect(crewHost.fittingSize.height >= DesignTokens.mateFrame)

        var activeCards: [PhoneCard?] = []
        let cardView = M4ACardStackPlaceholder().makeCardStackView(
            session: session,
            dispatcher: dispatcher,
            onActiveCardChanged: { activeCards.append($0) }
        )
        let cardHost = NSHostingView(rootView: cardView)
        cardHost.layoutSubtreeIfNeeded()
        #expect(cardHost.fittingSize.width >= 0)
        #expect(cardHost.fittingSize.height >= 0)
    }

    @Test func viewerCommandsAreFilteredWhenViewerIsClosed() {
        let closedMatch = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_S),
            modifiers: [.command],
            isRepeat: false,
            isComposing: false,
            viewerOpen: false
        )
        #expect(closedMatch == nil)

        let openMatch = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_S),
            modifiers: [.command],
            isRepeat: false,
            isComposing: false,
            viewerOpen: true
        )
        #expect(openMatch?.id == .viewerSavePicture)
    }

    @MainActor
    @Test func focusRouterDefaultsToGateWhenGateOpensAndRestoresComposerWhenClosed() {
        let router = FocusRouter()
        #expect(router.activeRegion == .composer)
        router.setGateOpen(true)
        #expect(router.activeRegion == .gate)
        router.setGateOpen(false)
        #expect(router.activeRegion == .composer)
    }

    @MainActor
    @Test func mainWindowControllerLiveUpdatesTintOnAppearanceChange() async throws {
        let suiteName = "inf-mac-window-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appearance = PhoneAppearance(defaults: defaults)
        appearance.look = .dark
        let controller = MainWindowController(appearance: appearance, contentView: Text("Home"))
        #expect(controller.scenePhaseState.phase == .background)
        controller.updateScenePhase()
        #expect(controller.scenePhaseState.phase == .background)
        let darkTint = controller.currentTintColor

        appearance.look = .light
        try await Task.sleep(for: .milliseconds(50))
        let lightTint = controller.currentTintColor
        #expect(darkTint != nil)
        #expect(lightTint != nil)
        #expect(darkTint != lightTint)
    }

    @MainActor
    @Test func viewerSavePictureAndPointAtRouteThroughFocusRouterWhenViewerIsOpen() async {
        let router = FocusRouter()
        let dispatcher = CommandDispatcher()

        var savedPictureCount = 0
        var viewerPointAtCount = 0
        var cardListenerCommands: [KeyboardCommandID] = []

        router.activeCardPresent = true
        router.isViewerOpen = true
        router.saveViewerPictureAction = { savedPictureCount += 1 }
        router.toggleViewerPointAtAction = { viewerPointAtCount += 1 }
        let token = dispatcher.registerCardHandler { cardListenerCommands.append($0) }
        defer { dispatcher.unregisterCardHandler(token) }

        dispatcher.dispatch(.viewerSavePicture, focusRouter: router)
        dispatcher.dispatch(.cardsPointAt, focusRouter: router)
        #expect(savedPictureCount == 1)
        #expect(viewerPointAtCount == 1)
        #expect(cardListenerCommands.isEmpty)

        router.isViewerOpen = false
        dispatcher.dispatch(.cardsPointAt, focusRouter: router)
        #expect(viewerPointAtCount == 1)
        #expect(cardListenerCommands == [.cardsPointAt])
    }

    @MainActor
    @Test func settingsOpenDispatchesAndSettingsSheetLayoutsCleanly() {
        let suiteName = "inf-mac-settings-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appearance = PhoneAppearance(defaults: defaults)
        let config = AppLaunchConfig.fromEnvironment(arguments: [], environment: [:])
        let localDoor = LocalDoorController(localDoorDirectory: config.localDoorDirectory)
        let gateStore = FirstRunGateStore()
        let voiceController = VoiceController.makeDefault(config: config)
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()

        var opened = 0
        dispatcher.onOpenSettings = { opened += 1 }
        dispatcher.dispatch(.settingsOpen, focusRouter: focusRouter)
        #expect(opened == 1)

        let sheetView = MacSettingsSheetView(
            appearance: appearance,
            localDoor: localDoor,
            gateStore: gateStore,
            voiceController: voiceController,
            dispatcher: dispatcher,
            focusRouter: focusRouter,
            launchConfig: config,
            onClose: {}
        )
        let host = NSHostingView(rootView: sheetView)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width >= 680)
        #expect(host.fittingSize.height >= 500)
    }
}
