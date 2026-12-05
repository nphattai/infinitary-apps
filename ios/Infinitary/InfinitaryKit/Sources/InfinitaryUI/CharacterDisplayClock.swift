import Observation
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// INF-1066: display-synchronized elapsed time. Only the scene observes this clock, not the shell.
/// A stopped clock consumes no callbacks and excludes time spent behind cards or in the background.
@MainActor @Observable public final class CharacterDisplayClock {
    public private(set) var now = 0.0
    public private(set) var running = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: Double?
    @ObservationIgnored private let target = DisplayTarget()

    public init() {}

    #if canImport(UIKit)
    /// INF-1208's direction A: the scene of the window the character is in. iPhone Duo has two displays, and the main
    /// screen is the outer one even while the inner one is lit, so the clock ticks with its window's own display.
    @ObservationIgnored private weak var scene: UIWindowScene?
    @ObservationIgnored private weak var tickingScreen: UIScreen?

    /// Ticks with the display of the character's window from now on, and moves a running clock there at once, as when a
    /// Duo folds and its window moves to the other display.
    public func show(in scene: UIWindowScene) {
        self.scene = scene
        guard running, scene.screen !== tickingScreen else { return }
        setRunning(false); setRunning(true)
    }

    public func setRunning(_ running: Bool) {
        guard running != self.running else { return }
        self.running = running
        if !running { link?.invalidate(); link = nil; last = nil; tickingScreen = nil; return }
        target.owner = self
        let link = displayLink()
        tickingScreen = scene?.screen
        // The captain selected the permitted display rate, up to 120. iOS retains power/thermal control, and clamps the
        // range to what the display can do while the window's display is not yet known.
        let maximum = Float(min(120, scene?.screen.maximumFramesPerSecond ?? 120))
        // Core Animation requires a positive minimum for a nondefault range; zero raises an exception.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: maximum, preferred: maximum)
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    private func displayLink() -> CADisplayLink {
        let selector = #selector(DisplayTarget.tick(_:))
        if #available(iOS 27, *), let scene, let link = scene.displayLink(target: target, selector: selector) { return link }
        if let link = scene?.screen.displayLink(withTarget: target, selector: selector) { return link }
        return CADisplayLink(target: target, selector: selector)
    }
    #elseif canImport(AppKit)
    @ObservationIgnored private weak var hostView: NSView?
    @ObservationIgnored private weak var tickingScreen: NSScreen?

    public func show(in view: NSView) {
        hostView = view
        let screen = view.window?.screen
        guard running, screen !== tickingScreen else { return }
        setRunning(false); setRunning(true)
    }

    public func setRunning(_ running: Bool) {
        guard running != self.running else { return }
        self.running = running
        if !running { link?.invalidate(); link = nil; last = nil; tickingScreen = nil; return }
        target.owner = self
        guard let link = displayLink() else { return }
        let screen = hostView?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        tickingScreen = screen
        let maximum = Float(min(120, screen?.maximumFramesPerSecond ?? 120))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: maximum, preferred: maximum)
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    private func displayLink() -> CADisplayLink? {
        let selector = #selector(DisplayTarget.tick(_:))
        if let hostView { return hostView.displayLink(target: target, selector: selector) }
        if let screen = NSScreen.main ?? NSScreen.screens.first { return screen.displayLink(target: target, selector: selector) }
        return nil
    }
    #endif

    public func advance(timestamp: Double) {
        if let last { now += max(0, timestamp - last) }
        last = timestamp
    }

    @MainActor private final class DisplayTarget: NSObject {
        weak var owner: CharacterDisplayClock?
        @objc func tick(_ link: CADisplayLink) { owner?.advance(timestamp: link.timestamp) }
    }
}

#if canImport(UIKit)
/// INF-1208's direction A: reports the window scene a view is in each time it lands in a window or that window changes
/// size, as a Duo's does when it folds or opens and its window moves to the other display.
public struct PhoneWindowSceneReader: UIViewRepresentable {
    public let found: (UIWindowScene) -> Void
    public init(found: @escaping (UIWindowScene) -> Void) { self.found = found }
    public func makeUIView(context: Context) -> Reader { Reader(found: found) }
    public func updateUIView(_ reader: Reader, context: Context) { reader.found = found }

    public final class Reader: UIView {
        public var found: (UIWindowScene) -> Void
        public init(found: @escaping (UIWindowScene) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }
        public override func didMoveToWindow() { super.didMoveToWindow(); report() }
        public override func layoutSubviews() { super.layoutSubviews(); report() }
        private func report() { if let scene = window?.windowScene { found(scene) } }
    }
}
#elseif canImport(AppKit)
public struct PhoneWindowSceneReader: NSViewRepresentable {
    public let found: (NSView) -> Void
    public init(found: @escaping (NSView) -> Void) { self.found = found }
    public func makeNSView(context: Context) -> Reader { Reader(found: found) }
    public func updateNSView(_ reader: Reader, context: Context) { reader.found = found }

    public final class Reader: NSView {
        public var found: (NSView) -> Void
        nonisolated(unsafe) private var observer: NSObjectProtocol?

        public init(found: @escaping (NSView) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
        public override func hitTest(_ point: NSPoint) -> NSView? { nil }
        public override func isAccessibilityElement() -> Bool { false }
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watchWindow()
            report()
        }
        public override func layout() { super.layout(); report() }

        private func watchWindow() {
            if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
        }

        private func report() { if window != nil { found(self) } }
    }
}
#endif
