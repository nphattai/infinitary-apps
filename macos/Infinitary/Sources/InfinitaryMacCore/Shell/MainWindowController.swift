import AppKit
import InfinitaryUI
import Observation
import SwiftUI

@MainActor
@Observable
public final class WindowScenePhaseState {
    public var phase: ScenePhase

    public init(phase: ScenePhase = .background) {
        self.phase = phase
    }
}

private struct WindowScenePhaseHost<Content: View>: View {
    let state: WindowScenePhaseState
    let content: Content

    var body: some View {
        content.environment(\.scenePhase, state.phase)
    }
}

/// Hosts the main macOS `NSWindow` with `NSVisualEffectView` (`.underWindowBackground`, `.active`, `.behindWindow`)
/// and a dynamic `--bg-0` tint wash (40% default, opaque when Reduce Transparency is enabled).
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let visualEffectView = NSVisualEffectView()
    private let tintView = NSView()
    private let appearance: PhoneAppearance
    public let scenePhaseState = WindowScenePhaseState(phase: .background)
    private var washOpacity: Double = DesignTokens.washDefault

    public var onWindowFocusChanged: (@MainActor (Bool) -> Void)?
    private nonisolated(unsafe) var transparencyObserver: NSObjectProtocol?
    private nonisolated(unsafe) var lifecycleObservers: [NSObjectProtocol] = []

    public init<Content: View>(
        appearance: PhoneAppearance,
        contentView: Content
    ) {
        self.appearance = appearance

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: DesignTokens.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.minSize = DesignTokens.minWindowSize
        window.center()

        super.init(window: window)
        window.delegate = self

        let rootContainer = NSView()
        rootContainer.autoresizingMask = [.width, .height]

        visualEffectView.material = .underWindowBackground
        visualEffectView.state = .active
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.autoresizingMask = [.width, .height]
        visualEffectView.frame = rootContainer.bounds
        rootContainer.addSubview(visualEffectView)

        tintView.wantsLayer = true
        tintView.autoresizingMask = [.width, .height]
        tintView.frame = rootContainer.bounds
        rootContainer.addSubview(tintView)

        let hosting = NSHostingView(
            rootView: WindowScenePhaseHost(state: scenePhaseState, content: contentView)
        )
        hosting.translatesAutoresizingMaskIntoConstraints = false
        rootContainer.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: rootContainer.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: rootContainer.bottomAnchor),
        ])

        window.contentView = rootContainer
        applyMaterialTint()
        observeAppearanceChanges()
        observeWindowLifecycle(window)
        updateScenePhase()

        transparencyObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyMaterialTint()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let transparencyObserver {
            let obs = transparencyObserver
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func observeWindowLifecycle(_ window: NSWindow) {
        let center = NotificationCenter.default
        for name in [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
        ] {
            lifecycleObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.updateScenePhase()
                    }
                }
            )
        }
        for name in [
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
        ] {
            lifecycleObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.updateScenePhase()
                    }
                }
            )
        }
    }

    public func updateScenePhase() {
        guard let window else {
            scenePhaseState.phase = .background
            return
        }
        let appHidden = NSApp?.isHidden ?? false
        let visibleForAnimation = window.isVisible
            && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
            && !appHidden
        scenePhaseState.phase = visibleForAnimation ? .active : .background
    }

    public var currentTintColor: CGColor? {
        tintView.layer?.backgroundColor
    }

    private func observeAppearanceChanges() {
        withObservationTracking {
            _ = appearance.look
            _ = appearance.ownThemes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyMaterialTint()
                self.observeAppearanceChanges()
            }
        }
    }

    public func setWashOpacity(_ opacity: Double) {
        washOpacity = min(1.0, max(0.0, opacity))
        applyMaterialTint()
    }

    public func applyMaterialTint() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let systemDark = DesignTokens.systemIsDark(appearance: window?.effectiveAppearance)
        let palette = DesignTokens.palette(for: appearance.look, systemIsDark: systemDark)
        let alpha = reduceTransparency ? 1.0 : washOpacity
        tintView.layer?.backgroundColor = palette.background.withAlphaComponent(alpha).cgColor
        visualEffectView.isHidden = reduceTransparency
        window?.appearance = appearance.look.themeStyle.nsAppearance
    }

    override public func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        updateScenePhase()
    }

    public func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        updateScenePhase()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        applyMaterialTint()
        updateScenePhase()
        onWindowFocusChanged?(true)
    }

    public func windowDidResignKey(_ notification: Notification) {
        onWindowFocusChanged?(false)
    }
}
