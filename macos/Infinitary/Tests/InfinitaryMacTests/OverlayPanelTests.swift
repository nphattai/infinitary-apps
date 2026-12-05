import AppKit
import Carbon
import SwiftUI
import Testing
@testable import InfinitaryMacCore

@Suite("F11 Overlay Panel")
struct OverlayPanelTests {
    @Test func overlayGeometryUsesHalfDisplayWidthClampedToMinimum608() {
        let fullWide = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visibleWide = CGRect(x: 0, y: 38, width: 1920, height: 1017)
        let frameWide = OverlayGeometry.computePanelFrame(
            visibleFrame: visibleWide,
            fullScreenFrame: fullWide,
            isRTL: false
        )
        #expect(frameWide.width == 960)
        #expect(frameWide.height == 1017)
        #expect(frameWide.minY == 38)
        #expect(frameWide.minX == 936)
        #expect(frameWide.maxX == CGFloat(1896))

        let fullNarrow = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let visibleNarrow = CGRect(x: 0, y: 24, width: 1024, height: 720)
        let frameNarrow = OverlayGeometry.computePanelFrame(
            visibleFrame: visibleNarrow,
            fullScreenFrame: fullNarrow,
            isRTL: false
        )
        #expect(frameNarrow.width == 608)
        #expect(frameNarrow.minX == 392)
        #expect(frameNarrow.maxX == CGFloat(1000))
    }

    @Test func overlayGeometrySupportsRTLLeadingInset() {
        let full = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let frame = OverlayGeometry.computePanelFrame(
            visibleFrame: visible,
            fullScreenFrame: full,
            isRTL: true
        )
        #expect(frame.minX == 24)
        #expect(frame.width == 720)
    }

    @Test func hotKeyValidatorRejectsReservedChordsAndAcceptsDefault() {
        #expect(OverlayHotKeyValidator.isValid(OverlayHotKeyValidator.defaultChord))

        let cmdQ = KeyChord(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.command], label: "⌘Q")
        let cmdC = KeyChord(keyCode: UInt16(kVK_ANSI_C), modifiers: [.command], label: "⌘C")
        let ctrlA = KeyChord(keyCode: UInt16(kVK_ANSI_A), modifiers: [.control], label: "⌃A")
        let esc = KeyChord(keyCode: UInt16(kVK_Escape), modifiers: [], label: "Esc")
        let cmdSpace = KeyChord(keyCode: UInt16(kVK_Space), modifiers: [.command], label: "⌘Space")

        #expect(!OverlayHotKeyValidator.isValid(cmdQ))
        #expect(!OverlayHotKeyValidator.isValid(cmdC))
        #expect(!OverlayHotKeyValidator.isValid(ctrlA))
        #expect(!OverlayHotKeyValidator.isValid(esc))
        #expect(!OverlayHotKeyValidator.isValid(cmdSpace))
    }

    @MainActor
    @Test func closeDetachesContentViewFiresOnDisappearAndClearsWindow() async {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited {
            _ = app.setActivationPolicy(.accessory)
        }
        let controller = OverlayPanelController()
        let probe = OverlayProbeState()

        controller.open(content: OverlayProbeView(state: probe))
        for _ in 0..<20 where !probe.appeared || probe.view?.window == nil {
            app.updateWindows()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.isOpen == true)
        #expect(probe.appeared == true)
        #expect(probe.view?.window != nil)

        controller.close()
        for _ in 0..<20 where !probe.disappeared || probe.view?.window != nil {
            app.updateWindows()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.isOpen == false)
        #expect(probe.disappeared == true)
        #expect(probe.view?.window == nil)
    }
}

@MainActor
private final class OverlayProbeState {
    var appeared = false
    var disappeared = false
    weak var view: NSView?
}

private struct OverlayProbeView: NSViewRepresentable {
    let state: OverlayProbeState

    func makeNSView(context: Context) -> NSView {
        let v = ProbeNSView()
        v.state = state
        state.view = v
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ProbeNSView: NSView {
        weak var state: OverlayProbeState?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                state?.appeared = true
            } else if state?.appeared == true {
                state?.disappeared = true
            }
        }
    }
}
