import Foundation
import Testing
@testable import InfinitaryKit
import InfinitaryUI
#if canImport(AppKit)
import AppKit
#endif

@MainActor
struct CharacterDisplayClockTests {
    @Test func initialStateAndPausedIntervals() {
        let clock = CharacterDisplayClock()
        #expect(clock.now == 0)
        #expect(!clock.running)

        clock.setRunning(true)
        #expect(clock.running)

        clock.advance(timestamp: 10.0)
        clock.advance(timestamp: 10.5)
        #expect(abs(clock.now - 0.5) < 1e-6)

        // Paused interval is excluded
        clock.setRunning(false)
        #expect(!clock.running)

        clock.setRunning(true)
        #expect(clock.running)
        clock.advance(timestamp: 25.0)
        clock.advance(timestamp: 25.25)
        #expect(abs(clock.now - 0.75) < 1e-6)

        clock.setRunning(false)
        #expect(!clock.running)
    }

    @Test func sceneRateClampsScreenAndLowPower() {
        #expect(PhoneSceneRate.rate(lowPower: false, screen: 60) == 60)
        #expect(PhoneSceneRate.rate(lowPower: false, screen: 120) == 120)
        #expect(PhoneSceneRate.rate(lowPower: false, screen: 240) == 120)

        for screen in [60, 120, 240] {
            #expect(PhoneSceneRate.rate(lowPower: true, screen: screen) == 30)
            let range = PhoneSceneRate.range(lowPower: true, screen: screen)
            #expect(range.minimum > 0)
            #expect(range.maximum == 30)
            #expect(range.preferred == 30)
        }

        let highRange = PhoneSceneRate.range(lowPower: false, screen: 120)
        #expect(highRange.minimum > 0)
        #expect(highRange.maximum == 120)
        #expect(highRange.preferred == 120)
    }

    #if canImport(AppKit)
    @Test func windowSceneReaderAndClockAttachToOffscreenNSWindow() {
        _ = NSApplication.shared
        let clock = CharacterDisplayClock()
        var reported: NSView?
        let reader = PhoneWindowSceneReader.Reader(found: { reported = $0 })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(reader)
        #expect(reported === reader)

        clock.show(in: reader)
        clock.setRunning(true)
        #expect(clock.running)

        reader.removeFromSuperview()
        clock.setRunning(false)
        #expect(!clock.running)
        window.close()
    }
    #endif
}
