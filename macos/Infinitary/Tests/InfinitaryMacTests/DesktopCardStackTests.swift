import AppKit
import Foundation
import InfinitaryKit
import InfinitaryUI
import SwiftUI
import Testing
@testable import InfinitaryMacCore

@Suite("F13b Desktop Card Stack & Controls", .serialized)
@MainActor
struct DesktopCardStackTests {
    // MARK: - Helpers

    private static func makeCard(
        id: String = "card-1",
        title: String = "Review merge request",
        author: String = "crewmate",
        body: String = "<p>Hello desktop card</p>",
        offerID: String? = "offer-1",
        width: String? = nil,
        isPast: Bool = false,
        chosenActionID: String? = nil,
        hasRisk: Bool = false,
        messages: [PhoneJSON] = []
    ) throws -> PhoneCard {
        var actions: [PhoneJSON] = [
            .object(["id": .string("approve"), "label": .string("Approve"), "default": .bool(true)]),
            .object(["id": .string("request-changes"), "label": .string("Request changes"), "variant": .string("secondary")]),
            .object(["id": .string("decline"), "label": .string("Decline"), "variant": .string("ghost")]),
        ]
        if id == "note-card" {
            actions = []
        }

        var fields: [String: PhoneJSON] = [
            "id": .string(id),
            "title": .string(title),
            "author": .string(author),
            "body": .string(body),
            "actions": .array(actions),
            "taskId": .string("task-1"),
        ]
        if let offerID { fields["offerId"] = .string(offerID) }
        if let width { fields["width"] = .string(width) }
        if hasRisk {
            fields["risk"] = .object([
                "declared": .object([
                    "blast": .object(["level": .string("low"), "why": .string("Single module")]),
                    "behavior": .object(["level": .string("medium"), "why": .string("Adds opt-in UI")]),
                    "undo": .object(["level": .string("low"), "why": .string("Clean revert")]),
                    "evidence": .object(["level": .string("low"), "why": .string("3x passing tests")]),
                    "sensitivity": .object(["level": .string("low"), "why": .string("No secrets")]),
                    "novelty": .object(["level": .string("high"), "why": .string("New desktop view")]),
                    "deps": .object(["level": .string("low"), "why": .string("No new packages")]),
                ])
            ])
        }
        if isPast {
            var ending: [String: PhoneJSON] = [
                "how": .string(chosenActionID != nil ? "chose" : "closed"),
                "at": .number(1_760_000_000_000),
            ]
            if let chosenActionID {
                ending["actionId"] = .string(chosenActionID)
                ending["label"] = .string("Approve")
            }
            fields["ending"] = .object(ending)
            fields["answers"] = .array([
                .object(["name": .string("anything_else"), "values": .array([]), "written": .string("Ship it")])
            ])
            fields["messages"] = .array(messages)
        }
        return try PhoneCard(.object(fields))
    }

    // MARK: - Geometry Tests

    @Test func cardGeometrySizesAndThreadPlacementLadder() {
        #expect(DesktopCardGeometry.cardSizes[.regular] == 560)
        #expect(DesktopCardGeometry.cardSizes[.wide] == 800)
        #expect(DesktopCardGeometry.cardSizes[.full] == 1_040)
        #expect(DesktopCardGeometry.threadMin == 288)
        #expect(DesktopCardGeometry.threadMax == 360)
        #expect(DesktopCardGeometry.cardMin == 400)
        #expect(DesktopCardGeometry.threadStageMargin == 32)

        // Default requested width is wide (800), clamped by dragged bounds [480, 1040]
        #expect(DesktopCardGeometry.requestedCardWidth(width: nil) == 800)
        #expect(DesktopCardGeometry.requestedCardWidth(width: .regular) == 560)
        #expect(DesktopCardGeometry.requestedCardWidth(width: .full) == 1_040)
        #expect(DesktopCardGeometry.requestedCardWidth(width: nil, dragged: 300) == 480)
        #expect(DesktopCardGeometry.requestedCardWidth(width: nil, dragged: 1_500) == 1_040)

        // Wide window fits beside cleanly
        let wideBeside = DesktopCardGeometry.threadPlacement(windowWidth: 1_280, railsWidth: 0, cardMax: 800)
        #expect(wideBeside.home == .beside)
        #expect(wideBeside.folded == false)
        #expect(wideBeside.thread == 360)
        #expect(wideBeside.card == 800)

        // Narrow window (< 720) falls back to in-place
        let narrow = DesktopCardGeometry.threadPlacement(windowWidth: 680, railsWidth: 0, cardMax: 560)
        #expect(narrow.home == .inPlace)
        #expect(narrow.thread == 0)
        #expect(narrow.card == 560)

        // Docked rails fold when stage leaves card < 400 but full window fits beside
        let foldedBeside = DesktopCardGeometry.threadPlacement(windowWidth: 900, railsWidth: 240, cardMax: 560)
        #expect(foldedBeside.home == .beside)
        #expect(foldedBeside.folded == true)
        #expect(foldedBeside.card >= 400)

        // Maximized placement
        let maxClosed = DesktopCardGeometry.maximizedPlacement(windowWidth: 1_200, threadOpen: false)
        #expect(maxClosed.home == .none)
        #expect(maxClosed.card == 1_168)
        #expect(maxClosed.thread == 0)

        let maxOpen = DesktopCardGeometry.maximizedPlacement(windowWidth: 1_200, threadOpen: true)
        #expect(maxOpen.home == .beside)
        #expect(maxOpen.thread == 360)
        #expect(maxOpen.card == 808)

        let maxNarrow = DesktopCardGeometry.maximizedPlacement(windowWidth: 680, threadOpen: true)
        #expect(maxNarrow.home == .inPlace)
        #expect(maxNarrow.thread == 0)
    }

    @Test func footerOrderAndShortcutMapping() throws {
        let card = try Self.makeCard()
        let ordered = DesktopCardGeometry.footerOrder(for: card.actions)
        // Ghost first, then non-default, then default last
        #expect(ordered.map { $0["id"].text } == ["decline", "request-changes", "approve"])

        // ⌘1 -> default/rightmost, ⌘2 -> 2nd from right, ⌘3 -> 3rd from right
        #expect(DesktopCardGeometry.shortcutAction(for: 1, in: card.actions)?["id"].text == "approve")
        #expect(DesktopCardGeometry.shortcutAction(for: 2, in: card.actions)?["id"].text == "request-changes")
        #expect(DesktopCardGeometry.shortcutAction(for: 3, in: card.actions)?["id"].text == "decline")
        #expect(DesktopCardGeometry.shortcutAction(for: 4, in: card.actions) == nil)
    }

    // MARK: - CardFind Tests

    @Test func cardFindMatcherFoldsDiacriticsQuotesWhitespaceAndUTF16Spans() {
        let source = "Café’s   “alpha”\n  beta 🚀 café"
        let spans = CardFindMatcher.findMatches(in: source, query: "cafe's \"alpha\" beta")
        #expect(spans.count == 1)
        if let first = spans.first {
            let ns = source as NSString
            let matched = ns.substring(with: NSRange(location: first.start, length: first.end - first.start))
            #expect(matched == "Café’s   “alpha”\n  beta")
        }

        // Surrogate pair UTF-16 offset preservation after emoji
        let cafeSpans = CardFindMatcher.findMatches(in: source, query: "cafe")
        #expect(cafeSpans.count == 2)
        if cafeSpans.count == 2 {
            let ns = source as NSString
            #expect(ns.substring(with: NSRange(location: cafeSpans[0].start, length: cafeSpans[0].end - cafeSpans[0].start)) == "Café")
            #expect(ns.substring(with: NSRange(location: cafeSpans[1].start, length: cafeSpans[1].end - cafeSpans[1].start)) == "café")
        }

        // Whitespace-only query finds nothing
        #expect(CardFindMatcher.findMatches(in: source, query: "   \n\t ").isEmpty)
    }

    @Test func cardFindPartitionOrdersTitleBodyFactsAndThread() {
        let part0 = CardFindController.computePartition(
            query: "apple",
            title: "Apple pie",
            bodyText: "One apple and two apple",
            factsText: "Fact apple",
            threadMessages: ["Thread apple", "No match", "Second apple"],
            currentIndex: 2
        )
        #expect(part0.totalCount == 6)
        #expect(part0.titleSpans.count == 1)
        #expect(part0.bodySpans.count == 2)
        #expect(part0.factsSpans.count == 1)
        #expect(part0.threadSpans[0]?.count == 1)
        #expect(part0.threadSpans[2]?.count == 1)
        #expect(part0.activeRegion == .body)
        #expect(part0.bodyLocalIndex == 1)

        // Wrap to thread message
        let partThread = CardFindController.computePartition(
            query: "apple",
            title: "Apple pie",
            bodyText: "One apple and two apple",
            factsText: "Fact apple",
            threadMessages: ["Thread apple", "No match", "Second apple"],
            currentIndex: 5
        )
        #expect(partThread.activeRegion == .threadMessage(2))
        #expect(partThread.bodyLocalIndex == -1)
    }

    // MARK: - RiskRadar Tests

    @Test func riskRadarGeometryMatchesSevenAxesAndStepMapping() {
        let geom = RiskRadarGeometry.compute()
        #expect(geom.height == 128)
        #expect(geom.radius == 40)
        #expect(geom.axes.map(\.id) == ["blast", "behavior", "undo", "evidence", "sensitivity", "novelty", "deps"])
        #expect(geom.axes[0].angle == 0)
        #expect(geom.width > 120)
        #expect(geom.bodyInset.width == geom.width + RiskRadarGeometry.gap)
        #expect(geom.bodyInset.height == geom.height - RiskRadarGeometry.oneLineHeadlineToBody)

        // Top point at radius 40, angle 0 -> (cx, cy - 40)
        let topPt = RiskRadarGeometry.radarPoint(cx: geom.cx, cy: geom.cy, radius: geom.radius, angle: 0)
        #expect(topPt.x == geom.cx)
        #expect(topPt.y == geom.cy - 40)

        #expect(RiskRadarGeometry.riskStep(level: "low") == 1)
        #expect(RiskRadarGeometry.riskStep(level: "medium") == 2)
        #expect(RiskRadarGeometry.riskStep(level: "high") == 3)
        #expect(RiskRadarGeometry.riskTone(level: "low") == "ok")
        #expect(RiskRadarGeometry.riskTone(level: "medium") == "warn")
        #expect(RiskRadarGeometry.riskTone(level: "high") == "danger")
    }

    // MARK: - Picture Mark Geometry Tests

    @Test func pictureMarkGeometryBoxesLinesAndSteps() {
        let size = PictureMarkGeometry.PictureSize(width: 1_000, height: 500)
        #expect(PictureMarkGeometry.markUnit(size) == 2.0)
        #expect(PictureMarkGeometry.keyStep(size: size) == 10.0)

        let box = PictureMarkGeometry.boxPlace(size: size, from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 50))
        #expect(box.box == PictureMarkGeometry.PlaceBox(x: 100, y: 50, width: 200, height: 150))

        let moved = PictureMarkGeometry.movedBox(box, dx: 900, dy: -20)
        #expect(moved.box?.x == 800)
        #expect(moved.box?.y == 30)

        let clampedTop = PictureMarkGeometry.movedBox(box, dx: -200, dy: -100)
        #expect(clampedTop.box?.x == 0)
        #expect(clampedTop.box?.y == 0)

        let sized = PictureMarkGeometry.sizedBox(box, dw: 50, dh: -200)
        #expect(sized.box?.width == 250)
        #expect(sized.box?.height == 1)

        // Over-limit line (>256 points) is thinned to maxLinePoints preserving start & end
        let manyPoints = (0..<400).map { PictureMarkGeometry.PlacePoint(x: Double($0), y: Double($0)) }
        let line = PictureMarkGeometry.linePlace(size: size, points: manyPoints)
        #expect(line?.lines?.first?.count == PictureMarkGeometry.maxLinePoints)
        #expect(line?.lines?.first?.first?.x == 0)
        #expect(line?.lines?.first?.last?.x == 399)
    }

    // MARK: - CardWebHost, CardAssets & Session Integration Tests

    @Test func cardAssetsResolvesCardHostAndWebHostDesktopMode() throws {
        let jsURL = CardAssets.resourceURL(for: "CardHost.generated", withExtension: "js")
        #expect(jsURL != nil)

        let session = ReadOnlySession.sample()
        let card = try Self.makeCard(hasRisk: true)
        let host = CardWebHost(
            card: card,
            session: session,
            fill: .array([]),
            desktopMode: true,
            bodyInset: RiskRadarGeometry.compute().bodyInset
        )
        #expect(host.desktopMode == true)
        #expect(host.bodyInset != nil)

        var escaped = false
        var openedEntry: String?
        var openedImage: PhoneJSON?
        host.onEscape = { escaped = true }
        host.onEntry = { openedEntry = $0 }
        host.onImage = { openedImage = $0 }

        host.onEscape?()
        host.onEntry?("entry-42")
        host.onImage?(.object(["index": .number(0)]))

        #expect(escaped == true)
        #expect(openedEntry == "entry-42")
        #expect(openedImage?["index"].numeric == 0)

        host.updateInset(CGSize(width: 220, height: 90))
        #expect(host.bodyInset == CGSize(width: 220, height: 90))
        host.updateTextScale(1.25)
        host.close()
    }

    @Test func hostPoolKeysByCardOfferAndPastFlag() throws {
        let session = ReadOnlySession.sample()
        let pool = DesktopCardHostPool()

        let cardA = try Self.makeCard(id: "c1", offerID: "o1", isPast: false)
        let cardASame = try Self.makeCard(id: "c1", offerID: "o1", isPast: false)
        let cardB = try Self.makeCard(id: "c1", offerID: "o2", isPast: false)
        let cardPast = try Self.makeCard(id: "c1", offerID: "o1", isPast: true)

        #expect(DesktopCardHostPool.key(cardA) == "c1:o1:false")
        #expect(DesktopCardHostPool.key(cardPast) == "c1:o1:true")

        let hostA = pool.host(for: cardA, session: session, fill: .array([]))
        let hostASame = pool.host(for: cardASame, session: session, fill: .array([]))
        let hostB = pool.host(for: cardB, session: session, fill: .array([]))
        let hostPast = pool.host(for: cardPast, session: session, fill: .array([]))

        #expect(hostA === hostASame)
        #expect(hostA !== hostB)
        #expect(hostA !== hostPast)
        #expect(pool.count == 3)

        pool.keep(only: [cardA], past: nil)
        #expect(pool.count == 1)
    }

    @Test func stackModelDraftThreadPastCardAndSampleSessionTransitions() async throws {
        let session = ReadOnlySession.sample()
        // Wait briefly for sample session initial cards if needed, or exercise direct model & session APIs
        for _ in 0..<20 where session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }

        let model = DesktopCardStackModel()
        model.reconcileStack(session: session, isTypingInBodyOrReply: false)

        if let first = session.stack.first {
            #expect(model.activeCard(in: session)?.id == first.id)

            // Thread open/collapse toggle
            #expect(model.isThreadOpen(for: first, messages: []) == false)
            model.toggleThread(for: first, messages: [])
            #expect(model.isThreadOpen(for: first, messages: []) == true)
            model.toggleThread(for: first, messages: [])
            #expect(model.isThreadOpen(for: first, messages: []) == false)

            // Point-At toggle
            #expect(model.isPointAtActive(for: first.id) == false)
            model.togglePointAt(for: first.id)
            #expect(model.isPointAtActive(for: first.id) == true)
            model.setPointAt(false, for: first.id)
            #expect(model.isPointAtActive(for: first.id) == false)

            // Draft words & notes state
            session.cardDrafts.type(first.id, words: "Looks good to me")
            #expect(session.cardDrafts.words[first.id] == "Looks good to me")
            let note: PhoneJSON = .object(["key": .string("p1"), "kind": .string("paragraph"), "excerpt": .string("Hello"), "comment": .string("Fix typo")])
            session.cardDrafts.note(first.id, notes: [note])
            #expect(session.cardDrafts.notes[first.id]?.count == 1)

            // Paging across sample stack
            if session.stack.count > 1 {
                let second = session.stack[1]
                model.page(delta: 1, in: session.stack)
                #expect(model.selectedCardID == second.id)
                model.page(delta: -1, in: session.stack)
                #expect(model.selectedCardID == first.id)
            }

            // Reply submission through ReadOnlySession.sample()
            try await session.change(
                .reply(card: first.id, text: "Checking details", before: 0),
                .reply,
                [.string(first.id), .object(["text": .string("Checking details")]), first.submission(), .bool(false)]
            )
            let threadMsgs = session.threads[first.id]?["messages"].list ?? []
            #expect(threadMsgs.count >= 2)
            #expect(model.isThreadOpen(for: first, messages: threadMsgs) == true)

            // Choosing an action on sample session removes card from stack
            if let action = first.actions.first {
                let countBefore = session.stack.count
                try await session.change(
                    .choose(card: first.id, lifecycle: first.lifecycleID, offer: first.offerID),
                    .act,
                    [.string(first.id), action["id"], .string("chrome"), .object(["answers": .array([])]), first.submission()]
                )
                #expect(session.stack.count == countBefore - 1)
            }
        }

        // Past card opening and formatting
        let pastMsg: PhoneJSON = .object(["who": .string("captain"), "text": .string("Please check"), "at": .number(1_760_000_000_000)])
        let past = try Self.makeCard(id: "past-1", isPast: true, chosenActionID: "approve", hasRisk: true, messages: [pastMsg])
        #expect(PastCardFormatter.chosenActionID(for: past) == .string("approve"))
        #expect(!PastCardFormatter.stripLine(for: past, taskKey: "INF-42").isEmpty)

        // Inject into pastCards via direct selection test: openPastCard on live stack or pastCards
        let slot = DesktopCardStackSlot(model: model)
        #expect(slot.model === model)
        model.activePastCard = past
        #expect(model.activeCard(in: session)?.id == "past-1")
        model.closePastCard()
        #expect(model.activePastCard == nil)

        // DesktopPictureViewer Esc priority & note queue seam
        var dismissed = false
        let viewer = DesktopPictureViewer(
            presentation: .object([
                "type": .string("pictures"),
                "index": .number(0),
                "pictures": .array([.object(["key": .string("pic-1"), "src": .string("data:image/png;base64,iVBORw0KGgo="), "alt": .string("Diagram"), "width": .number(800), "height": .number(600)])])
            ]),
            session: session,
            takesNotes: true,
            onDismiss: { dismissed = true }
        )
        viewer.handleEscape()
        #expect(dismissed == true)
    }

    @Test func hostPoolReplaceIncrementsRevisionAndInvalidatesObservation() throws {
        let session = ReadOnlySession.sample()
        let pool = DesktopCardHostPool()
        let card = try Self.makeCard(id: "retry-card", offerID: "o1")

        let invalidated = FlagBox()
        let initialHost = withObservationTracking {
            pool.host(for: card, session: session, fill: .array([]))
        } onChange: {
            invalidated.set()
        }
        let revBefore = pool.revision

        let replacement = pool.replace(card, session: session, fill: .array([]))
        #expect(invalidated.get() == true)
        #expect(pool.revision == revBefore &+ 1)
        #expect(replacement !== initialHost)
        #expect(pool.host(for: card, session: session, fill: .array([])) === replacement)
    }

    @Test func inlineReplyBarReregistersDictationFieldRegistryAcrossCardPaging() async throws {
        let session = ReadOnlySession.sample()
        let card1 = try Self.makeCard(id: "page-card-1", offerID: "o1")
        let card2 = try Self.makeCard(id: "page-card-2", offerID: "o2")

        let holder = CardHolder(card: card1)
        let hostPool = DesktopCardHostPool()
        let model = DesktopCardStackModel()
        let focusRouter = FocusRouter()
        let voiceController = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
            speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "hello")
        )
        let mainTarget = DummyDictationTarget(fieldID: .main)
        voiceController.fieldRegistry.register(mainTarget)

        let view = PagingCardPaneHarness(
            holder: holder,
            session: session,
            hostPool: hostPool,
            model: model,
            voiceController: voiceController,
            focusRouter: focusRouter
        )
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 680)
        hosting.layoutSubtreeIfNeeded()
        await Task.yield()

        #expect(voiceController.fieldRegistry.target(for: .cardReply("page-card-1"))?.fieldID == .cardReply("page-card-1"))
        #expect(voiceController.fieldRegistry.target(for: .cardReply("page-card-2"))?.fieldID == .main)

        holder.card = card2
        hosting.layoutSubtreeIfNeeded()
        await Task.yield()

        let card2Target = voiceController.fieldRegistry.target(for: .cardReply("page-card-2"))
        #expect(card2Target?.fieldID == .cardReply("page-card-2"))
        #expect(voiceController.fieldRegistry.target(for: .cardReply("page-card-1"))?.fieldID == .main)

        card2Target?.insertDictatedTranscript("dictated to card two")
        #expect(session.cardDrafts.words["page-card-2"] == "dictated to card two")
        #expect(session.cardDrafts.words["page-card-1"] == nil)
    }

    @Test func pictureViewerMakePictureNoteSatisfiesSchemaAndShiftArrowResizes() throws {
        let longAlt = String(repeating: "z", count: 310)
        let pic: PhoneJSON = .object([
            "key": .string("pic-9"),
            "alt": .string(longAlt),
            "width": .number(800.4),
            "height": .number(600.6),
        ])
        let rawPlace = PictureMarkGeometry.NotePlace(
            width: 800.4,
            height: 600.6,
            picture: nil,
            box: PictureMarkGeometry.PlaceBox(x: 10.6, y: 20.2, width: 100.4, height: 80.7)
        )
        let note = DesktopPictureViewer.makePictureNote(picture: pic, index: 2, place: rawPlace)
        #expect((note["start"].numeric ?? -1) >= 0)
        #expect((note["line"].numeric ?? 0) >= 1)
        #expect((note["excerpt"].text ?? "").count == 240)
        #expect(note["place"]["width"].numeric == 800)
        #expect(note["place"]["height"].numeric == 601)
        #expect(note["place"]["picture"].numeric == 3)
        #expect(note["place"]["box"]["x"].numeric == 11)
        #expect(note["place"]["box"]["y"].numeric == 20)

        let picWithPart: PhoneJSON = .object([
            "key": .string("pic-2"),
            "part": .number(4),
            "line": .number(17),
            "alt": .string("Diagram"),
        ])
        let noteWithPart = DesktopPictureViewer.makePictureNote(picture: picWithPart, index: 0, place: rawPlace)
        #expect(noteWithPart["start"].numeric == 4)
        #expect(noteWithPart["line"].numeric == 17)
        #expect(noteWithPart["excerpt"].text == "Diagram")

        let size = PictureMarkGeometry.PictureSize(width: 1_000, height: 500)
        let initial = PictureMarkGeometry.middleBox(size: size)
        let moved = DesktopPictureViewer.nextMarkPlace(current: initial, size: size, pictureNumber: 1, dx: 1, dy: 0, shift: false)
        #expect(moved.box?.x == (initial.box?.x ?? 0) + 10)
        #expect(moved.box?.width == initial.box?.width)

        let resized = DesktopPictureViewer.nextMarkPlace(current: initial, size: size, pictureNumber: 1, dx: 1, dy: -1, shift: true)
        #expect(resized.box?.x == initial.box?.x)
        #expect(resized.box?.width == (initial.box?.width ?? 0) + 10)
        #expect(resized.box?.height == (initial.box?.height ?? 0) - 10)
    }

    @Test func dualMountedCardSlotsDispatchOnceAndOverlayDismissPreservesMainFocusRouter() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let card = try #require(session.stack.first)

        let model = DesktopCardStackModel()
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()

        let mainSlot = DesktopCardStackSlot(focusRouter: focusRouter, model: model, isOverlaySurface: false)
        let overlaySlot = DesktopCardStackSlot(focusRouter: focusRouter, model: model, isOverlaySurface: true)

        let mainHost = NSHostingView(
            rootView: AnyView(
                mainSlot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
            )
        )
        let overlayHost = NSHostingView(
            rootView: AnyView(
                overlaySlot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
            )
        )
        mainHost.frame = NSRect(x: 0, y: 0, width: 960, height: 700)
        overlayHost.frame = NSRect(x: 0, y: 0, width: 640, height: 700)
        mainHost.layoutSubtreeIfNeeded()
        overlayHost.layoutSubtreeIfNeeded()
        await Task.yield()

        let messages = session.threads[card.id]?["messages"].list ?? []
        let initiallyOpen = model.isThreadOpen(for: card, messages: messages)

        focusRouter.isOverlayOpen = false
        dispatcher.dispatch(.cardsThread, focusRouter: focusRouter)
        #expect(model.isThreadOpen(for: card, messages: messages) == !initiallyOpen)

        focusRouter.isOverlayOpen = true
        dispatcher.dispatch(.cardsThread, focusRouter: focusRouter)
        #expect(model.isThreadOpen(for: card, messages: messages) == initiallyOpen)

        focusRouter.isOverlayOpen = false
        focusRouter.isCardMaximized = true
        focusRouter.isCardFindOpen = true
        focusRouter.isCardBodyFocused = true
        focusRouter.setActiveCardPresent(true)

        overlayHost.rootView = AnyView(EmptyView())
        overlayHost.layoutSubtreeIfNeeded()
        await Task.yield()

        #expect(focusRouter.activeCardPresent == true)
        #expect(focusRouter.isCardMaximized == true)
        #expect(focusRouter.isCardFindOpen == true)
        #expect(focusRouter.isCardBodyFocused == true)

        mainHost.rootView = AnyView(EmptyView())
        mainHost.layoutSubtreeIfNeeded()
        await Task.yield()
    }

    @Test func replyFileSerializationTruncatesNamesAndShortcutChoiceHonorsCarryAndSkips() async throws {
        let longName = String(repeating: "n", count: 150) + ".log"
        let serialized = DesktopCardPaneView.serializedReplyFiles([PastedTextItem(text: "hello", name: longName)])
        #expect((serialized.first?["name"].text ?? "").count == 120)

        let skippedAnswers: [PhoneJSON] = [
            .object(["name": .string("q1"), "values": .array([.string("yes")]), "skipped": .bool(true)])
        ]
        let stripped = DesktopCardStackSlot.sendableAnswers(skippedAnswers, homeReadsSkips: false)
        #expect(stripped.first?["skipped"] == .null)
        let kept = DesktopCardStackSlot.sendableAnswers(skippedAnswers, homeReadsSkips: true)
        #expect(kept.first?["skipped"] == .bool(true))

        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let card = try #require(session.stack.first)
        let model = DesktopCardStackModel()
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        defer { host.close() }

        // Sample home has homeTakesChoiceAttachments == false, so queuing a note holds shortcut choice submission
        let queuedNote: PhoneJSON = .object([
            "start": .number(0),
            "key": .string("p1"),
            "kind": .string("paragraph"),
            "excerpt": .string("Check this"),
            "comment": .string("Hold"),
            "line": .number(1),
        ])
        session.cardDrafts.note(card.id, notes: [queuedNote])
        let countBefore = session.stack.count
        await DesktopCardStackSlot.performShortcutChoice(
            number: 1,
            card: card,
            host: host,
            session: session,
            model: model,
            readingOverride: (value: .object(["answers": .array([]), "answered": .number(0), "of": .number(0)]), fresh: true),
            assumeRevealed: true
        )
        #expect(host.chosen == false)
        #expect(session.stack.count == countBefore)

        // Clearing the note allows shortcut choice submission and clears reply words
        session.cardDrafts.note(card.id, notes: [])
        session.cardDrafts.type(card.id, words: "Approved via shortcut")
        await DesktopCardStackSlot.performShortcutChoice(
            number: 1,
            card: card,
            host: host,
            session: session,
            model: model,
            readingOverride: (value: .object(["answers": .array([]), "answered": .number(0), "of": .number(0)]), fresh: true),
            assumeRevealed: true
        )
        #expect(host.chosen == true)
        #expect(session.cardDrafts.words[card.id] == nil)
        #expect(session.stack.count == countBefore - 1)
    }

    @Test func dictationFieldRegistryStackPreservesActiveTargetAcrossIncomingBeforeOutgoing() {
        let registry = DictationFieldRegistry()
        let mainTarget = DummyDictationTarget(fieldID: .main)
        let targetA = DummyDictationTarget(fieldID: .cardReply("c1"))
        let targetB = DummyDictationTarget(fieldID: .cardReply("c1"))

        registry.register(mainTarget)
        registry.register(targetA)
        registry.focusedField = .cardReply("c1")

        // Incoming view mounts and registers targetB before outgoing targetA unregisters
        registry.register(targetB)
        #expect(registry.target(for: .cardReply("c1")) === targetB)

        // Outgoing view unregisters targetA: targetB and focusedField stay intact
        registry.unregister(.cardReply("c1"), target: targetA)
        #expect(registry.target(for: .cardReply("c1")) === targetB)
        #expect(registry.focusedField == .cardReply("c1"))
        #expect(registry.isTopTarget(targetB, for: .cardReply("c1")) == true)
        #expect(registry.isTopTarget(targetA, for: .cardReply("c1")) == false)

        // Stale targetA unregister is a no-op
        registry.unregister(.cardReply("c1"), target: targetA)
        #expect(registry.target(for: .cardReply("c1")) === targetB)

        // Removing the last targetB falls back to .main and resets focusedField
        registry.unregister(.cardReply("c1"), target: targetB)
        #expect(registry.target(for: .cardReply("c1")) === mainTarget)
        #expect(registry.focusedField == .main)
    }

    @Test func threadToggleTwicePreservesCardReplyDictationTarget() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let card = try #require(session.stack.first)

        let model = DesktopCardStackModel()
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let voiceController = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
            speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "hello")
        )
        let mainTarget = DummyDictationTarget(fieldID: .main)
        voiceController.fieldRegistry.register(mainTarget)

        let slot = DesktopCardStackSlot(
            voiceController: voiceController,
            focusRouter: focusRouter,
            model: model
        )
        let host = NSHostingView(
            rootView: AnyView(
                slot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 1_120, height: 760)
        host.layoutSubtreeIfNeeded()
        await Task.yield()

        #expect(voiceController.fieldRegistry.target(for: .cardReply(card.id))?.fieldID == .cardReply(card.id))
        voiceController.fieldRegistry.focusedField = .cardReply(card.id)

        // Toggle 1 (⌘\): inline reply bar -> beside/in-place thread view
        dispatcher.dispatch(.cardsThread, focusRouter: focusRouter)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(25))
        await Task.yield()
        #expect(voiceController.fieldRegistry.target(for: .cardReply(card.id))?.fieldID == .cardReply(card.id))
        #expect(voiceController.fieldRegistry.focusedField == .cardReply(card.id))

        // Toggle 2 (⌘\): thread view -> inline reply bar
        dispatcher.dispatch(.cardsThread, focusRouter: focusRouter)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(25))
        await Task.yield()
        let resolved = voiceController.fieldRegistry.target(for: .cardReply(card.id))
        #expect(resolved?.fieldID == .cardReply(card.id))
        #expect(voiceController.fieldRegistry.focusedField == .cardReply(card.id))

        resolved?.insertDictatedTranscript("dictated after toggles")
        #expect(session.cardDrafts.words[card.id] == "dictated after toggles")
        #expect(mainTarget.inserted.isEmpty)

        host.rootView = AnyView(EmptyView())
        host.layoutSubtreeIfNeeded()
        await Task.yield()
    }

    @Test func dualMountedOverlayDismissPreservesMainCardReplyDictationTarget() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let card = try #require(session.stack.first)

        let model = DesktopCardStackModel()
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let voiceController = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: "/dev/null")),
            speechRecognizer: TestSpeechRecognizer(ready: true, transcript: "hello")
        )
        let mainTarget = DummyDictationTarget(fieldID: .main)
        voiceController.fieldRegistry.register(mainTarget)

        let mainSlot = DesktopCardStackSlot(
            voiceController: voiceController,
            focusRouter: focusRouter,
            model: model,
            isOverlaySurface: false
        )
        let overlaySlot = DesktopCardStackSlot(
            voiceController: voiceController,
            focusRouter: focusRouter,
            model: model,
            isOverlaySurface: true
        )

        let mainHost = NSHostingView(
            rootView: AnyView(
                mainSlot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
            )
        )
        let overlayHost = NSHostingView(
            rootView: AnyView(
                overlaySlot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
            )
        )
        mainHost.frame = NSRect(x: 0, y: 0, width: 960, height: 700)
        overlayHost.frame = NSRect(x: 0, y: 0, width: 640, height: 700)
        mainHost.layoutSubtreeIfNeeded()
        overlayHost.layoutSubtreeIfNeeded()
        await Task.yield()

        #expect(voiceController.fieldRegistry.target(for: .cardReply(card.id))?.fieldID == .cardReply(card.id))
        voiceController.fieldRegistry.focusedField = .cardReply(card.id)

        // Also register a note target (as if main window's note editor is open)
        let mainNoteTarget = DummyDictationTarget(fieldID: .noteComment(card.id))
        voiceController.fieldRegistry.register(mainNoteTarget)

        // Dismiss overlay: main window's cardReply and noteComment targets must remain intact
        overlayHost.rootView = AnyView(EmptyView())
        overlayHost.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(25))
        await Task.yield()

        #expect(voiceController.fieldRegistry.target(for: .cardReply(card.id))?.fieldID == .cardReply(card.id))
        #expect(voiceController.fieldRegistry.focusedField == .cardReply(card.id))
        #expect(voiceController.fieldRegistry.target(for: .noteComment(card.id)) === mainNoteTarget)

        mainHost.rootView = AnyView(EmptyView())
        mainHost.layoutSubtreeIfNeeded()
        await Task.yield()
    }

    @Test func nfdAndZwjStringsTruncateWithinUTF16AndScalarWireLimits() {
        let nfdExcerpt = String(repeating: "e\u{0301}", count: 200)
        let zwjExcerpt = String(repeating: "👨‍👩‍👧‍👦", count: 30)
        let place = PictureMarkGeometry.NotePlace(
            width: 800,
            height: 600,
            picture: 1,
            box: PictureMarkGeometry.PlaceBox(x: 10, y: 10, width: 100, height: 100)
        )

        let nfdNote = DesktopPictureViewer.makePictureNote(
            picture: .object(["key": .string("pic-nfd"), "alt": .string(nfdExcerpt)]),
            index: 0,
            place: place
        )
        let nfdOut = nfdNote["excerpt"].text ?? ""
        #expect(nfdOut.utf16.count == 240)
        #expect(nfdOut.unicodeScalars.count == 240)

        let zwjNote = DesktopPictureViewer.makePictureNote(
            picture: .object(["key": .string("pic-zwj"), "alt": .string(zwjExcerpt)]),
            index: 0,
            place: place
        )
        let zwjOut = zwjNote["excerpt"].text ?? ""
        #expect(zwjOut.utf16.count <= 240)
        #expect(zwjOut.unicodeScalars.count <= 240)
        #expect(!zwjOut.isEmpty)

        let nfdFilename = String(repeating: "e\u{0301}", count: 100) + ".txt"
        let zwjFilename = String(repeating: "👨‍👩‍👧‍👦", count: 20) + ".txt"
        let replyFiles = DesktopCardPaneView.serializedReplyFiles([
            PastedTextItem(text: "body1", name: nfdFilename),
            PastedTextItem(text: "body2", name: zwjFilename),
        ])
        let replyNfdName = replyFiles[0]["name"].text ?? ""
        let replyZwjName = replyFiles[1]["name"].text ?? ""
        #expect(replyNfdName.utf16.count == 120)
        #expect(replyNfdName.unicodeScalars.count == 120)
        #expect(replyZwjName.utf16.count <= 120)
        #expect(replyZwjName.unicodeScalars.count <= 120)
        #expect(!replyZwjName.isEmpty)
    }

    @Test func pastCardFindBarOpensViaCommandAndToggleAndClosesViaEscape() async throws {
        let session = ReadOnlySession.sample()
        let pastMsg1: PhoneJSON = .object(["who": .string("captain"), "text": .string("Check harbor beacon"), "at": .number(1)])
        let pastMsg2: PhoneJSON = .object(["who": .string("crewmate"), "text": .string("Harbor beacon verified"), "at": .number(2)])
        let pastCard = try Self.makeCard(
            id: "past-find-1",
            title: "Harbor Check",
            isPast: true,
            chosenActionID: "approve",
            messages: [pastMsg1, pastMsg2]
        )

        let model = DesktopCardStackModel()
        model.activePastCard = pastCard
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let slot = DesktopCardStackSlot(focusRouter: focusRouter, model: model)
        let messageContext = PhoneMessageContext()
        let view = slot.makeCardStackView(session: session, dispatcher: dispatcher, onActiveCardChanged: { _ in })
            .environment(messageContext)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_040, height: 720),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited {
            _ = app.setActivationPolicy(.accessory)
        }
        if !app.isRunning {
            app.finishLaunching()
        }
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(x: 0, y: 0, width: 1_040, height: 720)
        window.contentView = hosting
        window.displayIfNeeded()
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        app.updateWindows()
        CATransaction.flush()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        hosting.layoutSubtreeIfNeeded()

        defer {
            hosting.rootView = AnyView(EmptyView())
            hosting.layoutSubtreeIfNeeded()
            window.orderOut(nil)
            window.close()
        }

        let findPlaceholder = PhoneMessages.uiCardFindField()
        #expect(Self.findTextField(placeholder: findPlaceholder, in: hosting) == nil)
        #expect(focusRouter.isCardFindOpen == false)

        // 1. ⌘F opens PastCardView's CardFindBar (real NSTextField appears), ⌘G/⇧⌘G step, Esc closes it cleanly
        dispatcher.dispatch(.cardsFind, focusRouter: focusRouter)
        for _ in 0..<20 where Self.findTextField(placeholder: findPlaceholder, in: hosting) == nil {
            hosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(Self.findTextField(placeholder: findPlaceholder, in: hosting) != nil)
        #expect(focusRouter.isCardFindOpen == true)

        dispatcher.dispatch(.cardsFindNext, focusRouter: focusRouter)
        dispatcher.dispatch(.cardsFindPrevious, focusRouter: focusRouter)
        await Task.yield()

        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        for _ in 0..<20 where Self.findTextField(placeholder: findPlaceholder, in: hosting) != nil {
            hosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(Self.findTextField(placeholder: findPlaceholder, in: hosting) == nil)
        #expect(focusRouter.isCardFindOpen == false)

        // 2. Injected shared CardFindController (same controller path used by past-card-find-toggle)
        let sharedController = CardFindController()
        let injectedRouter = FocusRouter()
        injectedRouter.activeCardPresent = true
        let injectedHost = CardWebHost(card: pastCard, session: session, fill: .array([]), desktopMode: true)
        defer { injectedHost.close() }
        let injectedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        injectedWindow.isReleasedWhenClosed = false
        let injectedHosting = NSHostingView(
            rootView: AnyView(
                PastCardView(
                    card: pastCard,
                    session: session,
                    host: injectedHost,
                    availableWidth: 960,
                    focusRouter: injectedRouter,
                    findController: sharedController,
                    onClose: {}
                )
            )
        )
        injectedHosting.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
        injectedWindow.contentView = injectedHosting
        injectedWindow.displayIfNeeded()
        injectedWindow.orderFrontRegardless()
        injectedHosting.layoutSubtreeIfNeeded()
        app.updateWindows()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        injectedHosting.layoutSubtreeIfNeeded()
        defer {
            injectedHosting.rootView = AnyView(EmptyView())
            injectedHosting.layoutSubtreeIfNeeded()
            injectedWindow.orderOut(nil)
            injectedWindow.close()
        }

        sharedController.open()
        for _ in 0..<20 where Self.findTextField(placeholder: findPlaceholder, in: injectedHosting) == nil {
            injectedHosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(Self.findTextField(placeholder: findPlaceholder, in: injectedHosting) != nil)
        sharedController.close(host: injectedHost)
        for _ in 0..<20 where Self.findTextField(placeholder: findPlaceholder, in: injectedHosting) != nil {
            injectedHosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(Self.findTextField(placeholder: findPlaceholder, in: injectedHosting) == nil)

        // 3. Standalone PastCardView (externalFindController == nil) wires closeCardFindAction and closes on Esc
        let standaloneRouter = FocusRouter()
        standaloneRouter.activeCardPresent = true
        let standaloneHost = CardWebHost(card: pastCard, session: session, fill: .array([]), desktopMode: true)
        defer { standaloneHost.close() }
        let standaloneWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        standaloneWindow.isReleasedWhenClosed = false
        let standaloneHosting = NSHostingView(
            rootView: AnyView(
                PastCardView(
                    card: pastCard,
                    session: session,
                    host: standaloneHost,
                    availableWidth: 960,
                    focusRouter: standaloneRouter,
                    onClose: {}
                )
            )
        )
        standaloneHosting.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
        standaloneWindow.contentView = standaloneHosting
        standaloneWindow.displayIfNeeded()
        standaloneWindow.orderFrontRegardless()
        standaloneHosting.layoutSubtreeIfNeeded()
        app.updateWindows()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        standaloneHosting.layoutSubtreeIfNeeded()
        defer {
            standaloneHosting.rootView = AnyView(EmptyView())
            standaloneHosting.layoutSubtreeIfNeeded()
            standaloneWindow.orderOut(nil)
            standaloneWindow.close()
        }

        #expect(standaloneRouter.closeCardFindAction != nil)
        standaloneRouter.closeCardFindAction?()
        #expect(standaloneRouter.isCardFindOpen == false)
    }

    @Test func standalonePastCardViewHandlesCardsFindNextPreviousAndEscapeViaDispatcher() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited {
            _ = app.setActivationPolicy(.accessory)
        }
        let session = ReadOnlySession.sample()
        let pastMsg: PhoneJSON = .object([
            "who": .string("captain"),
            "text": .string("First harbor thread note"),
            "at": .number(1_760_000_000_000),
        ])
        let pastCard = try Self.makeCard(
            id: "standalone-past-find",
            title: "Harbor Check",
            isPast: true,
            chosenActionID: "approve",
            messages: [pastMsg]
        )
        let host = CardWebHost(card: pastCard, session: session, fill: .array([]), desktopMode: true)
        defer { host.close() }

        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(
            rootView: AnyView(
                PastCardView(
                    card: pastCard,
                    session: session,
                    host: host,
                    availableWidth: 960,
                    focusRouter: focusRouter,
                    dispatcher: dispatcher,
                    onClose: {}
                )
            )
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
        window.contentView = hosting
        window.displayIfNeeded()
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        app.updateWindows()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        hosting.layoutSubtreeIfNeeded()
        defer {
            hosting.rootView = AnyView(EmptyView())
            hosting.layoutSubtreeIfNeeded()
            window.orderOut(nil)
            window.close()
        }

        #expect(focusRouter.activeCardPresent == true)
        dispatcher.dispatch(.cardsFind, focusRouter: focusRouter)
        #expect(dispatcher.lastNotice == nil)
        #expect(focusRouter.isCardFindOpen == true)

        let findPlaceholder = PhoneMessages.uiCardFindField()
        for _ in 0..<20 where Self.findTextField(placeholder: findPlaceholder, in: hosting) == nil {
            hosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        let field = try #require(Self.findTextField(placeholder: findPlaceholder, in: hosting))
        #expect(field.placeholderString == findPlaceholder)

        dispatcher.dispatch(.cardsFindNext, focusRouter: focusRouter)
        dispatcher.dispatch(.cardsFindPrevious, focusRouter: focusRouter)
        #expect(dispatcher.lastNotice == nil)
        #expect(focusRouter.isCardFindOpen == true)

        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(focusRouter.isCardFindOpen == false)
        for _ in 0..<20 where Self.findTextField(placeholder: findPlaceholder, in: hosting) != nil {
            hosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(Self.findTextField(placeholder: findPlaceholder, in: hosting) == nil)
    }

    @Test func appKitBackingExposesEnabledButtonAndStaticTextMetadata() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        var clickCount = 0
        let disabledView = VStack {
            Button("Run") { clickCount += 1 }
                .phoneAppKitButton(identifier: "unit-ax-button", title: "Run") { clickCount += 1 }
                .disabled(true)
            Text("3 / 7")
                .phoneAppKitStaticText(identifier: "unit-ax-text", value: "3 / 7")
        }
        let hosting = NSHostingView(rootView: AnyView(disabledView))
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.displayIfNeeded()
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        NSApp.updateWindows()
        defer {
            hosting.rootView = AnyView(EmptyView())
            hosting.layoutSubtreeIfNeeded()
            window.orderOut(nil)
            window.close()
        }

        let button = try #require(Self.findView(identifier: "unit-ax-button", in: hosting) as? NSButton)
        #expect(button.isEnabled == false)
        button.performClick(nil)
        #expect(clickCount == 0)

        let enabledView = VStack {
            Button("Run") { clickCount += 1 }
                .phoneAppKitButton(identifier: "unit-ax-button", title: "Run") { clickCount += 1 }
                .disabled(false)
            Text("4 / 7")
                .phoneAppKitStaticText(identifier: "unit-ax-text", value: "4 / 7")
        }
        hosting.rootView = AnyView(enabledView)
        hosting.layoutSubtreeIfNeeded()

        #expect(button.isEnabled == true)
        #expect(button.accessibilityTitle() == "Run")
        button.performClick(nil)
        #expect(clickCount == 1)

        let textView = try #require(Self.findView(identifier: "unit-ax-text", in: hosting))
        #expect(textView.accessibilityRole() == .staticText)
        #expect(textView.accessibilityValue() as? String == "4 / 7")
        #expect(textView.hitTest(.zero) == nil)
    }

    @Test func noteEditorExposesAppKitQueueButtonOnMacOS() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        var queuedSendFlags: [Bool] = []
        let pick = PhoneNotePick(
            note: .object(["key": .string("pic-1"), "kind": .string("picture"), "excerpt": .string("Detail")]),
            box: CGRect(x: 0, y: 0, width: 100, height: 100),
            queued: []
        )
        let hostView = NoteEditorHarness(initialPick: pick) { send in
            queuedSendFlags.append(send)
        }
        let hosting = NSHostingView(rootView: AnyView(hostView))
        hosting.frame = NSRect(x: 0, y: 0, width: 460, height: 220)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.displayIfNeeded()
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        NSApp.updateWindows()
        defer {
            hosting.rootView = AnyView(EmptyView())
            hosting.layoutSubtreeIfNeeded()
            window.orderOut(nil)
            window.close()
        }

        let queueButton = try #require(Self.findView(identifier: "note-queue", in: hosting) as? NSButton)
        #expect(queueButton.isEnabled == true)
        queueButton.performClick(nil)
        #expect(queuedSendFlags == [false])
    }

    private static func findView(identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier {
            return root
        }
        for sub in root.subviews {
            if let found = findView(identifier: identifier, in: sub) {
                return found
            }
        }
        return nil
    }

    private static func findTextField(placeholder: String, in root: NSView) -> NSTextField? {
        if let field = root as? NSTextField, field.placeholderString == placeholder {
            return field
        }
        for sub in root.subviews {
            if let found = findTextField(placeholder: placeholder, in: sub) {
                return found
            }
        }
        return nil
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    func get() -> Bool { lock.withLock { value } }
}

@MainActor @Observable
private final class CardHolder {
    var card: PhoneCard
    init(card: PhoneCard) { self.card = card }
}

@MainActor
private final class DummyDictationTarget: DictationFieldTarget {
    let fieldID: DictationFieldID
    var inserted: [String] = []
    init(fieldID: DictationFieldID) { self.fieldID = fieldID }
    func insertDictatedTranscript(_ text: String) { inserted.append(text) }
    func submitDictatedTurn() async {}
}

private struct PagingCardPaneHarness: View {
    let holder: CardHolder
    let session: ReadOnlySession
    let hostPool: DesktopCardHostPool
    let model: DesktopCardStackModel
    let voiceController: VoiceController
    let focusRouter: FocusRouter
    @State private var pointAt = false

    var body: some View {
        let card = holder.card
        DesktopInlineReplyBar(
            card: card,
            session: session,
            reply: Binding(
                get: { session.cardDrafts.words[card.id] ?? "" },
                set: { session.cardDrafts.type(card.id, words: $0) }
            ),
            notes: Binding(
                get: { session.cardDrafts.notes[card.id] ?? [] },
                set: { session.cardDrafts.note(card.id, notes: $0) }
            ),
            photos: Binding(
                get: { model.fieldPhotos[card.id] ?? [] },
                set: { model.fieldPhotos[card.id] = $0 }
            ),
            files: Binding(
                get: { model.fieldFiles[card.id] ?? [] },
                set: { model.fieldFiles[card.id] = $0 }
            ),
            pointAt: $pointAt,
            noteFailures: [:],
            takesNotes: true,
            canSendReply: true,
            changing: false,
            hostDrawn: true,
            voiceController: voiceController,
            replyFocusRequestSeq: 0,
            onEditNote: { _ in },
            onRemoveNote: { _ in },
            onSendReply: {}
        )
    }
}

private struct NoteEditorHarness: View {
    @State private var pick: PhoneNotePick?
    @FocusState private var focused: Bool
    let onQueue: (Bool) -> Void

    init(initialPick: PhoneNotePick, onQueue: @escaping (Bool) -> Void) {
        _pick = State(initialValue: initialPick)
        self.onQueue = onQueue
    }

    var body: some View {
        PhoneNoteEditor(pick: $pick, focused: $focused, compact: false, onQueue: onQueue)
    }
}
