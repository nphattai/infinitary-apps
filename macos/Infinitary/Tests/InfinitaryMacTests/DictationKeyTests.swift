import AppKit
import Carbon
import Testing
@testable import InfinitaryMacCore

@Suite("F14 Dictation Key State Machine")
struct DictationKeyTests {
    @MainActor
    @Test func altRightStartsImmediatelyOnDownAndTogglesOrHolds() {
        let sm = DictationKeyStateMachine(targetKey: .altRight, holdDuration: .milliseconds(250))
        let t0 = ContinuousClock.now

        let down = sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option], now: t0)
        #expect(down == .startRecording)
        sm.isRecording = true

        // Quick release (<250ms) keeps toggle recording active
        let quickUp = sm.handleFlagsChanged(keyCode: 61, modifierFlags: [], now: t0 + .milliseconds(80))
        #expect(quickUp == .none)

        // Second press stops toggle recording
        let stopPress = sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option], now: t0 + .milliseconds(200))
        #expect(stopPress == .acceptRecording(held: false))
    }

    @MainActor
    @Test func altRightHoldOver250msAcceptsAsHeld() {
        let sm = DictationKeyStateMachine(targetKey: .altRight, holdDuration: .milliseconds(250))
        let t0 = ContinuousClock.now

        #expect(sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option], now: t0) == .startRecording)
        sm.isRecording = true

        let holdUp = sm.handleFlagsChanged(keyCode: 61, modifierFlags: [], now: t0 + .milliseconds(320))
        #expect(holdUp == .acceptRecording(held: true))
    }

    @MainActor
    @Test func metaRightWaits250msForHoldAndQuickTapToggles() async throws {
        let sm = DictationKeyStateMachine(targetKey: .metaRight, holdDuration: .milliseconds(60))
        var asyncActions: [DictationKeyAction] = []
        sm.onAction = { asyncActions.append($0) }

        let t0 = ContinuousClock.now
        // Down does not immediately start
        #expect(sm.handleFlagsChanged(keyCode: 54, modifierFlags: [.command], now: t0) == .none)
        // Quick release before 60ms toggles on immediately
        #expect(sm.handleFlagsChanged(keyCode: 54, modifierFlags: [], now: t0 + .milliseconds(15)) == .startRecording)

        // Now test hold past 60ms
        #expect(sm.handleFlagsChanged(keyCode: 54, modifierFlags: [.command], now: t0 + .milliseconds(100)) == .none)
        let deadline = ContinuousClock.now + .seconds(15)
        while asyncActions.isEmpty, ContinuousClock.now < deadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(asyncActions == [.startRecording])
    }

    @MainActor
    @Test func pointerClickAndEscapeAbandonActiveHoldRecording() {
        let sm = DictationKeyStateMachine(targetKey: .altRight, holdDuration: .milliseconds(250))
        #expect(sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option]) == .startRecording)
        sm.isRecording = true

        // Pointer click during hold abandons recording
        #expect(sm.handlePointerDown() == .abandonRecording)

        sm.isRecording = false
        #expect(sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option]) == .startRecording)
        sm.isRecording = true
        #expect(sm.handleKeyDown(keyCode: UInt16(kVK_Escape)) == .abandonRecording)

        sm.isRecording = false
        #expect(sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option]) == .startRecording)
        sm.isRecording = true
        sm.resetActivePress()
        #expect(sm.isRecording == false)
        #expect(sm.handleFlagsChanged(keyCode: 61, modifierFlags: []) == .none)
    }

    @MainActor
    @Test func localEventMonitorPassesMouseDownEventsWithoutKeyCodeException() throws {
        let sm = DictationKeyStateMachine(targetKey: .altRight, holdDuration: .milliseconds(250))
        var actions: [DictationKeyAction] = []
        sm.onAction = { actions.append($0) }
        let monitor = AppKitDictationKeyMonitor(stateMachine: sm)

        for mouseType in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let mouseEvent = try #require(NSEvent.mouseEvent(
                with: mouseType,
                location: NSPoint(x: 120, y: 120),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: mouseType == .leftMouseDown ? 1.0 : 0.0
            ))
            // Mouse clicks while idle must pass straight through without touching `event.keyCode`.
            #expect(monitor.handleMonitorEvent(mouseEvent) === mouseEvent)
        }
        #expect(actions.isEmpty)

        // Active hold recording + left mouse down cancels dictation and still forwards the click event.
        #expect(sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option]) == .startRecording)
        sm.isRecording = true
        let activeClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 80, y: 80),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1.0
        ))
        #expect(monitor.handleMonitorEvent(activeClick) === activeClick)
        #expect(actions == [.abandonRecording])

        // Escape during active hold recording consumes the keyDown event.
        actions.removeAll()
        sm.isRecording = false
        #expect(sm.handleFlagsChanged(keyCode: 61, modifierFlags: [.option]) == .startRecording)
        sm.isRecording = true
        let escapeEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: UInt16(kVK_Escape)
        ))
        #expect(monitor.handleMonitorEvent(escapeEvent) == nil)
        #expect(actions == [.abandonRecording])
    }
}
