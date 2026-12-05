import CryptoKit
import Foundation
import InfinitaryKit
@testable import InfinitaryUI
import PhoneTestIdentity
import Testing
@preconcurrency import WebKit
#if canImport(AppKit)
import AppKit
#endif

struct CardWatchdogAndBridgeTests {
    @Test func watchdogTracksMountReadyAndStallTransitions() {
        var watch = CardWatchdog()
        #expect(watch.look(shown: false) == .wait)
        #expect(watch.look(shown: true) == .ping(1))
        watch.pageMounted()
        watch.pageAnswered(1)
        watch.bodyReady()
        #expect(watch.look(shown: true) == .ping(2))
        watch.bodyAnswered(2)
        #expect(watch.look(shown: true) == .ping(3))
        #expect(watch.look(shown: true) == .ping(4))
        #expect(watch.look(shown: true) == .ping(5))
        #expect(watch.look(shown: true) == .stalled)
    }

    @Test @MainActor func cardWebHostConfiguresDesktopAndInsetAndClosesCleanly() async throws {
        let mac = JoinedMac(
            addresses: ["127.0.0.1:47321"],
            pin: String(repeating: "b", count: 64),
            deviceID: "7F1D2C3B-4A59-4E8F-9B7A-1C2D3E4F5A6B",
            name: "Studio Mac"
        )
        let session = ReadOnlySession(mac: mac, phone: try ScratchPhone.identity())
        let card = try PhoneCard(.object([
            "id": .string("card-1"),
            "title": .string("Review"),
            "body": .string("<p>Hello</p>"),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))

        let host = CardWebHost(
            card: card,
            session: session,
            fill: .array([]),
            desktopMode: true,
            bodyInset: CGSize(width: 96, height: 32)
        )
        #expect(host.desktopMode)
        #expect(host.bodyInset == CGSize(width: 96, height: 32))
        #expect(CardWebHost.liveReads(card, part: .body) == .object([:]))

        host.updateInset(CGSize(width: 120, height: 40))
        #expect(host.bodyInset == CGSize(width: 120, height: 40))
        #expect(await host.findRead() == nil)
        host.onEntry = { _ in }
        host.onEscape = {}
        host.close()
        #expect(host.onEntry == nil)
        #expect(host.onEscape == nil)
    }

    @Test @MainActor func cardWebHostBridgeEnforcesFrameTrustAndDesktopHooks() throws {
        let mac = JoinedMac(
            addresses: ["127.0.0.1:47321"],
            pin: String(repeating: "c", count: 64),
            deviceID: "8F1D2C3B-4A59-4E8F-9B7A-1C2D3E4F5A6B",
            name: "Studio Mac"
        )
        let session = ReadOnlySession(mac: mac, phone: try ScratchPhone.identity())
        let activeCard = try PhoneCard(.object([
            "id": .string("card-live"),
            "title": .string("Review"),
            "body": .string("<p>Hello</p>"),
            "author": .string("crewmate"),
            "reads": .array([.string("tasks"), .number(42)]),
            "sql": .array([.string("SELECT 1")]),
            "actions": .array([]),
        ]))
        let pastCard = try PhoneCard(.object([
            "id": .string("card-past"),
            "title": .string("Past"),
            "body": .string("<p>Old</p>"),
            "author": .string("crewmate"),
            "reads": .array([.string("tasks")]),
            "ended": .number(1234),
            "actions": .array([]),
        ]))

        #expect(CardWebHost.liveReads(activeCard, part: .body) == .object([
            "reads": .array([.string("tasks")]),
            "sql": .array([.string("SELECT 1")]),
        ]))
        #expect(CardWebHost.liveReads(activeCard, part: .facts) == .object([:]))
        #expect(CardWebHost.liveReads(activeCard, part: .cover) == .object([:]))
        #expect(CardWebHost.liveReads(pastCard, part: .body) == .object([:]))

        let host = CardWebHost(card: activeCard, session: session, fill: .array([]), desktopMode: true)
        defer { host.close() }

        func dispatch(_ fields: [String: PhoneJSON]) -> (value: Any?, error: String?) {
            var result: (Any?, String?) = (nil, nil)
            let payload = PhoneJSON.object(fields)
            let type = payload["type"].text ?? ""
            host.handleBridgeMessage(payload, type: type) { value, error in
                result = (value, error)
            }
            return result
        }

        // Hash accepts <= 262_144 bytes and rejects > 262_144 bytes.
        let okHash = dispatch(["type": .string("hash"), "scripts": .array([.string("console.log(1)")])])
        #expect(okHash.error == nil)
        #expect((okHash.value as? [String]) == ["sha256-" + Data(SHA256.hash(data: Data("console.log(1)".utf8))).base64EncodedString()])
        let tooBig = String(repeating: "a", count: 262_145)
        #expect(dispatch(["type": .string("hash"), "scripts": .array([.string(tooBig)])]).error != nil)

        // Links accept https and reject javascript:.
        var openedLinks: [URL] = []
        host.onLink = { openedLinks.append($0) }
        #expect(dispatch(["type": .string("link"), "href": .string("https://example.com/path")]).error == nil)
        #expect(openedLinks.map(\.absoluteString) == ["https://example.com/path"])
        #expect(dispatch(["type": .string("link"), "href": .string("javascript:alert(1)")]).error != nil)

        // Entry and Escape forward cleanly to desktop hooks.
        var entries: [String] = []
        var escapes = 0
        host.onEntry = { entries.append($0) }
        host.onEscape = { escapes += 1 }
        #expect(dispatch(["type": .string("entry"), "id": .string("entry-42")]).error == nil)
        #expect(entries == ["entry-42"])
        #expect(dispatch(["type": .string("escape")]).error == nil)
        #expect(escapes == 1)

        // Expand enforces 4_096 byte limit.
        #expect(dispatch(["type": .string("expand"), "index": .number(0), "state": .string(String(repeating: "x", count: 4096))]).error == nil)
        #expect(dispatch(["type": .string("expand"), "index": .number(0), "state": .string(String(repeating: "x", count: 4097))]).error != nil)

        // Sound enforces minted app-frame://media regex.
        #expect(dispatch(["type": .string("sound"), "src": .string("https://evil.example/clip.m4a")]).error != nil)
    }

    #if canImport(AppKit)
    @Test @MainActor func appKitCardBodyViewDoesNotSwallowTextOrDoubleFireQuestionKeys() throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = CardBodyView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        #expect(!view.isOpaque)
        #expect(!view.allowsMagnification)

        var intercepted: [(String, Bool)] = []
        view.onQuestionKey = { key, shift in intercepted.append((key, shift)) }

        let keyEvents: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("1", 18, []),
            ("9", 25, []),
            ("\r", 36, []),
            ("\r", 36, [.shift]),
            ("\r", 76, []),
            ("\r", 76, [.shift]),
            ("5", 23, [.command]),
            ("a", 0, []),
        ]
        for (chars, keyCode, flags) in keyEvents {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: keyCode
            ))
            view.keyDown(with: event)
        }
        // On AppKit, CardBodyView delegates directly to super.keyDown(with:) so text fields/textareas receive
        // 1-9 and Return/Enter natively and question controls receive a single DOM keydown without double-firing.
        #expect(intercepted.isEmpty)

        view.interactionEnabled = false
        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
        view.interactionEnabled = true
        #expect(view.hitTest(NSPoint(x: 10, y: 10)) != nil)
    }
    #endif

    @Test @MainActor func cardNotesQueuingReplacesMatchingSpanAndFormatsSendingText() {
        let first = PhoneJSON.object([
            "key": .string("p-1"),
            "kind": .string("paragraph"),
            "excerpt": .string("First"),
            "comment": .string("Check"),
            "start": .number(0),
            "span": .object(["start": .number(0), "end": .number(5)]),
        ])
        let updated = PhoneJSON.object([
            "key": .string("p-1"),
            "kind": .string("paragraph"),
            "excerpt": .string("First"),
            "comment": .string("Updated"),
            "start": .number(0),
            "span": .object(["start": .number(0), "end": .number(5)]),
        ])
        let second = PhoneJSON.object([
            "key": .string("p-2"),
            "kind": .string("paragraph"),
            "excerpt": .string("Second"),
            "comment": .string(""),
            "start": .number(10),
        ])

        #expect(PhoneCardNotes.same(first, updated))
        #expect(!PhoneCardNotes.same(first, second))
        let queued = PhoneCardNotes.queuing(second, in: PhoneCardNotes.queuing(updated, in: [first]))
        #expect(queued.count == 2)
        #expect(queued[0]["comment"].text == "Updated")
        #expect(PhoneQueuedNotes.id(first) == "p-1|0.0|0.0|5.0")
        let sending = PhoneCardNotes.sendingText("Looks good", [updated])
        #expect(sending.contains("Looks good"))
        #expect(sending.contains("Updated"))
    }

    @Test @MainActor func messageContextBuildsRoutingFieldsForCardAndTask() {
        let context = PhoneMessageContext()
        context.projectFocus = "proj-1"
        context.card = .current("card-a")
        #expect(context.fields == ["focusedProjectId": "proj-1", "visibleCardId": "card-a"])

        context.card = .past("card-b")
        #expect(context.fields == ["focusedProjectId": "proj-1", "pastCardId": "card-b"])

        context.cardsVisible = false
        #expect(context.fields == ["focusedProjectId": "proj-1"])

        context.taskID = "task-9"
        #expect(context.fields == ["focusedProjectId": "proj-1", "taskId": "task-9"])

        context.keyboardUp = true
        context.replyFocused = true
        #expect(context.composerAside)
    }
}
