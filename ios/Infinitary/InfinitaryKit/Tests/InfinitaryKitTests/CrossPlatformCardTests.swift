import CryptoKit
import Foundation
import InfinitaryKit
import InfinitaryUI
import PhoneTestIdentity
import SwiftUI
import Testing
@preconcurrency import WebKit

#if canImport(AppKit)
import AppKit
import QuartzCore
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
private func makeCardSession() throws -> ReadOnlySession {
    let mac = JoinedMac(
        addresses: ["127.0.0.1:47623"],
        pin: String(repeating: "a", count: 43),
        deviceID: "1F1D2C3B-4A59-4E8F-9B7A-1C2D3E4F5A6B",
        name: "Studio Mac"
    )
    return ReadOnlySession(mac: mac, phone: try ScratchPhone.identity())
}

@MainActor
private struct MountedCardHarness {
    let host: CardWebHost
    let webView: WKWebView
    #if canImport(AppKit)
    let window: NSWindow
    #elseif canImport(UIKit)
    let window: UIWindow
    #endif
    let isDrawn: Bool

    func close() {
        host.close()
        #if canImport(AppKit)
        window.orderOut(nil)
        window.close()
        #elseif canImport(UIKit)
        window.isHidden = true
        #endif
    }
}

#if canImport(AppKit)
@MainActor
private final class CardTestAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateCancel
    }
}

@MainActor
private enum CardTestApp {
    private static var launched = false
    private static var delegate: CardTestAppDelegate?
    private static var activity: (any NSObjectProtocol)?

    static func ensureReady() {
        let app = NSApplication.shared
        if delegate == nil {
            let testDelegate = CardTestAppDelegate()
            delegate = testDelegate
            app.delegate = testDelegate
        }
        if app.activationPolicy() == .prohibited {
            _ = app.setActivationPolicy(.accessory)
        }
        if !launched {
            launched = true
            app.finishLaunching()
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "WKWebView requestAnimationFrame in InfinitaryKitTests"
            )
        }
    }
}
#endif

@MainActor
private func mountCardHost(
    _ host: CardWebHost,
    theme: String = "light",
    colorTheme: PhoneDrawnTheme? = nil
) async throws -> MountedCardHarness {
    #if canImport(AppKit)
    CardTestApp.ensureReady()
    #endif
    let webView = host.makeView(theme: theme, colorTheme: colorTheme)
    #if canImport(AppKit)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.ignoresMouseEvents = true
    window.alphaValue = 1.0
    webView.frame = NSRect(x: 0, y: 0, width: 640, height: 640)
    window.contentView?.addSubview(webView)
    window.displayIfNeeded()
    window.orderFrontRegardless()
    NSApp.updateWindows()
    CATransaction.flush()
    #elseif canImport(UIKit)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 640))
    webView.frame = window.bounds
    window.addSubview(webView)
    window.isHidden = false
    #endif

    let handshakeDeadline = Date().addingTimeInterval(10.0)
    while host.reading["of"].numeric == nil && host.failure == nil && Date() < handshakeDeadline {
        #if canImport(AppKit)
        NSApp.updateWindows()
        CATransaction.flush()
        #endif
        try await Task.sleep(for: .milliseconds(25))
    }
    try #require(host.failure == nil, "CardWebHost failed: \(host.failure ?? "")")
    try #require(
        host.reading["of"].numeric != nil,
        "CardWebHost did not finish ready/form handshake within 10s"
    )

    #if canImport(AppKit)
    let drawDeadline = Date().addingTimeInterval(10.0)
    let occludedGraceDeadline = Date().addingTimeInterval(0.3)
    while !host.drawn && host.failure == nil && Date() < drawDeadline {
        if !window.occlusionState.contains(.visible), Date() >= occludedGraceDeadline {
            break
        }
        NSApp.updateWindows()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(25))
    }
    try #require(host.failure == nil, "CardWebHost failed: \(host.failure ?? "")")
    if !host.drawn {
        let isVisible = window.isVisible
        let occlusionVisible = window.occlusionState.contains(.visible)
        let hasScreen = window.screen != nil
        let policy = NSApp.activationPolicy().rawValue
        let jsState = try? await webView.evaluateJavaScript(
            "({hidden:document.hidden,vis:document.visibilityState,hasFrame:!!document.querySelector('iframe')})"
        ) as? [String: Any]
        let diagnostic = "CardWebHost failed to reach drawn == true within 10s (isVisible=\(isVisible), occlusionVisible=\(occlusionVisible), hasScreen=\(hasScreen), policy=\(policy), js=\(String(describing: jsState)))"
        if occlusionVisible {
            try #require(host.drawn, "\(diagnostic)")
        } else {
            #expect(jsState?["hasFrame"] as? Bool == true, "\(diagnostic)")
            #expect(jsState?["hidden"] as? Bool == true, "\(diagnostic)")
        }
    }
    #elseif canImport(UIKit)
    let drawDeadline = Date().addingTimeInterval(10.0)
    while !host.drawn && host.failure == nil && Date() < drawDeadline {
        try await Task.sleep(for: .milliseconds(25))
    }
    try #require(host.failure == nil, "CardWebHost failed: \(host.failure ?? "")")
    if !host.drawn {
        let diagnostic = "CardWebHost failed to reach drawn == true within 10s"
        try #require(host.drawn, "\(diagnostic)")
    }
    #endif
    return MountedCardHarness(host: host, webView: webView, window: window, isDrawn: host.drawn)
}

@MainActor
private final class F10NavWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private(set) var capturedFrame: WKFrameInfo?

    func waitForLoad(_ webView: WKWebView, html: String) async throws {
        webView.navigationDelegate = self
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        capturedFrame = navigationAction.sourceFrame
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

@Suite(.serialized)
@MainActor
struct CrossPlatformCardTests {
    // MARK: - Tier 1 (Happy Path)

    // F10-T1-01
    @Test func cardWebHostMountsRealWKWebViewNonScrollingCollectsAnswersAndHandlesFind() async throws {
        let session = try makeCardSession()
        let bodyHTML = """
        <div class="inf-question" data-q="decision">
          <p>Should we proceed with the release?</p>
          <label><input type="radio" name="decision" value="yes" checked> Yes, ship it</label>
          <label><input type="radio" name="decision" value="no"> Wait</label>
        </div>
        <p>Verification prose containing needle-alpha token.</p>
        """
        let card = try PhoneCard(.object([
            "id": .string("f10-t1-01"),
            "title": .string("Release Check"),
            "body": .string(bodyHTML),
            "author": .string("crewmate"),
            "actions": .array([
                .object(["id": .string("send"), "label": .string("Send")]),
            ]),
        ]))

        let host = CardWebHost(
            card: card,
            session: session,
            fill: .array([]),
            desktopMode: true,
            bodyInset: CGSize(width: 80, height: 24)
        )
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        #expect(host.failure == nil)
        #expect(host.height >= 48)

        let domCheck = try await harness.webView.evaluateJavaScript("""
        (() => {
          const iframe = document.querySelector("iframe");
          const srcdoc = iframe?.getAttribute("srcdoc") ?? "";
          return {
            docOverflow: document.documentElement.style.overflow,
            overscroll: document.documentElement.style.overscrollBehavior,
            frameOverflow: iframe ? iframe.style.overflow : null,
            scrolling: iframe ? iframe.getAttribute("scrolling") : null,
            sandbox: iframe ? iframe.getAttribute("sandbox") : null,
            hasInset: srcdoc.includes("<div data-inf-inset"),
            hasFrame: !!iframe
          };
        })()
        """) as? [String: Any]
        #expect(domCheck?["docOverflow"] as? String == "hidden")
        #expect(domCheck?["overscroll"] as? String == "none")
        #expect(domCheck?["frameOverflow"] as? String == "hidden")
        #expect(domCheck?["scrolling"] as? String == "no")
        #expect(domCheck?["sandbox"] as? String == "allow-scripts")
        #expect(domCheck?["hasInset"] as? Bool == true)
        #expect(domCheck?["hasFrame"] as? Bool == true)

        if harness.isDrawn {
            #expect(host.drawn)
            let findInfo = try #require(await host.findRead())
            #expect(findInfo.text.contains("needle-alpha"))
            if let range = findInfo.text.range(of: "needle-alpha") {
                let start = findInfo.text.distance(from: findInfo.text.startIndex, to: range.lowerBound)
                let end = findInfo.text.distance(from: findInfo.text.startIndex, to: range.upperBound)
                let rect = await host.findMark(seq: findInfo.seq, spans: [(start, end)], current: 0)
                #expect(rect != nil)
            }

            let collected = try await host.collect()
            #expect(collected["answers"] != .null)
        } else {
            #expect(host.reading["of"].numeric == 1)
            #expect(host.reading["answered"].numeric == 1)
            #expect(await host.findRead() == nil)
            await #expect(throws: PhoneRequestError.self) {
                _ = try await host.collect()
            }

            let rawFind = try await harness.webView.callAsyncJavaScript(
                "return await window.phoneCard.findRead()",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            let findJSON = try PhoneJSON.read(try #require(rawFind))
            #expect((findJSON["seq"].numeric ?? 0) >= 1)
            #expect(findJSON["text"].text?.contains("needle-alpha") == true)

            let rawCollect = try await harness.webView.callAsyncJavaScript(
                "return await window.phoneCard.collect()",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            let collectJSON = try PhoneJSON.read(try #require(rawCollect))
            let firstAnswer = try #require(collectJSON["answers"].list.first)
            #expect(firstAnswer["name"].text == "decision")
            #expect(firstAnswer["values"].list.first?.text == "yes")
        }
    }

    // F10-T1-02
    @Test func cardAssetsURLSchemeHandlerServesCardHostJSAndFontsOverAppFrame() async throws {
        let session = try makeCardSession()
        let assets = CardAssets(session: session)
        defer { assets.cancel() }

        let fontNames = [
            "jetbrainsmono-italic-cyrillic-ext",
            "jetbrainsmono-italic-cyrillic",
            "jetbrainsmono-italic-greek",
            "jetbrainsmono-italic-latin-ext",
            "jetbrainsmono-italic-latin",
            "jetbrainsmono-italic-vietnamese",
            "jetbrainsmono-normal-cyrillic-ext",
            "jetbrainsmono-normal-cyrillic",
            "jetbrainsmono-normal-greek",
            "jetbrainsmono-normal-latin-ext",
            "jetbrainsmono-normal-latin",
            "jetbrainsmono-normal-vietnamese",
            "spacegrotesk-latin-ext",
            "spacegrotesk-latin",
            "spacegrotesk-vietnamese",
        ]
        for font in fontNames {
            let url = try #require(URL(string: "app-frame://fonts/\(font).woff2"))
            let (data, mime) = try await assets.load(url)
            #expect(mime == "font/woff2")
            #expect(data.starts(with: Data("wOF2".utf8)))
        }

        // Valid 32-hex minted image path passes URL validation and awaits session reach (cancelled cleanly, not PhoneError.invalidReply).
        let validImageURL = try #require(URL(string: "app-frame://images/preview-\(String(repeating: "a", count: 32)).png"))
        let imageTask = Task { try await assets.load(validImageURL) }
        try await Task.sleep(for: .milliseconds(30))
        imageTask.cancel()
        do {
            _ = try await imageTask.value
            Issue.record("Expected cancellation when disconnected")
        } catch is CancellationError {
            // Expected: passed URL validation and entered session.read(.picture).
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(assets, forURLScheme: "app-frame")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        let waiter = F10NavWaiter()
        let html = """
        <!doctype html><html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' app-frame://runtime; font-src app-frame:; img-src data: app-frame:;">
        <script src="app-frame://runtime/CardHost.generated.js"></script>
        </head><body></body></html>
        """
        try await waiter.waitForLoad(webView, html: html)
        let typeofMount = try await webView.evaluateJavaScript("typeof window.phoneCard.mount") as? String
        #expect(typeofMount == "function")
    }

    // F10-T1-03
    @Test func cardWebHostRevealsSettledFactsAndPictureNotesAndForwardsEntryEscape() async throws {
        let session = try makeCardSession()
        let factsHTML = """
        <div class="inf-facts" data-facts><p class="inf-foot-line"><span class="inf-foot-v">Checks passed</span></p></div>
        """
        let card = try PhoneCard(.object([
            "id": .string("f10-t1-03"),
            "title": .string("Settle Review"),
            "reviewTaskId": .string("task-settle-1"),
            "body": .string("<p id=\"part-a\" data-inf-part=\"p1\">First paragraph for review.</p>\(factsHTML)"),
            "author": .string("crewmate"),
            "actions": .array([
                .object(["id": .string("merge"), "label": .string("Merge"), "effect": .string("settle")]),
            ]),
        ]))

        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        #expect(host.facts?.contains("Checks passed") == true)
        #expect(host.failure == nil)

        host.updateInset(CGSize(width: 96, height: 28))
        #expect(host.bodyInset == CGSize(width: 96, height: 28))

        host.updateTextScale(1.2)
        host.updateTheme("dark", colorTheme: .builtIn(.dracula))

        let revealResult = await host.revealWithPictures(.object([
            "key": .string("p1"),
            "kind": .string("paragraph"),
            "excerpt": .string("First paragraph"),
            "comment": .string("Check this"),
            "start": .number(0),
        ]))
        if harness.isDrawn {
            #expect(revealResult.reveal != .unavailable)
        } else {
            #expect(revealResult.reveal == .unavailable)
            #expect((try await harness.webView.evaluateJavaScript("typeof window.phoneCard.reveal") as? String) == "function")
        }
        #expect(host.failure == nil)
    }

    // F10-T1-04
    @Test func cardDrawingInlinesWoff2FontsIntoSVGDataURI() async throws {
        let session = try makeCardSession()
        let assets = CardAssets(session: session)
        defer { assets.cancel() }

        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="40">
          <style>@font-face{font-family:'JetBrains Mono';src:url('app-frame://fonts/jetbrainsmono-normal-latin.woff2') format('woff2');}</style>
          <text x="10" y="25" font-family="JetBrains Mono">OK</text>
        </svg>
        """
        let encoded = try #require(svg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let source = CardDrawing.prefix + encoded

        let output = await CardDrawing.withFaces(source, assets: assets)
        #expect(output.hasPrefix("data:image/svg+xml;base64,"))
        let base64Part = String(output.dropFirst("data:image/svg+xml;base64,".count))
        let decodedData = try #require(Data(base64Encoded: base64Part))
        let decodedSVG = try #require(String(data: decodedData, encoding: .utf8))
        #expect(decodedSVG.contains("data:font/woff2;base64,"))
        #expect(!decodedSVG.contains("app-frame://"))
    }

    // F10-T1-05
    @Test func cardMediaViewAndZoomCalculateFitAndPlatformInitWithSaveAndOverlayHooks() {
        let photoZoom = CardMediaZoom(width: 2400, height: 1600, drawing: false)
        let photoScale = photoZoom.doubleTapScale(room: CGSize(width: 600, height: 400))
        #expect(photoScale > 1.0 && photoScale <= CardMediaZoom.deepest)
        #expect(abs(photoScale - 4.0) < 0.01)

        let drawingZoom = CardMediaZoom(width: 20, height: 20, drawing: true)
        let drawingScale = drawingZoom.doubleTapScale(room: CGSize(width: 600, height: 400))
        #expect(drawingScale > 1.0 && drawingScale <= CardMediaZoom.deepest)

        let session = ReadOnlySession.sample()
        let picturesPresentation: PhoneJSON = .object([
            "type": .string("pictures"),
            "index": .number(0),
            "pictures": .array([
                .object(["src": .string("data:image/png;base64,iVBORw0KGgo="), "alt": .string("Shot"), "width": .number(100), "height": .number(100)]),
            ]),
        ])
        let defaultMedia = CardMediaView(presentation: picturesPresentation, session: session)
        _ = defaultMedia

        let customMedia = CardMediaView(
            presentation: .object(["type": .string("demo"), "src": .string("app-frame://media/clip-\(String(repeating: "b", count: 32)).mp4"), "caption": .string("Demo")]),
            session: session,
            onSavePicture: { _, _ in },
            pictureOverlay: { _, size in Color.clear.frame(width: size.width, height: size.height) }
        )
        _ = customMedia
    }

    // F10-T1-06
    @Test func crossPlatformCardWebViewAndPhoneCardsCompileAndBindOnBothPlatforms() throws {
        let session = try makeCardSession()
        let card = try PhoneCard(.object([
            "id": .string("f10-t1-06"),
            "title": .string("Binding Check"),
            "body": .string("<p>Cross-platform</p>"),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        defer { host.close() }

        let webView = CardWebView(host: host)
        _ = webView

        #if canImport(AppKit)
        let slot = CardWebSlot(host: host, view: host.makeView(theme: "light", colorTheme: nil))
        #expect(slot.isFlipped)
        #endif

        #expect(PhoneCardCopy.riskDimensions.count == 7)
        let labels = PhoneCardLabels(chat: "Chat", filesFirst: "Files")
        #expect(labels.chat == "Chat")
        let side = PhoneCardSide(turned: true, readCount: 2, faceOffer: "offer-1", refused: nil)
        #expect(side.turned && side.readCount == 2)

        let cardsView = PhoneCards(session: ReadOnlySession.sample(), sharedFoot: false) { stage, pager in
            VStack {
                stage
                pager
            }
        }
        .environment(PhoneMessageContext())
        .environment(\.phoneCardLabels, labels)
        _ = cardsView
    }

    // MARK: - Tier 2 (Boundary & Corner Cases)

    // F10-T2-01
    @Test func cardWebHostCSPBlocksExternalNetworkFetchAndInlineUntrustedScript() async throws {
        let session = try makeCardSession()
        let card = try PhoneCard(.object([
            "id": .string("f10-t2-01"),
            "title": .string("CSP Containment"),
            "body": .string("<p>Clean</p><img src=\"https://example.com/leak.png\" onerror=\"window.__evil=1\"><script src=\"https://example.com/evil.js\"></script>"),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        let cspCheck = try await harness.webView.evaluateJavaScript("""
        (() => {
          const iframe = document.querySelector("iframe");
          const srcdoc = iframe?.getAttribute("srcdoc") || "";
          return {
            hasDefaultNone: srcdoc.includes("default-src 'none'"),
            hasBaseNone: srcdoc.includes("base-uri 'none'"),
            hasFormNone: srcdoc.includes("form-action 'none'"),
            evilUnset: typeof window.__evil === "undefined"
          };
        })()
        """) as? [String: Any]
        #expect(cspCheck?["hasDefaultNone"] as? Bool == true)
        #expect(cspCheck?["hasBaseNone"] as? Bool == true)
        #expect(cspCheck?["hasFormNone"] as? Bool == true)
        #expect(cspCheck?["evilUnset"] as? Bool == true)

        let fetchOutcome = try await harness.webView.callAsyncJavaScript(
            "try { await fetch('https://example.com/'); return 'allowed'; } catch (e) { return 'blocked'; }",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? String
        #expect(fetchOutcome == "blocked")
    }

    // F10-T2-02
    @Test func cardWebHostNavigationPolicyBlocksExternalURLsAndPopupWindows() async throws {
        let session = try makeCardSession()
        let card = try PhoneCard(.object([
            "id": .string("f10-t2-02"),
            "title": .string("Nav Policy"),
            "body": .string("<p>Hello</p>"),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]))
        let webView = host.makeView(theme: "light", colorTheme: nil)
        defer { host.close() }

        let popup = host.webView(
            webView,
            createWebViewWith: WKWebViewConfiguration(),
            for: F10NavigationAction(url: URL(string: "https://example.com")!, type: .linkActivated),
            windowFeatures: WKWindowFeatures()
        )
        #expect(popup == nil)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let probeView = WKWebView(frame: .zero, configuration: config)
        let waiter = F10NavWaiter()
        try await waiter.waitForLoad(probeView, html: "<!doctype html><html><body></body></html>")
        let frame = try #require(waiter.capturedFrame)

        var mediaDecision: WKPermissionDecision?
        host.webView(
            webView,
            requestMediaCapturePermissionFor: frame.securityOrigin,
            initiatedByFrame: frame,
            type: .cameraAndMicrophone
        ) { decision in
            mediaDecision = decision
        }
        #expect(mediaDecision == .deny)

        func policy(for rawURL: String, type: WKNavigationType) -> WKNavigationActionPolicy {
            var chosen: WKNavigationActionPolicy = .cancel
            host.webView(webView, decidePolicyFor: F10NavigationAction(url: URL(string: rawURL)!, type: type)) { chosen = $0 }
            return chosen
        }

        #expect(policy(for: "https://example.com", type: .other) == .cancel)
        #expect(policy(for: "file:///etc/passwd", type: .other) == .cancel)
        #expect(policy(for: "about:srcdoc", type: .linkActivated) == .cancel)
        #expect(policy(for: "about:blank", type: .other) == .allow)
        #expect(policy(for: "about:srcdoc", type: .other) == .allow)
    }

    // F10-T2-03
    @Test func cardWebHostRejectsPreMountCollectAndNonBodyFillOrReadGrants() async throws {
        let session = try makeCardSession()
        let activeCard = try PhoneCard(.object([
            "id": .string("f10-t2-03-active"),
            "title": .string("Active"),
            "body": .string("<p>Body</p>"),
            "author": .string("crewmate"),
            "reads": .array([.string("tasks.board"), .number(7)]),
            "sql": .array([.string("SELECT 1")]),
            "actions": .array([]),
        ]))
        let pastCard = try PhoneCard(.object([
            "id": .string("f10-t2-03-past"),
            "title": .string("Past"),
            "body": .string("<p>Done</p>"),
            "author": .string("crewmate"),
            "ending": .string("answered"),
            "ended": .number(1234),
            "reads": .array([.string("tasks.board")]),
            "sql": .array([.string("SELECT 1")]),
            "actions": .array([]),
        ]))

        let unmounted = CardWebHost(card: activeCard, session: session, fill: .array([]))
        defer { unmounted.close() }
        await #expect(throws: PhoneRequestError.self) {
            _ = try await unmounted.collect()
        }

        let factsHost = CardWebHost(card: activeCard, session: session, fill: .array([]), part: .facts)
        let coverHost = CardWebHost(card: activeCard, session: session, fill: .array([]), part: .cover)
        let pastHost = CardWebHost(card: pastCard, session: session, fill: .array([]))
        defer { factsHost.close(); coverHost.close(); pastHost.close() }

        #expect(!factsHost.fill(.array([])))
        #expect(!coverHost.fill(.array([])))
        #expect(!pastHost.fill(.array([])))

        #expect(CardWebHost.liveReads(activeCard, part: .body) == .object([
            "reads": .array([.string("tasks.board")]),
            "sql": .array([.string("SELECT 1")]),
        ]))
        #expect(CardWebHost.liveReads(activeCard, part: .facts) == .object([:]))
        #expect(CardWebHost.liveReads(activeCard, part: .cover) == .object([:]))
        #expect(CardWebHost.liveReads(pastCard, part: .body) == .object([:]))
    }

    // F10-T2-04
    @Test func cardWebHostRefusesOversizedBodyActionAndUntrustedChildFrameMessages() async throws {
        let sampleSession = ReadOnlySession.sample()
        let pastCard = try PhoneCard(.object([
            "id": .string("f10-t2-04"),
            "title": .string("Refusals"),
            "body": .string("<p>Body</p>"),
            "author": .string("crewmate"),
            "ending": .string("answered"),
            "actions": .array([.object(["id": .string("act"), "label": .string("Act")])]),
        ]))
        let host = CardWebHost(card: pastCard, session: sampleSession, fill: .array([]), desktopMode: true)
        #expect(!host.beginChange())
        await #expect(throws: PhoneRequestError.self) {
            _ = try await host.submissionReading()
        }

        let harness = try await mountCardHost(host)
        defer { harness.close() }

        func postBridge(_ jsObject: String) async throws -> String {
            let script = """
            try {
              await window.webkit.messageHandlers.cardHost.postMessage(\(jsObject));
              return "ok";
            } catch (e) {
              return String(e?.message || e);
            }
            """
            return (try await harness.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? String) ?? ""
        }

        let unknownErr = try await postBridge("{ type: 'nonexistent-type' }")
        #expect(unknownErr != "ok" && !unknownErr.isEmpty)

        let oversizeExpandErr = try await postBridge("{ type: 'expand', index: 0, state: 'x'.repeat(4097) }")
        #expect(oversizeExpandErr != "ok" && !oversizeExpandErr.isEmpty)

        let badLinkErr = try await postBridge("{ type: 'link', href: 'javascript:alert(1)' }")
        #expect(badLinkErr != "ok" && !badLinkErr.isEmpty)

        let badSoundErr = try await postBridge("{ type: 'sound', src: 'https://evil.example/clip.m4a' }")
        #expect(badSoundErr != "ok" && !badSoundErr.isEmpty)

        let pastActionErr = try await postBridge("{ type: 'action', id: 'act', value: {} }")
        #expect(pastActionErr != "ok" && !pastActionErr.isEmpty)
    }

    // F10-T2-05
    @Test func cardAssetsRejectsPathTraversalWrongHexLengthAndOversizedMediaChunks() async throws {
        let session = try makeCardSession()
        let assets = CardAssets(session: session)
        defer { assets.cancel() }

        let invalidURLs = [
            "app-frame://images/%2e%2e/secret.png",
            "app-frame://images/pic-\(String(repeating: "a", count: 31)).png",
            "app-frame://images/pic-\(String(repeating: "a", count: 33)).png",
            "app-frame://logs/run-\(String(repeating: "b", count: 32)).log",
            "app-frame://images/pic-\(String(repeating: "c", count: 32)).exe",
            "app-frame://images/pic-\(String(repeating: "d", count: 32)).html",
        ]
        for raw in invalidURLs {
            let url = try #require(URL(string: raw))
            await #expect(throws: PhoneError.self) {
                _ = try await assets.load(url)
            }
        }

        // Valid 32-hex media URL passes regex validation and awaits session reach until cancelled cleanly.
        let mediaURL = try #require(URL(string: "app-frame://media/clip-\(String(repeating: "e", count: 32)).mp4"))
        let mediaTask = Task { try await assets.load(mediaURL) }
        try await Task.sleep(for: .milliseconds(30))
        mediaTask.cancel()
        do {
            _ = try await mediaTask.value
            Issue.record("Expected cancellation when disconnected")
        } catch is CancellationError {
            // Expected: entered session.read(.media) and cancelled cleanly.
        }

        // CardDrawing.withFaces preserves non-SVG or malformed percent-encoded inputs unchanged.
        let nonSVG = "https://example.com/not-svg.png"
        #expect(await CardDrawing.withFaces(nonSVG, assets: assets) == nonSVG)

        let malformedPercent = CardDrawing.prefix + "%E0%A4%A"
        #expect(await CardDrawing.withFaces(malformedPercent, assets: assets) == malformedPercent)
    }

    // F10-T2-06
    @Test func cardHostJSStaticContractVerifiesNonScrollingAndModernBridgeMarkers() throws {
        let url = try #require(CardAssets.resourceURL(for: "CardHost.generated", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let requiredMarkers = [
            "scrolling",
            "nonScrolling",
            "overscrollBehavior",
            "findRead",
            "findMark",
            "inset",
            "inf.",
        ]
        for marker in requiredMarkers {
            #expect(source.contains(marker), "Expected marker \(marker) in CardHost.generated.js")
        }
    }
}

private final class F10NavigationAction: WKNavigationAction {
    private let mockRequest: URLRequest
    private let mockType: WKNavigationType

    init(url: URL, type: WKNavigationType) {
        self.mockRequest = URLRequest(url: url)
        self.mockType = type
        super.init()
    }

    override var request: URLRequest { mockRequest }
    override var navigationType: WKNavigationType { mockType }
}
