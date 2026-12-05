import AppKit
import Carbon
import Foundation
import InfinitaryKit
import InfinitaryMacCore
import InfinitaryUI
import SwiftUI
import Testing
@preconcurrency import WebKit

@Suite("F11 Shell & Keyboard Sandbox-Safe E2E")
@MainActor
struct ShellAndKeyboardE2ETests {
    // F11-T1-01
    @Test func windowMaterialVisualEffectTokensAndWashParity() {
        let (_, defaults) = MacE2EPaths.makeIsolatedDefaults()
        let appearance = PhoneAppearance(defaults: defaults)
        appearance.look = .dark

        let darkPalette = DesignTokens.palette(for: .dark, systemIsDark: true)
        let lightPalette = DesignTokens.palette(for: .light, systemIsDark: false)
        let rosePalette = DesignTokens.palette(for: .theme(.rosePine), systemIsDark: true)

        let darkBg = darkPalette.background.usingColorSpace(.sRGB)
        let darkAccent = darkPalette.accent.usingColorSpace(.sRGB)
        let lightBg = lightPalette.background.usingColorSpace(.sRGB)
        let lightAccent = lightPalette.accent.usingColorSpace(.sRGB)
        #expect(abs((darkBg?.redComponent ?? 0) - 5.0 / 255.0) < 0.02)
        #expect(abs((darkAccent?.redComponent ?? 0) - 127.0 / 255.0) < 0.02)
        #expect(abs((lightBg?.redComponent ?? 0) - 238.0 / 255.0) < 0.02)
        #expect(abs((lightAccent?.blueComponent ?? 0) - 208.0 / 255.0) < 0.02)
        #expect(rosePalette.background == PhonePalette.rosePine.background)
        #expect(DesignTokens.washDefault == 0.40)
        #expect(DesignTokens.washSettingsFloor == 0.65)
        #expect(DesignTokens.durFast == 0.14)
        #expect(DesignTokens.durMedium == 0.24)
        #expect(DesignTokens.durSlow == 0.70)

        let controller = MainWindowController(appearance: appearance, contentView: Text("Home"))
        guard let window = controller.window else {
            Issue.record("MainWindowController created nil window")
            return
        }
        #expect(window.isOpaque == false)
        #expect(window.titleVisibility == .hidden)
        let visualEffect = window.contentView?.subviews.compactMap { $0 as? NSVisualEffectView }.first
        #expect(visualEffect != nil)
        #expect(visualEffect?.material == .underWindowBackground)
        #expect(visualEffect?.state == .active)
        #expect(visualEffect?.blendingMode == .behindWindow)

        let baseAlpha = controller.currentTintColor?.alpha ?? -1
        let expectedBaseAlpha = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1.0 : DesignTokens.washDefault
        #expect(abs(baseAlpha - expectedBaseAlpha) < 0.02)

        controller.setWashOpacity(DesignTokens.washSettingsFloor)
        let raisedAlpha = controller.currentTintColor?.alpha ?? -1
        let expectedRaised = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1.0 : DesignTokens.washSettingsFloor
        #expect(abs(raisedAlpha - expectedRaised) < 0.02)
    }

    // F11-T1-02
    @Test func commandSearchOpensGloballyFiltersAndExecutesCommand() async {
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        var commandSearchToggled = 0
        var settingsOpened = 0
        dispatcher.onToggleCommandSearch = {
            commandSearchToggled += 1
            focusRouter.isCommandSearchOpen.toggle()
        }
        dispatcher.onOpenSettings = {
            settingsOpened += 1
        }

        let matched = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_K),
            modifiers: [.command],
            isRepeat: false,
            isComposing: false
        )
        #expect(matched?.id == .commandsSearch)
        dispatcher.dispatch(.commandsSearch, focusRouter: focusRouter)
        #expect(commandSearchToggled == 1)
        #expect(focusRouter.isCommandSearchOpen == true)

        let filtered = KeyboardCommandCatalog.search("settings")
        #expect(filtered.contains(where: { $0.id == .settingsOpen }))

        var sheetOpen = true
        let sheet = CommandSearchSheet(
            isPresented: Binding(get: { sheetOpen }, set: { sheetOpen = $0 }),
            dispatcher: dispatcher,
            focusRouter: focusRouter
        )
        let hosting = NSHostingView(rootView: sheet)
        hosting.frame = NSRect(x: 0, y: 0, width: 520, height: 380)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width > 0)

        dispatcher.dispatch(.settingsOpen, focusRouter: focusRouter)
        #expect(settingsOpened == 1)
    }

    // F11-T1-03
    @Test func focusRoutingCommandLAndShiftCommandLPreserveDraftAndCaret() {
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let composer = ComposerStore()
        composer.updateDraft("hello world", start: 5, end: 5, kind: .step)

        let session = ReadOnlySession.sample()
        session.cardDrafts.type("card-1", words: "note")
        var composerFocusedCount = 0
        var cardReplyFocusedCount = 0

        focusRouter.activeCardPresent = true
        focusRouter.requestMainComposerFocus = { composerFocusedCount += 1 }
        focusRouter.requestCardReplyFocus = {
            cardReplyFocusedCount += 1
            focusRouter.activeRegion = .card
        }

        let replyChord = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_L),
            modifiers: [.command, .shift],
            isRepeat: false,
            isComposing: false
        )
        #expect(replyChord?.id == .focusCardReply)
        dispatcher.dispatch(.focusCardReply, focusRouter: focusRouter)
        #expect(cardReplyFocusedCount == 1)
        #expect(focusRouter.activeRegion == .card)
        #expect(session.cardDrafts.words["card-1"] == "note")
        #expect(composer.draft == "hello world")
        #expect(composer.selectionStart == 5)
        #expect(composer.selectionEnd == 5)

        let mainChord = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_L),
            modifiers: [.command],
            isRepeat: false,
            isComposing: false
        )
        #expect(mainChord?.id == .focusMainMessage)
        dispatcher.dispatch(.focusMainMessage, focusRouter: focusRouter)
        #expect(composerFocusedCount == 1)
        #expect(focusRouter.activeRegion == .composer)
        #expect(composer.draft == "hello world")
        #expect(composer.selectionStart == 5)
        #expect(composer.selectionEnd == 5)
        #expect(session.cardDrafts.words["card-1"] == "note")
    }

    // F11-T1-04
    @Test func f6AndShiftF6CycleFocusRegionsForwardBackwardAndWrap() {
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        focusRouter.gateOpen = false
        focusRouter.activeCardPresent = true
        focusRouter.activeRegion = .composer

        #expect(focusRouter.availableRegions == [.stage, .card, .composer])

        dispatcher.dispatch(.regionsNext, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .stage)
        dispatcher.dispatch(.regionsNext, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .card)
        dispatcher.dispatch(.regionsNext, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .composer)

        dispatcher.dispatch(.regionsPrevious, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .card)
        dispatcher.dispatch(.regionsPrevious, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .stage)
        dispatcher.dispatch(.regionsPrevious, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .composer)
    }

    // F11-T1-05
    @Test func sizingCommandsStepZoomDeltaMapScalesAndPersistAppearance() {
        let (suite, defaults) = MacE2EPaths.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let dispatcher = CommandDispatcher()
        let focusRouter = FocusRouter()

        #expect(dispatcher.textZoomDelta == 0)
        #expect(DesktopCardGeometry.zoomScale(for: 0) == 1.0)
        #expect(DesktopCardGeometry.dynamicTypeSize(for: 0) == .large)

        let plusSpec = KeyboardCommandCatalog.match(
            keyCode: UInt16(kVK_ANSI_Equal),
            modifiers: [.command],
            isRepeat: false,
            isComposing: false
        )
        #expect(plusSpec?.id == .sizeLarger)

        dispatcher.dispatch(.sizeLarger, focusRouter: focusRouter)
        #expect(dispatcher.textZoomDelta == 1)
        #expect(DesktopCardGeometry.zoomScale(for: 1) > 1.0)

        dispatcher.dispatch(.sizeLarger, focusRouter: focusRouter)
        #expect(dispatcher.textZoomDelta == 2)
        #expect(DesktopCardGeometry.dynamicTypeSize(for: 2) == .xxLarge)

        dispatcher.dispatch(.sizeSmaller, focusRouter: focusRouter)
        #expect(dispatcher.textZoomDelta == 1)

        dispatcher.dispatch(.sizeReset, focusRouter: focusRouter)
        #expect(dispatcher.textZoomDelta == 0)

        let appearance1 = PhoneAppearance(defaults: defaults)
        appearance1.look = .theme(.catppuccinMocha)
        let appearance2 = PhoneAppearance(defaults: UserDefaults(suiteName: suite)!)
        #expect(appearance2.look == .theme(.catppuccinMocha))
    }

    // F11-T1-06
    @Test func escapePriorityStackUnwindsStrictlyOneLayerPerPress() {
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        var order: [String] = []
        var voiceRecording = true

        dispatcher.onAbandonVoiceRecording = {
            guard voiceRecording else { return false }
            voiceRecording = false
            order.append("voice")
            return true
        }
        focusRouter.isCommandSearchOpen = true
        focusRouter.isViewerOpen = true
        focusRouter.isModalOpen = true
        focusRouter.isCardFindOpen = true
        focusRouter.isCardMaximized = true
        focusRouter.isCardBodyFocused = true
        focusRouter.isOverlayOpen = true

        focusRouter.closeCommandSearchAction = {
            order.append("commandSearch")
            focusRouter.isCommandSearchOpen = false
        }
        focusRouter.closeViewerAction = {
            order.append("viewer")
            focusRouter.isViewerOpen = false
        }
        focusRouter.closeModalAction = {
            order.append("modal")
            focusRouter.isModalOpen = false
        }
        focusRouter.closeCardFindAction = {
            order.append("cardFind")
            focusRouter.isCardFindOpen = false
        }
        focusRouter.restoreMaximizedCardAction = {
            order.append("maximized")
            focusRouter.isCardMaximized = false
        }
        focusRouter.blurCardBodyAction = {
            order.append("cardBody")
            focusRouter.isCardBodyFocused = false
        }
        focusRouter.closeOverlayAction = {
            order.append("overlay")
            focusRouter.isOverlayOpen = false
        }

        for _ in 0..<8 {
            dispatcher.dispatch(.escape, focusRouter: focusRouter)
        }
        #expect(order == [
            "voice",
            "commandSearch",
            "viewer",
            "modal",
            "cardFind",
            "maximized",
            "cardBody",
            "overlay",
        ])
    }

    // F11-T1-07
    @Test func focusRingModifierAndAccentGlowTokens() {
        let darkGlow = DesignTokens.accentGlow(colorScheme: .dark, theme: nil)
        let lightGlow = DesignTokens.accentGlow(colorScheme: .light, theme: nil)
        #expect(darkGlow != lightGlow)

        let outerView = Text("Pill")
            .infinitaryFocusRing(focused: true, cornerRadius: DesignTokens.pillRadius, inset: false)
        let insetView = Text("Card Body")
            .infinitaryFocusRing(focused: true, cornerRadius: DesignTokens.cardRadius, inset: true)
        let unfocusedView = Text("Plain")
            .infinitaryFocusRing(focused: false)

        let outerHost = NSHostingView(rootView: VStack { outerView; insetView; unfocusedView })
        outerHost.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        outerHost.layoutSubtreeIfNeeded()
        #expect(outerHost.fittingSize.width > 0)
        #expect(outerHost.fittingSize.height > 0)
    }

    // F11-T2-01
    @Test func commandRefusalsBlockFocusAndCardCommandsWhenUnavailable() {
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()

        focusRouter.gateOpen = true
        focusRouter.activeCardPresent = false
        focusRouter.isViewerOpen = false
        focusRouter.activeRegion = .gate

        dispatcher.dispatch(.focusMainMessage, focusRouter: focusRouter)
        #expect(dispatcher.lastNotice == "Connect a subscription first.")
        #expect(focusRouter.activeRegion == .gate)

        dispatcher.dispatch(.focusCardReply, focusRouter: focusRouter)
        #expect(dispatcher.lastNotice == "No card is currently shown.")

        focusRouter.activeCardPresent = true
        dispatcher.dispatch(.viewerSavePicture, focusRouter: focusRouter)
        #expect(dispatcher.lastNotice == "No picture is open.")
    }

    // F11-T2-02
    @Test func escapeAbandonsVoiceKeepingDraftAndDoesNotDismissDecisionCard() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f11-t2-02")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wavURL = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)

        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let composer = ComposerStore()
        composer.updateDraft("keep me", start: 7, end: 7, kind: .step)

        let recognizer = RecordingSpeechRecognizer(ready: true, response: "ignored")
        let voice = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: wavURL),
            speechRecognizer: recognizer
        )
        let target = HarnessDictationTarget { transcript in
            composer.applyDictatedTranscript(transcript)
        }
        voice.fieldRegistry.register(target)

        dispatcher.onAbandonVoiceRecording = {
            if voice.isRecording {
                voice.abandonRecording()
                return true
            }
            return false
        }

        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let decisionCard = try #require(session.stack.first(where: { !$0.actions.isEmpty }))

        let model = DesktopCardStackModel()
        model.selectedCardID = decisionCard.id
        focusRouter.activeCardPresent = true
        focusRouter.isCardBodyFocused = true
        focusRouter.isOverlayOpen = true
        focusRouter.blurCardBodyAction = { focusRouter.isCardBodyFocused = false }
        focusRouter.closeOverlayAction = { focusRouter.isOverlayOpen = false }

        let started = await voice.startRecording()
        #expect(started == true)
        #expect(voice.isRecording == true)
        #expect(voice.keyStateMachine.isRecording == true)

        dispatcher.dispatch(.escape, focusRouter: focusRouter)

        #expect(voice.isRecording == false)
        #expect(voice.keyStateMachine.isRecording == false)
        #expect(recognizer.transcribeCalls == 0)
        #expect(composer.draft == "keep me")
        #expect(focusRouter.isCardBodyFocused == true)
        #expect(focusRouter.isOverlayOpen == true)
        #expect(model.selectedCardID == decisionCard.id)
        #expect(session.stack.contains(where: { $0.id == decisionCard.id }))
        #expect(model.activeCard(in: session)?.id == decisionCard.id)
    }

    // F11-T2-03
    @Test func nonRepeatingCommandGuardAndIMECompositionBypass() {
        #expect(
            KeyboardCommandCatalog.match(
                keyCode: UInt16(kVK_ANSI_K),
                modifiers: [.command],
                isRepeat: true,
                isComposing: false
            ) == nil
        )
        #expect(
            KeyboardCommandCatalog.match(
                keyCode: UInt16(kVK_F6),
                modifiers: [],
                isRepeat: true,
                isComposing: false
            ) == nil
        )
        #expect(
            KeyboardCommandCatalog.match(
                keyCode: UInt16(kVK_ANSI_Equal),
                modifiers: [.command],
                isRepeat: true,
                isComposing: false
            )?.id == .sizeLarger
        )
        #expect(
            KeyboardCommandCatalog.match(
                keyCode: UInt16(kVK_ANSI_K),
                modifiers: [.command],
                isRepeat: false,
                isComposing: true
            ) == nil
        )
        #expect(
            KeyboardCommandCatalog.match(
                keyCode: UInt16(kVK_ANSI_L),
                modifiers: [.command],
                isRepeat: false,
                isComposing: true
            ) == nil
        )
    }

    // F11-T2-04
    @Test func f6SkipsComposerWhileGateOpenAndWrapsAtBoundaries() {
        let focusRouter = FocusRouter()
        focusRouter.setGateOpen(true)
        #expect(focusRouter.availableRegions == [.stage, .gate])
        #expect(!focusRouter.availableRegions.contains(.composer))
        #expect(focusRouter.activeRegion == .gate)

        focusRouter.cycleNext()
        #expect(focusRouter.activeRegion == .stage)
        focusRouter.cycleNext()
        #expect(focusRouter.activeRegion == .gate)
        focusRouter.cyclePrevious()
        #expect(focusRouter.activeRegion == .stage)

        focusRouter.setGateOpen(false)
        #expect(focusRouter.availableRegions == [.stage, .composer])
        #expect(focusRouter.activeRegion == .stage)
        focusRouter.cyclePrevious()
        #expect(focusRouter.activeRegion == .composer)
    }

    // F11-T2-05
    @Test func zoomDeltaClampsAtFloorAndCeilingAndWorksWhileGatedOrViewerOpen() {
        let dispatcher = CommandDispatcher()
        let focusRouter = FocusRouter()
        focusRouter.gateOpen = true
        focusRouter.isViewerOpen = true

        for _ in 0..<10 {
            dispatcher.dispatch(.sizeSmaller, focusRouter: focusRouter)
        }
        #expect(dispatcher.textZoomDelta == -4)
        #expect(dispatcher.lastNotice == nil)

        for _ in 0..<15 {
            dispatcher.dispatch(.sizeLarger, focusRouter: focusRouter)
        }
        #expect(dispatcher.textZoomDelta == 6)
        #expect(dispatcher.lastNotice == nil)

        dispatcher.dispatch(.sizeReset, focusRouter: focusRouter)
        #expect(dispatcher.textZoomDelta == 0)
    }

    // F11-T2-07
    @Test func reducedMotionAndOverlayGeometryContracts() {
        // Zero-duration reduceMotion path for LastTurnFadeClock and FirstRunGateStore
        let clock = LastTurnFadeClock(readingDuration: .zero, fadeDuration: .seconds(2))
        clock.sync(key: "round-2", readable: true, reduceMotion: true)
        #expect(clock.isHidden == true)
        #expect(clock.opacity == 0.0)

        let gateStore = FirstRunGateStore()
        gateStore.applyFirstRun(FirstRunView(gateOpen: true), reduceMotion: true)
        #expect(gateStore.shown == true)
        gateStore.applyFirstRun(FirstRunView(gateOpen: false), reduceMotion: true)
        #expect(gateStore.shown == false)
        #expect(gateStore.dissolving == false)

        // Overlay panel geometry + hotkey validator contracts
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let full = CGRect(x: 0, y: 0, width: 1000, height: 900)
        let ltr = OverlayGeometry.computePanelFrame(visibleFrame: visible, fullScreenFrame: full, isRTL: false)
        let rtl = OverlayGeometry.computePanelFrame(visibleFrame: visible, fullScreenFrame: full, isRTL: true)
        #expect(ltr.width == DesignTokens.overlayMinWidth)
        #expect(ltr.maxX == visible.maxX - DesignTokens.overlayTrailingInset)
        #expect(rtl.minX == visible.minX + DesignTokens.overlayTrailingInset)

        #expect(OverlayHotKeyValidator.isValid(OverlayHotKeyValidator.defaultChord))
        #expect(!OverlayHotKeyValidator.isValid(KeyChord(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.command], label: "⌘Q")))
        #expect(!OverlayHotKeyValidator.isValid(KeyChord(keyCode: UInt16(kVK_ANSI_A), modifiers: [.control], label: "⌃A")))
    }
}

@Suite("F11 Shell & Keyboard WebView E2E", .serialized)
@MainActor
struct ShellAndKeyboardWebViewE2ETests {
    private static func isWebViewFocused(_ webView: WKWebView, in window: NSWindow) -> Bool {
        guard let responderView = window.firstResponder as? NSView else { return false }
        return responderView === webView || responderView.isDescendant(of: webView)
    }

    // F11-T2-06
    @Test func commandSearchModalRestoresPreviousCardWebFocusAndOverlayPanelCyclesCleanly() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f11-t2-06")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (suite, defaults) = MacE2EPaths.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!session.stack.isEmpty)

        let controller = LocalDoorController(session: session)
        let sidecar = SidecarSupervisor()
        let gateStore = FirstRunGateStore(transport: MockFirstRunTransport())
        gateStore.applyFirstRun(FirstRunView(gateOpen: false), reduceMotion: true)
        let composerStore = ComposerStore(transport: MockComposerTransport())
        let voiceController = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
            speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "")
        )
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()

        let shellView = HomeShellView(
            appearance: PhoneAppearance(defaults: defaults),
            localDoor: controller,
            sidecar: sidecar,
            gateStore: gateStore,
            composerStore: composerStore,
            voiceController: voiceController,
            focusRouter: focusRouter,
            dispatcher: dispatcher,
            launchConfig: AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, noSidecar: true, isolated: true),
            crewSlot: DesktopCrewOrbitSlot(),
            cardSlot: DesktopCardStackSlot(voiceController: voiceController, focusRouter: focusRouter)
        )
        let (window, hosting) = MacE2EAccessibility.mountView(shellView, width: 1_120, height: 780)
        defer { MacE2EAccessibility.closeWindow(window, hosting: hosting) }

        let viewsMounted = await MacE2EAccessibility.waitUntil(pump: hosting) {
            MacE2EAccessibility.findTextView(in: hosting) != nil
                && MacE2EAccessibility.findWKWebView(in: hosting) != nil
        }
        #expect(viewsMounted == true)
        let textView = try #require(MacE2EAccessibility.findTextView(in: hosting))
        let webView = try #require(MacE2EAccessibility.findWKWebView(in: hosting))

        // 1. ComposerTextView -> ⌘K -> CommandSearchSheet takes focus -> Esc restores ComposerTextView
        #expect(window.makeFirstResponder(textView) == true)
        #expect(window.firstResponder === textView)

        dispatcher.dispatch(.commandsSearch, focusRouter: focusRouter)
        let composerSearchOpened = await MacE2EAccessibility.waitUntil(pump: hosting) {
            focusRouter.isCommandSearchOpen
                && MacE2EAccessibility.findTextField(placeholder: PhoneMessages.commandCommandsSearch(), in: hosting) != nil
                && window.firstResponder !== textView
        }
        #expect(composerSearchOpened == true)

        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        let composerRestored = await MacE2EAccessibility.waitUntil(pump: hosting) {
            !focusRouter.isCommandSearchOpen && window.firstResponder === textView
        }
        #expect(composerRestored == true)

        // 2. Card WKWebView -> ⌘K -> CommandSearchSheet takes focus -> Esc restores WKWebView
        let webFocused = await MacE2EAccessibility.waitUntil(timeout: .seconds(5), pump: hosting) {
            window.makeFirstResponder(webView) && Self.isWebViewFocused(webView, in: window)
        }
        #expect(webFocused == true)

        dispatcher.dispatch(.commandsSearch, focusRouter: focusRouter)
        let webSearchOpened = await MacE2EAccessibility.waitUntil(pump: hosting) {
            focusRouter.isCommandSearchOpen
                && MacE2EAccessibility.findTextField(placeholder: PhoneMessages.commandCommandsSearch(), in: hosting) != nil
                && !Self.isWebViewFocused(webView, in: window)
        }
        #expect(webSearchOpened == true)

        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        let webRestored = await MacE2EAccessibility.waitUntil(pump: hosting) {
            !focusRouter.isCommandSearchOpen && Self.isWebViewFocused(webView, in: window)
        }
        #expect(webRestored == true)

        // 3. OverlayPanelController cycles cleanly
        let overlay = OverlayPanelController()
        overlay.open(content: Text("Overlay"))
        #expect(overlay.isOpen == true)
        overlay.close()
        #expect(overlay.isOpen == false)
    }
}
