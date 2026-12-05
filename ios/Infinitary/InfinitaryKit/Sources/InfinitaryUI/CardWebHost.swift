import CryptoKit
import InfinitaryKit
import Observation
import SwiftUI
@preconcurrency import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A separate, nonpersistent web process holds only its own card: the shown one or one beside it in the row. No account or
/// Mac URL enters it.
@MainActor @Observable public final class CardWebHost: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    public var height: CGFloat = 48
    public var drawn = false
    public var busy = false
    public var chosen = false
    public var changing: Bool { busy || chosen }
    public var failure: String?
    public var reading: PhoneJSON = .object(["answers": .array([])])
    public var presentation: PhoneJSON?
    /// INF-3881: a part of the body, such as the map, asked to open live in a cover of its own: its index and where it stood.
    public var expansion: PhoneJSON?
    /// In a cover, where its part last said it stands, which Done hands back to the card.
    public private(set) var place: PhoneJSON?
    public var notice: String?
    /// A field in the body holds the keyboard.
    public var typing = false
    public private(set) var card: PhoneCard
    private let session: ReadOnlySession
    private var view: WKWebView?
    private var assets: CardAssets?
    private var watchdog: Task<Void, Never>?
    private var collection: (id: UUID, continuation: CheckedContinuation<PhoneJSON, Error>)?
    private var collectionTimeout: Task<Void, Never>?
    private var watch = CardWatchdog()
    private var theme = "light"
    /// The color theme the body draws on `theme`, or none (docs/themes.md, "On the phone").
    private var colorTheme: PhoneDrawnTheme?
    /// The device's Text Size as a factor of the Mac's sizes (`PhoneTextSize`), which the page draws the body at.
    private var textScale = 1.0
    public private(set) var revealed = false
    /// INF-3110: the card sits beside the shown one in the row, so its body is one closed element with no name, which
    /// no search reaches; WebKit ignores the hidden-children flag, so this is the only way to keep its page out.
    public var aside = false { didSet { if aside != oldValue { applyReach() } } }
    /// The height the page last reported its body drew at; `height` is the frame native code asks the view for.
    private var bodyHeight: CGFloat = 48
    /// The answers the body starts with, which another screen's draft adds to until the body is born.
    @ObservationIgnored private var fill: PhoneJSON
    /// The page was handed the body, and the body was born and can take answers (INF-5445 piece 2).
    @ObservationIgnored private var mounted = false
    @ObservationIgnored private var bodyReady = false
    private let heightLag: TimeInterval
    /// INF-1524: a settle card draws its fact strip in a second, read-only host pinned above its choices, as the Mac does.
    /// INF-3881: a cover draws one part of the same body live and read-only, filling the screen (`covering`).
    public enum Part: Sendable { case body, facts, cover }
    private let part: Part
    private let covering: PhoneJSON?
    private let keys: [String]
    /// The body's own fact strip, once the page has split it off; nil when the card takes none.
    public var facts: String?
    /// The body is a playable preview, so the count of its answers reads as settings.
    public var preview = false
    public var onReading: ((PhoneJSON) -> Void)?
    public var onDrawn: (() -> Void)?
    public var onLink: ((URL) -> Void)?
    public var onDraft: ((String) -> Void)?
    public var onTask: ((String) -> Void)?
    /// A press on one of the body's sound clips' Listen buttons: the clip's served name, caption and length.
    public var onSound: ((PhoneJSON) -> Void)?
    /// INF-3296's phone piece: a part or selected words to note, in the body view's points, which the card's popover
    /// opens on; the frame went back to how the card's notes stand; Point at ended in the body.
    public var onAnnotate: ((PhoneJSON, CGRect) -> Void)?
    public var onAnnotationIdle: (() -> Void)?
    public var onPointExit: (() -> Void)?
    /// The body's own Enter or Shift+Enter on a question moved to another one, which the card's scroller brings into view.
    public var onQuestioned: ((QuestionStep) -> Void)?
    /// Optional M4 desktop hooks (nil / false defaults on iOS).
    public var desktopMode: Bool
    public var bodyInset: CGSize?
    public var onEntry: ((String) -> Void)?
    public var onLog: ((PhoneJSON) -> Void)?
    public var onDemo: ((PhoneJSON) -> Void)?
    public var onImage: ((PhoneJSON) -> Void)?
    public var onEscape: (() -> Void)?
    /// The card takes notes, so the selection's menu offers Annotate.
    public var annotates = false { didSet { (view as? CardBodyView)?.annotates = annotates } }
    /// INF-3460: the row keeps this body loaded while its card sits beside the shown one, and moves its one view between the
    /// edge it loads behind and the card that shows it, so a view leaving the screen never closes it; the row closes it.
    public var kept = false

    public init(card: PhoneCard, session: ReadOnlySession, fill: PhoneJSON, part: Part = .body, keys: [String] = [],
                heightLag: TimeInterval = 0, covering: PhoneJSON? = nil, desktopMode: Bool = false, bodyInset: CGSize? = nil) {
        self.card = card; self.session = session; self.fill = fill; self.part = part; self.keys = keys
        self.heightLag = heightLag; self.covering = part == .cover ? covering : nil
        self.desktopMode = desktopMode; self.bodyInset = bodyInset
        self.granted = .object([:])
        super.init()
        self.granted = Self.liveReads(card, part: part)
    }

    /// INF-5531 piece 2: the live reads and views the body's own script may subscribe to now, as the Mac grants them
    /// (docs/ui-plugins.md, "A card's reads"): the ones the card's crewmate declared, only while the card is open, and none
    /// to a past card, a fact strip or a cover, as on the Mac. An empty object grants nothing.
    public static func liveReads(_ card: PhoneCard, part: Part) -> PhoneJSON {
        guard part == .body, !card.isPast, card.value["ended"] == .null else { return .object([:]) }
        var fields: [String: PhoneJSON] = [:]
        for key in ["reads", "sql"] where !card.value[key].list.isEmpty { fields[key] = .array(card.value[key].list.filter { $0.text != nil }) }
        return .object(fields)
    }
    /// What the page grants the body now, and the session's pushes it hears while it grants any.
    @ObservationIgnored private var granted: PhoneJSON
    @ObservationIgnored private var hearing: UUID?
    private var grantsReads: Bool { granted != .object([:]) }

    /// The card changed under the body, as when its author ended it: a read it no longer grants ends at once in the page,
    /// whose body keeps what it drew.
    public func declare(_ next: PhoneCard) {
        let reads = Self.liveReads(next, part: part)
        guard reads != granted else { return }
        granted = reads
        hearReads()
        guard mounted, let view, let value = try? reads.foundation else { return }
        view.callAsyncJavaScript("window.phoneCard?.reads(value)", arguments: ["value": value], in: nil, in: .page, completionHandler: nil)
    }

    /// While the body may read live, the session hands the page each push and reload its reads read again on.
    private func hearReads() {
        if grantsReads, hearing == nil {
            hearing = session.hearReads(push: { [weak self] channel, payload in
                guard let self, let view = self.view, self.mounted, let value = try? payload.foundation else { return }
                view.callAsyncJavaScript("window.phoneCard?.push(channel, payload)", arguments: ["channel": channel, "payload": value],
                                         in: nil, in: .page, completionHandler: nil)
            }, resync: { [weak self] in
                guard let self, self.mounted else { return }
                self.view?.evaluateJavaScript("window.phoneCard?.resync()", completionHandler: nil)
            })
        } else if !grantsReads, let hearing {
            session.stopHearingReads(hearing); self.hearing = nil
        }
    }

    /// INF-1574: the isolated phone gate's stand-in for a loaded computer, where a retried body's drawn height reaches
    /// its native frame this many seconds after the page reports it.
    public static var retriedHeightLag: TimeInterval {
        #if targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        guard environment["INFINITARY_ISOLATED_PHONE_TEST"] == "1" else { return 0 }
        return TimeInterval(environment["INFINITARY_TEST_RETRIED_CARD_LAG"] ?? "") ?? 0
        #else
        0
        #endif
    }

    /// The body's one view: made and loaded the first time, then the same view, already drawn, wherever it shows next.
    public func makeView(theme: String, colorTheme: PhoneDrawnTheme?) -> WKWebView {
        if let view { updateTheme(theme, colorTheme: colorTheme); return view }
        self.theme = theme
        self.colorTheme = colorTheme
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        #if canImport(UIKit)
        configuration.allowsInlineMediaPlayback = true
        #endif
        let assets = CardAssets(session: session)
        self.assets = assets
        configuration.setURLSchemeHandler(assets, forURLScheme: "app-frame")
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "cardHost")
        // INF-3110: the body's own sideways controls, read in a world of their own, which the row's swipe leaves alone.
        configuration.userContentController.addUserScript(CardClaims.script)
        configuration.userContentController.add(CardClaimsReader(), contentWorld: CardClaims.world, name: CardClaims.handler)
        // INF-3468: where the body's focused text box sits, so the card keeps a margin under the whole box as it types.
        configuration.userContentController.addUserScript(CardFocus.script)
        configuration.userContentController.add(CardFocusReader(), contentWorld: CardFocus.world, name: CardFocus.handler)
        let view = CardBodyView(frame: .zero, configuration: configuration)
        view.onLayout = { [weak self] in self?.revealIfShown() }
        view.onTyping = { [weak self] typing in self?.typing = typing }
        view.onQuestionKey = { [weak self] key, shift in self?.questionKey(key, shift: shift) }
        view.annotates = annotates
        view.onAnnotateSelection = { [weak self] in self?.annotateSelection() }
        view.allowsLinkPreview = false
        view.navigationDelegate = self; view.uiDelegate = self
        #if canImport(UIKit)
        view.isOpaque = false; view.backgroundColor = .clear; view.scrollView.backgroundColor = .clear
        // INF-944 items 1 and 2: the card's native scroller is the only one. The web view is always as tall as its
        // body, takes no safe-area insets of its own and cannot be zoomed, so it never scrolls inside the card.
        view.scrollView.isScrollEnabled = false
        view.scrollView.bounces = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.minimumZoomScale = 1; view.scrollView.maximumZoomScale = 1
        view.scrollView.pinchGestureRecognizer?.isEnabled = false
        view.accessibilityIdentifier = identifier
        // INF-1263 / INF-1651: until the reveal, the body is one closed accessibility element that takes no taps.
        // WebKit ignores the hidden-children flag, and hiding the frame inside the page sticks on iOS 27.0.
        view.isAccessibilityElement = true; view.isUserInteractionEnabled = false
        // INF-1337: the card's own scroller or swipe moves this whole view with the finger, which the page cannot tell.
        view.addGestureRecognizer(PressMoveWatch { [weak self] in self?.pressMoved() })
        #elseif canImport(AppKit)
        view.allowsMagnification = false
        view.setValue(false, forKey: "drawsBackground")
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityElement(true)
        view.interactionEnabled = false
        view.isCover = part == .cover
        #endif
        self.view = view
        applyReach()
        // Agent HTML is assigned to an opaque iframe's srcdoc, never interpolated into this parent.
        // Its own hash policy narrows this parent's inline permission. Neither realm can use the network.
        // INF-3460: a kept body that drew while it moved between places is revealed once it reaches the window again.
        view.onWindow = { [weak self] in self?.loadOnWindow(); self?.revealIfShown() }
        let overflow = part == .cover ? "" : "overflow:hidden;overscroll-behavior:none;"
        page = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' app-frame://runtime; style-src 'unsafe-inline'; frame-src about:; img-src data: app-frame:; font-src app-frame:; base-uri 'none'; form-action 'none'">
        <style>html,body{margin:0;padding:0;background:transparent;\(overflow)}iframe{width:100%;border:0}</style>
        <script src="app-frame://runtime/CardHost.generated.js"></script></head><body></body></html>
        """
        loadOnWindow()
        watch = CardWatchdog()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                // INF-804: only a shown card can stall. WebKit pauses a card behind another tab or in the background,
                // and a page still loading is WebKit starting the card's own process, which a busy device can take a while to do.
                let page = self.view
                #if canImport(UIKit)
                let appActive = UIApplication.shared.applicationState == .active
                #elseif canImport(AppKit)
                let appActive = NSApplication.shared.isActive
                #endif
                let shown = appActive && page?.window != nil && page?.isLoading == false
                switch self.watch.look(shown: shown) {
                case .wait: continue
                case .stalled: self.fail(); return
                case .ping(let seq):
                    Task { @MainActor [weak self, weak page] in
                        guard let page else { return }
                        _ = try? await page.evaluateJavaScript("window.phoneCard?.ping(\(seq))")
                        guard self?.view === page else { return }
                        self?.watch.pageAnswered(seq)
                    }
                }
            }
        }
        return view
    }

    private var page: String?
    /// A body built behind another tab loads only once it is on the screen. WebKit suspends a hidden view's process, and a
    /// page that began loading there drew about half a minute after its tab showed again, its choices unusable until then.
    private func loadOnWindow() {
        guard let view, view.window != nil, let page else { return }
        self.page = nil
        view.loadHTMLString(page, baseURL: nil)
    }

    public func close() {
        watchdog?.cancel(); watchdog = nil
        if let id = collection?.id { finishCollection(id, .failure(PhoneRequestError(PhoneMessages.phoneCardWebNoAnswer()))) }
        onReading = nil; onDrawn = nil; onLink = nil; onDraft = nil; onTask = nil; onSound = nil
        onAnnotate = nil; onAnnotationIdle = nil; onPointExit = nil; onQuestioned = nil
        onEntry = nil; onLog = nil; onDemo = nil; onImage = nil; onEscape = nil
        view?.configuration.userContentController.removeScriptMessageHandler(forName: "cardHost", contentWorld: .page)
        view?.configuration.userContentController.removeScriptMessageHandler(forName: CardClaims.handler, contentWorld: CardClaims.world)
        view?.configuration.userContentController.removeScriptMessageHandler(forName: CardFocus.handler, contentWorld: CardFocus.world)
        assets?.cancel(); assets = nil
        view?.stopLoading(); view?.navigationDelegate = nil; view?.uiDelegate = nil; view = nil
        detachDraft?(); detachDraft = nil
        if let hearing { session.stopHearingReads(hearing); self.hearing = nil }
    }

    /// INF-5445 piece 2: lets go of the card's draft when the body closes.
    @ObservationIgnored public var detachDraft: (@MainActor () -> Void)?
    /// Another screen changed the card's draft: a born body takes the answers by name and reads them back, and true says
    /// so. A body not yet born starts with them, and false asks the draft to keep them for the next body too.
    public func fill(_ answers: PhoneJSON) -> Bool {
        guard part == .body, !card.isPast, failure == nil else { return false }
        if !bodyReady { fill = .array(PhoneDraftSync.withDraftAnswers(fill.list, answers.list)) }
        // Before its birth the page takes the whole fill, the mount's answers with every one that arrived since.
        guard mounted, let view, let argument = try? (bodyReady ? answers : fill).foundation else { return false }
        view.callAsyncJavaScript("window.phoneCard?.fill(answers)", arguments: ["answers": argument], in: nil, in: .page, completionHandler: nil)
        return bodyReady
    }
    private func fail() { failure = PhoneMessages.phoneCardWebStopped(); close() }

    public func updateTheme(_ theme: String, colorTheme: PhoneDrawnTheme?) {
        guard theme != self.theme || colorTheme != self.colorTheme else { return }
        self.theme = theme
        self.colorTheme = colorTheme
        view?.evaluateJavaScript("window.phoneCard?.theme('\(theme == "dark" ? "dark" : "light")', \(PhoneDrawnTheme.script(colorTheme)))",
                                 completionHandler: nil)
    }

    /// The finger on the body moved on the screen farther than a press may: the page leaves that press to WebKit.
    private func pressMoved() {
        guard drawn else { return }
        view?.evaluateJavaScript("window.phoneCard?.pressMoved()", completionHandler: nil)
    }

    /// The device's Text Size: a body not yet mounted takes it with its mount, and a shown one redraws at it in place.
    public func updateTextScale(_ scale: Double) {
        guard scale != textScale else { return }
        textScale = scale
        view?.callAsyncJavaScript("window.phoneCard?.textScale(value)", arguments: ["value": scale], in: nil, in: .page, completionHandler: nil)
    }

    /// Updates the top-right RiskChart chrome inset on a mounted card body.
    public func updateInset(_ size: CGSize?) {
        guard bodyInset != size else { return }
        bodyInset = size
        guard mounted, let view else { return }
        let width = size?.width ?? 0
        let height = size?.height ?? 0
        view.callAsyncJavaScript("window.phoneCard?.inset(width, height)", arguments: ["width": width, "height": height],
                                 in: nil, in: .page, completionHandler: nil)
    }

    /// INF-1263 / INF-1574: the body takes taps and reaches accessibility, and the footer enables, only once
    /// the view's own layout holds the drawn height, so nothing is offered where the 48-point placeholder clipped it.
    /// A SwiftUI update that reads `drawn` runs before that layout, so it cannot be the signal. The reveal waits one
    /// main-queue turn, so no view update or layout pass changes what the footer reads.
    public func revealIfShown() {
        guard isShown else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShown else { return }
            self.revealed = true
            #if canImport(UIKit)
            self.view?.isUserInteractionEnabled = true
            self.applyReach()
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
            #elseif canImport(AppKit)
            (self.view as? CardBodyView)?.interactionEnabled = true
            self.applyReach()
            if let view = self.view {
                NSAccessibility.post(element: view, notification: .layoutChanged)
            }
            #endif
        }
    }
    private func applyReach() {
        guard let view else { return }
        #if canImport(UIKit)
        view.accessibilityIdentifier = aside ? nil : identifier
        view.isAccessibilityElement = aside || !revealed
        #elseif canImport(AppKit)
        view.setAccessibilityIdentifier(aside ? nil : identifier)
        view.setAccessibilityElement(aside || !revealed)
        #endif
    }
    private var identifier: String { part == .facts ? "card-facts" : part == .cover ? "card-diagram" : "card-body" }
    private var isShown: Bool {
        guard drawn, !revealed, let view else { return false }
        // A cover's frame fills the cover, whatever height its body drew at.
        if part == .cover { return view.bounds.height > 0 }
        return abs(view.bounds.height - bodyHeight) < 0.5
    }

    public func beginChange() -> Bool {
        guard !changing, session.canChange else { return false }
        busy = true
        return true
    }

    /// A failed body may use its last observed draft, never label it as a fresh reading.
    /// A timeout during this press still refuses it; only a later deliberate press takes this fallback.
    public func submissionReading() async throws -> (value: PhoneJSON, fresh: Bool) {
        if failure != nil, reading["of"].numeric != nil { return (reading, false) }
        return (try await collect(), true)
    }

    public func collect() async throws -> PhoneJSON {
        guard drawn, let view, failure == nil, collection == nil else { throw PhoneRequestError(PhoneMessages.phoneCardWebNotReady()) }
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            collection = (id, continuation)
            // The JavaScript timeout cannot run if the web process is stalled. Native chrome must still recover.
            collectionTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.finishCollection(id, .failure(PhoneRequestError(PhoneMessages.phoneCardWebNoAnswer())))
            }
            view.callAsyncJavaScript("return await window.phoneCard.collect()", arguments: [:], in: nil, in: .page) { [weak self] result in
                do { self?.finishCollection(id, .success(try PhoneJSON.read(result.get()))) }
                catch { self?.finishCollection(id, .failure(PhoneRequestError(PhoneMessages.phoneCardWebNoAnswer()))) }
            }
        }
    }
    private func finishCollection(_ id: UUID, _ result: Result<PhoneJSON, Error>) {
        guard let pending = collection, pending.id == id else { return }
        collection = nil; collectionTimeout?.cancel(); collectionTimeout = nil
        pending.continuation.resume(with: result)
    }

    /// INF-3296: how the card's notes stand, for the frame to light: Point at, the queued notes and the one being
    /// written. The notes go whole to the card's own page, which hands the frame their targets and never a comment.
    /// `clearsSelection` drops the words selected in the body, as a text note just queued leaves (INF-3746).
    public func annotate(mode: Bool, queued: [PhoneJSON], current: PhoneJSON?, clearsSelection: Bool = false) {
        guard drawn, failure == nil, let view else { return }
        var state: [String: PhoneJSON] = ["mode": .bool(mode), "queued": .array(queued)]
        if clearsSelection { state["clear"] = .bool(true) }
        if let current { state["current"] = current }
        guard let argument = try? PhoneJSON.object(state).foundation else { return }
        view.callAsyncJavaScript("window.phoneCard.annotate(state)", arguments: ["state": argument], in: nil, in: .page, completionHandler: nil)
    }
    /// INF-3881: where the part stood when its cover closed, so the card's own part goes there too.
    public func handBack(_ place: PhoneJSON) {
        guard drawn, failure == nil, part == .body, let index = place["index"].numeric, let state = place["state"].text else { return }
        view?.callAsyncJavaScript("window.phoneCard.expanded(index, state)", arguments: ["index": index, "state": state],
                                  in: nil, in: .page, completionHandler: nil)
    }
    /// The selection menu's Annotate: the frame reads the words selected now.
    public func annotateSelection() {
        guard annotates, drawn else { return }
        view?.evaluateJavaScript("window.phoneCard?.annotateSelection()", completionHandler: nil)
    }
    /// The body view's width, which a queued note's part spans when its Edit opens the editor under it.
    public var width: CGFloat { view?.bounds.width ?? 1 }
    public enum NoteReveal: Equatable, Sendable { case revealed(top: CGFloat, height: CGFloat), missing, unavailable }
    /// Lights a note's part or words in the body and says where they sit, in the body view's points.
    public func reveal(_ note: PhoneJSON) async -> NoteReveal {
        await revealWithPictures(note).reveal
    }

    /// Lights a note's part or words in the body and also returns any picture set returned by `revealed`.
    public func revealWithPictures(_ note: PhoneJSON) async -> (reveal: NoteReveal, index: Int?, pictures: [PhoneJSON]?) {
        guard drawn, failure == nil, let view, let argument = try? note.foundation else { return (.unavailable, nil, nil) }
        let result = try? await view.callAsyncJavaScript("return await window.phoneCard.reveal(note)", arguments: ["note": argument],
                                                         in: nil, contentWorld: .page)
        guard let value = try? PhoneJSON.read(result as Any) else { return (.unavailable, nil, nil) }
        if value.text == "missing" { return (.missing, nil, nil) }
        guard let top = value["top"].numeric, let height = value["height"].numeric else { return (.unavailable, nil, nil) }
        let index = value["index"].numeric.map(Int.init)
        let pictures = value["pictures"].list
        return (.revealed(top: top, height: height), index, pictures.isEmpty ? nil : pictures)
    }

    /// Reads visible body text for desktop in-card find (`⌘F`).
    public func findRead() async -> (seq: Int, text: String)? {
        guard drawn, failure == nil, let view else { return nil }
        let result = try? await view.callAsyncJavaScript("return await window.phoneCard.findRead()", arguments: [:],
                                                         in: nil, contentWorld: .page)
        guard let value = try? PhoneJSON.read(result as Any),
              let seq = value["seq"].numeric, let text = value["text"].text else { return nil }
        return (Int(seq), text)
    }

    /// Highlights find matches and returns the current match's rect in body points.
    public func findMark(seq: Int, spans: [(Int, Int)], current: Int) async -> CGRect? {
        guard drawn, failure == nil, let view else { return nil }
        let spanArgs = spans.map { [$0.0, $0.1] }
        let result = try? await view.callAsyncJavaScript("return await window.phoneCard.findMark(seq, spans, current)",
                                                         arguments: ["seq": seq, "spans": spanArgs, "current": current],
                                                         in: nil, contentWorld: .page)
        guard let value = try? PhoneJSON.read(result as Any),
              let top = value["top"].numeric, let height = value["height"].numeric else { return nil }
        return CGRect(x: 0, y: top, width: 1, height: max(1, height))
    }

    /// Where a step through the body's questions went, in the body view's points: the question it marked, past the last one,
    /// or nowhere when the body asks none or does not answer.
    public enum QuestionStep: Equatable, Sendable { case moved(top: CGFloat, height: CGFloat), end, none }
    /// A step through the body's questions (docs/keyboard.md, "Moving between a card's questions"): `unpicked` goes to the
    /// next question with no answer; `keyboard` gives the body focus so its bridge moves it to the question.
    public func question(step: Int, unpicked: Bool, keyboard: Bool) async -> QuestionStep {
        guard drawn, failure == nil, let view else { return .none }
        if keyboard {
            #if canImport(UIKit)
            _ = view.becomeFirstResponder()
            #elseif canImport(AppKit)
            _ = view.window?.makeFirstResponder(view)
            #endif
        }
        let ask: [String: Any] = ["step": step < 0 ? -1 : 1, "unpicked": unpicked, "keyboard": keyboard]
        let result = try? await view.callAsyncJavaScript("return await window.phoneCard.question(ask)", arguments: ["ask": ask],
                                                         in: nil, contentWorld: .page)
        return Self.questionStep(try? PhoneJSON.read(result as Any))
    }
    /// A number key or Return that reached the body's view: WebKit gave it no keydown in the body, though the body's frame held
    /// the focus a question step put on a question, so the body's bridge presses it on that question's control itself.
    private func questionKey(_ key: String, shift: Bool) {
        guard drawn, failure == nil, revealed, let view else { return }
        view.callAsyncJavaScript("window.phoneCard?.questionKey(key, shift)", arguments: ["key": key, "shift": shift],
                                 in: nil, in: .page, completionHandler: nil)
    }
    /// Brings the question a step went to into the room the card's scroller shows, once the step's layout has run.
    public func showQuestion(top: CGFloat, height: CGFloat, animated: Bool) {
        DispatchQueue.main.async { [weak self] in
            (self?.view as? CardBodyView)?.reveal(CGRect(x: 0, y: top, width: 1, height: max(1, height)), animated: animated)
        }
    }
    private static func questionStep(_ value: PhoneJSON?) -> QuestionStep {
        guard let value else { return .none }
        if value.text == "end" { return .end }
        guard let top = value["top"].numeric, let height = value["height"].numeric else { return .none }
        return .moved(top: top, height: height)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let effectIDs = Set(card.actions.filter { $0["effect"] != .null }.compactMap { $0["id"].text })
        let actions = card.actions.compactMap { action -> PhoneJSON? in
            guard let id = action["id"].text, !effectIDs.contains(id) else { return nil }; return .string(id)
        }
        // A cover answers nothing (it carries no actions), but its map's own buttons, Fit among them, stay pressable: a
        // read-only body locks every button in it.
        var input: PhoneJSON = .object(["body": .string(card.body), "theme": .string(theme), "colorTheme": colorTheme?.frameValue ?? .null, "textScale": .number(textScale), "language": .string(PhoneWords.language), "readOnly": .bool(part == .facts || (part == .body && card.isPast)),
            "fill": fill, "actions": .array(part != .body ? [] : actions), "width": card.value["width"] == .null ? .string("wide") : card.value["width"],
            "keys": .array(keys.map(PhoneJSON.string)),
            "nonScrolling": .bool(true),
            "desktop": .bool(desktopMode)])
        if part == .body, let bodyInset, case .object(var fields) = input {
            fields["inset"] = .object(["width": .number(bodyInset.width), "height": .number(bodyInset.height)])
            input = .object(fields)
        }
        if part == .body, case .object(var fields) = input {
            var facts: [String: PhoneJSON] = ["actions": .array(card.actions)]
            for key in ["reviewTaskId", "risk"] where card.value[key] != .null { facts[key] = card.value[key] }
            fields["card"] = .object(facts)
            fields["marks"] = card.value["changes"]["marks"] == .null ? .array([]) : card.value["changes"]["marks"]
            input = .object(fields)
        }
        if let covering, case .object(var fields) = input {
            fields["expanded"] = .object(["index": covering["index"], "state": covering["state"]])
            input = .object(fields)
        }
        if case .object(var fields) = input, case .object(let reads) = granted, !reads.isEmpty {
            fields.merge(reads) { _, read in read }
            input = .object(fields)
        }
        hearReads()
        do {
            mounted = true
            webView.callAsyncJavaScript("await window.phoneCard.mount(input)", arguments: ["input": try input.foundation], in: nil, in: .page) { [weak self] result in
                if case .failure = result { self?.fail() }
            }
        } catch { fail() }
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                      replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        // The opaque child can see WebKit's handler too. It may NEVER call the native host directly.
        guard message.frameInfo.isMainFrame, message.webView === view,
              let payload = try? PhoneJSON.read(message.body), let type = payload["type"].text else {
            // i18n-exempt: a refusal to a frame that may never call the host, not shown
            replyHandler(nil, "This frame has no native access."); return
        }
        handleBridgeMessage(payload, type: type, replyHandler: replyHandler)
    }

    internal func handleBridgeMessage(_ payload: PhoneJSON, type: String,
                                      replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        switch type {
        case "hash":
            let scripts = payload["scripts"].list.compactMap(\.text)
            guard scripts.reduce(0, { $0 + $1.utf8.count }) <= 262_144 else { replyHandler(nil, PhoneMessages.phoneCardWebTooLarge()); return }
            replyHandler(scripts.map { "sha256-" + Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString() }, nil)
        case "answers":
            reading = payload["reading"]; onReading?(reading); replyHandler(true, nil)
            // A field that grows as it types, such as a text area, keeps its caret in view.
            #if canImport(UIKit)
            (view as? CardBodyView)?.queueReveal()
            #endif
        case "drawn":
            let drawnHeight = max(48, min(100_000, payload["height"].numeric ?? 48))
            bodyHeight = drawnHeight
            if heightLag > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + heightLag) { [weak self] in self?.height = drawnHeight }
            } else { height = drawnHeight }
            if !drawn { drawn = true; onDrawn?() }
            if part == .body { PhoneCardRowProbe.shared?.reported(card.id) }
            revealIfShown()
            replyHandler(true, nil)
        case "ready": watch.bodyReady(); bodyReady = true; replyHandler(true, nil)
        case "pong": watch.bodyAnswered(Int(payload["seq"].numeric ?? 0)); replyHandler(true, nil)
        case "mac-only": notice = PhoneMessages.phoneCardWebMacOnly(computer: session.mac.name); replyHandler(true, nil)
        case "entry":
            if let onEntry, let id = payload["id"].text { onEntry(id) }
            else { notice = PhoneMessages.phoneCardWebMacOnly(computer: session.mac.name) }
            replyHandler(true, nil)
        case "mounted":
            watch.pageMounted()
            if part == .body { facts = payload["facts"].text; preview = payload["preview"] == .bool(true) }
            replyHandler(true, nil)
        case "link":
            // The page checked the address against the Mac's own rule; this checks the scheme once more before it leaves.
            guard let url = URL(string: payload["href"].text ?? ""), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
                replyHandler(nil, PhoneMessages.phoneCardWebLinkRefused()); return
            }
            onLink?(url); replyHandler(true, nil)
        case "draft":
            guard let text = payload["text"].text, !text.isEmpty else { replyHandler(nil, PhoneMessages.phoneCardWebCannotDo()); return }
            onDraft?(text); replyHandler(true, nil)
        case "task":
            guard let key = payload["key"].text, keys.contains(key) else { replyHandler(nil, PhoneMessages.phoneCardWebCannotDo()); return }
            onTask?(key); replyHandler(true, nil)
        case "image":
            if let onImage { onImage(payload) } else { presentation = payload }
            replyHandler(true, nil)
        case "demo":
            if let onDemo { onDemo(payload) } else { presentation = payload }
            replyHandler(true, nil)
        case "log":
            if let onLog { onLog(payload) } else { presentation = payload }
            replyHandler(true, nil)
        case "escape":
            onEscape?(); replyHandler(true, nil)
        case "sound":
            // The page checked the clip is one this card's body names; this checks it is a minted clip's name once more.
            guard part == .body, !card.isPast, let src = payload["src"].text,
                  src.range(of: "^app-frame://media/[A-Za-z0-9_-]{1,64}-[0-9a-f]{32}\\.(m4a|mp3|wav)$", options: .regularExpression) != nil else {
                replyHandler(nil, PhoneMessages.phoneCardWebCannotDo()); return
            }
            onSound?(payload); replyHandler(true, nil)
        case "questioned":
            if part == .body { onQuestioned?(Self.questionStep(payload["where"])) }
            replyHandler(true, nil)
        case "expand":
            // INF-3881: the part's place is its own small JSON; a card opens its cover, a cover keeps it for Done.
            guard part != .facts, let index = payload["index"].numeric, index >= 0, index == index.rounded(),
                  let state = payload["state"].text, state.utf8.count <= 4_096 else { replyHandler(nil, PhoneMessages.phoneCardWebCannotDo()); return }
            if part == .cover { place = payload } else { expansion = payload }
            replyHandler(true, nil)
        case "annotate":
            let box = payload["box"]
            guard annotates, part == .body, payload["note"]["key"].text != nil,
                  let top = box["top"].numeric, let bottom = box["bottom"].numeric,
                  let left = box["left"].numeric, let right = box["right"].numeric else {
                replyHandler(nil, PhoneMessages.phoneCardWebCannotDo()); return
            }
            onAnnotate?(payload["note"], CGRect(x: left, y: top, width: max(1, right - left), height: max(1, bottom - top)))
            replyHandler(true, nil)
        case "annotation-idle": onAnnotationIdle?(); replyHandler(true, nil)
        case "point-exit": onPointExit?(); replyHandler(true, nil)
        case "action":
            guard !card.isPast, let id = payload["id"].text,
                  card.actions.contains(where: { $0["id"].text == id }),
                  !card.actions.contains(where: { $0["id"].text == id && $0["effect"] != .null }) else {
                replyHandler(nil, PhoneMessages.phoneCardWebFooterOnly()); return
            }
            guard beginChange() else {
                let words = session.changeRefusal ?? PhoneMessages.phoneCardWebChoiceInProgress()
                notice = words; replyHandler(nil, words); return
            }
            Task {
                defer { busy = false }
                do {
                    // INF-2553: a body choice leaves the stage at the tap, as a footer choice does.
                    let result = try await session.change(.choose(card: card.id, lifecycle: card.lifecycleID, offer: card.offerID), .act,
                        [.string(card.id), .string(id), .string("frame"), payload["value"], card.submission()])
                    chosen = true
                    replyHandler(try result.foundation, nil)
                } catch {
                    // The session's own notice says why a change was taken back; the page still hears the refusal.
                    replyHandler(nil, error.localizedDescription)
                }
            }
        case "ask":
            // INF-5531 piece 2: one of the live reads the open card declared, asked as a panel's page asks it, on a read's
            // channel alone: never a change, a panel's store, files or background work. The page holds the grant.
            guard grantsReads, let name = payload["channel"].text, let channel = PhonePanelRequest(rawValue: name),
                  PhonePanelRequest.cardReads.contains(channel) else {
                replyHandler(nil, PhoneMessages.phoneCardWebCannotDo()); return
            }
            let args = payload["args"].list
            Task {
                do { replyHandler(try await session.panelAsk(channel, args).foundation, nil) }
                catch { replyHandler(nil, error.localizedDescription) }
            }
        case "data":
            // A data file the card's body names, its text from the Mac's copy (docs/card-authoring.md, "Data by reference").
            guard let name = payload["name"].text,
                  name.range(of: "^[A-Za-z0-9_-]{1,64}-[0-9a-f]{32}\\.json$", options: .regularExpression) != nil else {
                replyHandler(nil, PhoneMessages.phoneCardWebNoDataFile()); return
            }
            Task {
                do {
                    let file = try await session.read(.data, [.string(name)])
                    guard let text = file["data"].text else { replyHandler(nil, PhoneMessages.phoneCardWebDataUnreadable()); return }
                    replyHandler(text, nil)
                } catch {
                    replyHandler(nil, error.localizedDescription)
                }
            }
        default: replyHandler(nil, PhoneMessages.phoneCardWebCannotDo())
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url?.absoluteString ?? ""
        // Only the initial parent and its one srcdoc child. Even a meta refresh cannot leave the page.
        decisionHandler((url == "about:blank" || url == "about:srcdoc") && navigationAction.navigationType == .other ? .allow : .cancel)
    }
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    public func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}
