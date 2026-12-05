import CoreGraphics
import Foundation
import InfinitaryKit
import InfinitaryUI
import Metal
import QuartzCore
import SwiftUI
import Testing

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

private func makeF9Board(home: Int, remote: Int, includeProgram: Bool = false) throws -> PhoneBoard {
    var tasks: [[String: Any]] = []
    for i in 1...max(1, home) where home > 0 {
        tasks.append([
            "id": "h-\(i)",
            "key": "INF-\(i)",
            "projectId": "p1",
            "kind": "work",
            "title": "Home task \(i)",
            "status": "active",
            "createdAt": Double(i),
            "blockedBy": [String](),
            "activity": i % 2 == 0 ? "running" : "idle",
        ])
    }
    for i in 1...max(1, remote) where remote > 0 {
        tasks.append([
            "id": "r-\(i)",
            "key": "INF-\(100 + i)",
            "projectId": "p2",
            "kind": "work",
            "title": "Remote task \(i)",
            "status": "active",
            "createdAt": Double(50 + i),
            "blockedBy": [String](),
            "executionDeviceId": "studio",
            "activity": "running",
        ])
    }
    if includeProgram {
        tasks.append([
            "id": "prog-1",
            "key": "INF-900",
            "projectId": "p1",
            "kind": "work",
            "title": "Program Root",
            "status": "active",
            "program": true,
            "createdAt": 200.0,
            "blockedBy": [String](),
        ])
        for part in 1...4 {
            tasks.append([
                "id": "prog-part-\(part)",
                "key": "INF-\(900 + part)",
                "projectId": "p1",
                "parentId": "prog-1",
                "kind": "work",
                "title": "Part \(part)",
                "status": "active",
                "createdAt": Double(200 + part),
                "blockedBy": [String](),
                "activity": "running",
            ])
        }
    }
    let json: [String: Any] = [
        "seq": 1,
        "tasks": tasks,
        "projects": [
            ["id": "p1", "name": "Core", "repo": ["name": "core", "kind": "local"]],
            ["id": "p2", "name": "Studio", "repo": ["name": "studio", "kind": "local"]],
        ],
        "links": [[String: Any]](),
    ]
    return try JSONDecoder().decode(PhoneBoard.self, from: JSONSerialization.data(withJSONObject: json))
}

private func renderPoseBitmap(_ pose: CharacterPose, size: CGSize = CGSize(width: 160, height: 160)) throws -> [UInt8] {
    let width = Int(size.width)
    let height = Int(size.height)
    let bytesPerRow = width * 4
    var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
    let cg = try #require(bytes.withUnsafeMutableBytes { raw in
        ScenePen.bitmap(width: width, height: height, data: raw.baseAddress, bytesPerRow: bytesPerRow)
    })
    cg.translateBy(x: 0, y: CGFloat(height))
    cg.scaleBy(x: 1, y: -1)
    var pen = ScenePen(cg)
    let cache = CharacterPainter.Cache()
    let palette = CharacterPainter.Palette(.dark)
    CharacterPainter.draw(pose, in: &pen, size: size, cache: cache, palette: palette, source: "f9")
    return bytes
}

private func nonZeroPixelCount(in bgra: [UInt8]) -> Int {
    var count = 0
    for i in stride(from: 0, to: bgra.count, by: 4) {
        if bgra[i + 3] > 0 { count += 1 }
    }
    return count
}

#if canImport(AppKit)
@MainActor
private func findBrowsingResponder(in view: NSView?) -> PhoneBrowsingKeys.Responder? {
    guard let view else { return nil }
    if let match = view as? PhoneBrowsingKeys.Responder { return match }
    for child in view.subviews {
        if let found = findBrowsingResponder(in: child) { return found }
    }
    return nil
}
#endif

@Suite(.serialized)
@MainActor
struct CrewRendererTests {
    // MARK: - Tier 1 (Happy Path)

    // F9-T1-01
    @Test func phoneCharacterDrawingAtProducesDistinctPosesForAllStatesAndFolding() throws {
        let idleBytes = try renderPoseBitmap(CharacterPose.still(.idle, folding: false, at: 1.0))
        let listeningBytes = try renderPoseBitmap(CharacterPose.still(.listening, folding: false, at: 1.0))
        let workingBytes = try renderPoseBitmap(CharacterPose.still(.working, folding: false, at: 1.0))
        let foldedBytes = try renderPoseBitmap(CharacterPose.still(.working, folding: true, at: 1.0))

        #expect(nonZeroPixelCount(in: idleBytes) > 50)
        #expect(nonZeroPixelCount(in: listeningBytes) > 50)
        #expect(nonZeroPixelCount(in: workingBytes) > 50)
        #expect(nonZeroPixelCount(in: foldedBytes) > 50)

        #expect(idleBytes != workingBytes)
        #expect(workingBytes != foldedBytes)

        let character = PhoneCharacter(state: .working, fold: CharacterFold(folding: true, starts: 1))
        let stillView = character.drawing(at: 1.0)
        _ = stillView
    }

    // F9-T1-02
    @Test func metalPenBatchEncodesCharacterAndCrewOrbitsAcrossLightAndDarkPalettes() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let gpu = try #require(ScenePenGPU(device: device))
        let queue = try #require(device.makeCommandQueue())

        let board = try makeF9Board(home: 4, remote: 2)
        let presence = try JSONDecoder().decode(
            [PhoneComputerPresence].self,
            from: Data(#"[{"id":"studio","name":"Studio","inReach":true}]"#.utf8)
        )
        let roster = PhoneSceneRoster.Cache().read(
            board: board,
            presence: presence,
            homeName: "Mac",
            inReach: true,
            generation: 1,
            revision: 1
        )
        let motion = PhoneSceneMotion()
        let frame = motion.frame(roster: roster, now: 1.5, settled: true)

        func renderTexture(palette: CharacterPainter.Palette) throws -> [UInt8] {
            let width = 320
            let height = 320
            let batch = PenBatch()
            batch.reset(width: width, height: height, scale: 1)
            var pen = ScenePen(batch)
            let cache = CharacterPainter.Cache()
            let pose = CharacterPose.still(.working, folding: false, at: 1.5)
            CharacterPainter.draw(pose, in: &pen, size: CGSize(width: 140, height: 140), cache: cache, palette: palette, source: "f9")
            pen.translateBy(x: 160 - roster.homeX, y: 160 - roster.height / 2)
            PhoneCrewPainter.draw(frame, roster: roster, now: 1.5, still: true, in: &pen, palette: palette)

            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: ScenePenGPU.pixelFormat,
                width: width,
                height: height,
                mipmapped: false
            )
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            let texture = try #require(device.makeTexture(descriptor: descriptor))
            let commands = try #require(queue.makeCommandBuffer())
            gpu.encode(batch, into: texture, slot: ScenePenGPU.Slot(), commands: commands)
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.error == nil)

            let bytesPerRow = width * 4
            var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
            texture.getBytes(&pixels, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return pixels
        }

        let lightPixels = try renderTexture(palette: CharacterPainter.Palette(.light))
        let darkPixels = try renderTexture(palette: CharacterPainter.Palette(.dark, theme: .tokyoNight))
        #expect(nonZeroPixelCount(in: lightPixels) > 100)
        #expect(nonZeroPixelCount(in: darkPixels) > 100)
        #expect(lightPixels != darkPixels)
    }

    // F9-T1-03
    @Test func phoneSceneRosterPositionsHomeProgramsAndRemoteComputersByComputerAndProject() throws {
        let board = try makeF9Board(home: 3, remote: 2, includeProgram: true)
        let presence = try JSONDecoder().decode(
            [PhoneComputerPresence].self,
            from: Data(#"[{"id":"studio","name":"Studio","inReach":true}]"#.utf8)
        )

        let byComputerCache = PhoneSceneRoster.Cache()
        let computerRoster = byComputerCache.read(
            board: board,
            presence: presence,
            homeName: "Mac",
            inReach: true,
            generation: 1,
            revision: 1,
            grouping: "computer"
        )
        #expect(!computerRoster.byProject)
        #expect(computerRoster.computers.map(\.id).contains("home"))
        #expect(computerRoster.computers.map(\.id).contains("studio"))

        let homeComputer = try #require(computerRoster.computers.first { $0.id == "home" })
        let program = try #require(homeComputer.programs.first)
        #expect(program.parts.count == 4)
        let rings = PhoneSceneRoster.Program.moonRings(4)
        #expect(!rings.isEmpty)
        let places = program.places(at: 1.0)
        #expect(places.count == 4)
        for place in places {
            #expect(place.x.isFinite && place.y.isFinite && place.z.isFinite)
        }

        let motion = PhoneSceneMotion()
        let frame = motion.frame(roster: computerRoster, now: 1.0, settled: true)
        #expect(!frame.marks.isEmpty)
        #expect(!frame.glyphs.isEmpty)

        let byProjectCache = PhoneSceneRoster.Cache()
        let projectRoster = byProjectCache.read(
            board: board,
            presence: presence,
            homeName: "Mac",
            inReach: true,
            generation: 1,
            revision: 1,
            grouping: "project",
            focus: "p1"
        )
        #expect(projectRoster.byProject)
        #expect(projectRoster.computers.count >= 2)
    }

    // F9-T1-04
    @Test func phoneSceneRendererAttachesUpdatesLayoutsPansAndDetachesCleanly() async throws {
        let board = try makeF9Board(home: 2, remote: 0)
        let roster = PhoneSceneRoster.Cache().read(
            board: board,
            presence: [],
            homeName: "Mac",
            inReach: true,
            generation: 1,
            revision: 1
        )
        let renderer = PhoneSceneRenderer()
        let surface = PhoneSceneSurfaceView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        surface.renderer = renderer
        renderer.attach(surface.metalLayer)
        renderer.update(.init(
            roster: roster,
            state: .working,
            still: false,
            running: true,
            offset: .zero,
            palette: CharacterPainter.Palette(.dark)
        ))
        renderer.layout(size: CGSize(width: 640, height: 480), scale: 2)
        renderer.pan(to: CGPoint(x: 24, y: 12))
        renderer.updateScreenRate(120)

        try await Task.sleep(for: .milliseconds(30))
        renderer.detach()
        surface.renderer = nil

        #if canImport(AppKit)
        #expect(surface.hitTest(NSPoint(x: 10, y: 10)) == nil)
        #expect(!surface.isAccessibilityElement())
        #elseif canImport(UIKit)
        #expect(!surface.isUserInteractionEnabled)
        #expect(surface.accessibilityElementsHidden)
        #endif
        _ = renderer.character.advance(to: 1.0, state: .idle)
    }

    // F9-T1-05
    @Test func characterCuesCoordinateGreetingLastCardFidgetAndEmoteDelivery() {
        let previousGreeting = CharacterCues.greetingPending
        defer { CharacterCues.greetingPending = previousGreeting }

        CharacterCues.greetOnNextSight()
        #expect(CharacterCues.greetingPending)
        #expect(CharacterCues.takeGreeting())
        #expect(!CharacterCues.takeGreeting())

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        CharacterCues.pressed("card-f9-1", at: t0)
        #expect(CharacterCues.clearedByPress(["card-f9-1"], at: t0.addingTimeInterval(5)))

        CharacterCues.fidgetOnNextSight(at: t0)
        #expect(CharacterCues.takeClearFidget(at: t0.addingTimeInterval(1)))
        #expect(!CharacterCues.takeClearFidget(at: t0.addingTimeInterval(1)))

        let motion = CharacterMotion()
        _ = motion.advance(to: 0.0, state: .idle)
        CharacterCues.shown.add(motion)
        defer { CharacterCues.shown.remove(motion) }
        CharacterCues.reacted("nod")
        let pose = motion.advance(to: 0.1, state: .idle)
        #expect(pose.mode == .nod || pose.mode.reply)
    }

    // F9-T1-06
    @Test func phoneCrewSceneInstantiatesWithEmptyAndPopulatedReadOnlySession() {
        let pan = PanReading()
        let scene = PhoneCrewScene(session: ReadOnlySession.sample(), pan: pan, cardsVisible: true) { _, _ in
            EmptyView()
        }
        _ = scene

        let v1 = PhoneSceneViewport(
            scene: CGSize(width: 900, height: 600),
            home: CGPoint(x: 450, y: 300),
            size: CGSize(width: 390, height: 420),
            generation: 1
        )
        let centered = v1.centered
        pan.point = centered
        pan.viewport = v1
        #expect(centered.x >= 0 && centered.y >= 0)

        let v2 = PhoneSceneViewport(
            scene: CGSize(width: 1100, height: 640),
            home: CGPoint(x: 550, y: 320),
            size: CGSize(width: 390, height: 420),
            generation: 1
        )
        let preserved = v2.preserving(centered, from: v1)
        #expect(preserved.x.isFinite && preserved.y.isFinite)
        #expect(v2.clamped(preserved) == preserved)
    }

    // MARK: - Tier 2 (Boundary & Corner Cases)

    // F9-T2-01
    @Test func zeroCrewmatesAndNilBoardProduceValidHomeCenterWithoutNaNOrEmptyWidth() throws {
        let cache = PhoneSceneRoster.Cache()
        let nilRoster = cache.read(
            board: nil,
            presence: [],
            homeName: "Mac",
            inReach: true,
            generation: 1,
            revision: 1
        )
        #expect(nilRoster.computers.count == 1)
        #expect(nilRoster.computers.first?.id == "home")
        #expect(nilRoster.computers.first?.tasks.isEmpty == true)
        #expect(nilRoster.width > 0 && nilRoster.height > 0)
        #expect(!nilRoster.homeX.isNaN && nilRoster.homeX.isFinite)

        let emptyBoard = try makeF9Board(home: 0, remote: 0)
        let emptyRoster = cache.read(
            board: emptyBoard,
            presence: [],
            homeName: "Mac",
            inReach: true,
            generation: 1,
            revision: 2
        )
        let motion = PhoneSceneMotion()
        let frame = motion.frame(roster: emptyRoster, now: 1.0, settled: true)
        #expect(frame.glyphs.isEmpty)
        #expect(frame.marks.isEmpty)

        let batch = PenBatch()
        batch.reset(width: 200, height: 200, scale: 1)
        var pen = ScenePen(batch)
        PhoneCrewPainter.draw(frame, roster: emptyRoster, now: 1.0, still: true, in: &pen, palette: CharacterPainter.Palette(.light))
        #expect(batch.targets[0].instances.isEmpty)
    }

    // F9-T2-02
    @Test func extremeViewportsZeroNegativeAndUltraWideClampScrollOffsetsWithoutNaN() {
        let sizes = [
            CGSize.zero,
            CGSize(width: 1, height: 1),
            CGSize(width: 5120, height: 2880),
        ]
        for size in sizes {
            let vp = PhoneSceneViewport(
                scene: CGSize(width: 600, height: 400),
                home: CGPoint(x: 300, y: 200),
                size: size,
                generation: 1
            )
            #expect(vp.content.width >= size.width)
            #expect(vp.content.height >= size.height)
            #expect(!vp.centered.x.isNaN && !vp.centered.y.isNaN)

            let clamped = vp.clamped(CGPoint(x: -999, y: 999_999))
            #expect(clamped.x >= 0 && clamped.x <= max(0, vp.content.width - size.width))
            #expect(clamped.y >= 0 && clamped.y <= max(0, vp.content.height - size.height))
        }

        let prev = PhoneSceneViewport(scene: CGSize(width: 600, height: 400), home: CGPoint(x: 300, y: 200), size: CGSize(width: 400, height: 300), generation: 1)
        let next = PhoneSceneViewport(scene: CGSize(width: 600, height: 400), home: CGPoint(x: 300, y: 200), size: CGSize(width: 400, height: 300), generation: 2)
        #expect(next.preserving(CGPoint(x: 42, y: 12), from: prev) == next.centered)
    }

    // F9-T2-03
    @Test func rendererAndPenBatchHandleNoMetalOrZeroSizeFrameSafely() throws {
        let batch = PenBatch()
        batch.reset(width: 0, height: 0, scale: 1)
        #expect(batch.targets[0].instances.isEmpty)
        batch.reset(width: 1, height: 1, scale: 0)
        #expect(batch.scale == 0)

        let emptyRoster = PhoneSceneRoster(board: nil, presence: [], homeName: "Mac", inReach: false, generation: 1)
        let frame = PhoneSceneMotion().frame(roster: emptyRoster, now: 0, settled: true)
        var pen = ScenePen(batch)
        PhoneCrewPainter.draw(frame, roster: emptyRoster, now: 0, still: true, in: &pen, palette: CharacterPainter.Palette(.dark))
        #expect(batch.targets[0].instances.isEmpty)
        #expect(ScenePen.bitmap(width: 0, height: 0) == nil)

        let renderer = PhoneSceneRenderer()
        renderer.detach()
        renderer.detach()
        renderer.updateScreenRate(0)
        renderer.updateScreenRate(-10)
        renderer.layout(size: .zero, scale: 0)
        #expect(renderer.crew.current.glyphs.isEmpty)
    }

    // F9-T2-04
    @Test func characterCuesExpireStalePressesClearFidgetTimeoutAndIgnoreUnknownEmotes() {
        let previousGreeting = CharacterCues.greetingPending
        CharacterCues.greetingPending = false
        defer { CharacterCues.greetingPending = previousGreeting }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        CharacterCues.pressed("card-stale", at: t0)
        #expect(!CharacterCues.clearedByPress(["card-stale"], at: t0.addingTimeInterval(16)))
        #expect(!CharacterCues.clearedByPress([], at: t0))

        CharacterCues.fidgetOnNextSight(at: t0)
        #expect(!CharacterCues.takeClearFidget(at: t0.addingTimeInterval(4)))

        let motion = CharacterMotion()
        _ = motion.advance(to: 0.0, state: .idle)
        CharacterCues.shown.add(motion)
        defer { CharacterCues.shown.remove(motion) }
        CharacterCues.reacted("nonexistent-emote")
        let pose = motion.advance(to: 0.1, state: .idle)
        #expect(pose.mode == .idle)
    }

    // F9-T2-05
    @Test func sceneTouchViewHandlesEmptyTargetsOffSquareMissAndAccessibilityActivation() throws {
        let crew = PhoneSceneMotion()
        let view = PhoneSceneTouchView(crew: crew)
        #expect(view.targets().isEmpty)
        #expect(view.target(at: .zero) == nil)

        let board = try makeF9Board(home: 1, remote: 0)
        let roster = PhoneSceneRoster(board: board, presence: [], homeName: "Mac", inReach: true, generation: 1)
        let task = try #require(board.tasks.first)
        let glyph = PhoneSceneMotion.Glyph(task: task, point: CGPoint(x: 100, y: 100), center: CGPoint(x: 100, y: 100))
        crew.recordFrame(PhoneSceneMotion.Frame(glyphs: [glyph], marks: [], packets: [], links: []))
        view.roster = roster
        view.latestRead = nil

        var openedID: String?
        view.open = { openedTask, _ in openedID = openedTask.id }

        #expect(view.target(at: CGPoint(x: 123, y: 100)) == nil)
        #expect(view.target(at: CGPoint(x: 100, y: 100))?.id == "h-1")

        #if canImport(AppKit)
        let elements = try #require(view.accessibilityChildren() as? [PhoneSceneTouchView.Element])
        #expect(elements.count == 1)
        #expect(elements[0].accessibilityPerformPress())
        #expect(openedID == "h-1")
        #endif
    }

    // F9-T2-06
    @Test func browsingKeysIgnoresModifiersAndReleasesMonitorWhenInactiveOrDetached() throws {
        #if canImport(AppKit)
        _ = NSApplication.shared
        var handled: [PhoneBrowsingKeys.Key] = []
        let inactiveView = PhoneBrowsingKeys(active: false, yieldsToPresentations: true) { handled.append($0) }
        #expect(!inactiveView.active)
        #expect(inactiveView.yieldsToPresentations)

        let hosting = NSHostingView(rootView: inactiveView)
        hosting.frame = NSRect(x: 0, y: 0, width: 100, height: 100)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(hosting)
        hosting.layoutSubtreeIfNeeded()
        defer { window.close() }

        let responder = try #require(findBrowsingResponder(in: hosting))
        #expect(!responder.acceptsFirstResponder)

        hosting.rootView = PhoneBrowsingKeys(active: true, yieldsToPresentations: true) { handled.append($0) }
        hosting.layoutSubtreeIfNeeded()
        #expect(responder.acceptsFirstResponder)

        PhoneBrowsingKeys.dismantleNSView(responder, coordinator: ())
        #expect(!responder.acceptsFirstResponder)
        #expect(handled.isEmpty)
        #else
        let view = PhoneBrowsingKeys(active: false, yieldsToPresentations: true) { _ in }
        #expect(!view.active)
        #expect(view.yieldsToPresentations)
        #endif
    }
}
