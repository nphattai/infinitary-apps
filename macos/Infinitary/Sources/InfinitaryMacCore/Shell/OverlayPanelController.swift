import AppKit
import Carbon
import InfinitaryUI
import SwiftUI

/// Pure overlay frame geometry (`docs/card-overlay.md`):
/// half display width clamped to `[608, screenWidth]`, full work-area height, `24pt` trailing inset.
public enum OverlayGeometry {
    public static func computePanelFrame(
        visibleFrame: CGRect,
        fullScreenFrame: CGRect,
        isRTL: Bool = false
    ) -> CGRect {
        let halfWidth = floor(fullScreenFrame.width * 0.5)
        let width = min(visibleFrame.width, max(DesignTokens.overlayMinWidth, halfWidth))
        let inset = DesignTokens.overlayTrailingInset
        let x: CGFloat = if isRTL {
            visibleFrame.minX + inset
        } else {
            max(visibleFrame.minX, visibleFrame.maxX - width - inset)
        }
        return CGRect(x: x, y: visibleFrame.minY, width: width, height: visibleFrame.height)
    }
}

/// Rejects reserved macOS / global hotkey chords (`docs/card-overlay.md`).
public enum OverlayHotKeyValidator {
    public static let defaultChord = KeyChord(
        keyCode: UInt16(kVK_ANSI_O),
        modifiers: [.control, .shift],
        label: "⌃⇧O"
    )

    private static let reservedKeyCodesWithoutShiftOrAlt: Set<UInt16> = [
        UInt16(kVK_ANSI_Q),
        UInt16(kVK_ANSI_W),
        UInt16(kVK_ANSI_C),
        UInt16(kVK_ANSI_V),
        UInt16(kVK_ANSI_X),
        UInt16(kVK_ANSI_A),
        UInt16(kVK_ANSI_H),
        UInt16(kVK_ANSI_M),
        UInt16(kVK_Tab),
    ]

    private static let alwaysDisallowedKeys: Set<UInt16> = [
        UInt16(kVK_Escape),
        UInt16(kVK_Tab),
        UInt16(kVK_Return),
        UInt16(kVK_ANSI_KeypadEnter),
        UInt16(kVK_Space),
        UInt16(kVK_Delete),
        UInt16(kVK_ForwardDelete),
    ]

    public static func isValid(_ chord: KeyChord) -> Bool {
        let mods = chord.modifiers.intersection([.command, .option, .control, .shift])
        let hasPrimaryModifier = !mods.intersection([.command, .option, .control]).isEmpty
        if !hasPrimaryModifier { return false }
        if alwaysDisallowedKeys.contains(chord.keyCode) && mods == [.command] { return false }
        if mods == [.command] && reservedKeyCodesWithoutShiftOrAlt.contains(chord.keyCode) {
            return false
        }
        if mods == [.control] && chord.keyCode == UInt16(kVK_ANSI_A) {
            return false
        }
        return true
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        return carbon
    }
}

/// Carbon global hotkey registrar (`RegisterEventHotKey`, default `⌃⇧O`).
@MainActor
public final class OverlayHotKeyRegistrar {
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var handlerRef: EventHandlerRef?
    private var onTrigger: (@MainActor () -> Void)?

    public init() {}

    @discardableResult
    public func register(chord: KeyChord = OverlayHotKeyValidator.defaultChord, onTrigger: @escaping @MainActor () -> Void) -> Bool {
        unregister()
        guard OverlayHotKeyValidator.isValid(chord) else { return false }
        self.onTrigger = onTrigger

        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let registrar = Unmanaged<OverlayHotKeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
                MainActor.assumeIsolated {
                    registrar.onTrigger?()
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &handlerRef
        )
        guard installStatus == noErr else { return false }

        let hotKeyID = EventHotKeyID(signature: OSType(0x494E464F), id: 1) // 'INFO'
        let regStatus = RegisterEventHotKey(
            UInt32(chord.keyCode),
            OverlayHotKeyValidator.carbonModifiers(from: chord.modifiers),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if regStatus != noErr {
            unregister()
            return false
        }
        return true
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        onTrigger = nil
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }
}

/// Floating non-activating `NSPanel` Card Overlay (`docs/card-overlay.md`).
@MainActor @Observable
public final class OverlayPanelController {
    public private(set) var isOpen = false
    private var panel: NSPanel?
    private var previousFrontApp: NSRunningApplication?
    private var panelWasActivated = false
    private let hotKeyRegistrar = OverlayHotKeyRegistrar()
    @ObservationIgnored private nonisolated(unsafe) var activationObserver: NSObjectProtocol?

    public init() {}

    public func configureHotKey(chord: KeyChord = OverlayHotKeyValidator.defaultChord, onToggle: @escaping @MainActor () -> Void) {
        hotKeyRegistrar.register(chord: chord, onTrigger: onToggle)
    }

    public func toggle<Content: View>(content: () -> Content) {
        if isOpen {
            close()
        } else {
            open(content: content())
        }
    }

    public func open<Content: View>(content: Content) {
        let currentFront = NSWorkspace.shared.frontmostApplication
        if currentFront?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontApp = currentFront
        }
        panelWasActivated = false

        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let fullFrame = screen?.frame ?? visibleFrame
        let isRTL = NSApp.userInterfaceLayoutDirection == .rightToLeft
        let frame = OverlayGeometry.computePanelFrame(visibleFrame: visibleFrame, fullScreenFrame: fullFrame, isRTL: isRTL)

        let targetPanel: NSPanel
        if let existing = panel {
            targetPanel = existing
        } else {
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.hidesOnDeactivate = false
            panel = p
            targetPanel = p
        }

        targetPanel.setFrame(frame, display: true)
        targetPanel.contentView = NSHostingView(rootView: content.environment(\.scenePhase, .active))
        targetPanel.orderFrontRegardless()
        isOpen = true

        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: targetPanel,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.panelWasActivated = true
                }
            }
        }
    }

    public func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        isOpen = false
        if panelWasActivated, let app = previousFrontApp, !app.isTerminated {
            app.activate()
        }
        previousFrontApp = nil
        panelWasActivated = false
    }

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }
}
