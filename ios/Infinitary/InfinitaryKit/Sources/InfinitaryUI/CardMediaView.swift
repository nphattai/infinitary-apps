@preconcurrency import AVKit
import InfinitaryKit
import UniformTypeIdentifiers
import SwiftUI
@preconcurrency import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct CardMediaView<Overlay: View>: View {
    public let presentation: PhoneJSON
    public let session: ReadOnlySession
    /// The viewer's own title in place of the picture's kind, as for the pictures the captain sent.
    public var title: String? = nil
    /// The picture shown changed, by its place in the presentation's pictures.
    public var onIndex: ((Int) -> Void)? = nil
    /// The shown picture's place, for a caller that keeps the selection itself, as one paging a growing list does: the
    /// viewer then draws that place in the same update as the list and only reports a page through onIndex.
    public var selected: Int? = nil
    /// Optional M4 hook to save the currently viewed picture (`⌘S`).
    public var onSavePicture: ((String, String) -> Void)? = nil
    /// Optional M4 overlay (e.g. `PictureMarks` for `⇧⌘A`).
    @ViewBuilder public var pictureOverlay: (PhoneJSON, CGSize) -> Overlay

    @State private var index = 0
    private var at: Int { selected ?? index }
    @State private var recording: MemoryCardRecording?
    @State private var gif: String?
    @State private var playGif = false
    @State private var recordingFinished = false
    @State private var playbackFailed = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    private var pictures: [PhoneJSON] { presentation["pictures"].list }

    public init(
        presentation: PhoneJSON,
        session: ReadOnlySession,
        title: String? = nil,
        onIndex: ((Int) -> Void)? = nil,
        selected: Int? = nil,
        onSavePicture: ((String, String) -> Void)? = nil,
        @ViewBuilder pictureOverlay: @escaping (PhoneJSON, CGSize) -> Overlay
    ) {
        self.presentation = presentation
        self.session = session
        self.title = title
        self.onIndex = onIndex
        self.selected = selected
        self.onSavePicture = onSavePicture
        self.pictureOverlay = pictureOverlay
    }

    public var body: some View {
        NavigationStack {
            VStack {
                if presentation["type"].text == "demo" {
                    if let recording {
                        CardRecordingPlayer(recording: recording, play: presentation["play"].flag)
                            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime,
                                object: recording.player.currentItem)) { _ in recordingFinished = true }
                            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime,
                                object: recording.player.currentItem)) { _ in playbackFailed = true }
                        if recordingFinished {
                            Text(PhoneMessages.phoneMediaRecordingFinished()).font(PhoneFont.caption).accessibilityIdentifier("recording-finished")
                            Button(PhoneMessages.phoneMediaPlayAgain()) {
                                recordingFinished = false
                                Task { await recording.player.seek(to: .zero); recording.player.play() }
                            }
                        }
                        if playbackFailed { Text(PhoneMessages.phoneMediaRecordingFailed()).foregroundStyle(PhoneTheme.warning) }
                    } else if let gif {
                        if playGif { PassiveCardMedia(source: gif, session: session) }
                        else if let poster = presentation["poster"]["src"].text { PassiveCardMedia(source: poster, session: session) }
                        Button(playGif ? PhoneMessages.phoneMediaStopRecording() : PhoneMessages.phoneMediaPlayRecording()) { playGif.toggle() }
                    } else if let failure {
                        Text(failure).foregroundStyle(PhoneTheme.warning)
                        Button(PhoneMessages.phoneCommonRetry()) { Task { await loadRecording() } }
                    } else { ProgressView(PhoneMessages.phoneMediaLoadingRecording()) }
                    Text(presentation["caption"].text ?? "").font(PhoneFont.caption)
                } else if pictures.indices.contains(at), let source = pictures[at]["src"].text {
                    // INF-3107: one viewer for pictures and diagrams - fitted, pinch to 8x, double-tap to its own size, drag.
                    PassiveCardMedia(source: source, session: session,
                                     zoom: CardMediaZoom(width: pictures[at]["width"].numeric ?? 0,
                                                         height: pictures[at]["height"].numeric ?? 0,
                                                         drawing: source.hasPrefix(CardDrawing.prefix)),
                                     // A picture's own key, where its caller gives one, keeps its view, and so its zoom,
                                     // when pages join before it.
                                     close: { dismiss() })
                        .id(pictures[at]["key"].text ?? String(at))
                        .overlay {
                            GeometryReader { proxy in
                                pictureOverlay(pictures[at], proxy.size)
                            }
                        }
                    Text(pictures[at]["alt"].text ?? "").font(PhoneFont.caption)
                    if pictures.count > 1 {
                        pager
                    } else if selected != nil {
                        // A list that grows keeps this row's room, unseen and unread, while it holds one picture: the row
                        // arriving with a second page would shrink the picture's view, and WebKit puts a zoom set in code
                        // back to the page's own scale when its view changes size, so the picture shown would lose its
                        // zoom. The kept row is the row itself, its count laid out as for two pictures, so it wraps alike.
                        // A UI test still reads a view hidden from accessibility, so an empty stand-in replaces the
                        // kept row's whole accessibility: neither its count nor its buttons can be found.
                        pager.opacity(0).allowsHitTesting(false).accessibilityRepresentation { Color.clear }
                    }
                }
            }.background(PhoneTheme.background)
                .phoneTitle(title ?? (presentation["type"].text == "demo" ? PhoneMessages.phoneMediaTitleRecording()
                    : (pictures.indices.contains(at) && pictures[at]["src"].text?.hasPrefix(CardDrawing.prefix) == true)
                        ? PhoneMessages.phoneMediaTitleDiagram() : PhoneMessages.phoneMediaTitlePicture()))
                .toolbar {
                    if let onSavePicture, pictures.indices.contains(at), let source = pictures[at]["src"].text {
                        ToolbarItem(placement: .automatic) {
                            Button(PhoneMessages.uiPictureViewerSaveToDownloads()) {
                                onSavePicture(source, pictures[at]["alt"].text ?? "")
                            }
                            .keyboardShortcut("s", modifiers: .command)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button(PhoneMessages.phoneCommonDone()) { dismiss() } }
                }
        }.onAppear { index = Int(presentation["index"].numeric ?? 0); playGif = presentation["play"].flag }
        .onChange(of: index) { _, now in onIndex?(now) }
            .task { if presentation["type"].text == "demo" { await loadRecording() } }
    }
    private var pager: some View {
        HStack {
            Button(PhoneMessages.phoneMediaPreviousPicture()) { page(to: at - 1) }.disabled(at == 0)
            let count = Text(PhoneMessages.phoneMediaPicturePosition(count: max(pictures.count, 2), position: String(at + 1)))
            // Equal-width digits keep the kept row's count as wide as the shown row's, so both wrap alike.
            if selected != nil { count.monospacedDigit() } else { count }
            // INF-7148: the card's own name for the picture's column or section, such as After.
            if let place = pictures[at]["where"].text { Text(place).font(PhoneFont.caption) }
            Button(PhoneMessages.phoneMediaNextPicture()) { page(to: at + 1) }.disabled(at >= pictures.count - 1)
        }.padding()
    }
    private func page(to place: Int) {
        if selected == nil { index = place } else { onIndex?(place) }
    }
    private func loadRecording() async {
        guard let source = presentation["src"].text, let url = URL(string: source) else { return }
        failure = nil
        do {
            // The native player reads only these verified bytes, never a network or filesystem URL.
            let (bytes, type) = try await CardAssets(session: session).load(url)
            try Task.checkCancellation()
            guard type == "video/mp4" || type == "image/gif" else { throw PhoneError.invalidReply }
            if type == "video/mp4" { recording = MemoryCardRecording(bytes: bytes) }
            else { gif = "data:image/gif;base64,\(bytes.base64EncodedString())" }
        } catch { if !Task.isCancelled { failure = PhoneMessages.phoneMediaRecordingLoadFailed() } }
    }
}

extension CardMediaView where Overlay == EmptyView {
    public init(
        presentation: PhoneJSON,
        session: ReadOnlySession,
        title: String? = nil,
        onIndex: ((Int) -> Void)? = nil,
        selected: Int? = nil,
        onSavePicture: ((String, String) -> Void)? = nil
    ) {
        self.init(
            presentation: presentation,
            session: session,
            title: title,
            onIndex: onIndex,
            selected: selected,
            onSavePicture: onSavePicture,
            pictureOverlay: { _, _ in EmptyView() }
        )
    }
}

/// INF-3107: how the viewer zooms a picture or diagram - its own size, from the card, and whether it is a drawing,
/// which may fill the screen larger than its own size since it stays sharp at any zoom.
public struct CardMediaZoom: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var drawing: Bool
    /// The deepest pinch, counted from the fitted view.
    public static let deepest: CGFloat = 8

    public init(width: Double, height: Double, drawing: Bool) {
        self.width = width
        self.height = height
        self.drawing = drawing
    }

    /// What a double-tap goes to: the picture's own size, one unit to a point, where that is larger than fitted,
    /// and otherwise twice fitted.
    public func doubleTapScale(room: CGSize) -> CGFloat {
        guard width > 0, height > 0, room.width > 0, room.height > 0 else { return 2 }
        let fitted = min(drawing ? .infinity : 1, room.width / width, room.height / height)
        let own = 1 / fitted
        return min(Self.deepest, own > 1.05 ? own : 2)
    }

    #if canImport(UIKit)
    /// A double-tap's zoom back to fitted. The scroll view's own animated zoom ignores every touch that starts during its
    /// 0.3 s, so a swipe down begun just after this double-tap never reached the viewer; this animation lets it through.
    @MainActor public static func fit(_ scroll: UIScrollView) {
        UIView.animate(withDuration: 0.3, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut]) {
            scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
        }
    }
    #elseif canImport(AppKit)
    @MainActor public static func fit(_ scroll: NSScrollView) {
        let center = NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scroll.animator().setMagnification(scroll.minMagnification, centeredAt: center)
        }
    }
    #endif
}

/// A diagram the card wrote out (`DRAWING_SOURCE_PREFIX`): its typefaces go inside it, since a picture loads nothing.
public enum CardDrawing {
    public static let prefix = "data:image/svg+xml;charset=utf-8,"
    @MainActor public static func withFaces(_ source: String, assets: CardAssets) async -> String {
        guard source.hasPrefix(prefix), let markup = String(source.dropFirst(prefix.count)).removingPercentEncoding,
              let pattern = try? NSRegularExpression(pattern: "app-frame://fonts/([a-z0-9-]+\\.woff2)") else { return source }
        let whole = NSRange(markup.startIndex..., in: markup)
        var faces: [String: String] = [:]
        for match in pattern.matches(in: markup, range: whole) {
            guard let range = Range(match.range, in: markup), faces[String(markup[range])] == nil,
                  let url = URL(string: String(markup[range])),
                  let face = try? await assets.load(url), face.1 == "font/woff2" else { continue }
            faces[String(markup[range])] = "data:font/woff2;base64,\(face.0.base64EncodedString())"
        }
        var embedded = markup
        for (address, face) in faces { embedded = embedded.replacingOccurrences(of: address, with: face) }
        return "data:image/svg+xml;base64,\(Data(embedded.utf8).base64EncodedString())"
    }
}

private enum PassiveCardMediaHTML {
    static func page(_ source: String, zoom: CardMediaZoom?, theme: String?) -> String {
        let escaped = source.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        let element = "<img alt=\"Card picture\" src=\"\(escaped)\"\(zoom?.drawing == true ? " class=\"drawing\"" : "")>"
        let viewport = zoom == nil ? "width=device-width,initial-scale=1"
            : "width=device-width,initial-scale=1,minimum-scale=1,maximum-scale=\(Int(CardMediaZoom.deepest))"
        return """
        <!doctype html><html><head><meta name="viewport" content="\(viewport)">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: app-frame://images app-frame://media; media-src 'none'; style-src 'unsafe-inline'; base-uri 'none'">
        <style>html,body{margin:0;height:100%;background:\(css(dark: false, theme: theme))}@media(prefers-color-scheme:dark){html,body{background:\(css(dark: true, theme: theme))}}html{touch-action:manipulation}body{display:flex;align-items:center;justify-content:center}img,video{max-width:100%;max-height:100%;object-fit:contain}img.drawing{width:100%;height:100%}</style>
        </head><body>\(element)</body></html>
        """
    }

    static func css(dark: Bool, theme: String?) -> String {
        let platform = PhoneTheme.palette(theme: theme, dark: dark).background
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        platform.getRed(&r, green: &g, blue: &b, alpha: &a)
        #elseif canImport(AppKit)
        let srgb = platform.usingColorSpace(.sRGB) ?? platform
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        return "rgb(\(Int((r * 255).rounded())),\(Int((g * 255).rounded())),\(Int((b * 255).rounded())))"
    }
}

#if canImport(UIKit)
/// No script, native handler, filesystem URL, external page or shared website data in a picture viewer.
private struct PassiveCardMedia: UIViewRepresentable {
    let source: String
    let session: ReadOnlySession
    var zoom: CardMediaZoom? = nil
    var close: (() -> Void)? = nil
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.setURLSchemeHandler(context.coordinator.assets, forURLScheme: "app-frame")
        let view = FittingWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.navigationDelegate = context.coordinator
        view.isOpaque = false; view.backgroundColor = .clear; view.accessibilityIdentifier = "card-picture"
        context.coordinator.view = Views.next()
        view.scrollView.backgroundColor = .clear
        if zoom != nil {
            let twice = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
            twice.numberOfTapsRequired = 2
            twice.delegate = context.coordinator
            view.addGestureRecognizer(twice)
            let down = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipedDown(_:)))
            down.direction = .down
            down.delegate = context.coordinator
            view.addGestureRecognizer(down)
        }
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.zoom = zoom
        context.coordinator.close = close
        let theme = context.environment.phoneColorTheme
        guard context.coordinator.source != source || context.coordinator.theme != theme else { return }
        context.coordinator.source = source
        context.coordinator.theme = theme
        let drawing = zoom?.drawing == true
        let assets = context.coordinator.assets
        context.coordinator.loading?.cancel()
        context.coordinator.loading = Task { @MainActor in
            let shown = drawing ? await CardDrawing.withFaces(source, assets: assets) : source
            guard !Task.isCancelled else { return }
            view.loadHTMLString(PassiveCardMediaHTML.page(shown, zoom: zoom, theme: theme), baseURL: nil)
            context.coordinator.loads += 1
            Views.witness(view, number: context.coordinator.view, loads: context.coordinator.loads)
        }
    }
    @MainActor enum Views {
        private static var made = 0
        static func next() -> Int { made += 1; return made }
        static func witness(_ view: WKWebView, number: Int, loads: Int) {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["INFINITARY_ISOLATED_PHONE_TEST"] == "1" {
                view.accessibilityValue = "view \(number), load \(loads)" // i18n-exempt: read by the phone test alone
            }
            #endif
        }
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.loading?.cancel(); view.stopLoading(); coordinator.assets.cancel()
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, UIGestureRecognizerDelegate {
        let assets: CardAssets
        var source: String?
        var theme: String?
        var zoom: CardMediaZoom?
        var close: (() -> Void)?
        var loading: Task<Void, Never>?
        var view = 0
        var loads = 0
        init(session: ReadOnlySession) { assets = CardAssets(session: session) }
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? WKWebView, let zoom else { return }
            let scroll = view.scrollView
            if scroll.zoomScale > scroll.minimumZoomScale + 0.01 { CardMediaZoom.fit(scroll); return }
            let scale = zoom.doubleTapScale(room: scroll.bounds.size)
            let tapped = gesture.location(in: scroll)
            let point = CGPoint(x: tapped.x / scroll.zoomScale, y: tapped.y / scroll.zoomScale)
            let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
                        animated: true)
        }
        @objc func swipedDown(_ gesture: UISwipeGestureRecognizer) {
            guard let view = gesture.view as? WKWebView, view.scrollView.zoomScale <= view.scrollView.minimumZoomScale + 0.01 else { return }
            close?()
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let mine = gestureRecognizer as? UITapGestureRecognizer, mine.numberOfTapsRequired == 2,
                  let theirs = other as? UITapGestureRecognizer, theirs !== mine, theirs.numberOfTapsRequired == 2,
                  theirs.numberOfTouchesRequired == 1, let web = mine.view, let view = theirs.view else { return false }
            return view.isDescendant(of: web)
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.request.url?.absoluteString == "about:blank" && navigationAction.navigationType == .other ? .allow : .cancel)
        }
    }
}

private final class FittingWebView: WKWebView {
    private var laidOut: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut else { return }
        let first = laidOut == .zero
        laidOut = bounds.size
        if !first { scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false) }
    }
}
#elseif canImport(AppKit)
private struct PassiveCardMedia: NSViewRepresentable {
    let source: String
    let session: ReadOnlySession
    var zoom: CardMediaZoom? = nil
    var close: (() -> Void)? = nil
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.allowsMagnification = zoom != nil
        scroll.minMagnification = 1
        scroll.maxMagnification = CardMediaZoom.deepest
        scroll.magnification = 1

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.setURLSchemeHandler(context.coordinator.assets, forURLScheme: "app-frame")
        let view = FittingWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.allowsMagnification = false
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.setAccessibilityIdentifier("card-picture")
        view.autoresizingMask = [.width, .height]
        view.onResize = { [weak scroll] in
            guard let scroll else { return }
            scroll.magnification = scroll.minMagnification
        }
        scroll.documentView = view
        context.coordinator.webView = view
        context.coordinator.scrollView = scroll

        if zoom != nil {
            let twice = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleClicked(_:)))
            twice.numberOfClicksRequired = 2
            scroll.addGestureRecognizer(twice)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.zoom = zoom
        context.coordinator.close = close
        scroll.allowsMagnification = zoom != nil
        let theme = context.environment.phoneColorTheme
        guard context.coordinator.source != source || context.coordinator.theme != theme,
              let view = context.coordinator.webView else { return }
        context.coordinator.source = source
        context.coordinator.theme = theme
        let drawing = zoom?.drawing == true
        let assets = context.coordinator.assets
        context.coordinator.loading?.cancel()
        context.coordinator.loading = Task { @MainActor in
            let shown = drawing ? await CardDrawing.withFaces(source, assets: assets) : source
            guard !Task.isCancelled else { return }
            view.loadHTMLString(PassiveCardMediaHTML.page(shown, zoom: zoom, theme: theme), baseURL: nil)
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.loading?.cancel()
        coordinator.webView?.stopLoading()
        coordinator.assets.cancel()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let assets: CardAssets
        weak var webView: FittingWebView?
        weak var scrollView: NSScrollView?
        var source: String?
        var theme: String?
        var zoom: CardMediaZoom?
        var close: (() -> Void)?
        var loading: Task<Void, Never>?

        init(session: ReadOnlySession) { assets = CardAssets(session: session) }

        @objc func doubleClicked(_ gesture: NSClickGestureRecognizer) {
            guard let scroll = scrollView, let zoom else { return }
            if scroll.magnification > scroll.minMagnification + 0.01 {
                CardMediaZoom.fit(scroll)
                return
            }
            let scale = zoom.doubleTapScale(room: scroll.bounds.size)
            let point = gesture.location(in: scroll)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                scroll.animator().setMagnification(scale, centeredAt: point)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.request.url?.absoluteString == "about:blank" && navigationAction.navigationType == .other ? .allow : .cancel)
        }
    }
}

private final class FittingWebView: WKWebView {
    private var laidOut: CGSize = .zero
    var onResize: (() -> Void)?
    override var isOpaque: Bool { false }
    override func layout() {
        super.layout()
        guard bounds.size != laidOut else { return }
        let first = laidOut == .zero
        laidOut = bounds.size
        if !first { onResize?() }
    }
}
#endif

/// AVFoundation's resource loader is a byte reader, not a URL fetcher. Nothing is written to disk.
@MainActor public final class MemoryCardRecording: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    private let bytes: Data
    public lazy var player: AVPlayer = {
        let asset = AVURLAsset(url: URL(string: "infinitary-recording://local/clip.mp4")!, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ])
        asset.resourceLoader.setDelegate(self, queue: .main)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.allowsExternalPlayback = false
        return player
    }()
    public init(bytes: Data) { self.bytes = bytes }
    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                               shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let information = request.contentInformationRequest {
            information.contentType = UTType.mpeg4Movie.identifier
            information.contentLength = Int64(bytes.count)
            information.isByteRangeAccessSupported = true
        }
        if let data = request.dataRequest {
            let start = data.currentOffset
            guard start >= 0, start <= bytes.count else { request.finishLoading(with: PhoneError.invalidReply); return true }
            let end = data.requestsAllDataToEndOfResource ? bytes.count : min(bytes.count, Int(start) + data.requestedLength)
            data.respond(with: bytes.subdata(in: Int(start)..<end))
        }
        request.finishLoading(); return true
    }
}

#if canImport(UIKit)
public struct CardRecordingPlayer: UIViewControllerRepresentable {
    public let recording: MemoryCardRecording
    public let play: Bool
    public init(recording: MemoryCardRecording, play: Bool) { self.recording = recording; self.play = play }
    public func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = recording.player
        controller.allowsPictureInPicturePlayback = false
        controller.view.accessibilityIdentifier = "card-recording"
        if play { recording.player.play() }
        return controller
    }
    public func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
    public static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause(); controller.player = nil
    }
}
#elseif canImport(AppKit)
public struct CardRecordingPlayer: NSViewRepresentable {
    public let recording: MemoryCardRecording
    public let play: Bool
    public init(recording: MemoryCardRecording, play: Bool) { self.recording = recording; self.play = play }
    public func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = recording.player
        view.allowsPictureInPicturePlayback = false
        view.controlsStyle = .inline
        view.setAccessibilityIdentifier("card-recording")
        if play { recording.player.play() }
        return view
    }
    public func updateNSView(_ view: AVPlayerView, context: Context) {}
    public static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause(); view.player = nil
    }
}
#endif

/// INF-3881: one of a card's parts, such as the map, live and filling the screen: the same body read-only, opened where the
/// part stood in the card. A drag moves it, a pinch zooms and a tap chooses, all the part's own; Done hands back where it
/// stands now, so the card's part follows.
public struct CardDiagramCover: View {
    public let host: CardWebHost
    @State private var cover: CardWebHost
    @Environment(\.dismiss) private var dismiss

    public init(host: CardWebHost, request: PhoneJSON, session: ReadOnlySession) {
        self.host = host
        _cover = State(initialValue: CardWebHost(card: host.card, session: session, fill: .array([]), part: .cover, covering: request, desktopMode: host.desktopMode))
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let failure = cover.failure { Text(failure).foregroundStyle(PhoneTheme.warning).padding() }
                else { CardWebView(host: cover) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PhoneTheme.background)
            .phoneTitle(PhoneMessages.phoneMediaTitleDiagram())
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(PhoneMessages.phoneCommonDone()) { close() } } }
        }
    }

    private func close() {
        if let place = cover.place { host.handBack(place) }
        dismiss()
    }
}
