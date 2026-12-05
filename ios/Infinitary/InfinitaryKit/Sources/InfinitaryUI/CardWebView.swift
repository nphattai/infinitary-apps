import InfinitaryKit
import SwiftUI
@preconcurrency import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The card body's own layout is when its drawn height becomes the geometry taps and accessibility use.
public final class CardBodyView: WKWebView {
    public var onLayout: (() -> Void)?
    /// A number key 1 to 9, Return or Shift-Return that reached this view, for a question's keys (docs/ios.md).
    public var onQuestionKey: ((String, Bool) -> Void)?
    /// INF-3296's phone piece: selected words in a card that takes notes offer Annotate beside Copy in their menu.
    public var annotates = false
    public var onAnnotateSelection: (() -> Void)?
    public var onWindow: (() -> Void)?
    /// Whether a field in the body holds the keyboard, which on a phone on its side asks the message box to step aside
    /// for it, as a card's reply does (INF-2568).
    public var onTyping: ((Bool) -> Void)?
    /// INF-3468: the body's focused text box, in the view's points, as its frame last reported it; nil while none has
    /// the focus.
    public var focusedBox: CGRect? {
        didSet {
            #if canImport(UIKit)
            if focusedBox != oldValue && typing { queueReveal() }
            #endif
        }
    }
    /// INF-3110: where the body's own sideways controls sit, in the view's points, as its frame last reported them.
    public var claimed: [CGRect] = []
    public func claims(_ point: CGPoint) -> Bool { claimed.contains { $0.contains(point) } }

    #if canImport(UIKit)
    public override func layoutSubviews() { super.layoutSubviews(); onLayout?() }

    public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            guard let key = press.key else { continue }
            let flags = key.modifierFlags.subtracting([.alphaShift, .numericPad])
            if key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter, flags.isSubset(of: .shift) {
                onQuestionKey?("Enter", flags.contains(.shift))
            } else if flags.isEmpty, key.charactersIgnoringModifiers.count == 1, let digit = key.charactersIgnoringModifiers.first,
                      ("1"..."9").contains(digit) {
                onQuestionKey?(String(digit), false)
            }
        }
        super.pressesBegan(presses, with: event)
    }

    public override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard annotates, let onAnnotateSelection else { return }
        let annotate = UIAction(title: PhoneMessages.cardNoteAnnotate(), image: UIImage(systemName: "text.bubble")) { _ in onAnnotateSelection() }
        builder.insertSibling(UIMenu(options: .displayInline, children: [annotate]), afterMenu: .standardEdit)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        watchTyping(window != nil)
        onWindow?()
    }

    /// INF-3427: WebKit reveals a focused field by moving the page inside the web view's own scroll view, which never
    /// scrolls (INF-944). Keeping the page at top lets the card's native scroller bring the caret into view instead.
    private var offsetWatch: NSKeyValueObservation?
    private var contentWatch: NSKeyValueObservation?
    private weak var watchedScroller: UIScrollView?
    private var keyboardWatch: [NSObjectProtocol] = []
    private var revealQueued = false
    private func watchTyping(_ on: Bool) {
        keyboardWatch.forEach(NotificationCenter.default.removeObserver)
        keyboardWatch = []
        guard on else { readTyping(hides: true); keyboardFrame = nil; return }
        if offsetWatch == nil {
            offsetWatch = scrollView.observe(\.contentOffset) { [weak self] scroll, _ in
                MainActor.assumeIsolated {
                    guard scroll.contentOffset != .zero else { return }
                    scroll.contentOffset = .zero
                    self?.queueReveal()
                }
            }
        }
        for name in [UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidChangeFrameNotification] {
            keyboardWatch.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                MainActor.assumeIsolated { self?.keyboardFrame = end; self?.queueReveal() }
            })
        }
        for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillChangeFrameNotification,
                     UIResponder.keyboardWillHideNotification] {
            let hides = name == UIResponder.keyboardWillHideNotification
            keyboardWatch.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readTyping(hides: hides) }
            })
        }
    }

    private var typing = false
    private func readTyping(hides: Bool) {
        if hides { keyboardFrame = nil }
        let now = !hides && window != nil && phoneFirstResponder() != nil
        guard now != typing else { return }
        typing = now
        onTyping?(now)
    }

    public func queueReveal() {
        guard !revealQueued else { return }
        revealQueued = true
        DispatchQueue.main.async { [weak self] in self?.revealQueued = false; self?.revealTyping() }
    }

    private var keyboardFrame: CGRect?

    private func revealTyping() {
        guard let window, let typing = phoneFirstResponder() as? UITextInput,
              let range = typing.selectedTextRange, let scroller = enclosingScroller() else { return }
        let caret = typing.caretRect(for: range.end)
        guard !caret.isNull, !caret.isInfinite, caret.height > 0 else { return }
        let line = (typing.textInputView ?? self).convert(caret, to: window)
        let frame = scroller.convert(scroller.bounds, to: window)
        let inset = scroller.adjustedContentInset
        var top = frame.minY + inset.top, foot = frame.maxY - inset.bottom
        if let keyboardFrame {
            let keys = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
            if keys.minY < window.bounds.maxY - 1 { foot = min(foot, keys.minY) }
        }
        top = max(top, window.bounds.minY)
        var move: CGFloat = 0
        let box = focusedBox.map { convert($0, to: window) }
        if let box, box.minY - 1 <= line.midY, line.midY <= box.maxY + 1, box.height + PhoneTyping.margin <= foot - top {
            if box.maxY + PhoneTyping.margin > foot { move = box.maxY + PhoneTyping.margin - foot }
            if box.minY - move < top { move = box.minY - top }
        } else {
            let margin = min(PhoneTheme.space4, max(0, (foot - top - line.height) / 2))
            if line.maxY + margin > foot { move = line.maxY + margin - foot }
            if line.minY - margin - move < top { move = line.minY - margin - top }
        }
        if watchedScroller !== scroller {
            watchedScroller = scroller
            contentWatch = scroller.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
                MainActor.assumeIsolated {
                    guard let self, self.typing, change.oldValue != change.newValue else { return }
                    self.queueReveal()
                }
            }
        }
        guard abs(move) > 0.5 else { return }
        let lowest = max(-inset.top, scroller.contentSize.height + inset.bottom - scroller.bounds.height)
        let y = min(max(scroller.contentOffset.y + move, -inset.top), lowest)
        scroller.setContentOffset(CGPoint(x: scroller.contentOffset.x, y: y), animated: true)
    }

    public func reveal(_ place: CGRect, animated: Bool) {
        guard let window, let scroller = enclosingScroller() else { return }
        let box = convert(place, to: window)
        let frame = scroller.convert(scroller.bounds, to: window)
        let inset = scroller.adjustedContentInset
        let top = max(frame.minY + inset.top, window.bounds.minY)
        var foot = frame.maxY - inset.bottom
        if let keyboardFrame {
            let keys = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
            if keys.minY < window.bounds.maxY - 1 { foot = min(foot, keys.minY) }
        }
        guard foot > top else { return }
        let move = box.height <= foot - top ? box.midY - (top + foot) / 2 : box.minY - top
        let lowest = max(-inset.top, scroller.contentSize.height + inset.bottom - scroller.bounds.height)
        let y = min(max(scroller.contentOffset.y + move, -inset.top), lowest)
        guard abs(y - scroller.contentOffset.y) > 0.5 else { return }
        scroller.setContentOffset(CGPoint(x: scroller.contentOffset.x, y: y), animated: animated)
    }

    private func enclosingScroller() -> UIScrollView? {
        var parent = superview
        while let view = parent { if let scroller = view as? UIScrollView { return scroller }; parent = view.superview }
        return nil
    }
    #elseif canImport(AppKit)
    public var interactionEnabled = true
    public var isCover = false
    public override var isOpaque: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        interactionEnabled ? super.hitTest(point) : nil
    }

    public override func layout() {
        super.layout()
        onLayout?()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?()
    }

    public override func keyDown(with event: NSEvent) {
        // AppKit WKWebView forwards keyDown directly to WebContent as DOM keydown events, so text fields/textareas
        // receive digits 1-9 and Return/Enter naturally and frameQuestionScript handles question keys once without
        // double-firing or swallowing input.
        super.keyDown(with: event)
    }

    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard annotates, onAnnotateSelection != nil else { return }
        let item = NSMenuItem(title: PhoneMessages.cardNoteAnnotate(),
                              action: #selector(annotateSelectionMenu(_:)),
                              keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        menu.insertItem(NSMenuItem.separator(), at: 0)
        menu.insertItem(item, at: 0)
    }

    @objc private func annotateSelectionMenu(_ sender: Any?) {
        onAnnotateSelection?()
    }

    public override func scrollWheel(with event: NSEvent) {
        if !isCover, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            if let scroll = enclosingScrollView {
                scroll.scrollWheel(with: event)
                return
            }
            if let next = nextResponder {
                next.scrollWheel(with: event)
                return
            }
        }
        super.scrollWheel(with: event)
    }

    public func reveal(_ place: CGRect, animated: Bool) {
        guard let scroll = enclosingScrollView, let doc = scroll.documentView else { return }
        let target = convert(place, to: doc)
        let visible = scroll.contentView.bounds
        let docBounds = doc.bounds
        guard visible.height > 0 else { return }
        let rawY = target.height <= visible.height ? target.midY - visible.height / 2 : target.minY
        let maxY = max(docBounds.minY, docBounds.maxY - visible.height)
        let clampedY = min(max(rawY, docBounds.minY), maxY)
        let destination = NSPoint(x: visible.origin.x, y: clampedY)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                scroll.contentView.animator().setBoundsOrigin(destination)
            }
        } else {
            scroll.contentView.scroll(to: destination)
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    #endif
}

#if canImport(UIKit)
/// INF-3460: the place a body's view shows. A kept body moves its one view from the edge it loaded behind into the card
/// that shows it, so the view sits in a slot of its own, which a slot going away lets go only while it still holds it.
public final class CardWebSlot: UIView {
    public let host: CardWebHost
    public init(host: CardWebHost, view: WKWebView) {
        self.host = host
        super.init(frame: .zero)
        view.frame = bounds; view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    /// A body that drew before its view reached this place at its drawn height has no layout of its own left to reveal it.
    public override func layoutSubviews() { super.layoutSubviews(); host.revealIfShown() }
}

public struct CardWebView: UIViewRepresentable {
    public let host: CardWebHost
    @Environment(\.colorScheme) private var scheme
    @Environment(\.phoneColorTheme) private var colorTheme
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(host: CardWebHost) { self.host = host }

    public func makeUIView(context: Context) -> CardWebSlot {
        host.updateTextScale(PhoneTextSize.scale(for: typeSize))
        return CardWebSlot(host: host, view: host.makeView(theme: scheme == .dark ? "dark" : "light",
                                                           colorTheme: PhoneDrawnTheme.shown(colorTheme, dark: scheme == .dark)))
    }
    public func updateUIView(_ slot: CardWebSlot, context: Context) {
        host.updateTheme(scheme == .dark ? "dark" : "light", colorTheme: PhoneDrawnTheme.shown(colorTheme, dark: scheme == .dark))
        host.updateTextScale(PhoneTextSize.scale(for: typeSize))
        host.revealIfShown()
    }
    public static func dismantleUIView(_ slot: CardWebSlot, coordinator: ()) {
        for view in slot.subviews { view.removeFromSuperview() }
        if !slot.host.kept { slot.host.close() }
    }
}
#elseif canImport(AppKit)
public final class CardWebSlot: NSView {
    public let host: CardWebHost
    public override var isFlipped: Bool { true }
    public init(host: CardWebHost, view: WKWebView) {
        self.host = host
        super.init(frame: .zero)
        view.frame = bounds; view.autoresizingMask = [.width, .height]
        addSubview(view)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    public override func layout() { super.layout(); host.revealIfShown() }
}

public struct CardWebView: NSViewRepresentable {
    public let host: CardWebHost
    @Environment(\.colorScheme) private var scheme
    @Environment(\.phoneColorTheme) private var colorTheme
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(host: CardWebHost) { self.host = host }

    public func makeNSView(context: Context) -> CardWebSlot {
        host.updateTextScale(PhoneTextSize.scale(for: typeSize))
        return CardWebSlot(host: host, view: host.makeView(theme: scheme == .dark ? "dark" : "light",
                                                           colorTheme: PhoneDrawnTheme.shown(colorTheme, dark: scheme == .dark)))
    }
    public func updateNSView(_ slot: CardWebSlot, context: Context) {
        host.updateTheme(scheme == .dark ? "dark" : "light", colorTheme: PhoneDrawnTheme.shown(colorTheme, dark: scheme == .dark))
        host.updateTextScale(PhoneTextSize.scale(for: typeSize))
        host.revealIfShown()
    }
    public static func dismantleNSView(_ slot: CardWebSlot, coordinator: ()) {
        for view in slot.subviews { view.removeFromSuperview() }
        if !slot.host.kept { slot.host.close() }
    }
}
#endif
