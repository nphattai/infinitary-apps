import AppKit
import AVFoundation
import Carbon
import Darwin
import Foundation
import InfinitaryKit
import InfinitaryUI
import SwiftUI
import Testing
@testable import InfinitaryMacCore

@Suite("F15 Home Workflow Smoke", .serialized)
@MainActor
struct HomeWorkflowSmokeTests {
    // MARK: - Helpers

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func writeTestWav(to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let frameCount = AVAudioFrameCount(16_000 * 0.6)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let ptr = buffer.floatChannelData![0]
        for i in 0..<Int(frameCount) {
            ptr[i] = 0.2 * sinf(2.0 * Float.pi * 440.0 * Float(i) / 16_000.0)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private static func makeRiskCard(
        id: String = "smoke-card-1",
        isPast: Bool = false
    ) throws -> PhoneCard {
        var fields: [String: PhoneJSON] = [
            "id": .string(id),
            "title": .string("Deploy release candidate"),
            "author": .string("crewmate"),
            "body": .string("<p>Verify risk radar and desktop controls for alpha release.</p>"),
            "taskId": .string("task-smoke-1"),
            "actions": .array([
                .object(["id": .string("approve"), "label": .string("Approve"), "default": .bool(true)]),
                .object(["id": .string("decline"), "label": .string("Decline"), "variant": .string("ghost")]),
            ]),
            "risk": .object([
                "declared": .object([
                    "blast": .object(["level": .string("low"), "why": .string("Scoped to shell")]),
                    "behavior": .object(["level": .string("medium"), "why": .string("Wires Home workflow")]),
                    "undo": .object(["level": .string("low"), "why": .string("Revertible")]),
                    "evidence": .object(["level": .string("low"), "why": .string("Smoke tests")]),
                    "sensitivity": .object(["level": .string("low"), "why": .string("No secrets")]),
                    "novelty": .object(["level": .string("medium"), "why": .string("New desktop stack")]),
                    "deps": .object(["level": .string("low"), "why": .string("Existing packages")]),
                ])
            ]),
        ]
        if isPast {
            fields["ending"] = .object([
                "how": .string("chose"),
                "actionId": .string("approve"),
                "label": .string("Approve"),
                "at": .number(1_760_000_000_000),
            ])
            fields["answers"] = .array([
                .object(["name": .string("anything_else"), "values": .array([]), "written": .string("Verified")])
            ])
            fields["messages"] = .array([
                .object(["who": .string("captain"), "text": .string("Looks solid"), "at": .number(1_760_000_000_000)])
            ])
        }
        return try PhoneCard(.object(fields))
    }

    // MARK: - Smoke 1: In-Sandbox Shell + Voice + Composer + Conversation + TakeBack

    @Test func homeShellVoiceListeningComposerConversationAndTakeBackSmoke() async throws {
        let tmp = try Self.makeTempDir(prefix: "inf-smoke-shell")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let wavURL = tmp.appendingPathComponent("voice-smoke.wav")
        try Self.writeTestWav(to: wavURL)

        let defaultsSuite = "inf-smoke-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let appearance = PhoneAppearance(defaults: defaults)
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let localDoor = LocalDoorController(session: session)
        let sidecar = SidecarSupervisor()
        let gateStore = FirstRunGateStore()
        let composerTransport = LocalDoorComposerTransport(session: session)
        let composerStore = ComposerStore(transport: composerTransport)
        let conversationStore = HomeConversationStore(session: session)
        let cardSlotModel = DesktopCardStackModel()
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()

        let voiceController = VoiceController.makeDefault(
            config: AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true),
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "1",
                "INFINITARY_TEST_AUDIO_WAV": wavURL.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "Check the release checklist",
            ]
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
            crewSlot: DesktopCrewOrbitSlot(),
            cardSlot: DesktopCardStackSlot(
                voiceController: voiceController,
                focusRouter: focusRouter,
                model: cardSlotModel
            )
        )

        let hosting = NSHostingView(rootView: shellView)
        hosting.frame = NSRect(x: 0, y: 0, width: 1_280, height: 864)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width > 0)
        await Task.yield()

        // Null state -> Listening via VoiceController -> ComposerStore.draft
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: false, isListening: false) == "Null state")
        #expect(await voiceController.startRecording() == true)
        #expect(voiceController.isRecording == true)
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: false, isListening: voiceController.isRecording) == "Listening")

        let transcript = await voiceController.acceptRecording(held: true)
        #expect(transcript == "Check the release checklist")
        #expect(composerStore.draft == "Check the release checklist")
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: false, isListening: !composerStore.draft.isEmpty) == "Listening")

        // Submit through LocalDoorComposerTransport -> ReadOnlySession.sample()
        let sent = await composerStore.submit()
        #expect(sent == true)
        #expect(composerStore.draft.isEmpty)

        // Sync conversation store & render LastTurnStripView + HomeConversationView
        conversationStore.syncComposerFromLastTurn(session.lastTurn, composerStore: composerStore)
        await conversationStore.refreshStrip()

        let stripHost = NSHostingView(
            rootView: LastTurnStripView(
                store: conversationStore,
                session: session,
                composerStore: composerStore,
                cardsVisible: false,
                isWindowFocused: true
            )
            .environment(\.phoneColorTheme, appearance.look.traitValue)
        )
        stripHost.frame = NSRect(x: 0, y: 0, width: 560, height: 120)
        stripHost.layoutSubtreeIfNeeded()
        #expect(stripHost.fittingSize.height > 0)
        await Task.yield()

        // Open conversation via command dispatcher (.firstmateReply) and render both tabs
        dispatcher.onOpenConversation = { conversationStore.openConversation() }
        dispatcher.dispatch(.firstmateReply, focusRouter: focusRouter)
        #expect(conversationStore.isConversationOpen == true)

        conversationStore.conversationTab = .everything
        let convEverythingHost = NSHostingView(
            rootView: HomeConversationView(
                store: conversationStore,
                session: session,
                onSelectCard: { _ in },
                onDismiss: { conversationStore.closeConversation() }
            )
        )
        convEverythingHost.frame = NSRect(x: 0, y: 0, width: 620, height: 680)
        convEverythingHost.layoutSubtreeIfNeeded()

        conversationStore.conversationTab = .cards
        convEverythingHost.layoutSubtreeIfNeeded()
        conversationStore.closeConversation()
        #expect(conversationStore.isConversationOpen == false)

        // Edit round -> sets replacingAskId; clearing draft clears replacingAskId = nil
        let nowMs = Date().timeIntervalSince1970 * 1000
        let lastTurn = try JSONDecoder().decode(
            PhoneLastTurn.self,
            from: Data("""
            {
              "you": "Original question",
              "askId": "ask-edit-1",
              "sentAt": \(nowMs)
            }
            """.utf8)
        )
        let sampleRound = try #require(PhoneConversation.strip(turn: lastTurn, page: nil, readAt: nil).first)
        conversationStore.editRound(sampleRound, composerStore: composerStore)
        #expect(composerStore.draft == "Original question")
        #expect(composerStore.replacingAskId == "ask-edit-1")
        composerStore.draft = ""
        #expect(composerStore.replacingAskId == nil)

        // Verify PhoneTakeBackResult decoding compatibility on LocalDoorComposerTransport
        let holdsJson = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"withdrawn"}"#.utf8))
        let alreadyJson = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"refused","reason":"taken-back"}"#.utf8))
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(holdsJson) == true)
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(alreadyJson) == true)
    }

    // MARK: - Smoke 2: Card Stack, App-Frame, RiskChart, CardFind, Thread, PastCard, KeyDown & 6-Level Esc

    @Test func desktopCardStackWebHostFindRiskChartThreadPastCardAndFocusEscSmoke() async throws {
        let jsURL = CardAssets.resourceURL(for: "CardHost.generated", withExtension: "js")
        #expect(jsURL != nil)

        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }

        let riskCard = try Self.makeRiskCard(id: "smoke-risk-card", isPast: false)
        let pastCard = try Self.makeRiskCard(id: "smoke-past-card", isPast: true)

        // M3C INSET_SPACER contract: RiskChart cards must pass non-nil bodyInset at CardWebHost init
        let initialInset = RiskRadarGeometry.compute().bodyInset
        let riskHost = CardWebHost(
            card: riskCard,
            session: session,
            fill: .array([]),
            desktopMode: true,
            bodyInset: initialInset
        )
        #expect(riskHost.desktopMode == true)
        #expect(riskHost.bodyInset == initialInset)

        // Live inset update from RiskChartView measurement
        riskHost.updateInset(RiskRadarGeometry.bodyInset(for: CGSize(width: 240, height: 128)))
        #expect(riskHost.bodyInset == CGSize(width: 256, height: 89))
        riskHost.close()

        // CardFindController partition + find bar rendering
        let findController = CardFindController()
        findController.open()
        findController.query = "alpha"
        let partition = CardFindController.computePartition(
            query: findController.query,
            title: riskCard.title,
            bodyText: "Verify risk radar and desktop controls for alpha release.",
            factsText: "alpha branch ready",
            threadMessages: ["Checking alpha details"],
            currentIndex: 0
        )
        #expect(partition.totalCount == 3)

        // CardWebView / CardBodyView keyDown parity: bare 1-9 & Return stay unconsumed by WindowKeyboardMonitor
        for digitKey in [kVK_ANSI_1, kVK_ANSI_5, kVK_ANSI_9, kVK_Return] {
            #expect(
                KeyboardCommandCatalog.match(
                    keyCode: UInt16(digitKey),
                    modifiers: [],
                    isRepeat: false,
                    isComposing: false
                ) == nil
            )
        }
        #expect(
            KeyboardCommandCatalog.match(
                keyCode: UInt16(kVK_ANSI_1),
                modifiers: [.command],
                isRepeat: false,
                isComposing: false
            )?.id == .cardsChoice1
        )

        // DesktopCardStackSlot + DesktopCardThreadView + DictationFieldRegistry + PastCardView
        let model = DesktopCardStackModel()
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let voiceController = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
            speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "reply transcript")
        )
        let messageContext = PhoneMessageContext()
        let stackSlot = DesktopCardStackSlot(
            voiceController: voiceController,
            focusRouter: focusRouter,
            model: model
        )
        let stackView = stackSlot.makeCardStackView(
            session: session,
            dispatcher: dispatcher,
            onActiveCardChanged: { _ in }
        )
        .environment(messageContext)

        let stackHost = NSHostingView(rootView: stackView)
        stackHost.frame = NSRect(x: 0, y: 0, width: 1_120, height: 760)
        stackHost.layoutSubtreeIfNeeded()
        await Task.yield()

        if let first = session.stack.first {
            dispatcher.dispatch(.cardsThread, focusRouter: focusRouter)
            #expect(model.isThreadOpen(for: first, messages: session.threads[first.id]?["messages"].list ?? []) == true)
        }

        // PastCardView read-only rendering even when stack is empty
        model.activePastCard = pastCard
        let pastHost = CardWebHost(
            card: pastCard,
            session: session,
            fill: pastCard.value["answers"],
            desktopMode: true,
            bodyInset: initialInset
        )
        let pastHostingView = NSHostingView(
            rootView: PastCardView(
                card: pastCard,
                session: session,
                host: pastHost,
                availableWidth: 960,
                focusRouter: focusRouter,
                onClose: { model.closePastCard() }
            )
        )
        pastHostingView.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
        pastHostingView.layoutSubtreeIfNeeded()
        await Task.yield()
        #expect(pastCard.isPast == true)
        pastHost.close()

        // Verify 6-level Esc priority + PictureViewer Point-At step-back coordination
        var viewerEscapes = 0
        var modalClosed = false
        var findClosed = false
        var restoredMax = false
        var blurredBody = false
        var closedOverlay = false
        var commandSearchClosed = false

        focusRouter.isCommandSearchOpen = true
        focusRouter.isViewerOpen = true
        focusRouter.isModalOpen = true
        focusRouter.isCardFindOpen = true
        focusRouter.isCardMaximized = true
        focusRouter.isCardBodyFocused = true
        focusRouter.isOverlayOpen = true
        focusRouter.closeCommandSearchAction = {
            commandSearchClosed = true
            focusRouter.isCommandSearchOpen = false
        }
        focusRouter.closeViewerAction = {
            viewerEscapes += 1
            if viewerEscapes >= 2 { focusRouter.isViewerOpen = false }
        }
        focusRouter.closeModalAction = {
            modalClosed = true
            focusRouter.isModalOpen = false
        }
        focusRouter.closeCardFindAction = {
            findClosed = true
            focusRouter.isCardFindOpen = false
        }
        focusRouter.restoreMaximizedCardAction = {
            restoredMax = true
            focusRouter.isCardMaximized = false
        }
        focusRouter.blurCardBodyAction = {
            blurredBody = true
            focusRouter.isCardBodyFocused = false
        }
        focusRouter.closeOverlayAction = {
            closedOverlay = true
            focusRouter.isOverlayOpen = false
        }

        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(commandSearchClosed == true)
        #expect(viewerEscapes == 0)

        // Viewer Esc 1 (exits Point-At), Viewer Esc 2 (dismisses viewer)
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(viewerEscapes == 1)
        #expect(focusRouter.isViewerOpen == true)
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(viewerEscapes == 2)
        #expect(focusRouter.isViewerOpen == false)

        // Modal (HomeConversationView) -> CardFind -> Maximized -> CardBody -> Overlay
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(modalClosed == true)
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(findClosed == true)
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(restoredMax == true)
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(blurredBody == true)
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(closedOverlay == true)

        // Live DesktopPictureViewer onAppear/onDisappear wiring for ⌘S save and ⇧⌘A Point-At
        var savedFileName: String?
        var savedBytesCount = 0
        let viewerRouter = FocusRouter()
        viewerRouter.activeCardPresent = true
        let viewer = DesktopPictureViewer(
            presentation: .object([
                "type": .string("pictures"),
                "index": .number(0),
                "pictures": .array([
                    .object([
                        "key": .string("pic-1"),
                        "src": .string("data:image/png;base64,iVBORw0KGgo="),
                        "alt": .string("Architecture diagram"),
                        "width": .number(800),
                        "height": .number(600),
                    ])
                ]),
            ]),
            session: session,
            takesNotes: true,
            focusRouter: viewerRouter,
            savePictureHandler: { data, name in
                savedBytesCount = data.count
                savedFileName = name
                return true
            },
            onDismiss: {}
        )
        let viewerHost = NSHostingView(rootView: AnyView(viewer))
        viewerHost.frame = NSRect(x: 0, y: 0, width: 720, height: 560)
        viewerHost.layoutSubtreeIfNeeded()
        await Task.yield()

        #expect(viewerRouter.isViewerOpen == true)
        #expect(viewerRouter.saveViewerPictureAction != nil)
        #expect(viewerRouter.toggleViewerPointAtAction != nil)

        dispatcher.dispatch(.viewerSavePicture, focusRouter: viewerRouter)
        for _ in 0..<20 where savedFileName == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(savedFileName == "Architecture diagram.png")
        #expect(savedBytesCount > 0)

        viewerHost.rootView = AnyView(EmptyView())
        viewerHost.layoutSubtreeIfNeeded()
        await Task.yield()
        #expect(viewerRouter.isViewerOpen == false)
        #expect(viewerRouter.saveViewerPictureAction == nil)
        #expect(viewerRouter.toggleViewerPointAtAction == nil)
    }

    // MARK: - Smoke 3: Sidecar Crash-Recovery State & Restart Action

    @Test func sidecarCrashRecoveryBannerAndRestartCallbackSmoke() async throws {
        let tmp = try Self.makeTempDir(prefix: "inf-smoke-crash")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fakeRepo = tmp.appendingPathComponent("repo", isDirectory: true)
        let headlessDir = fakeRepo.appendingPathComponent("out/headless", isDirectory: true)
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        try FileManager.default.createDirectory(at: headlessDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)

        let crashEntry = headlessDir.appendingPathComponent("daemonMain.mjs")
        try "process.exit(42);\n".write(to: crashEntry, atomically: true, encoding: .utf8)

        let config = AppLaunchConfig(
            userDataDirectory: userData,
            repoRoot: fakeRepo,
            besideDoor: false,
            noSidecar: false,
            isolated: true
        )
        let supervisor = SidecarSupervisor()
        try await supervisor.start(config: config)

        let deadline = ContinuousClock.now + .seconds(10)
        while supervisor.state != .crashed(status: 42), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(supervisor.state == .crashed(status: 42))

        // Mount HomeShellView with crashed sidecar state and verify recovery callback fires cleanly
        let defaultsSuite = "inf-smoke-crash-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        var restartInvoked = false
        let localDoor = LocalDoorController(userDataDirectory: userData)
        let shellView = HomeShellView(
            appearance: PhoneAppearance(defaults: defaults),
            localDoor: localDoor,
            sidecar: supervisor,
            gateStore: FirstRunGateStore(),
            composerStore: ComposerStore(),
            voiceController: VoiceController(
                micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
                audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
                speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "")
            ),
            focusRouter: FocusRouter(),
            dispatcher: CommandDispatcher(),
            launchConfig: config,
            onRestartSidecar: {
                restartInvoked = true
                await supervisor.stop()
            },
            crewSlot: M4ACrewOrbitPlaceholder(),
            cardSlot: M4ACardStackPlaceholder()
        )
        let hosting = NSHostingView(rootView: shellView)
        hosting.frame = NSRect(x: 0, y: 0, width: 1_280, height: 864)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width > 0)
        await Task.yield()

        // Invoke recovery action cleanly
        try "setInterval(() => {}, 60000);\n".write(to: crashEntry, atomically: true, encoding: .utf8)
        await shellView.onRestartSidecar?()
        #expect(restartInvoked == true)
        #expect(supervisor.state == .stopped)

        // S9: LocalDoorController.restartSidecar preserves supervisor.lastExtraEnvironment and propagates errors
        let missingNode = tmp.appendingPathComponent("missing-node-bin").path
        await #expect(throws: NodeBinaryResolverError.self) {
            try await supervisor.start(
                config: config,
                extraEnvironment: ["INFINITARY_NODE_BINARY": missingNode, "PI_OFFLINE": "1"]
            )
        }
        #expect(supervisor.lastExtraEnvironment["INFINITARY_NODE_BINARY"] == missingNode)
        #expect(supervisor.lastExtraEnvironment["PI_OFFLINE"] == "1")

        // Calling restartSidecar with default extraEnvironment merges supervisor.lastExtraEnvironment,
        // so it still hits the preserved missingNode override instead of silently dropping isolated env.
        await #expect(throws: NodeBinaryResolverError.self) {
            try await localDoor.restartSidecar(supervisor: supervisor, config: config)
        }
        #expect(supervisor.lastExtraEnvironment["INFINITARY_NODE_BINARY"] == missingNode)
        #expect(supervisor.lastExtraEnvironment["PI_OFFLINE"] == "1")

        // Missing repoRoot also propagates SidecarError.missingRepoRoot cleanly.
        let failingConfig = AppLaunchConfig(userDataDirectory: userData, repoRoot: nil, isolated: true)
        await #expect(throws: SidecarError.self) {
            try await localDoor.restartSidecar(supervisor: supervisor, config: failingConfig)
        }
    }

    // MARK: - Smoke 4: Live Headless Daemon + Loopback MockProvider E2E Smoke

    @Test func liveHomeWorkflowWithMockProviderAndTeardown() async throws {
        guard let repoRoot = AppLaunchConfig.discoverRepoRoot(startingAt: [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
            URL(fileURLWithPath: #filePath),
        ]) else {
            Issue.record("Could not discover repo root from \(#filePath)")
            return
        }

        let tmp = try Self.makeTempDir(prefix: "inf-smoke-live")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let isolatedHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: isolatedHome, withIntermediateDirectories: true)

        let mockProvider = try LoopbackMockProviderServer(replyText: "Mock first mate steady on course.")
        defer { mockProvider.stop() }
        try mockProvider.writeModelsJson(in: userData)

        let config = AppLaunchConfig(
            userDataDirectory: userData,
            repoRoot: repoRoot,
            besideDoor: false,
            noSidecar: false,
            isolated: true
        )
        let supervisor = SidecarSupervisor()
        let localDoor = LocalDoorController(userDataDirectory: userData)
        let gateStore = FirstRunGateStore(transport: LocalDoorFirstRunTransport(controller: localDoor))
        let conversationStore = HomeConversationStore(session: localDoor.session)
        let composerStore = ComposerStore(transport: LocalDoorComposerTransport(session: localDoor.session))

        var reachedRefreshed = false
        localDoor.addPushObserver { channel, payload, replayed in
            gateStore.handlePush(channel: channel, payload: payload)
            conversationStore.handlePush(channel: channel, payload: payload, replayed: replayed)
        }
        localDoor.onLiveEvent = { channel, payload in
            conversationStore.handleLive(channel: channel, payload: payload)
        }
        localDoor.onReachedRefresh = {
            await gateStore.refresh(reduceMotion: true)
            await conversationStore.refreshStrip()
            reachedRefreshed = true
        }

        try await supervisor.start(
            config: config,
            extraEnvironment: [
                "HOME": isolatedHome.path,
                "CFFIXED_USER_HOME": isolatedHome.path,
                "PI_OFFLINE": "1",
                "INFINITARY_LANGUAGE": "en",
            ]
        ) { _ in
            localDoor.startSession()
        }

        let reachDeadline = ContinuousClock.now + .seconds(25)
        while localDoor.session.contact != "in-reach" || !reachedRefreshed, ContinuousClock.now < reachDeadline {
            if case .crashed(let status) = supervisor.state {
                Issue.record("Sidecar crashed with status \(status): \(supervisor.recentLogs.joined(separator: "\n"))")
                break
            }
            if case .failed(let msg) = supervisor.state {
                Issue.record("Sidecar failed: \(msg)")
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        #expect(localDoor.session.contact == "in-reach")
        #expect(localDoor.session.access == "full")

        let modelDeadline = ContinuousClock.now + .seconds(10)
        var mockModelReady = false
        while ContinuousClock.now < modelDeadline, localDoor.session.contact == "in-reach" {
            if let models = try? await localDoor.session.request(LocalDoorRequest.modelsAvailable),
               models.list.contains(where: { $0["id"].text == "inf-mock-1" }) {
                mockModelReady = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(mockModelReady == true)
        await gateStore.refresh(reduceMotion: true)
        #expect(gateStore.isOpen == false)

        // Mount full HomeShellView against live session & MockProvider
        let defaultsSuite = "inf-smoke-live-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let shellView = HomeShellView(
            appearance: PhoneAppearance(defaults: defaults),
            localDoor: localDoor,
            sidecar: supervisor,
            gateStore: gateStore,
            composerStore: composerStore,
            voiceController: VoiceController(
                micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
                audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
                speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "")
            ),
            focusRouter: FocusRouter(),
            dispatcher: CommandDispatcher(),
            conversationStore: conversationStore,
            cardSlotModel: DesktopCardStackModel(),
            launchConfig: config,
            crewSlot: DesktopCrewOrbitSlot(),
            cardSlot: DesktopCardStackSlot()
        )
        let hosting = NSHostingView(rootView: shellView)
        hosting.frame = NSRect(x: 0, y: 0, width: 1_280, height: 864)
        hosting.layoutSubtreeIfNeeded()

        // Send a First Mate message through ComposerStore
        composerStore.updateDraft("Status report please", start: 20, end: 20, kind: .step)
        let sent = await composerStore.submit()
        #expect(sent == true)

        // Wait for firstmate_reply & lastTurn round to settle from MockProvider
        let replyDeadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < replyDeadline {
            if localDoor.session.lastTurn?.reply != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        #expect(localDoor.session.lastTurn?.you == "Status report please")
        #expect(localDoor.session.lastTurn?.reply != nil)
        #expect(mockProvider.requestCount >= 1)

        conversationStore.syncComposerFromLastTurn(localDoor.session.lastTurn, composerStore: composerStore)
        await conversationStore.loadThread(reset: true)
        #expect(!conversationStore.rounds.isEmpty)

        if let askId = localDoor.session.lastTurn?.askId {
            _ = await conversationStore.takeBack(askId: askId, composerStore: composerStore)
        }

        localDoor.stopSession()
        await supervisor.stop()
        #expect(supervisor.state == .stopped)
    }
}

// MARK: - In-Process POSIX Loopback Mock OpenAI-Compatible Provider

private final class LoopbackMockProviderServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let replyText: String
    private let lock = NSLock()
    private var stopped = false
    private var _requestCount = 0
    private var acceptThread: Thread?

    var requestCount: Int {
        lock.withLock { _requestCount }
    }

    init(replyText: String) throws {
        self.replyText = replyText

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(.EIO)
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = POSIXErrorCode(rawValue: errno) ?? .EADDRNOTAVAIL
            Darwin.close(fd)
            throw POSIXError(err)
        }
        guard Darwin.listen(fd, 16) == 0 else {
            let err = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(err)
        }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "InfinitaryMockProviderAccept"
        thread.start()
        self.acceptThread = thread
    }

    deinit {
        stop()
    }

    func writeModelsJson(in userDataDir: URL) throws {
        let authDir = userDataDir.appendingPathComponent("auth", isDirectory: true)
        try FileManager.default.createDirectory(at: authDir, withIntermediateDirectories: true)
        let json: [String: Any] = [
            "providers": [
                "inf-mock": [
                    "name": "Infinitary Mock Provider",
                    "baseUrl": "http://127.0.0.1:\(port)/v1",
                    "api": "openai-completions",
                    "apiKey": "mock-key",
                    "models": [
                        [
                            "id": "inf-mock-1",
                            "name": "Infinitary Mock Model",
                            "input": ["text", "image"],
                        ]
                    ],
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: authDir.appendingPathComponent("models.json"), options: .atomic)
    }

    func stop() {
        let shouldClose: Bool = lock.withLock {
            if stopped { return false }
            stopped = true
            return true
        }
        if shouldClose {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }
    }

    private func acceptLoop() {
        while true {
            let isStopped = lock.withLock { stopped }
            if isStopped { break }
            var clientAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFD, sa, &addrLen)
                }
            }
            if clientFD < 0 {
                break
            }
            handleClient(clientFD)
            Darwin.close(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var headerEnd: Int?
        var expectedBodyLength = 0

        while true {
            let n = Darwin.recv(clientFD, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if headerEnd == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = range.upperBound
                let headerStr = String(data: buffer[..<range.lowerBound], encoding: .utf8) ?? ""
                for line in headerStr.split(separator: "\r\n") {
                    let lower = line.lowercased()
                    if lower.hasPrefix("content-length:"),
                       let lenStr = line.split(separator: ":").dropFirst().first?.trimmingCharacters(in: .whitespaces),
                       let parsed = Int(lenStr) {
                        expectedBodyLength = parsed
                    }
                }
            }
            if let end = headerEnd, buffer.count >= end + expectedBodyLength {
                break
            }
        }

        guard let end = headerEnd else { return }
        let headerText = String(data: buffer[..<end], encoding: .utf8) ?? ""
        let firstLine = headerText.split(separator: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let path = parts.dropFirst().first.map(String.init) ?? "/"
        let bodyData = buffer[end..<min(buffer.count, end + expectedBodyLength)]

        lock.withLock { _requestCount += 1 }

        if method == "GET" && path.hasPrefix("/v1/models") {
            let payload = #"{"object":"list","data":[{"id":"inf-mock-1","object":"model","owned_by":"infinitary"}]}"#
            sendHTTP(clientFD, status: "200 OK", contentType: "application/json", body: payload)
            return
        }

        if method == "POST" && path.hasPrefix("/v1/chat/completions") {
            let reqObj = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
            let stream = (reqObj?["stream"] as? Bool) == true
            let model = (reqObj?["model"] as? String) ?? "inf-mock-1"
            let nowSec = Int(Date().timeIntervalSince1970)
            if stream {
                let chunkObj: [String: Any] = [
                    "id": "chatcmpl-inf-mock",
                    "object": "chat.completion.chunk",
                    "created": nowSec,
                    "model": model,
                    "choices": [["index": 0, "delta": ["role": "assistant", "content": replyText], "finish_reason": NSNull()]],
                ]
                let endObj: [String: Any] = [
                    "id": "chatcmpl-inf-mock",
                    "object": "chat.completion.chunk",
                    "created": nowSec,
                    "model": model,
                    "choices": [["index": 0, "delta": [String: Any](), "finish_reason": "stop"]],
                ]
                let c1 = (try? JSONSerialization.data(withJSONObject: chunkObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                let c2 = (try? JSONSerialization.data(withJSONObject: endObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                let sse = "data: \(c1)\n\ndata: \(c2)\n\ndata: [DONE]\n\n"
                sendHTTP(clientFD, status: "200 OK", contentType: "text/event-stream", body: sse)
            } else {
                let respObj: [String: Any] = [
                    "id": "chatcmpl-inf-mock",
                    "object": "chat.completion",
                    "created": nowSec,
                    "model": model,
                    "choices": [[
                        "index": 0,
                        "message": ["role": "assistant", "content": replyText],
                        "finish_reason": "stop",
                    ]],
                    "usage": ["prompt_tokens": 8, "completion_tokens": 12, "total_tokens": 20],
                ]
                let body = (try? JSONSerialization.data(withJSONObject: respObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                sendHTTP(clientFD, status: "200 OK", contentType: "application/json", body: body)
            }
            return
        }

        sendHTTP(clientFD, status: "404 Not Found", contentType: "application/json", body: #"{"error":{"message":"Not found"}}"#)
    }

    private func sendHTTP(_ fd: Int32, status: String, contentType: String, body: String) {
        let bodyBytes = Array(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyBytes.count)\r\nConnection: close\r\n\r\n"
        var all = Array(header.utf8)
        all.append(contentsOf: bodyBytes)
        all.withUnsafeBytes { raw in
            var sent = 0
            while sent < all.count {
                let n = Darwin.send(fd, raw.baseAddress!.advanced(by: sent), all.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}
