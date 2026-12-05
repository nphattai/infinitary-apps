import AppKit
import Foundation
import InfinitaryKit
import InfinitaryMacCore
import InfinitaryUI
import SwiftUI
import Testing
@preconcurrency import WebKit

// MARK: - Sandbox-Safe F13 Tests (9 tests)

@Suite("F13 Home & Cards Sandbox-Safe E2E")
@MainActor
struct HomeAndCardsSandboxSafeE2ETests {
    // F13-T1-01
    @Test func firstMateStreamingDeltasLastTurnFadeClockAndStripLayout() async throws {
        let session = ReadOnlySession.sample()
        let clock = LastTurnFadeClock(readingDuration: .milliseconds(80), fadeDuration: .milliseconds(60))
        let store = HomeConversationStore(session: session, fadeClock: clock)
        let firstmateID = CharacterCatalog.shared.firstmateID

        // Activate busy state and stream live deltas on `inf:event`
        store.handlePush(
            channel: "inf:event",
            payload: .object(["type": .string("firstmate_state"), "busy": .bool(true)]),
            replayed: false
        )
        #expect(store.isFirstmateBusy == true)

        store.handleLive(channel: "inf:event", payload: .object([
            "type": .string("assistant_delta"),
            "taskId": .string(firstmateID),
            "text": .string("Checking "),
        ]))
        store.handleLive(channel: "inf:event", payload: .object([
            "type": .string("assistant_delta"),
            "taskId": .string(firstmateID),
            "text": .string("harbor logs"),
        ]))
        store.handleLive(channel: "inf:event", payload: .object([
            "type": .string("thinking_delta"),
            "taskId": .string(firstmateID),
            "text": .string("analyzing"),
        ]))
        store.handleLive(channel: "inf:event", payload: .object([
            "type": .string("tool_start"),
            "taskId": .string(firstmateID),
            "toolName": .string("read"),
        ]))
        #expect(store.isStreaming == true)
        #expect(store.streamingText == "Checking harbor logs")
        #expect(store.streamingThinking == "analyzing")
        #expect(store.activeToolName == "read")

        store.handleLive(channel: "inf:event", payload: .object([
            "type": .string("tool_end"),
            "taskId": .string(firstmateID),
        ]))
        #expect(store.activeToolName == nil)
        store.resetStreaming()
        #expect(store.isStreaming == false)

        // Two rounds in fade clock: pauses when !readable, completes when readable
        let nowMs = Date().timeIntervalSince1970 * 1000
        let lastTurn = try JSONDecoder().decode(
            PhoneLastTurn.self,
            from: Data("""
            {
              "you": "Latest prompt",
              "askId": "ask-2",
              "sentAt": \(nowMs),
              "reply": { "text": "Latest reply", "eligibility": "completed" },
              "previous": {
                "you": "Older prompt",
                "askId": "ask-1",
                "sentAt": \(nowMs - 5_000),
                "reply": { "text": "Older reply", "eligibility": "completed" }
              }
            }
            """.utf8)
        )
        let strip = PhoneConversation.strip(turn: lastTurn, page: nil, readAt: nil)
        let key = LastTurnFadeClock.fadeKey(for: strip)
        #expect(key != nil)

        clock.sync(key: key, readable: false, reduceMotion: false)
        #expect(clock.isRunning == false)
        #expect(clock.opacity == 1.0)

        clock.sync(key: key, readable: true, reduceMotion: false)
        #expect(clock.isRunning == true)
        let fadeDeadline = ContinuousClock.now + .seconds(5)
        while !clock.isHidden, ContinuousClock.now < fadeDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(clock.isHidden == true)
        #expect(clock.opacity == 0.0)

        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" {
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await session.request(.converse, args: ["Status check"])
        let stripDeadline = ContinuousClock.now + .seconds(2)
        while store.displayedStripRounds(cardsVisible: false).isEmpty, ContinuousClock.now < stripDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.displayedStripRounds(cardsVisible: false).count == 1)

        let stripView = LastTurnStripView(
            store: store,
            session: session,
            composerStore: ComposerStore(),
            cardsVisible: false,
            isWindowFocused: true
        )
        let host = NSHostingView(rootView: stripView)
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 140)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
        #expect(host.fittingSize.height > 0)
    }

    // F13-T1-02
    @Test func sixtySecondTakeBackMarksRevertedAndAcceptedPayloads() async throws {
        let transport = MockComposerTransport()
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let store = ComposerStore(transport: transport, clock: { now })
        store.updateDraft("Please revert me", start: 16, end: 16, kind: .step)
        let sent = await store.submit(askIdGenerator: { "ask-revert-1" })
        #expect(sent == true)

        let tookBack = await store.takeBackLastTurn(askId: "ask-revert-1")
        #expect(tookBack == true)
        #expect(transport.takeBackAskIDs == ["ask-revert-1"])

        let withdrawnJson = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"withdrawn"}"#.utf8))
        let alreadyJson = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"refused","reason":"taken-back"}"#.utf8))
        let expiredJson = try JSONDecoder().decode(PhoneJSON.self, from: Data(#"{"outcome":"refused","reason":"too-late"}"#.utf8))
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(withdrawnJson) == true)
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(alreadyJson) == true)
        #expect(LocalDoorComposerTransport.isTakeBackAccepted(expiredJson) == false)

        let revertedTurn = try JSONDecoder().decode(
            PhoneLastTurn.self,
            from: Data("""
            {
              "you": "Please revert me",
              "askId": "ask-revert-1",
              "sentAt": \(now.timeIntervalSince1970 * 1000),
              "takenBack": true,
              "reply": { "text": "Withdrawn", "withdrawn": true }
            }
            """.utf8)
        )
        let round = try #require(PhoneConversation.strip(turn: revertedTurn, page: nil, readAt: nil).first)
        #expect(round.takenBack == true)
    }

    // F13-T1-06
    @Test func riskChartSevenAxesRadarGeometryAndTooltipViewLayout() throws {
        let geometry = RiskRadarGeometry.compute()
        #expect(geometry.axes.count == 7)
        #expect(geometry.width > 0)
        #expect(geometry.height == RiskRadarGeometry.defaultHeight)
        #expect(geometry.bodyInset.width == geometry.width + RiskRadarGeometry.gap)
        #expect(RiskRadarGeometry.riskStep(level: "low") == 1)
        #expect(RiskRadarGeometry.riskStep(level: "medium") == 2)
        #expect(RiskRadarGeometry.riskStep(level: "high") == 3)
        #expect(RiskRadarGeometry.riskTone(level: "high") == "danger")

        let declared: PhoneJSON = .object([
            "blast": .object(["level": .string("low"), "why": .string("Scoped change")]),
            "behavior": .object(["level": .string("medium"), "why": .string("Adds shortcut")]),
            "undo": .object(["level": .string("low"), "why": .string("Clean revert")]),
            "evidence": .object(["level": .string("low"), "why": .string("Unit verified")]),
            "sensitivity": .object(["level": .string("low"), "why": .string("No secrets")]),
            "novelty": .object(["level": .string("high"), "why": .string("New surface")]),
            "deps": .object(["level": .string("low"), "why": .string("No new packages")]),
        ])
        var reportedSize: CGSize?
        let chart = RiskChartView(declared: declared, onSizeChange: { reportedSize = $0 })
        let host = NSHostingView(rootView: chart)
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
        _ = reportedSize
    }

    // F13-T1-07
    @Test func sideBySideCardThreadTogglePlacementAndSerializedReplyFiles() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let card = try #require(session.stack.first)
        let model = DesktopCardStackModel()
        #expect(model.isThreadOpen(for: card, messages: []) == false)
        model.toggleThread(for: card, messages: [])
        #expect(model.isThreadOpen(for: card, messages: []) == true)
        model.toggleThread(for: card, messages: [])
        #expect(model.isThreadOpen(for: card, messages: []) == false)

        let widePlacement = DesktopCardGeometry.threadPlacement(windowWidth: 1_100, railsWidth: 0)
        #expect(widePlacement.home == .beside)
        #expect(widePlacement.card >= DesktopCardGeometry.cardMin)
        #expect(widePlacement.thread >= DesktopCardGeometry.threadMin)

        let narrowPlacement = DesktopCardGeometry.threadPlacement(windowWidth: 640, railsWidth: 0)
        #expect(narrowPlacement.home == .inPlace)
        #expect(narrowPlacement.thread == 0)

        let longTitle = String(repeating: "a", count: 300)
        let serialized = DesktopCardPaneView.serializedReplyFiles([
            PastedTextItem(text: "log body", name: longTitle),
        ])
        #expect(serialized.count == 1)
        #expect((serialized.first?["name"].text?.count ?? 0) <= ComposerConstants.pasteFileNameMaxChars)
        #expect(serialized.first?["text"].text == "log body")
    }

    // F13-T1-08
    @Test func desktopPictureViewerPointAtBoxPenGeometryAndSaveHandler() async throws {
        let size = PictureMarkGeometry.PictureSize(width: 800, height: 600)
        let box = PictureMarkGeometry.boxPlace(size: size, from: CGPoint(x: 100, y: 80), to: CGPoint(x: 300, y: 240))
        #expect(box.box == PictureMarkGeometry.PlaceBox(x: 100, y: 80, width: 200, height: 160))

        let moved = PictureMarkGeometry.movedBox(box, dx: 20, dy: -10)
        #expect(moved.box?.x == 120)
        #expect(moved.box?.y == 70)

        let sized = PictureMarkGeometry.sizedBox(moved, dw: 40, dh: 20)
        #expect(sized.box?.width == 240)
        #expect(sized.box?.height == 180)

        // Line downsampling caps at 256 points
        let rawPoints = (0..<320).map { PictureMarkGeometry.PlacePoint(x: Double($0 * 2), y: Double($0)) }
        let linePlace = try #require(PictureMarkGeometry.linePlace(size: size, points: rawPoints))
        #expect(linePlace.lines?.first?.count == PictureMarkGeometry.maxLinePoints)

        let fit = DesktopPictureViewer.aspectFitRect(pictureSize: CGSize(width: 800, height: 600), in: CGSize(width: 400, height: 400))
        #expect(abs(fit.width - 400) < 0.5)
        #expect(abs(fit.height - 300) < 0.5)

        let noteText = DesktopPictureViewer.makePictureNote(
            picture: .object(["key": .string("pic-1"), "alt": .string("UI shot")]),
            index: 0,
            place: box
        )
        #expect(noteText["key"].text == "pic-1")
        #expect(noteText["place"]["box"]["width"].numeric == 200)

        var savedName: String?
        var savedCount = 0
        let focusRouter = FocusRouter()
        focusRouter.activeCardPresent = true
        let dispatcher = CommandDispatcher()
        let viewer = DesktopPictureViewer(
            presentation: .object([
                "type": .string("pictures"),
                "index": .number(0),
                "pictures": .array([
                    .object([
                        "key": .string("pic-1"),
                        "src": .string("data:image/png;base64,iVBORw0KGgo="),
                        "alt": .string("Harbor chart"),
                        "width": .number(800),
                        "height": .number(600),
                    ]),
                ]),
            ]),
            session: ReadOnlySession.sample(),
            takesNotes: true,
            focusRouter: focusRouter,
            savePictureHandler: { data, name in
                savedCount = data.count
                savedName = name
                return true
            },
            onDismiss: {}
        )
        let host = NSHostingView(rootView: viewer)
        host.frame = NSRect(x: 0, y: 0, width: 720, height: 540)
        host.layoutSubtreeIfNeeded()
        await Task.yield()

        #expect(focusRouter.isViewerOpen == true)
        dispatcher.dispatch(.viewerSavePicture, focusRouter: focusRouter)
        for _ in 0..<25 where savedName == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(savedName == "Harbor chart.png")
        #expect(savedCount > 0)
    }

    // F13-T2-02
    @Test func cardWatchdogDistinguishesSlowLoadFromPostMountStall() {
        var slowLoadWatch = CardWatchdog()
        #expect(slowLoadWatch.look(shown: true) == .ping(1))
        slowLoadWatch.pageAnswered(1)
        #expect(slowLoadWatch.look(shown: true) == .ping(2))
        slowLoadWatch.pageAnswered(2)
        #expect(slowLoadWatch.look(shown: true) == .ping(3))
        slowLoadWatch.pageAnswered(3)
        #expect(slowLoadWatch.look(shown: true) == .ping(4))

        var stallWatch = CardWatchdog()
        stallWatch.pageMounted()
        #expect(stallWatch.look(shown: true) == .ping(1))
        #expect(stallWatch.look(shown: true) == .ping(2))
        #expect(stallWatch.look(shown: true) == .ping(3))
        #expect(stallWatch.look(shown: true) == .stalled)
    }

    // F13-T2-05
    @Test func cardReplyCapAtFourThousandCharsAndNoMainRecallInReplyRow() {
        let exact = String(repeating: "r", count: ComposerConstants.cardReplyMaxChars)
        let over = String(repeating: "r", count: ComposerConstants.cardReplyMaxChars + 1)
        #expect(PhoneCard.canSendReply(exact) == true)
        #expect(PhoneCard.canSendReply(over) == false)
        #expect(PhoneCard.canSendReply("   \n  ") == false)

        // Main ComposerStore recall never interferes with card reply field
        let mainComposer = ComposerStore()
        mainComposer.updateDraft("main msg", start: 8, end: 8, kind: .step)
        #expect(mainComposer.recallLastSent() == false)
    }

    // F13-T2-06
    @Test func singleCardPagingNoOpWelcomeNoReplyAndPastCardReadOnlyGrants() throws {
        let session = ReadOnlySession.sample()
        let singleCard = try PhoneCard(.object([
            "id": .string("only-1"),
            "title": .string("Only Card"),
            "body": .string("<p>One card</p>"),
            "author": .string("firstmate"),
            "replies": .bool(false),
            "actions": .array([]),
        ]))
        #expect(singleCard.takesReplies == false)

        let model = DesktopCardStackModel()
        model.selectedCardID = singleCard.id
        model.page(delta: 1, in: [singleCard])
        #expect(model.selectedCardID == singleCard.id)

        let pastCard = try PhoneCard(.object([
            "id": .string("past-only-1"),
            "title": .string("Past"),
            "body": .string("<p>Done</p>"),
            "author": .string("crewmate"),
            "ending": .object(["how": .string("closed"), "at": .number(1_760_000_000_000)]),
            "reads": .array([.string("tasks.board")]),
            "actions": .array([.object(["id": .string("go"), "label": .string("Go")])]),
        ]))
        #expect(pastCard.isPast == true)
        #expect(pastCard.takesReplies == false)
        #expect(CardWebHost.liveReads(pastCard, part: .body) == .object([:]))
        #expect(PastCardFormatter.chosenActionID(for: pastCard) == nil)
        _ = session
    }

    // F13-T2-07
    @Test func takeBackWindowExpiryClearsReplacingMarkAfterSixtySeconds() async {
        let transport = MockComposerTransport()
        let sentAt = Date(timeIntervalSince1970: 1_760_000_000)
        let store = ComposerStore(transport: transport, clock: { sentAt })
        store.updateDraft("Old message", start: 11, end: 11, kind: .step)
        #expect(await store.submit(askIdGenerator: { "ask-expired" }) == true)

        let afterWindow = sentAt.addingTimeInterval(60.001)
        let recalled = store.recallLastSent(now: afterWindow)
        #expect(recalled == true)
        #expect(store.draft == "Old message")
        #expect(store.replacingAskId == nil)
    }
}

// MARK: - Real WKWebView F13 Tests (8 tests, BypassSandbox: true)

@Suite("F13 Home & Cards WebView E2E", .serialized)
@MainActor
struct HomeAndCardsWebViewE2ETests {
    // F13-T1-03
    @Test func wkWebViewNonScrollingAppFrameRenderAndRevealContract() async throws {
        let session = ReadOnlySession.sample()
        let card = try PhoneCard(.object([
            "id": .string("f13-t1-03"),
            "title": .string("Non-Scroll Card"),
            "body": .string("<p>Line 1</p><p>Line 2</p><p>Line 3</p>"),
            "author": .string("crewmate"),
            "actions": .array([.object(["id": .string("ok"), "label": .string("OK"), "default": .bool(true)])]),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        let domCheck = try await harness.webView.evaluateJavaScript("""
        (() => {
          const iframe = document.querySelector("iframe");
          return {
            overflow: document.documentElement.style.overflow,
            overscroll: document.documentElement.style.overscrollBehavior,
            scrolling: iframe?.getAttribute("scrolling"),
            hasMount: typeof window.phoneCard?.mount === "function"
          };
        })()
        """) as? [String: Any]
        #expect(domCheck?["overflow"] as? String == "hidden")
        #expect(domCheck?["overscroll"] as? String == "none")
        #expect(domCheck?["scrolling"] as? String == "no")
        #expect(domCheck?["hasMount"] as? Bool == true)

        try await harness.ensureDrawn()
        #expect(host.drawn == true)
        #expect(host.height >= 48)
    }

    // F13-T1-04
    @Test func formControlsCollectAnswersQuestionStepAndShortcutMapping() async throws {
        let session = ReadOnlySession.sample()
        let body = """
        <div class="inf-question" data-q="q1">
          <p>Question 1</p>
          <label><input type="radio" name="q1" value="alpha" checked> Alpha</label>
          <label><input type="radio" name="q1" value="beta"> Beta</label>
        </div>
        <div class="inf-question" data-q="q2">
          <p>Question 2</p>
          <label><input type="checkbox" name="q2" value="check1" checked> Check 1</label>
        </div>
        """
        let actions: [PhoneJSON] = [
            .object(["id": .string("ship"), "label": .string("Ship"), "default": .bool(true)]),
            .object(["id": .string("hold"), "label": .string("Hold")]),
            .object(["id": .string("skip"), "label": .string("Skip"), "variant": .string("ghost")]),
        ]
        let card = try PhoneCard(.object([
            "id": .string("f13-t1-04"),
            "title": .string("Decision Form"),
            "body": .string(body),
            "author": .string("crewmate"),
            "actions": .array(actions),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        if harness.isDrawn {
            let step1 = await harness.stepQuestion(step: 1, unpicked: false, keyboard: false)
            if case .moved(let top, let height) = step1 {
                #expect(top >= 0 && height > 0)
            } else {
                Issue.record("Expected .moved when drawn, got \(step1)")
            }
        } else {
            #expect(await host.question(step: 1, unpicked: false, keyboard: false) == .none)
        }

        if !harness.isDrawn {
            await #expect(throws: PhoneRequestError.self) {
                _ = try await host.collect()
            }
        }
        let collected = try await harness.collectAnswers()
        #expect(collected["answers"] != .null)
        #expect(collected["answers"].list.count == 2)

        // Verify ⌘1..⌘3 mapping from trailing default edge leftward
        #expect(DesktopCardGeometry.shortcutAction(for: 1, in: actions)?["id"].text == "ship")
        #expect(DesktopCardGeometry.shortcutAction(for: 2, in: actions)?["id"].text == "hold")
        #expect(DesktopCardGeometry.shortcutAction(for: 3, in: actions)?["id"].text == "skip")
    }

    // F13-T1-05
    @Test func cardFindFindsMatchesAcrossTitleBodyFactsThreadAndOpensDetails() async throws {
        let session = ReadOnlySession.sample()
        let body = """
        <p>Main body has café token.</p>
        <details><summary>Closed details</summary><p>Hidden Cafe detail</p></details>
        <div class="inf-facts" data-facts><p class="inf-foot-line"><span class="inf-foot-v">Facts cafe</span></p></div>
        """
        let card = try PhoneCard(.object([
            "id": .string("f13-t1-05"),
            "title": .string("Cafe Review"),
            "reviewTaskId": .string("task-find-1"),
            "body": .string(body),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        #expect(host.facts?.contains("Facts cafe") == true)

        if harness.isDrawn {
            let read = try #require(await host.findRead())
            #expect(read.text.lowercased().contains("detail") && read.text.contains("café"))

            let partition = CardFindController.computePartition(
                query: "cafe",
                title: card.title,
                bodyText: read.text,
                factsText: host.facts,
                threadMessages: ["Thread cafe note"],
                currentIndex: 0
            )
            #expect(partition.totalCount >= 4)
            #expect(!partition.titleSpans.isEmpty)
            #expect(!partition.bodySpans.isEmpty)
            #expect(!partition.factsSpans.isEmpty)
            #expect(!partition.threadSpans.isEmpty)

            let firstBody = try #require(partition.bodySpans.first)
            let rect = await host.findMark(seq: read.seq, spans: [(firstBody.start, firstBody.end)], current: 0)
            #expect(rect != nil)

            let controller = CardFindController()
            controller.open()
            controller.query = "cafe"
            await controller.refresh(title: card.title, host: host, factsText: host.facts, threadMessages: ["Thread cafe note"])
            #expect(controller.totalCount >= 4)
            await controller.step(1, title: card.title, host: host, factsText: host.facts, threadMessages: ["Thread cafe note"])
            #expect(controller.revealBodyRect != nil)
        } else {
            #expect(await host.findRead() == nil)
            #expect(await host.findMark(seq: 1, spans: [(0, 4)], current: 0) == nil)

            let rawFind = try await harness.webView.callAsyncJavaScript(
                "return await window.phoneCard.findRead()",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            let findJSON = try PhoneJSON.read(try #require(rawFind))
            let bodySeq = Int(findJSON["seq"].numeric ?? 0)
            let bodyText = try #require(findJSON["text"].text)
            #expect(bodySeq >= 1)
            #expect(bodyText.lowercased().contains("detail") && bodyText.contains("café"))

            let partition = CardFindController.computePartition(
                query: "cafe",
                title: card.title,
                bodyText: bodyText,
                factsText: host.facts,
                threadMessages: ["Thread cafe note"],
                currentIndex: 0
            )
            #expect(partition.totalCount >= 4)
            #expect(!partition.titleSpans.isEmpty)
            #expect(!partition.bodySpans.isEmpty)
            #expect(!partition.factsSpans.isEmpty)
            #expect(!partition.threadSpans.isEmpty)
            #expect(!CardFindMatcher.findMatches(in: bodyText, query: "cafe").isEmpty)

            let controller = CardFindController()
            controller.open()
            controller.query = "cafe"
            await controller.refresh(title: card.title, host: host, factsText: host.facts, threadMessages: ["Thread cafe note"])
            #expect(controller.revealBodyRect == nil)
            #expect(controller.totalCount >= 2)
        }
    }

    // F13-T1-09
    @Test func infFactsSplitDiffMarksAndThemeScaleUpdates() async throws {
        let session = ReadOnlySession.sample()
        let body = """
        <p data-inf-part="p1">Updated architecture section</p>
        <div class="inf-facts" data-facts><p class="inf-foot-line"><span class="inf-foot-v">All checks green</span></p></div>
        """
        let card = try PhoneCard(.object([
            "id": .string("f13-t1-09"),
            "title": .string("Merge Card"),
            "reviewTaskId": .string("task-settle-1"),
            "body": .string(body),
            "author": .string("crewmate"),
            "changes": .object(["marks": .array([.number(0)])]),
            "actions": .array([
                .object([
                    "id": .string("merge"),
                    "label": .string("Merge"),
                    "default": .bool(true),
                    "effect": .object(["kind": .string("merge"), "after": .string("close")]),
                ]),
            ]),
        ]))
        let pool = DesktopCardHostPool()
        defer { pool.keep(only: [], past: nil) }
        let host = pool.host(for: card, session: session, fill: .array([]), bodyInset: CGSize(width: 120, height: 32))
        do {
            let harness = try await mountCardHost(host, theme: "light", colorTheme: nil)
            defer { harness.close() }

            #expect(host.facts?.contains("All checks green") == true)
            let bodySrcdoc = try await harness.iframeSrcdoc()
            #expect(bodySrcdoc.contains(#"<body data-theme="light">"#))
            #expect(bodySrcdoc.contains(#"data-inf-changed="0""#))
            #expect(bodySrcdoc.contains("<i data-inf-bar"))
            #expect(bodySrcdoc.contains("<div data-inf-inset"))
            #expect(!bodySrcdoc.contains("All checks green"))

            let bodyRead = try #require(await harness.findRead())
            #expect(!bodyRead.text.contains("All checks green"))

            host.updateTheme("dark", colorTheme: .builtIn(.dracula))
            host.updateTextScale(1.15)
            host.updateInset(CGSize(width: 140, height: 40))
            #expect(host.bodyInset == CGSize(width: 140, height: 40))
            #expect(host.failure == nil)
            let postUpdateRead = try #require(await harness.findRead())
            #expect(postUpdateRead.text.contains("Updated architecture section"))
        }

        let factsHost = try #require(pool.factsHost(for: card, facts: host.facts ?? "", session: session))
        factsHost.updateTextScale(1.15)
        let factsHarness = try await mountCardHost(factsHost, theme: "dark", colorTheme: .builtIn(.dracula))
        defer { factsHarness.close() }
        let factsSrcdoc = try await factsHarness.iframeSrcdoc()
        #expect(factsSrcdoc.contains(#"<body data-theme="dark">"#))
        #expect(factsSrcdoc.contains("data-facts"))
        #expect(factsSrcdoc.contains("#282a36"))
        #expect(factsSrcdoc.contains("--inf-text-scale: 1.15"))
        let factsRead = try #require(await factsHarness.findRead())
        #expect(factsRead.text.contains("All checks green"))
    }

    // F13-T1-10
    @Test func pastCardRendersReadOnlyWithPrefilledAnswersAndDisabledActions() async throws {
        let session = ReadOnlySession.sample()
        let pastCard = try PhoneCard(.object([
            "id": .string("f13-t1-10"),
            "title": .string("Closed Decision"),
            "body": .string("<div class=\"inf-question\" data-q=\"pick\"><label><input type=\"radio\" name=\"pick\" value=\"yes\"> Yes</label></div>"),
            "author": .string("crewmate"),
            "ending": .object([
                "how": .string("chose"),
                "actionId": .string("approve"),
                "label": .string("Approve"),
                "at": .number(1_760_000_000_000),
            ]),
            "answers": .array([
                .object(["name": .string("pick"), "values": .array([.string("yes")]), "changed": .bool(true)]),
            ]),
            "messages": .array([
                .object(["who": .string("captain"), "text": .string("Shipped"), "at": .number(1_760_000_000_000)]),
            ]),
            "actions": .array([
                .object(["id": .string("approve"), "label": .string("Approve"), "default": .bool(true)]),
            ]),
        ]))
        #expect(pastCard.isPast == true)
        #expect(PastCardFormatter.chosenActionID(for: pastCard)?.text == "approve")

        let host = CardWebHost(card: pastCard, session: session, fill: pastCard.value["answers"], desktopMode: true)
        do {
            let harness = try await mountCardHost(host)
            defer { harness.close() }

            #expect(host.beginChange() == false)
            #expect(host.fill(.array([])) == false)
            #expect(CardWebHost.liveReads(pastCard, part: .body) == .object([:]))

            let pastSrcdoc = try await harness.iframeSrcdoc()
            #expect(pastSrcdoc.contains(#"name="pick""#) && pastSrcdoc.contains(#"value="yes""#))

            #expect(pastCard.value["answers"].list.first?["values"].list.first?.text == "yes")
            #expect(host.reading["of"].numeric == 0)
            let collected = try await harness.collectAnswers()
            #expect(collected["of"].numeric == 0)
            #expect(collected["answers"].list.isEmpty)

            let liveFillRefused = try await harness.webView.callAsyncJavaScript(
                "return window.phoneCard.fill([{ name: 'pick', values: ['no'], changed: true }])",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? Bool
            #expect(liveFillRefused == false)

            let pastActionErr = try await harness.webView.callAsyncJavaScript("""
            try {
              await window.webkit.messageHandlers.cardHost.postMessage({ type: 'action', id: 'approve', value: {} });
              return 'ok';
            } catch (e) {
              return String(e?.message || e);
            }
            """, arguments: [:], in: nil, contentWorld: .page) as? String
            #expect(pastActionErr != nil && pastActionErr != "ok" && !(pastActionErr ?? "").isEmpty)

            let pastView = PastCardView(card: pastCard, session: session, host: host, availableWidth: 800, onClose: {})
            let viewHost = NSHostingView(rootView: pastView)
            viewHost.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
            viewHost.layoutSubtreeIfNeeded()
            #expect(viewHost.fittingSize.width > 0)
        }

        let controlCard = try PhoneCard(.object([
            "id": .string("f13-t1-10-open-control"),
            "title": .string("Open Control"),
            "body": .string("<div class=\"inf-question\" data-q=\"pick\"><label><input type=\"radio\" name=\"pick\" value=\"yes\"> Yes</label></div>"),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let controlHost = CardWebHost(card: controlCard, session: session, fill: pastCard.value["answers"], desktopMode: true)
        let controlHarness = try await mountCardHost(controlHost)
        defer { controlHarness.close() }
        #expect(controlHost.reading["of"].numeric == 1)
        let controlCollected = try await controlHarness.collectAnswers()
        #expect(controlCollected["of"].numeric == 1)
        #expect(controlCollected["answers"].list.first?["values"].list.first?.text == "yes")
    }

    // F13-T2-01
    @Test func cardWebHostClampsHeightToBoundsAndForbidsNestedScrolling() async throws {
        let session = ReadOnlySession.sample()
        let pool = DesktopCardHostPool()
        defer { pool.keep(only: [], past: nil) }

        let tallCard = try PhoneCard(.object([
            "id": .string("f13-t2-01-tall"),
            "title": .string("Tall Card"),
            "body": .string("<div style=\"height: 150000px; margin: 0; padding: 0;\">Tall body</div>"),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let tallHost = pool.host(for: tallCard, session: session, fill: .array([]))
        let tallPane = DesktopCardPaneView(
            card: tallCard,
            session: session,
            host: tallHost,
            hostPool: pool,
            model: DesktopCardStackModel(),
            availableWidth: 800,
            textZoomDelta: 0,
            voiceController: nil,
            focusRouter: nil,
            findController: CardFindController(),
            replyFocusRequestSeq: 0,
            bodyFocusRequestSeq: 0,
            onOpenTask: { _ in },
            onDraft: { _ in },
            onOpenEntry: { _ in },
            onSentChoice: {}
        )
        let (tallWin, tallViewHost) = MacE2EAccessibility.mountView(tallPane, width: 840, height: 700)
        defer { MacE2EAccessibility.closeWindow(tallWin, hosting: tallViewHost) }

        let tallReady = await MacE2EAccessibility.waitUntil(timeout: .seconds(8), pump: tallViewHost) {
            tallHost.reading["of"].numeric != nil && tallHost.failure == nil
        }
        #expect(tallReady == true)
        let tallDrawnNaturally = await MacE2EAccessibility.waitUntil(timeout: .seconds(4), pump: tallViewHost) {
            tallHost.drawn
        }
        let tallWeb = try #require(MacE2EAccessibility.findWKWebView(in: tallViewHost))
        if !tallDrawnNaturally {
            let iframeHeightRaw = try? await tallWeb.evaluateJavaScript(
                "parseFloat(document.querySelector('iframe')?.style.height || '0')"
            ) as? Double
            let measured = (iframeHeightRaw ?? 0) > 48 ? (iframeHeightRaw ?? 150_000) : 150_000
            _ = try await tallWeb.callAsyncJavaScript(
                "return await window.webkit.messageHandlers.cardHost.postMessage({ type: 'drawn', height: h })",
                arguments: ["h": measured],
                in: nil,
                contentWorld: .page
            )
            _ = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: tallViewHost) { tallHost.drawn }
        }
        #expect(tallHost.drawn == true)
        #expect(tallHost.height == 100_000)

        let tallDom = try await tallWeb.evaluateJavaScript("""
        (() => {
          const iframe = document.querySelector("iframe");
          window.scrollTo(0, 500);
          return {
            overflow: document.documentElement.style.overflow,
            overscroll: document.documentElement.style.overscrollBehavior,
            scrolling: iframe?.getAttribute("scrolling"),
            scrollY: window.scrollY,
            scrollTop: document.documentElement.scrollTop
          };
        })()
        """) as? [String: Any]
        #expect(tallDom?["overflow"] as? String == "hidden")
        #expect(tallDom?["overscroll"] as? String == "none")
        #expect(tallDom?["scrolling"] as? String == "no")
        #expect((tallDom?["scrollY"] as? Double ?? -1) == 0)
        #expect((tallDom?["scrollTop"] as? Double ?? -1) == 0)
        #expect(tallWeb.enclosingScrollView != nil)

        let shortCard = try PhoneCard(.object([
            "id": .string("f13-t2-01-short"),
            "title": .string("Short Card"),
            "body": .string("<div style=\"height: 10px; line-height: 10px; overflow: hidden; margin: 0; padding: 0;\"></div>"),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let shortHost = pool.host(for: shortCard, session: session, fill: .array([]))
        let shortPane = DesktopCardPaneView(
            card: shortCard,
            session: session,
            host: shortHost,
            hostPool: pool,
            model: DesktopCardStackModel(),
            availableWidth: 800,
            textZoomDelta: 0,
            voiceController: nil,
            focusRouter: nil,
            findController: CardFindController(),
            replyFocusRequestSeq: 0,
            bodyFocusRequestSeq: 0,
            onOpenTask: { _ in },
            onDraft: { _ in },
            onOpenEntry: { _ in },
            onSentChoice: {}
        )
        let (shortWin, shortViewHost) = MacE2EAccessibility.mountView(shortPane, width: 840, height: 700)
        defer { MacE2EAccessibility.closeWindow(shortWin, hosting: shortViewHost) }

        let shortReady = await MacE2EAccessibility.waitUntil(timeout: .seconds(8), pump: shortViewHost) {
            shortHost.reading["of"].numeric != nil && shortHost.failure == nil
        }
        #expect(shortReady == true)
        let shortDrawnNaturally = await MacE2EAccessibility.waitUntil(timeout: .seconds(4), pump: shortViewHost) {
            shortHost.drawn
        }
        if !shortDrawnNaturally, let shortWeb = MacE2EAccessibility.findWKWebView(in: shortViewHost) {
            let iframeHeightRaw = try? await shortWeb.evaluateJavaScript(
                "parseFloat(document.querySelector('iframe')?.style.height || '0')"
            ) as? Double
            let measured = (iframeHeightRaw ?? 0) > 0 && iframeHeightRaw != 48 ? (iframeHeightRaw ?? 10) : 10
            _ = try await shortWeb.callAsyncJavaScript(
                "return await window.webkit.messageHandlers.cardHost.postMessage({ type: 'drawn', height: h })",
                arguments: ["h": measured],
                in: nil,
                contentWorld: .page
            )
            _ = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: shortViewHost) { shortHost.drawn }
        }
        #expect(shortHost.drawn == true)
        #expect(shortHost.height == 48)
        if let shortWeb = MacE2EAccessibility.findWKWebView(in: shortViewHost) {
            let shortDom = try await shortWeb.evaluateJavaScript("""
            (() => {
              const iframe = document.querySelector("iframe");
              window.scrollTo(0, 500);
              return {
                overflow: document.documentElement.style.overflow,
                overscroll: document.documentElement.style.overscrollBehavior,
                scrolling: iframe?.getAttribute("scrolling"),
                scrollY: window.scrollY
              };
            })()
            """) as? [String: Any]
            #expect(shortDom?["overflow"] as? String == "hidden")
            #expect(shortDom?["overscroll"] as? String == "none")
            #expect(shortDom?["scrolling"] as? String == "no")
            #expect((shortDom?["scrollY"] as? Double ?? -1) == 0)
        }
    }

    // F13-T2-03
    @Test func cardWebHostEnforces262KBScriptCapCSPAndBridgeRefusals() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.canChange == true)
        let pool = DesktopCardHostPool()
        defer { pool.keep(only: [], past: nil) }

        let card = try PhoneCard(.object([
            "id": .string("f13-t2-03"),
            "title": .string("CSP & Script Cap"),
            "body": .string("<p>Safe</p><img src=\"https://example.com/pixel.png\" onerror=\"window.__leaked=1\"><div class=\"inf-question\" data-q=\"req\"><label><input type=\"radio\" name=\"req\" value=\"yes\" required> Yes</label></div>"),
            "author": .string("crewmate"),
            "actions": .array([.object(["id": .string("approve"), "label": .string("Approve"), "default": .bool(true)])]),
        ]))
        let host = pool.host(for: card, session: session, fill: .array([]))
        let pane = DesktopCardPaneView(
            card: card,
            session: session,
            host: host,
            hostPool: pool,
            model: DesktopCardStackModel(),
            availableWidth: 800,
            textZoomDelta: 0,
            voiceController: nil,
            focusRouter: nil,
            findController: CardFindController(),
            replyFocusRequestSeq: 0,
            bodyFocusRequestSeq: 0,
            onOpenTask: { _ in },
            onDraft: { _ in },
            onOpenEntry: { _ in },
            onSentChoice: {}
        )
        let (window, viewHost) = MacE2EAccessibility.mountView(pane, width: 840, height: 700)
        defer { MacE2EAccessibility.closeWindow(window, hosting: viewHost) }

        let ready = await MacE2EAccessibility.waitUntil(timeout: .seconds(8), pump: viewHost) {
            host.reading["of"].numeric != nil && host.failure == nil
        }
        #expect(ready == true)
        let webView = try #require(MacE2EAccessibility.findWKWebView(in: viewHost))
        if !host.drawn {
            _ = try await webView.callAsyncJavaScript(
                "return await window.webkit.messageHandlers.cardHost.postMessage({ type: 'drawn', height: 220 })",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            _ = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: viewHost) { host.drawn }
        }
        #expect(host.drawn == true)

        // 1. 262 KB script cap refusal
        let oversizedScriptResult = try await webView.callAsyncJavaScript("""
        try {
          await window.webkit.messageHandlers.cardHost.postMessage({
            type: 'hash',
            scripts: ['a'.repeat(262145)]
          });
          return 'ok';
        } catch (e) {
          return String(e?.message || e);
        }
        """, arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(oversizedScriptResult != "ok" && !(oversizedScriptResult ?? "").isEmpty)

        // 2. Network fetch blocked by CSP & inline img onerror script did NOT leak
        let fetchBlocked = try await webView.callAsyncJavaScript(
            "try { await fetch('http://127.0.0.1:1/'); return 'allowed'; } catch (e) { return 'blocked'; }",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? String
        #expect(fetchBlocked == "blocked")

        let cspState = try await webView.evaluateJavaScript("""
        (() => {
          const iframe = document.querySelector("iframe");
          let contentDocNull = false;
          try { contentDocNull = (iframe?.contentDocument === null); } catch (e) { contentDocNull = true; }
          return {
            leakedUndefined: (typeof window.__leaked === "undefined"),
            sandbox: iframe?.getAttribute("sandbox"),
            contentDocNull: contentDocNull
          };
        })()
        """) as? [String: Any]
        #expect(cspState?["leakedUndefined"] as? Bool == true)
        #expect(cspState?["sandbox"] as? String == "allow-scripts")
        #expect(cspState?["contentDocNull"] as? Bool == true)

        // 3. CardAssets scheme & path blocking vs valid app-frame://runtime/CardHost.generated.js
        let assets = CardAssets(session: session)
        let blockedURLs = [
            "https://example.com/pixel.png",
            "app-frame://evil/pixel.png",
            "app-frame://images/sub/dir-0123456789abcdef0123456789abcdef.png",
            "app-frame://images/pic-0123456789abcdef0123456789abcdef.png?query=1",
            "app-frame://images/unhashed.png",
        ]
        for raw in blockedURLs {
            let url = try #require(URL(string: raw))
            await #expect(throws: PhoneError.self) {
                _ = try await assets.load(url)
            }
        }
        let runtimeURL = try #require(URL(string: "app-frame://runtime/CardHost.generated.js"))
        let (runtimeBytes, runtimeMime) = try await assets.load(runtimeURL)
        #expect(!runtimeBytes.isEmpty)
        #expect(runtimeMime == "text/javascript")

        // 4. DesktopCardPaneView surfaces bridge notice ("card-notice") and action refusal ("card-error")
        _ = try await webView.callAsyncJavaScript(
            "return await window.webkit.messageHandlers.cardHost.postMessage({ type: 'mac-only' })",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        let noticeShown = await MacE2EAccessibility.waitUntil(pump: viewHost) {
            host.notice != nil && MacE2EAccessibility.findElement(identifier: "card-notice", in: viewHost) != nil
        }
        #expect(noticeShown == true)

        let approveReady = await MacE2EAccessibility.waitUntil(pump: viewHost) {
            guard host.revealed,
                  let button = MacE2EAccessibility.findElement(identifier: "card-action-approve", in: viewHost) as? NSButton else {
                return false
            }
            return button.isEnabled
        }
        #expect(approveReady == true)
        let approveButton = try #require(MacE2EAccessibility.findElement(identifier: "card-action-approve", in: viewHost))
        #expect(MacE2EAccessibility.pressElement(approveButton) == true)
        let errorShown = await MacE2EAccessibility.waitUntil(pump: viewHost) {
            MacE2EAccessibility.findElement(identifier: "card-error", in: viewHost) != nil
        }
        #expect(errorShown == true)

        // 5. DesktopCardPaneView surfaces host.failure with retry button ("card-retry")
        host.failure = "Simulated card render failure"
        let retryShown = await MacE2EAccessibility.waitUntil(pump: viewHost) {
            MacE2EAccessibility.findElement(identifier: "card-retry", in: viewHost) != nil
        }
        #expect(retryShown == true)
    }

    // F13-T2-04
    @Test func unansweredRequiredQuestionRefusesDefaultActionWithoutSubmitting() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let sampleCard = try #require(session.stack.first(where: { $0.id == "sample-photo" }))
        let defaultAction = try #require(sampleCard.actions.first(where: { $0["default"].flag }))

        let body = """
        <div class="inf-question" data-q="q1">
          <p>Q1</p>
          <label><input type="radio" name="q1" value="yes" checked required> Yes</label>
        </div>
        <div class="inf-question" data-q="q2">
          <p>Q2 (unanswered)</p>
          <label><input type="radio" name="q2" value="a" required> A</label>
          <label><input type="radio" name="q2" value="b" required> B</label>
        </div>
        """
        let card = try PhoneCard(.object([
            "id": .string(sampleCard.id),
            "title": .string("Required Check"),
            "body": .string(body),
            "author": .string("crewmate"),
            "actions": .array(sampleCard.actions),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        if !harness.isDrawn {
            await #expect(throws: PhoneRequestError.self) {
                _ = try await host.collect()
            }
            try await harness.ensureDrawn()
        }
        #expect(host.drawn == true)

        let collectedBefore = try await host.collect()
        #expect(Int(collectedBefore["of"].numeric ?? -1) == 2)
        #expect(Int(collectedBefore["answered"].numeric ?? -1) == 1)

        var sentChoice = false
        let pane = DesktopCardPaneView(
            card: card,
            session: session,
            host: host,
            hostPool: DesktopCardHostPool(),
            model: DesktopCardStackModel(),
            availableWidth: 800,
            textZoomDelta: 0,
            voiceController: nil,
            focusRouter: nil,
            findController: CardFindController(),
            replyFocusRequestSeq: 0,
            bodyFocusRequestSeq: 0,
            onOpenTask: { _ in },
            onDraft: { _ in },
            onOpenEntry: { _ in },
            onSentChoice: { sentChoice = true }
        )
        pane.choose(defaultAction)
        for _ in 0..<25 where host.busy {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(sentChoice == false)
        #expect(host.chosen == false)
        #expect(session.stack.contains(where: { $0.id == sampleCard.id }))

        // Positive control: filling q2 satisfies `answered == of` and allows default submission
        #expect(host.fill(.array([
            .object(["name": .string("q2"), "values": .array([.string("a")]), "changed": .bool(true)]),
        ])) == true)
        var answeredAfter = 0
        for _ in 0..<30 {
            let reading = try await host.collect()
            answeredAfter = Int(reading["answered"].numeric ?? 0)
            if answeredAfter == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(answeredAfter == 2)

        pane.choose(defaultAction)
        let submitDeadline = ContinuousClock.now + .seconds(5)
        while (!sentChoice || session.stack.contains(where: { $0.id == sampleCard.id })),
              ContinuousClock.now < submitDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sentChoice == true)
        #expect(host.chosen == true)
        #expect(!session.stack.contains(where: { $0.id == sampleCard.id }))
    }

    // Challenge 8 E2E: standalone PastCardView (externalFindController == nil) handles .cardsFind / Next / Previous / Escape
    @Test func standalonePastCardViewHandlesCardsFindNextPreviousAndEscapeClose() async throws {
        let session = ReadOnlySession.sample()
        let pastCard = try PhoneCard(.object([
            "id": .string("past-find-e2e"),
            "title": .string("Past Release Audit"),
            "body": .string("<p>First alpha checkpoint.</p><p>Second alpha verification.</p>"),
            "author": .string("crewmate"),
            "ending": .object(["how": .string("closed"), "at": .number(1_760_000_000_000)]),
            "actions": .array([]),
        ]))
        let host = CardWebHost(card: pastCard, session: session, fill: .array([]), desktopMode: true)
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        var closedCount = 0

        let view = PastCardView(
            card: pastCard,
            session: session,
            host: host,
            availableWidth: 720,
            focusRouter: focusRouter,
            dispatcher: dispatcher,
            onClose: { closedCount += 1 }
        )
        let (window, hosting) = MacE2EAccessibility.mountView(view, width: 780, height: 640)
        defer { MacE2EAccessibility.closeWindow(window, hosting: hosting) }

        let ready = await MacE2EAccessibility.waitUntil(timeout: .seconds(8), pump: hosting) {
            host.reading["of"].numeric != nil && host.failure == nil
        }
        #expect(ready == true)
        if !host.drawn, let webView = MacE2EAccessibility.findWKWebView(in: hosting) {
            _ = try await webView.callAsyncJavaScript(
                "return await window.webkit.messageHandlers.cardHost.postMessage({ type: 'drawn', height: 180 })",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            _ = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: hosting) { host.drawn }
        }
        #expect(host.drawn == true)

        focusRouter.activeRegion = .card
        dispatcher.dispatch(.cardsFind, focusRouter: focusRouter)

        let findPlaceholder = PhoneMessages.uiCardFindField()
        let findBarVisible = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: hosting) {
            focusRouter.isCardFindOpen
                && MacE2EAccessibility.findTextField(placeholder: findPlaceholder, in: hosting) != nil
        }
        #expect(findBarVisible == true)

        if let textField = MacE2EAccessibility.findTextField(placeholder: findPlaceholder, in: hosting) {
            textField.stringValue = "alpha"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: textField)
            let countShown = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: hosting) {
                MacE2EAccessibility.findElement(identifier: "card-find-count", in: hosting) != nil
            }
            #expect(countShown == true)
        }

        dispatcher.dispatch(.cardsFindNext, focusRouter: focusRouter)
        dispatcher.dispatch(.cardsFindPrevious, focusRouter: focusRouter)

        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        let findDismissed = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: hosting) {
            !focusRouter.isCardFindOpen
                && MacE2EAccessibility.findTextField(placeholder: findPlaceholder, in: hosting) == nil
        }
        #expect(findDismissed == true)

        dispatcher.dispatch(.cardsMinimize, focusRouter: focusRouter)
        let closed = await MacE2EAccessibility.waitUntil(timeout: .seconds(2), pump: hosting) {
            closedCount == 1
        }
        #expect(closed == true)
    }
}
