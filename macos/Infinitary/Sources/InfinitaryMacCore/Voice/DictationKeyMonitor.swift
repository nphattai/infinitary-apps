import AppKit
import Carbon
import Foundation

public enum DictationKey: String, CaseIterable, Sendable, Equatable {
    case altRight = "AltRight"
    case metaRight = "MetaRight"
    case controlRight = "ControlRight"

    public var keyCode: UInt16 {
        switch self {
        case .altRight: 61      // kVK_RightOption
        case .metaRight: 54     // kVK_RightCommand
        case .controlRight: 62  // kVK_RightControl
        }
    }

    public var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .altRight: .option
        case .metaRight: .command
        case .controlRight: .control
        }
    }

    public var holdsShortcuts: Bool {
        self != .altRight
    }

    public var displayLabel: String {
        switch self {
        case .altRight: "right ⌥"     // i18n-exempt: keycap symbol
        case .metaRight: "right ⌘"    // i18n-exempt: keycap symbol
        case .controlRight: "right ⌃" // i18n-exempt: keycap symbol
        }
    }

    public static func from(keyCode: UInt16) -> DictationKey? {
        allCases.first { $0.keyCode == keyCode }
    }
}

public enum DictationKeyAction: Equatable, Sendable {
    case none
    case startRecording
    case acceptRecording(held: Bool)
    case abandonRecording
}

/// Pure, testable lone-right-modifier state machine (`HOLD_MS = 250`, matching `dictationKey.ts`).
@MainActor
public final class DictationKeyStateMachine {
    public static let holdThreshold: Duration = .milliseconds(250)

    private struct PressState {
        let key: DictationKey
        let pressedAt: ContinuousClock.Instant
        let stoppingToggle: Bool
        var holdTriggered: Bool
        var timerTask: Task<Void, Never>?
    }

    public var targetKey: DictationKey = .altRight
    public var enabled = true
    public var pickingKey = false
    public var mainInputHeld = false
    public var isRecording = false

    public var onAction: ((DictationKeyAction) -> Void)?

    private var press: PressState?
    private let clock: ContinuousClock
    private let holdDuration: Duration

    public init(
        targetKey: DictationKey = .altRight,
        holdDuration: Duration = DictationKeyStateMachine.holdThreshold,
        clock: ContinuousClock = ContinuousClock()
    ) {
        self.targetKey = targetKey
        self.holdDuration = holdDuration
        self.clock = clock
    }

    public func handleFlagsChanged(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        now: ContinuousClock.Instant? = nil
    ) -> DictationKeyAction {
        guard enabled, !pickingKey, !mainInputHeld else { return .none }
        guard keyCode == targetKey.keyCode else {
            // Another modifier pressed while tracking target key cancels pre-hold or abandons active hold
            if press != nil {
                return cancelByOtherInput()
            }
            return .none
        }

        let relevant = modifierFlags.intersection([.command, .option, .control, .shift])
        let isDown = relevant.contains(targetKey.modifierFlag)
        let otherModifiers = relevant.subtracting([targetKey.modifierFlag])

        if isDown {
            if !otherModifiers.isEmpty {
                return press != nil ? cancelByOtherInput() : .none
            }
            guard press == nil else { return .none }
            let timestamp = now ?? clock.now
            let stopping = isRecording
            if stopping {
                press = PressState(key: targetKey, pressedAt: timestamp, stoppingToggle: true, holdTriggered: false, timerTask: nil)
                return .acceptRecording(held: false)
            }
            if !targetKey.holdsShortcuts {
                press = PressState(key: targetKey, pressedAt: timestamp, stoppingToggle: false, holdTriggered: true, timerTask: nil)
                return .startRecording
            }

            let delay = holdDuration
            var state = PressState(key: targetKey, pressedAt: timestamp, stoppingToggle: false, holdTriggered: false, timerTask: nil)
            state.timerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, var current = self.press, !current.stoppingToggle, !current.holdTriggered else {
                    return
                }
                current.holdTriggered = true
                current.timerTask = nil
                self.press = current
                self.onAction?(.startRecording)
            }
            press = state
            return .none
        } else {
            guard let existing = press else { return .none }
            existing.timerTask?.cancel()
            press = nil
            if existing.stoppingToggle {
                return .none
            }
            if existing.key.holdsShortcuts && !existing.holdTriggered {
                // Released under 250ms: tap-to-toggle
                return .startRecording
            }
            let elapsed = (now ?? clock.now) - existing.pressedAt
            if !existing.key.holdsShortcuts && elapsed < holdDuration {
                // AltRight starts immediately on key down; quick release stays in toggle-recording mode
                return .none
            }
            return .acceptRecording(held: true)
        }
    }

    public func handleKeyDown(keyCode: UInt16) -> DictationKeyAction {
        if keyCode == UInt16(kVK_Escape), (isRecording || press != nil) {
            press?.timerTask?.cancel()
            press = nil
            return isRecording ? .abandonRecording : .none
        }
        guard press != nil else { return .none }
        return cancelByOtherInput()
    }

    public func handlePointerDown() -> DictationKeyAction {
        guard press != nil else { return .none }
        return cancelByOtherInput()
    }

    public func handleResignActive() -> DictationKeyAction {
        guard press != nil else { return .none }
        return cancelByOtherInput()
    }

    public func resetActivePress() {
        press?.timerTask?.cancel()
        press = nil
        isRecording = false
    }

    private func cancelByOtherInput() -> DictationKeyAction {
        guard let existing = press else { return .none }
        existing.timerTask?.cancel()
        press = nil
        if existing.holdTriggered && !existing.stoppingToggle && isRecording {
            return .abandonRecording
        }
        return .none
    }
}

/// AppKit local event monitor (`NSEvent.addLocalMonitorForEvents`) requiring zero Input Monitoring permissions.
@MainActor
public final class AppKitDictationKeyMonitor {
    public let stateMachine: DictationKeyStateMachine
    private nonisolated(unsafe) var eventMonitor: Any?
    private nonisolated(unsafe) var resignActiveObserver: NSObjectProtocol?
    private nonisolated(unsafe) var resignKeyObserver: NSObjectProtocol?

    public init(stateMachine: DictationKeyStateMachine) {
        self.stateMachine = stateMachine
    }

    public func start() {
        guard eventMonitor == nil else { return }
        let machine = stateMachine
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
            let consume = MainActor.assumeIsolated {
                Self.handleMonitorEvent(event, stateMachine: machine) == nil
            }
            return consume ? nil : event
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let action = self.stateMachine.handleResignActive()
                if action != .none { self.stateMachine.onAction?(action) }
            }
        }

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let action = self.stateMachine.handleResignActive()
                if action != .none { self.stateMachine.onAction?(action) }
            }
        }
    }

    /// Routes an `NSEvent` through the dictation state machine without reading `.keyCode` on non-key events
    /// (reading `-[NSEvent keyCode]` on mouse events throws `NSInternalInconsistencyException` in AppKit).
    @discardableResult
    public func handleMonitorEvent(_ event: NSEvent) -> NSEvent? {
        Self.handleMonitorEvent(event, stateMachine: stateMachine)
    }

    @discardableResult
    public static func handleMonitorEvent(_ event: NSEvent, stateMachine: DictationKeyStateMachine) -> NSEvent? {
        switch event.type {
        case .flagsChanged:
            let action = stateMachine.handleFlagsChanged(
                keyCode: event.keyCode,
                modifierFlags: event.modifierFlags
            )
            if action != .none { stateMachine.onAction?(action) }
        case .keyDown:
            let keyCode = event.keyCode
            let action = stateMachine.handleKeyDown(keyCode: keyCode)
            if action != .none {
                stateMachine.onAction?(action)
                if action == .abandonRecording && keyCode == UInt16(kVK_Escape) {
                    return nil
                }
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let action = stateMachine.handlePointerDown()
            if action != .none { stateMachine.onAction?(action) }
        default:
            break
        }
        return event
    }

    public func stop() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
    }

    deinit {
        if let eventMonitor {
            let m = eventMonitor
            DispatchQueue.main.async { NSEvent.removeMonitor(m) }
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
        }
    }
}
