import AppKit
import Carbon
import CryptoKit
import Darwin
import Foundation
import InfinitaryKit
import InfinitaryMacCore
import InfinitaryUI
import Network
import Security
import SwiftUI
import Synchronization
import Testing
@preconcurrency import WebKit

@MainActor
extension MacRealWorldLiveAndWebViewTests {
    // T4-04
    @Test func workflowInfinitaryKitMacOSLocalDoorSessionWithHomeAndViewsAndPushes() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t4-04")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        let offeredRepo = tmp.appendingPathComponent("offered-harbor-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: offeredRepo, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer(replyText: "Harbor push telemetry.")
        defer { mock.stop() }

        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        controller.onStartAtLoginChanged = { $0 ?? false }
        var observedPushes: [String] = []
        var observedEventTypes: [String] = []
        controller.addPushObserver { channel, payload, _ in
            observedPushes.append(channel)
            if channel == LocalDoorPush.event.rawValue, let type = payload["type"].text {
                observedEventTypes.append(type)
            }
        }

        try await supervisor.start(
            config: AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true),
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")
        #expect(LocalDoorContract.changes.contains("conversation-thread"))

        _ = try await controller.session.homeRequest(.ownWindowHere)

        // Invoke both `home` and `views` channels
        let updatedPresence = try await controller.session.homeRequest(
            .presenceSet,
            args: [["startAtLogin": false, "showInDock": false]]
        )
        #expect(updatedPresence["startAtLogin"] == .bool(false))
        #expect(updatedPresence["showInDock"] == .bool(false))
        let presence = try await controller.session.homeRequest(.presenceGet)
        #expect(presence["startAtLogin"] == .bool(false))
        #expect(presence["showInDock"] == .bool(false))

        let initialCards = try await controller.session.request(.cardsList, as: [PhoneCard].self)
        #expect(initialCards.isEmpty)

        // Trigger live `inf:cards` push via `inf:repos:offer-folder` and live `inf:event` push via `inf:converse`
        let offerResult = try await controller.session.homeRequest(.reposOfferFolder, args: [offeredRepo.path])
        #expect(offerResult["kind"].text == "card")

        try await connectMockProviderViaLocalDoor(controller: controller, mock: mock)
        _ = try await controller.session.request(
            .converse,
            args: [["text": "Ping push channels", "askId": "ask-t4-04"]]
        )

        let pushDeadline = ContinuousClock.now + .seconds(20)
        while !(observedPushes.contains(LocalDoorPush.presenceDock.rawValue)
                && observedPushes.contains(LocalDoorPush.ownWindowAsk.rawValue)
                && observedPushes.contains(LocalDoorPush.cards.rawValue)
                && observedPushes.contains(LocalDoorPush.event.rawValue)
                && controller.session.lastTurn?.reply != nil),
              ContinuousClock.now < pushDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(observedPushes.contains(LocalDoorPush.presenceDock.rawValue))
        #expect(observedPushes.contains(LocalDoorPush.ownWindowAsk.rawValue))
        #expect(observedPushes.contains(LocalDoorPush.cards.rawValue))
        #expect(observedPushes.contains(LocalDoorPush.event.rawValue))
        #expect(observedEventTypes.contains("firstmate_reply"))

        let afterOfferCards = try await controller.session.request(.cardsList, as: [PhoneCard].self)
        #expect(!afterOfferCards.isEmpty)

        await supervisor.stop()
    }

    // T4-05
    @Test func workflowFirstRunOnboardingToFirstMateReplyAndSixtySecondTakeBack() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t4-05")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let gateStore = FirstRunGateStore(transport: LocalDoorFirstRunTransport(controller: controller))
        let conversation = HomeConversationStore(session: controller.session)
        let composer = ComposerStore(transport: LocalDoorComposerTransport(session: controller.session))
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let voiceController = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
            speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "")
        )

        var sawStreamingDelta = false
        controller.addPushObserver { ch, payload, replayed in
            gateStore.handlePush(channel: ch, payload: payload)
            conversation.handlePush(channel: ch, payload: payload, replayed: replayed)
        }
        controller.onLiveEvent = { ch, payload in
            conversation.handleLive(channel: ch, payload: payload)
            if !conversation.streamingText.isEmpty {
                sawStreamingDelta = true
            }
        }

        try await supervisor.start(
            config: AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true),
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }

        let (suite, defaults) = MacE2EPaths.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let shellView = HomeShellView(
            appearance: PhoneAppearance(defaults: defaults),
            localDoor: controller,
            sidecar: supervisor,
            gateStore: gateStore,
            composerStore: composer,
            voiceController: voiceController,
            focusRouter: focusRouter,
            dispatcher: dispatcher,
            conversationStore: conversation,
            cardSlotModel: DesktopCardStackModel(),
            launchConfig: AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true),
            crewSlot: DesktopCrewOrbitSlot(),
            cardSlot: DesktopCardStackSlot(voiceController: voiceController, focusRouter: focusRouter)
        )
        let (window, hosting) = MacE2EAccessibility.mountView(shellView, width: 1_280, height: 864)
        defer { MacE2EAccessibility.closeWindow(window, hosting: hosting) }

        await gateStore.refresh(reduceMotion: false)
        let textView = try #require(MacE2EAccessibility.findTextView(in: hosting))
        let gateAppeared = await MacE2EAccessibility.waitUntil(pump: hosting) {
            gateStore.isOpen == true && gateStore.shown == true && composer.isFirstRunGateOpen == true && !textView.isEditable
        }
        #expect(gateAppeared == true)
        #expect(textView.isEditable == false)
        gateStore.pick(.here)

        let mock = try LoopbackMockProviderServer(replyText: "Aye captain, telemetry verified.")
        defer { mock.stop() }
        try await connectMockProviderViaLocalDoor(controller: controller, mock: mock)

        let gateDeadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < gateDeadline {
            await gateStore.refresh(reduceMotion: false)
            hosting.layoutSubtreeIfNeeded()
            if !gateStore.isOpen { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let dissolved = await MacE2EAccessibility.waitUntil(timeout: .seconds(5), pump: hosting) {
            !gateStore.isOpen && !gateStore.shown && !composer.isFirstRunGateOpen && textView.isEditable
        }
        #expect(dissolved == true)
        #expect(gateStore.shown == false)
        #expect(composer.isFirstRunGateOpen == false)
        #expect(textView.isEditable == true)

        // Dispatch ⌘L (.focusMainMessage) on the live HomeShellView
        focusRouter.activeRegion = .stage
        dispatcher.dispatch(.focusMainMessage, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .composer)
        let composerFocused = await MacE2EAccessibility.waitUntil(pump: hosting) {
            window.firstResponder === textView
        }
        #expect(composerFocused == true)

        composer.updateDraft("Verify harbor telemetry", start: 23, end: 23, kind: .step)
        #expect(await composer.submit() == true)

        let replyWait = ContinuousClock.now + .seconds(20)
        while controller.session.lastTurn?.reply == nil, ContinuousClock.now < replyWait {
            if !conversation.streamingText.isEmpty {
                sawStreamingDelta = true
            }
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(mock.streamedCount >= 1)
        #expect(controller.session.lastTurn?.reply?.text == "Aye captain, telemetry verified.")
        #expect(sawStreamingDelta == true)

        await conversation.loadThread(reset: true)
        #expect(conversation.rounds.contains { $0.reply?.text == "Aye captain, telemetry verified." })

        let askId = try #require(controller.session.lastTurn?.askId)
        let tookBack = await conversation.takeBack(askId: askId, composerStore: composer)
        #expect(tookBack == true)
        #expect(controller.session.lastTurn?.takenBack == true)
        await supervisor.stop()
    }

    // T4-06
    @Test func workflowDesktopMergeCardReviewFindRiskPointAtSubmitAndPastCard() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let sampleCard = try #require(session.stack.first(where: { $0.id == "sample-photo" }))

        // Note: radio `confirm` starts UNCHECKED so the test performs interactive fill before ⌘1
        let mergeBody = """
        <p data-inf-part="diff-1">Refactor Local Door transport</p>
        <div class="inf-question" data-q="confirm"><label><input type="radio" name="confirm" value="yes" required> Confirmed</label></div>
        <div class="inf-facts" data-facts><p class="inf-foot-line"><span class="inf-foot-v">All checks passed</span></p></div>
        """
        let mergeAction: PhoneJSON = .object([
            "id": .string("merge"),
            "label": .string("Merge"),
            "default": .bool(true),
            "effect": .object(["kind": .string("merge"), "after": .string("close")]),
        ])
        let mergeCard = try PhoneCard(.object([
            "id": .string(sampleCard.id),
            "title": .string("Merge Review"),
            "reviewTaskId": .string("task-merge-t4-06"),
            "body": .string(mergeBody),
            "author": .string("crewmate"),
            "changes": .object(["marks": .array([.number(0)])]),
            "risk": .object([
                "declared": .object([
                    "blast": .object(["level": .string("low"), "why": .string("Isolated module")]),
                    "evidence": .object(["level": .string("low"), "why": .string("Passed E2E")]),
                ]),
            ]),
            "actions": .array([mergeAction]),
        ]))

        // 1. Mount RiskChartView and verify 7-dot layout + active axis tooltip state
        let dispatcher = CommandDispatcher()
        do {
            var measuredRiskSize: CGSize?
            let idleRiskChart = RiskChartView(
                declared: mergeCard.value["risk"]["declared"],
                onSizeChange: { measuredRiskSize = $0 }
            )
            let (idleWin, idleHost) = MacE2EAccessibility.mountView(idleRiskChart, width: 340, height: 220)
            let idleProxies = MacE2EAccessibility.countKeyViewProxies(in: idleHost)
            MacE2EAccessibility.closeWindow(idleWin, hosting: idleHost)
            #expect(idleProxies == 7)

            let hoveredRiskChart = RiskChartView(
                declared: mergeCard.value["risk"]["declared"],
                initialHoveredAxis: "blast",
                onSizeChange: { measuredRiskSize = $0 }
            )
            let (riskWin, riskHost) = MacE2EAccessibility.mountView(hoveredRiskChart, width: 340, height: 220)
            defer { MacE2EAccessibility.closeWindow(riskWin, hosting: riskHost) }
            let sized = await MacE2EAccessibility.waitUntil(pump: riskHost) {
                measuredRiskSize != nil && riskHost.fittingSize.width > 0
            }
            #expect(sized == true)
            #expect((measuredRiskSize?.width ?? 0) > 0)
        }

        // 2. Mount DesktopPictureViewer and dispatch ⇧⌘A (.cardsPointAt) to queue a picture note,
        //    then verify two-step Esc behavior (1st Esc exits Point-At without dismissing; 2nd Esc dismisses)
        do {
            let viewerRouter = FocusRouter()
            viewerRouter.activeCardPresent = true
            var dismissCount = 0
            let viewer = DesktopPictureViewer(
                presentation: .object([
                    "type": .string("pictures"),
                    "index": .number(0),
                    "pictures": .array([
                        .object([
                            "key": .string("pic-1"),
                            "src": .string("data:image/png;base64,iVBORw0KGgo="),
                            "alt": .string("Diagram"),
                            "width": .number(640),
                            "height": .number(480),
                        ]),
                    ]),
                ]),
                session: session,
                cardID: mergeCard.id,
                takesNotes: true,
                focusRouter: viewerRouter,
                onQueueNote: { note in
                    let current = session.cardDrafts.notes[mergeCard.id] ?? []
                    session.cardDrafts.note(mergeCard.id, notes: PhoneCardNotes.queuing(note, in: current))
                },
                onDismiss: { dismissCount += 1 }
            )
            let (viewerWin, viewerHost) = MacE2EAccessibility.mountView(viewer, width: 720, height: 540)
            defer { MacE2EAccessibility.closeWindow(viewerWin, hosting: viewerHost) }

            let viewerReady = await MacE2EAccessibility.waitUntil(pump: viewerHost) {
                viewerRouter.isViewerOpen
                    && viewerRouter.toggleViewerPointAtAction != nil
                    && viewerRouter.closeViewerAction != nil
            }
            #expect(viewerReady == true)
            #expect(dismissCount == 0)

            dispatcher.dispatch(.cardsPointAt, focusRouter: viewerRouter)
            let canvasReady = await MacE2EAccessibility.waitUntil(pump: viewerHost) {
                MacE2EAccessibility.findElement(identifier: "viewer-point-canvas", in: viewerHost) != nil
            }
            #expect(canvasReady == true)

            let dragStartWin = NSPoint(x: viewerHost.bounds.midX - 60, y: viewerHost.bounds.midY - 40)
            let dragEndWin = NSPoint(x: viewerHost.bounds.midX + 60, y: viewerHost.bounds.midY + 40)
            if let downEv = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: dragStartWin,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: viewerWin.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            ),
               let dragEv = NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: dragEndWin,
                modifierFlags: [],
                timestamp: 0.02,
                windowNumber: viewerWin.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
               ),
               let upEv = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: dragEndWin,
                modifierFlags: [],
                timestamp: 0.04,
                windowNumber: viewerWin.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 0.0
               ) {
                viewerWin.sendEvent(downEv)
                viewerWin.sendEvent(dragEv)
                viewerWin.sendEvent(upEv)
            }

            var noteEditorMounted = await MacE2EAccessibility.waitUntil(timeout: .milliseconds(500), pump: viewerHost) {
                MacE2EAccessibility.findElement(identifier: "note-queue", in: viewerHost) != nil
            }
            if !noteEditorMounted {
                // Drive Point-At box creation via keyboard move + Return on the mounted viewer canvas
                _ = viewerWin.makeFirstResponder(viewerHost)
                if let rightEv = NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: viewerWin.windowNumber,
                    context: nil,
                    characters: String(UnicodeScalar(NSRightArrowFunctionKey)!),
                    charactersIgnoringModifiers: String(UnicodeScalar(NSRightArrowFunctionKey)!),
                    isARepeat: false,
                    keyCode: UInt16(kVK_RightArrow)
                ),
                   let retEv = NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0.02,
                    windowNumber: viewerWin.windowNumber,
                    context: nil,
                    characters: "\r",
                    charactersIgnoringModifiers: "\r",
                    isARepeat: false,
                    keyCode: UInt16(kVK_Return)
                   ) {
                    viewerWin.sendEvent(rightEv)
                    viewerWin.sendEvent(retEv)
                }
                noteEditorMounted = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: viewerHost) {
                    MacE2EAccessibility.findElement(identifier: "note-queue", in: viewerHost) != nil
                }
            }
            #expect(noteEditorMounted == true)
            let queueButton = try #require(MacE2EAccessibility.findElement(identifier: "note-queue", in: viewerHost))
            #expect(MacE2EAccessibility.pressElement(queueButton) == true)
            let noteQueued = await MacE2EAccessibility.waitUntil(pump: viewerHost) {
                (session.cardDrafts.notes[mergeCard.id]?.count ?? 0) == 1
            }
            #expect(noteQueued == true)
            #expect(session.cardDrafts.notes[mergeCard.id]?.first?["place"]["box"] != .null)
            session.cardDrafts.note(mergeCard.id, notes: [])
            let pointAtAutoExited = await MacE2EAccessibility.waitUntil(pump: viewerHost) {
                MacE2EAccessibility.findElement(identifier: "viewer-point-canvas", in: viewerHost) == nil
            }
            #expect(pointAtAutoExited == true)

            // Re-enter Point-At to exercise two-step Esc (1st Esc exits Point-At; 2nd Esc dismisses)
            dispatcher.dispatch(.cardsPointAt, focusRouter: viewerRouter)
            let pointAtReentered = await MacE2EAccessibility.waitUntil(pump: viewerHost) {
                MacE2EAccessibility.findElement(identifier: "viewer-point-canvas", in: viewerHost) != nil
            }
            #expect(pointAtReentered == true)

            // 1st Esc exits Point-At mode without calling onDismiss
            dispatcher.dispatch(.escape, focusRouter: viewerRouter)
            let pointAtExitedOnEscape = await MacE2EAccessibility.waitUntil(pump: viewerHost) {
                MacE2EAccessibility.findElement(identifier: "viewer-point-canvas", in: viewerHost) == nil
            }
            #expect(pointAtExitedOnEscape == true)
            #expect(dismissCount == 0)
            #expect(viewerRouter.isViewerOpen == true)

            // 2nd Esc dismisses the viewer now that Point-At mode is off
            dispatcher.dispatch(.escape, focusRouter: viewerRouter)
            let dismissedOnSecondEscape = await MacE2EAccessibility.waitUntil(pump: viewerHost) {
                dismissCount == 1
            }
            #expect(dismissedOnSecondEscape == true)
        }

        // 3. Mount DesktopCardStackSlot and dispatch ⌘F, Esc, ⌘\, and ⌘1 through CommandDispatcher
        let stackModel = DesktopCardStackModel()
        let stackRouter = FocusRouter()
        let fridayCard = try #require(session.stack.first(where: { $0.id == "sample-friday" }))
        stackModel.selectedCardID = fridayCard.id
        do {
            let slot = DesktopCardStackSlot(focusRouter: stackRouter, model: stackModel)
            let stackView = slot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
                .environment(PhoneMessageContext())
            let (stackWin, stackHost) = MacE2EAccessibility.mountView(stackView, width: 1_120, height: 760)
            defer { MacE2EAccessibility.closeWindow(stackWin, hosting: stackHost) }

            let mountedWeb = await MacE2EAccessibility.waitUntil(pump: stackHost) {
                MacE2EAccessibility.findWKWebView(in: stackHost) != nil
            }
            #expect(mountedWeb == true)

            // ⌘F opens CardFindBar; Esc closes it
            let findPlaceholder = PhoneMessages.uiCardFindField()
            dispatcher.dispatch(.cardsFind, focusRouter: stackRouter)
            let findOpened = await MacE2EAccessibility.waitUntil(pump: stackHost) {
                stackRouter.isCardFindOpen && MacE2EAccessibility.findTextField(placeholder: findPlaceholder, in: stackHost) != nil
            }
            #expect(findOpened == true)
            dispatcher.dispatch(.escape, focusRouter: stackRouter)
            let findClosed = await MacE2EAccessibility.waitUntil(pump: stackHost) {
                !stackRouter.isCardFindOpen && MacE2EAccessibility.findTextField(placeholder: findPlaceholder, in: stackHost) == nil
            }
            #expect(findClosed == true)

            // ⌘\ toggles DesktopCardThreadView
            dispatcher.dispatch(.cardsThread, focusRouter: stackRouter)
            #expect(stackModel.isThreadOpen(for: fridayCard, messages: session.threads[fridayCard.id]?["messages"].list ?? []) == true)

            // Wait for WKWebView drawn height and reveal before dispatching ⌘1 (.cardsChoice1)
            let fridayWeb = try #require(MacE2EAccessibility.findWKWebView(in: stackHost))
            let fridaySlot = try #require(fridayWeb.superview as? CardWebSlot)
            let fridayDrawn = try await waitForSlotDrawnAndRevealed(
                slot: fridaySlot,
                webView: fridayWeb,
                window: stackWin,
                hosting: stackHost
            )
            #expect(fridayDrawn == true)
            #expect(fridaySlot.host.drawn == true)
            #expect(fridaySlot.host.revealed == true)
            #expect(fridaySlot.host.height >= 48)
            #expect(fridayWeb.bounds.height >= 48)
            dispatcher.dispatch(.cardsChoice1, focusRouter: stackRouter)
            let choseFriday = await MacE2EAccessibility.waitUntil(timeout: .seconds(5), pump: stackHost) {
                !session.stack.contains(where: { $0.id == fridayCard.id })
            }
            #expect(choseFriday == true)
        }

        // 4. Interactive form fill (0/1 -> 1/1) + splitSettleFacts + diff marks + ⌘1 submit via CommandDispatcher on mergeCard
        let mergeTmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t4-06-merge")
        defer { try? FileManager.default.removeItem(at: mergeTmp) }
        let mergeDoorDir = LocalDoorConfig.doorDirectory(in: mergeTmp)
        try FileManager.default.createDirectory(at: mergeDoorDir, withIntermediateDirectories: true)
        let mergeKey = String(repeating: "m", count: 64)
        let mergeServer = try await T406MergeDoorServer(card: mergeCard, expectedKey: mergeKey)
        defer { mergeServer.stop() }
        try (mergeServer.address + "\n").write(to: mergeDoorDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        try (mergeServer.pin + "\n").write(to: mergeDoorDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
        try (mergeKey + "\n").write(to: mergeDoorDir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        let mergeRun = LocalDoorRun(pid: Int(ProcessInfo.processInfo.processIdentifier), startedAt: "2026-12-05T03:00:00.000Z")
        try JSONEncoder().encode(mergeRun).write(to: mergeDoorDir.appendingPathComponent("run"))

        let mergeSession = ReadOnlySession(userDataDirectory: mergeTmp)
        mergeSession.start()
        defer { mergeSession.stop() }
        let mergeReach = ContinuousClock.now + .seconds(15)
        while (mergeSession.contact != "in-reach" || mergeSession.stack.isEmpty), ContinuousClock.now < mergeReach {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(mergeSession.contact == "in-reach")

        let mergeModel = DesktopCardStackModel()
        let mergeRouter = FocusRouter()
        let mergeSlot = DesktopCardStackSlot(focusRouter: mergeRouter, model: mergeModel)
        let mergeView = mergeSlot.makeCardStackView(session: mergeSession, dispatcher: dispatcher, onActiveCardChanged: { _ in })
            .environment(PhoneMessageContext())
        let (mergeWin, mergeHostView) = MacE2EAccessibility.mountView(mergeView, width: 1_120, height: 760)
        defer { MacE2EAccessibility.closeWindow(mergeWin, hosting: mergeHostView) }

        let mergeMounted = await MacE2EAccessibility.waitUntil(timeout: .seconds(15), pump: mergeHostView) {
            mergeWin.displayIfNeeded()
            guard let bodyWeb = MacE2EAccessibility.findElement(identifier: "card-body", in: mergeHostView) as? WKWebView,
                  let bodySlot = bodyWeb.superview as? CardWebSlot,
                  bodySlot.host.card.id == mergeCard.id,
                  bodySlot.host.facts != nil,
                  let factsWeb = MacE2EAccessibility.findElement(identifier: "card-facts", in: mergeHostView) as? WKWebView,
                  let factsSlot = factsWeb.superview as? CardWebSlot else {
                return false
            }
            return factsSlot.host !== bodySlot.host
                && factsSlot.host.card.id == mergeCard.id
                && factsSlot.host.failure == nil
        }
        #expect(mergeMounted == true)
        let mergeWeb = try #require(
            (MacE2EAccessibility.findElement(identifier: "card-body", in: mergeHostView) as? WKWebView)
                ?? MacE2EAccessibility.findWKWebView(in: mergeHostView)
        )
        let mergeCardSlot = try #require(mergeWeb.superview as? CardWebSlot)
        let mergeDrawn = try await waitForSlotDrawnAndRevealed(
            slot: mergeCardSlot,
            webView: mergeWeb,
            window: mergeWin,
            hosting: mergeHostView
        )
        #expect(mergeDrawn == true)
        #expect(mergeCardSlot.host.drawn == true)
        #expect(mergeCardSlot.host.revealed == true)
        #expect(mergeCardSlot.host.height > 48)
        #expect(mergeWeb.bounds.height > 48)

        let srcdoc = (try? await mergeWeb.evaluateJavaScript("document.querySelector('iframe')?.getAttribute('srcdoc') ?? ''")) as? String ?? ""
        #expect(srcdoc.contains(#"data-inf-changed="0""#))
        #expect(srcdoc.contains("<i data-inf-bar"))
        #expect(!srcdoc.contains("All checks passed"))

        let beforeRaw = try await mergeWeb.callAsyncJavaScript(
            "return await window.phoneCard.collect()",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        let beforeFill = try PhoneJSON.read(beforeRaw as Any)
        #expect(Int(beforeFill["of"].numeric ?? -1) == 1)
        #expect(Int(beforeFill["answered"].numeric ?? -1) == 0)

        let fillOk = try await mergeWeb.callAsyncJavaScript(
            "return window.phoneCard.fill([{ name: 'confirm', values: ['yes'], changed: true }])",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? Bool
        #expect(fillOk == true)

        let afterRaw = try await mergeWeb.callAsyncJavaScript(
            "return await window.phoneCard.collect()",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        let afterFill = try PhoneJSON.read(afterRaw as Any)
        #expect(Int(afterFill["of"].numeric ?? -1) == 1)
        #expect(Int(afterFill["answered"].numeric ?? -1) == 1)

        // Verify split factsHost WebView renders "All checks passed"
        let splitFacts = try #require(mergeCardSlot.host.facts)
        let pool = DesktopCardHostPool()
        defer { pool.keep(only: [], past: nil) }
        let factsHost = try #require(pool.factsHost(for: mergeCard, facts: splitFacts, session: mergeSession))
        do {
            let factsHarness = try await mountCardHost(factsHost)
            defer { factsHarness.close() }
            let factsSrcdoc = try await factsHarness.iframeSrcdoc()
            #expect(factsSrcdoc.contains("data-facts"))
            #expect(factsSrcdoc.contains("All checks passed"))
        }

        // Dispatch ⌘1 (.cardsChoice1) through CommandDispatcher on the live mounted DesktopCardStackSlot
        dispatcher.dispatch(.cardsChoice1, focusRouter: mergeRouter)
        let mergeSubmitted = await MacE2EAccessibility.waitUntil(timeout: .seconds(5), pump: mergeHostView) {
            !mergeSession.stack.contains(where: { $0.id == mergeCard.id })
                && mergeServer.lastChosenActionId() == "merge"
        }
        #expect(mergeSubmitted == true)
        #expect(mergeServer.lastChosenActionId() == "merge")

        // 5. Inspect read-only PastCard inside DesktopCardStackSlot with ⌘F + Esc
        let pastCard = try PhoneCard(.object([
            "id": .string("e2e-t4-06-past"),
            "title": .string(mergeCard.title),
            "body": .string(mergeBody),
            "author": .string("crewmate"),
            "ending": .object(["how": .string("chose"), "actionId": .string("merge"), "label": .string("Merge"), "at": .number(1_760_000_000_000)]),
            "actions": mergeCard.value["actions"],
        ]))
        #expect(pastCard.isPast == true)
        #expect(PastCardFormatter.chosenActionID(for: pastCard)?.text == "merge")
        let pastHost = CardWebHost(card: pastCard, session: session, fill: .array([]), desktopMode: true)
        do {
            let pastHarness = try await mountCardHost(pastHost)
            defer { pastHarness.close() }
            #expect(pastHost.fill(.array([])) == false)
            #expect(CardWebHost.liveReads(pastCard, part: .body) == .object([:]))
            let liveFillRefused = try await pastHarness.webView.callAsyncJavaScript(
                "return window.phoneCard.fill([{ name: 'confirm', values: ['no'], changed: true }])",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? Bool
            #expect(liveFillRefused == false)
            let pastActionErr = try await pastHarness.webView.callAsyncJavaScript("""
            try {
              await window.webkit.messageHandlers.cardHost.postMessage({ type: 'action', id: 'merge', value: {} });
              return 'ok';
            } catch (e) {
              return String(e?.message || e);
            }
            """, arguments: [:], in: nil, contentWorld: .page) as? String
            #expect(pastActionErr != nil && pastActionErr != "ok" && !(pastActionErr ?? "").isEmpty)
        }

        let pastSlotModel = DesktopCardStackModel()
        pastSlotModel.activePastCard = pastCard
        let pastRouter = FocusRouter()
        let pastSlot = DesktopCardStackSlot(focusRouter: pastRouter, model: pastSlotModel)
        let (pastWin, pastViewHost) = MacE2EAccessibility.mountView(
            pastSlot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
                .environment(PhoneMessageContext()),
            width: 960,
            height: 680
        )
        defer { MacE2EAccessibility.closeWindow(pastWin, hosting: pastViewHost) }

        #expect(pastViewHost.fittingSize.width > 0)
        let pastFindPlaceholder = PhoneMessages.uiCardFindField()
        dispatcher.dispatch(.cardsFind, focusRouter: pastRouter)
        let pastFindOpened = await MacE2EAccessibility.waitUntil(pump: pastViewHost) {
            pastRouter.isCardFindOpen && MacE2EAccessibility.findTextField(placeholder: pastFindPlaceholder, in: pastViewHost) != nil
        }
        #expect(pastFindOpened == true)
        dispatcher.dispatch(.escape, focusRouter: pastRouter)
        let pastFindClosed = await MacE2EAccessibility.waitUntil(pump: pastViewHost) {
            !pastRouter.isCardFindOpen && MacE2EAccessibility.findTextField(placeholder: pastFindPlaceholder, in: pastViewHost) == nil
        }
        #expect(pastFindClosed == true)
    }

    // T4-08
    @Test func workflowSidecarCrashRecoveryReconnectAndCleanAppQuitReap() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t4-08")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        let offeredRepo = tmp.appendingPathComponent("crash-recovery-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: offeredRepo, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer(replyText: "Pre-crash turn persisted.")
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let gateStore = FirstRunGateStore(transport: LocalDoorFirstRunTransport(controller: controller))
        let conversation = HomeConversationStore(session: controller.session)
        let composer = ComposerStore(transport: LocalDoorComposerTransport(session: controller.session))
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let voiceController = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
            speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "")
        )
        let extraEnv = ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]

        controller.addPushObserver { ch, payload, replayed in
            gateStore.handlePush(channel: ch, payload: payload)
            conversation.handlePush(channel: ch, payload: payload, replayed: replayed)
        }
        controller.onLiveEvent = { ch, payload in
            conversation.handleLive(channel: ch, payload: payload)
        }

        try await supervisor.start(config: config, extraEnvironment: extraEnv) { _ in
            controller.startSession()
        }
        let reach1 = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")

        let (suite, defaults) = MacE2EPaths.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let shellView = HomeShellView(
            appearance: PhoneAppearance(defaults: defaults),
            localDoor: controller,
            sidecar: supervisor,
            gateStore: gateStore,
            composerStore: composer,
            voiceController: voiceController,
            focusRouter: focusRouter,
            dispatcher: dispatcher,
            conversationStore: conversation,
            cardSlotModel: DesktopCardStackModel(),
            launchConfig: config,
            crewSlot: DesktopCrewOrbitSlot(),
            cardSlot: DesktopCardStackSlot(voiceController: voiceController, focusRouter: focusRouter)
        )
        let (window, hosting) = MacE2EAccessibility.mountView(shellView, width: 1_280, height: 864)
        defer { MacE2EAccessibility.closeWindow(window, hosting: hosting) }

        // Seed pre-crash conversation turn + persisted card + child Chromium Task Browser
        let taskBrowserProfile = userData.appendingPathComponent("task-browser-headless", isDirectory: true)
        defer {
            for pid in MacE2EAccessibility.chromiumPids(forProfile: taskBrowserProfile) {
                kill(pid, SIGKILL)
            }
        }
        let modelDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < modelDeadline {
            if let models = try? await controller.session.request(.modelsAvailable),
               models.list.contains(where: { $0["id"].text == "inf-mock-1" }) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try await controller.session.homeRequest(.reposOfferFolder, args: [offeredRepo.path])
        composer.updateDraft("Persist telemetry before crash", start: 30, end: 30, kind: .step)
        #expect(await composer.submit() == true)
        let replyWait = ContinuousClock.now + .seconds(20)
        while controller.session.lastTurn?.reply == nil, ContinuousClock.now < replyWait {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.lastTurn?.reply?.text == "Pre-crash turn persisted.")

        // Spawn a real child Chromium Task Browser via crewmate + HostTaskBrowser before crash
        composer.updateDraft("SPAWN_BROWSER_TEST", start: 18, end: 18, kind: .step)
        #expect(await composer.submit() == true)
        let chromiumSpawnDeadline1 = ContinuousClock.now + .seconds(25)
        var chromiumPids1: [pid_t] = []
        while ContinuousClock.now < chromiumSpawnDeadline1 {
            chromiumPids1 = MacE2EAccessibility.chromiumPids(forProfile: taskBrowserProfile)
            if !chromiumPids1.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!chromiumPids1.isEmpty)

        // Mid-session SIGKILL -> verify HomeShellView mounts recovery banner in AX tree & reaps child Chromium
        let preCrashMounted = await MacE2EAccessibility.waitUntil(pump: hosting) {
            guard !controller.session.stack.isEmpty,
                  MacE2EAccessibility.findWKWebView(in: hosting) != nil,
                  let stageTopY = T408BannerOracle.stageScrollMinY(in: hosting),
                  stageTopY >= 36 else {
                return false
            }
            return true
        }
        #expect(preCrashMounted == true)
        hosting.layoutSubtreeIfNeeded()
        let stageTopYBefore = try #require(T408BannerOracle.stageScrollMinY(in: hosting))
        #expect(stageTopYBefore >= 36)
        #expect(T408BannerOracle.hasBannerButton(in: hosting) == false)
        let bannerSnapBefore = T408BannerOracle.captureBannerBand(hosting, topY: stageTopYBefore)
        #expect(!bannerSnapBefore.isEmpty)

        guard case .running(let pid1) = supervisor.state else {
            Issue.record("Expected running PID")
            return
        }
        kill(pid1, SIGKILL)
        let crashBannerShown = await MacE2EAccessibility.waitUntil(timeout: .seconds(10), pump: hosting) {
            guard case .crashed = supervisor.state,
                  let stageTopYCrash = T408BannerOracle.stageScrollMinY(in: hosting),
                  stageTopYCrash >= stageTopYBefore + 44 else {
                return false
            }
            let buttonMounted = T408BannerOracle.hasBannerButton(in: hosting)
            let bannerSnapCrash = T408BannerOracle.captureBannerBand(hosting, topY: stageTopYBefore)
            return buttonMounted && T408BannerOracle.differingBytes(bannerSnapBefore, bannerSnapCrash) > 0
        }
        #expect(crashBannerShown == true)
        let bannerSnapCrash = T408BannerOracle.captureBannerBand(hosting, topY: stageTopYBefore)

        // Verify Chromium child died on pipe EOF after sidecar crash
        let crashChromiumReapDeadline = ContinuousClock.now + .seconds(8)
        while !MacE2EAccessibility.chromiumPids(forProfile: taskBrowserProfile).isEmpty,
              ContinuousClock.now < crashChromiumReapDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(MacE2EAccessibility.chromiumPids(forProfile: taskBrowserProfile).isEmpty)

        // Click "Restart Core" button via NSAccessibility -> preserves extraEnv, reconnects Local Door, clears banner
        let restartButton = try #require(MacE2EAccessibility.findElement(identifier: "sidecar-restart-button", in: hosting))
        #expect(MacE2EAccessibility.pressElement(restartButton) == true)

        let reach2 = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach2 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")
        #expect(supervisor.lastExtraEnvironment["HOME"] == fakeHome.path)
        let bannerCleared = await MacE2EAccessibility.waitUntil(pump: hosting) {
            guard case .running = supervisor.state,
                  !controller.session.stack.isEmpty,
                  let stageTopYAfter = T408BannerOracle.stageScrollMinY(in: hosting),
                  abs(stageTopYAfter - stageTopYBefore) < 2 else {
                return false
            }
            let buttonStillMounted = T408BannerOracle.hasBannerButton(in: hosting)
            let bannerSnapAfter = T408BannerOracle.captureBannerBand(hosting, topY: stageTopYBefore)
            return !buttonStillMounted && T408BannerOracle.differingBytes(bannerSnapCrash, bannerSnapAfter) > 0
        }
        #expect(bannerCleared == true)

        await conversation.loadThread(reset: true)
        #expect(conversation.rounds.contains {
            $0.you == "Persist telemetry before crash" && $0.reply?.text == "Pre-crash turn persisted."
        })
        let cards = try await controller.session.request(.cardsList, as: [PhoneCard].self)
        #expect(!cards.isEmpty)

        guard case .running(let pid2) = supervisor.state else {
            Issue.record("Expected restarted PID")
            return
        }
        #expect(pid2 > 0 && pid2 != pid1)

        // Spawn Chromium Task Browser again after recovery, then verify clean quit reaps BOTH sidecar pid2 & Chromium
        composer.updateDraft("SPAWN_BROWSER_TEST", start: 18, end: 18, kind: .step)
        #expect(await composer.submit() == true)
        let chromiumSpawnDeadline2 = ContinuousClock.now + .seconds(25)
        var chromiumPids2: [pid_t] = []
        while ContinuousClock.now < chromiumSpawnDeadline2 {
            chromiumPids2 = MacE2EAccessibility.chromiumPids(forProfile: taskBrowserProfile)
            if !chromiumPids2.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!chromiumPids2.isEmpty)

        // Clean stop/quit -> verify restarted sidecar PID and child Chromium Task Browser are reaped
        controller.stopSession()
        await supervisor.stop()
        #expect(supervisor.state == .stopped)

        let reapDeadline = ContinuousClock.now + .seconds(5)
        while Darwin.kill(pid2, 0) == 0, ContinuousClock.now < reapDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let probeStatus = Darwin.kill(pid2, 0)
        let probeErrno = errno
        #expect(probeStatus != 0)
        #expect(probeErrno == ESRCH)

        let quitChromiumReapDeadline = ContinuousClock.now + .seconds(8)
        while !MacE2EAccessibility.chromiumPids(forProfile: taskBrowserProfile).isEmpty,
              ContinuousClock.now < quitChromiumReapDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(MacE2EAccessibility.chromiumPids(forProfile: taskBrowserProfile).isEmpty)
    }

    private func waitForSlotDrawnAndRevealed(
        slot: CardWebSlot,
        webView: WKWebView,
        window: NSWindow,
        hosting: NSHostingView<AnyView>,
        fallbackHeight: Double = 180
    ) async throws -> Bool {
        let ready = await MacE2EAccessibility.waitUntil(timeout: .seconds(8), pump: hosting) {
            slot.host.reading["of"].numeric != nil && slot.host.failure == nil
        }
        guard ready else { return false }
        let visible = window.occlusionState.contains(.visible)
        let naturalTimeout: Duration = visible ? .seconds(10) : .milliseconds(400)
        let natural = await MacE2EAccessibility.waitUntil(timeout: naturalTimeout, pump: hosting) {
            slot.host.failure == nil
                && slot.host.drawn
                && slot.host.revealed
                && slot.host.height > 48
                && abs(webView.bounds.height - slot.host.height) < 1
        }
        if natural || visible {
            return natural
        }
        if !slot.host.drawn {
            _ = try await webView.callAsyncJavaScript(
                "return await window.webkit.messageHandlers.cardHost.postMessage({ type: 'drawn', height: h })",
                arguments: ["h": fallbackHeight],
                in: nil,
                contentWorld: .page
            )
        }
        return await MacE2EAccessibility.waitUntil(timeout: .seconds(4), pump: hosting) {
            slot.host.failure == nil
                && slot.host.drawn
                && slot.host.revealed
                && slot.host.height > 48
                && abs(webView.bounds.height - slot.host.height) < 1
        }
    }
}

@MainActor
private enum T408BannerOracle {
    static func findPhoneSceneTouchView(in root: NSView) -> PhoneSceneTouchView? {
        if let touch = root as? PhoneSceneTouchView {
            return touch
        }
        for sub in root.subviews {
            if let found = findPhoneSceneTouchView(in: sub) {
                return found
            }
        }
        return nil
    }

    static func stageScrollMinY(in hosting: NSView) -> CGFloat? {
        guard let touch = findPhoneSceneTouchView(in: hosting),
              touch.bounds.height > 100 else {
            return nil
        }
        let anchor: NSView = touch.enclosingScrollView ?? touch
        let rect = anchor.convert(anchor.bounds, to: hosting)
        guard rect.height > 100 else {
            return nil
        }
        return rect.minY
    }

    static func hasBannerButton(in hosting: NSView) -> Bool {
        MacE2EAccessibility.findElement(identifier: "sidecar-restart-button", in: hosting) != nil
    }

    static func captureBannerBand(_ hosting: NSView, topY: CGFloat) -> [UInt8] {
        let rawRect = NSRect(x: 340, y: max(0, topY - 2), width: 600, height: 70)
        let rect = rawRect.intersection(hosting.bounds)
        guard !rect.isEmpty, rect.width >= 1, rect.height >= 1 else {
            return []
        }
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: rect) else {
            return []
        }
        hosting.cacheDisplay(in: rect, to: rep)
        guard let data = rep.bitmapData else {
            return []
        }
        return Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
    }

    static func differingBytes(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
        let count = min(lhs.count, rhs.count)
        guard count > 0 else { return 0 }
        var diff = 0
        for index in 0..<count where lhs[index] != rhs[index] {
            diff += 1
        }
        return diff
    }
}

private final class T406MergeDoorServer: @unchecked Sendable {
    let port: UInt16
    let pin: String
    private let cardJSONData: Data
    private let queue = DispatchQueue(label: "T406MergeDoorServer")
    private let listener: NWListener
    private let state = StateBox()

    private final class StateBox: @unchecked Sendable {
        let mutex = Mutex(State())
    }

    private struct State: Sendable {
        var connections: [NWConnection] = []
        var sessions: [ObjectIdentifier: ConnectionSession] = [:]
        var chosenActionId: String?
        var cardRemoved = false
        var stopped = false
    }

    var address: String { "127.0.0.1:\(port)" }

    init(card: PhoneCard, expectedKey: String) async throws {
        self.cardJSONData = try JSONSerialization.data(withJSONObject: try card.value.foundation)
        let serverIdentity = try PhoneIdentity.inMemory()
        guard let pin = PhoneIdentity.pin(of: serverIdentity.certificate) else {
            throw PhoneError.invalidReply
        }
        self.pin = pin

        let tlsOptions = NWProtocolTLS.Options()
        if let secIdentity = sec_identity_create(serverIdentity.identity) {
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        }
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv13)

        let params = NWParameters(tls: tlsOptions)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener

        let capturedQueue = queue
        let capturedState = state
        let capturedCardData = cardJSONData
        listener.newConnectionHandler = { connection in
            let session = ConnectionSession(
                connection: connection,
                queue: capturedQueue,
                state: capturedState,
                expectedKey: expectedKey,
                cardJSONData: capturedCardData
            )
            let sessionID = ObjectIdentifier(connection)
            let shouldStart = capturedState.mutex.withLock { state -> Bool in
                guard !state.stopped else { return false }
                state.connections.append(connection)
                state.sessions[sessionID] = session
                return true
            }
            if shouldStart {
                session.start()
            } else {
                connection.cancel()
            }
        }

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let settled = Mutex(false)
            listener.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    if let port = listener.port?.rawValue,
                       settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            listener.start(queue: capturedQueue)
        }
        self.port = boundPort
    }

    func lastChosenActionId() -> String? {
        state.mutex.withLock { $0.chosenActionId }
    }

    func stop() {
        let connections = state.mutex.withLock {
            $0.stopped = true
            let list = $0.connections
            $0.connections.removeAll()
            $0.sessions.removeAll()
            return list
        }
        for conn in connections { conn.cancel() }
        listener.cancel()
    }

    private static func sendFrame(
        opcode: UInt8,
        payload: Data,
        on connection: NWConnection,
        completion: (@Sendable () -> Void)? = nil
    ) {
        var header: [UInt8] = [0x80 | (opcode & 0x0F)]
        let count = payload.count
        if count < 126 {
            header.append(UInt8(count))
        } else if count <= 0xFFFF {
            header.append(126)
            header.append(UInt8((count >> 8) & 0xFF))
            header.append(UInt8(count & 0xFF))
        } else {
            header.append(127)
            let len64 = UInt64(count)
            for shift in stride(from: 56, through: 0, by: -8) {
                header.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        var frame = Data(header)
        frame.append(payload)
        connection.send(content: frame, isComplete: true, completion: .contentProcessed { _ in
            completion?()
        })
    }

    private final class ConnectionSession: @unchecked Sendable {
        private static let wsMagicGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        private static let headerTerminator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
        private let connection: NWConnection
        private let queue: DispatchQueue
        private let state: StateBox
        private let expectedKey: String
        private let cardJSONData: Data
        private var buffer: [UInt8] = []
        private var upgraded = false
        private var closed = false
        private var fragmentOpcode: UInt8?
        private var fragmentData = Data()
        private var seq = 0

        init(connection: NWConnection, queue: DispatchQueue, state: StateBox, expectedKey: String, cardJSONData: Data) {
            self.connection = connection
            self.queue = queue
            self.state = state
            self.expectedKey = expectedKey
            self.cardJSONData = cardJSONData
        }

        private func releaseFromState() {
            let id = ObjectIdentifier(connection)
            state.mutex.withLock {
                _ = $0.sessions.removeValue(forKey: id)
                $0.connections.removeAll { ObjectIdentifier($0) == id }
            }
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                if case .failed = newState {
                    self.closed = true
                    self.releaseFromState()
                } else if case .cancelled = newState {
                    self.closed = true
                    self.releaseFromState()
                }
            }
            connection.start(queue: queue)
            readNext()
        }

        private func readNext() {
            guard !closed else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] content, _, isComplete, error in
                guard let self, !self.closed else { return }
                if let content, !content.isEmpty {
                    self.buffer.append(contentsOf: content)
                }
                if !self.upgraded {
                    if !self.processHTTPUpgrade(isComplete: isComplete, error: error) { return }
                } else {
                    if !self.processWebSocketFrames() { return }
                }
                if isComplete || error != nil {
                    self.closed = true
                    self.connection.cancel()
                    self.releaseFromState()
                    return
                }
                self.readNext()
            }
        }

        private func findHeaderEnd() -> Int? {
            guard buffer.count >= Self.headerTerminator.count else { return nil }
            for i in 0...(buffer.count - Self.headerTerminator.count) {
                if buffer[i] == 0x0D && buffer[i + 1] == 0x0A && buffer[i + 2] == 0x0D && buffer[i + 3] == 0x0A {
                    return i
                }
            }
            return nil
        }

        private func rejectUpgrade() {
            closed = true
            let response = Data("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
            let conn = connection
            releaseFromState()
            conn.send(content: response, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
        }

        private func processHTTPUpgrade(isComplete: Bool, error: NWError?) -> Bool {
            guard let headerEnd = findHeaderEnd() else {
                if buffer.count > 64 * 1024 || isComplete || error != nil {
                    rejectUpgrade()
                    return false
                }
                return true
            }
            let headerBytes = Data(buffer[0..<headerEnd])
            buffer.removeFirst(headerEnd + Self.headerTerminator.count)
            guard let headerText = String(data: headerBytes, encoding: .utf8),
                  let requestLine = headerText.components(separatedBy: "\r\n").first else {
                rejectUpgrade()
                return false
            }
            let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
            guard requestParts.count >= 2 else {
                rejectUpgrade()
                return false
            }
            let path = String(requestParts[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            var headers: [String: String] = [:]
            for line in headerText.components(separatedBy: "\r\n").dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { headers[name] = value }
            }
            guard String(requestParts[0]) == "GET",
                  path == LocalDoorContract.connectionPath,
                  headers[LocalDoorContract.keyHeader] == expectedKey,
                  headers["upgrade"]?.lowercased() == "websocket",
                  let wsKey = headers["sec-websocket-key"], !wsKey.isEmpty else {
                rejectUpgrade()
                return false
            }
            let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + Self.wsMagicGUID).utf8))).base64EncodedString()
            let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            connection.send(content: Data(response.utf8), isComplete: true, completion: .contentProcessed { _ in })
            upgraded = true
            return processWebSocketFrames()
        }

        private func processWebSocketFrames() -> Bool {
            while !closed {
                guard buffer.count >= 2 else { return true }
                let b0 = buffer[0], b1 = buffer[1]
                let fin = (b0 & 0x80) != 0
                let opcode = b0 & 0x0F
                let masked = (b1 & 0x80) != 0
                let lenByte = b1 & 0x7F
                var offset = 2
                let payloadLength: Int
                if lenByte < 126 {
                    payloadLength = Int(lenByte)
                } else if lenByte == 126 {
                    guard buffer.count >= offset + 2 else { return true }
                    payloadLength = (Int(buffer[offset]) << 8) | Int(buffer[offset + 1])
                    offset += 2
                } else {
                    guard buffer.count >= offset + 8 else { return true }
                    var len64: UInt64 = 0
                    for i in 0..<8 { len64 = (len64 << 8) | UInt64(buffer[offset + i]) }
                    offset += 8
                    guard (len64 >> 63) == 0, len64 <= UInt64(LocalDoorContract.maxFrameBytes) else {
                        closed = true; connection.cancel(); releaseFromState(); return false
                    }
                    payloadLength = Int(len64)
                }
                var mask: [UInt8] = []
                if masked {
                    guard buffer.count >= offset + 4 else { return true }
                    mask = Array(buffer[offset..<(offset + 4)])
                    offset += 4
                }
                guard buffer.count >= offset + payloadLength else { return true }
                var payload = Array(buffer[offset..<(offset + payloadLength)])
                buffer.removeFirst(offset + payloadLength)
                if masked {
                    for i in 0..<payload.count { payload[i] ^= mask[i & 3] }
                }
                let payloadData = Data(payload)
                switch opcode {
                case 0x8:
                    closed = true
                    let closeBody = payloadData.count >= 2 ? Data(payloadData.prefix(2)) : Data()
                    let conn = connection
                    releaseFromState()
                    T406MergeDoorServer.sendFrame(opcode: 0x8, payload: closeBody, on: conn) { conn.cancel() }
                    return false
                case 0x9:
                    T406MergeDoorServer.sendFrame(opcode: 0xA, payload: payloadData, on: connection)
                case 0x1, 0x2:
                    if fin {
                        if opcode == 0x1 { handleJSON(payloadData) }
                    } else {
                        fragmentOpcode = opcode
                        fragmentData = payloadData
                    }
                case 0x0:
                    if fragmentOpcode != nil {
                        fragmentData.append(payloadData)
                        if fin {
                            let assembled = fragmentOpcode
                            let data = fragmentData
                            fragmentOpcode = nil
                            fragmentData = Data()
                            if assembled == 0x1 { handleJSON(data) }
                        }
                    }
                default:
                    break
                }
            }
            return !closed
        }

        private func handleJSON(_ content: Data) {
            guard let json = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
                  let type = json["t"] as? String else { return }
            if type == "hello" {
                let welcome: [String: Any] = [
                    "t": "welcome",
                    "epoch": "epoch-t406",
                    "seq": 0,
                    "catchUp": "reload",
                    "access": "full",
                    "protocolVersion": LocalDoorContract.version,
                    "name": "T4-06 Door",
                    "changes": LocalDoorContract.changes,
                    "laterChanges": LocalDoorContract.laterChanges,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: welcome) {
                    T406MergeDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                }
                return
            }
            guard type == "invoke", let id = json["id"] as? Int, let channel = json["channel"] as? String else { return }
            let args = json["args"] as? [Any] ?? []
            if channel == PhoneCardRequest.act.rawValue {
                let actionId = args.dropFirst().first as? String
                state.mutex.withLock {
                    $0.chosenActionId = actionId
                    $0.cardRemoved = true
                }
                if let data = try? JSONSerialization.data(withJSONObject: ["t": "result", "id": id, "ok": true, "value": [String: Any]()]) {
                    T406MergeDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                }
                seq += 1
                let push: [String: Any] = [
                    "t": "push",
                    "seq": seq,
                    "channel": PhoneContract.cards,
                    "payload": [Any](),
                ]
                if let pushData = try? JSONSerialization.data(withJSONObject: push) {
                    T406MergeDoorServer.sendFrame(opcode: 0x1, payload: pushData, on: connection)
                }
                return
            }
            let value = replyValue(for: channel)
            if let data = try? JSONSerialization.data(withJSONObject: ["t": "result", "id": id, "ok": true, "value": value]) {
                T406MergeDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
            }
        }

        private func replyValue(for channel: String) -> Any {
            switch channel {
            case PhoneContract.cards:
                if state.mutex.withLock({ $0.cardRemoved }) {
                    return [Any]()
                }
                let cardObject = (try? JSONSerialization.jsonObject(with: cardJSONData)) ?? [String: Any]()
                return [cardObject]
            case PhoneContract.feed, PhoneRequest.computers.rawValue, PhoneCardRequest.drafts.rawValue:
                return [Any]()
            case PhoneRequest.lastTurn.rawValue:
                return NSNull()
            case PhoneRequest.board.rawValue:
                return ["seq": 1, "projects": [Any](), "tasks": [Any]()]
            case PhoneRequest.conversationState.rawValue:
                return ["busy": false]
            case PhoneRequest.conversation.rawValue:
                return ["rounds": [Any](), "more": false]
            case PhoneRequest.ownThemes.rawValue:
                return ["themes": [Any]()]
            case PhoneRequest.crewGrouping.rawValue:
                return ["grouping": "computer"]
            default:
                return [String: Any]()
            }
        }
    }
}
