import Foundation
import QuartzCore
import SwiftUI
import Testing
@testable import InfinitaryKit
@testable import InfinitaryUI
#if canImport(AppKit)
import AppKit
#endif

@MainActor
struct PhoneSceneTouchesAndAccessibilityTests {
    private static func makeBoard() throws -> PhoneBoard {
        let json: [String: Any] = [
            "seq": 1,
            "tasks": [
                [
                    "id": "t-1",
                    "key": "INF-1",
                    "projectId": "p",
                    "kind": "work",
                    "title": "First mate orbit",
                    "status": "active",
                    "createdAt": 1.0,
                    "blockedBy": [String](),
                    "activity": "running",
                ],
                [
                    "id": "t-2",
                    "key": "INF-2",
                    "projectId": "p",
                    "kind": "work",
                    "title": "Second mate orbit",
                    "status": "active",
                    "createdAt": 2.0,
                    "blockedBy": [String](),
                    "activity": "idle",
                ],
            ],
            "projects": [["id": "p", "name": "Infinitary"]],
            "links": [[String: Any]](),
        ]
        return try JSONDecoder().decode(PhoneBoard.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func touchCellVoronoiClipsToNearerCenter() {
        let left = CGPoint(x: 100, y: 100)
        let right = CGPoint(x: 120, y: 100)
        let leftPath = PhoneTouchCell(center: left, neighbors: [left, right])
            .path(in: PhoneSceneTouchView.square(left))
        let rightPath = PhoneTouchCell(center: right, neighbors: [left, right])
            .path(in: PhoneSceneTouchView.square(right))

        #expect(leftPath.contains(CGPoint(x: 105, y: 100)))
        #expect(!rightPath.contains(CGPoint(x: 105, y: 100)))
        #expect(rightPath.contains(CGPoint(x: 115, y: 100)))
        #expect(!leftPath.contains(CGPoint(x: 115, y: 100)))
    }

    @Test func touchViewTargetsHitTestingAndAccessibility() throws {
        let board = try Self.makeBoard()
        let roster = PhoneSceneRoster(
            board: board,
            presence: [],
            homeName: "Mac",
            inReach: true,
            generation: 1
        )
        let crew = PhoneSceneMotion()
        let g1 = PhoneSceneMotion.Glyph(
            task: board.tasks[0],
            point: CGPoint(x: 100, y: 120),
            center: CGPoint(x: 100, y: 120)
        )
        let g2 = PhoneSceneMotion.Glyph(
            task: board.tasks[1],
            point: CGPoint(x: 120, y: 120),
            center: CGPoint(x: 120, y: 120)
        )
        crew.recordFrame(PhoneSceneMotion.Frame(glyphs: [g1, g2], marks: [], packets: [], links: []))

        let view = PhoneSceneTouchView(crew: crew)
        view.roster = roster
        view.offset = CGSize(width: 10, height: 20)
        view.selection = "t-2"
        var opened: (String, String)?
        view.open = { task, computer in opened = (task.id, computer) }

        #if canImport(AppKit)
        #expect(view.isFlipped)
        #endif

        let targets = view.targets()
        #expect(targets.map(\.id) == ["t-1", "t-2"])
        #expect(targets[0].point == CGPoint(x: 110, y: 140))

        // Overlapping squares resolve to the nearer center
        let hitLeft = view.target(at: CGPoint(x: 115, y: 140))
        #expect(hitLeft?.id == "t-1")
        let hitRight = view.target(at: CGPoint(x: 125, y: 140))
        #expect(hitRight?.id == "t-2")

        #if canImport(AppKit)
        let children = try #require(view.accessibilityChildren() as? [PhoneSceneTouchView.Element])
        #expect(children.count == 2)
        #expect(children[0].accessibilityIdentifier() == "crew-task-t-1")
        #expect(children[0].accessibilityLabel() == "INF-1, First mate orbit")
        #expect(!children[0].isAccessibilitySelected())
        #expect(children[1].isAccessibilitySelected())
        #expect(children[0].accessibilityPerformPress())
        #expect(opened?.0 == "t-1")
        #expect(opened?.1 == "home")
        #endif
    }

    #if canImport(AppKit)
    @Test func surfaceViewUsesCAMetalLayerAndRendererAttachDetachLifecycle() {
        let surface = PhoneSceneSurfaceView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        #expect(surface.wantsLayer)
        #expect(surface.layer is CAMetalLayer)
        #expect(surface.hitTest(NSPoint(x: 10, y: 10)) == nil)
        #expect(!surface.isAccessibilityElement())

        let renderer = PhoneSceneRenderer()
        surface.renderer = renderer
        renderer.attach(surface.metalLayer)
        renderer.layout(size: CGSize(width: 320, height: 240), scale: 2)
        renderer.updateScreenRate(120)
        renderer.detach()
        surface.renderer = nil
    }

    @Test func browsingKeysResponderAndPanReadingLifecycle() {
        _ = NSApplication.shared
        let pan = PanReading()
        #expect(pan.point == .zero)
        #expect(pan.viewport == nil)

        var handled: [PhoneBrowsingKeys.Key] = []
        let responder = PhoneBrowsingKeys.Responder()
        responder.handle = { handled.append($0) }
        responder.active = true
        responder.returnOpens = true

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(responder)
        responder.sync()
        #expect(responder.acceptsFirstResponder)

        PhoneBrowsingKeys.dismantleNSView(responder, coordinator: ())
        #expect(!responder.active)
        #expect(handled.isEmpty)
        window.close()
    }
    #endif
}
