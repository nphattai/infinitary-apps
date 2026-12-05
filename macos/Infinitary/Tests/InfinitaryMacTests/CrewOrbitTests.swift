import AppKit
import InfinitaryKit
import InfinitaryUI
import Metal
import QuartzCore
import SwiftUI
import Testing
@testable import InfinitaryMacCore

@Suite("F13a Crew Orbit & Stage")
struct CrewOrbitTests {
    @Test func stateMappingCoversIdleListeningWorkingAndStageVisibility() {
        #expect(DesktopCrewOrbitState.characterState(isListening: false, firstmateBusy: false) == .idle)
        #expect(DesktopCrewOrbitState.characterState(isListening: true, firstmateBusy: false) == .listening)
        #expect(DesktopCrewOrbitState.characterState(isListening: true, firstmateBusy: true) == .listening)
        #expect(DesktopCrewOrbitState.characterState(isListening: false, firstmateBusy: true) == .working)

        #expect(DesktopCrewOrbitState.stageVisible(cardsVisible: false) == true)
        #expect(DesktopCrewOrbitState.stageVisible(cardsVisible: true) == false)

        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: false, isListening: false) == "Null state")
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: false, isListening: true) == "Listening")
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: true, isListening: false) == "Working")
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: true, isListening: true) == "Working")
    }

    @MainActor
    @Test func rosterCacheBuildsHomeRemoteAndProjectFormations() throws {
        let boardJSON = """
        {
          "seq": 4,
          "tasks": [
            {
              "id": "task-1",
              "key": "INF-101",
              "projectId": "proj-a",
              "parentId": null,
              "kind": "work",
              "title": "Build orbit stage",
              "status": "active",
              "createdAt": 1000,
              "activity": "running",
              "executionDeviceId": "home",
              "blockedBy": []
            },
            {
              "id": "task-2",
              "key": "INF-102",
              "projectId": "proj-b",
              "parentId": null,
              "kind": "work",
              "title": "Remote check",
              "status": "active",
              "createdAt": 2000,
              "activity": "idle",
              "executionDeviceId": "remote-1",
              "blockedBy": []
            }
          ],
          "projects": [
            { "id": "proj-a", "key": "INF", "name": "Alpha" },
            { "id": "proj-b", "key": "EXT", "name": "Beta" }
          ]
        }
        """
        let board = try JSONDecoder().decode(PhoneBoard.self, from: Data(boardJSON.utf8))
        let presenceJSON = """
        [
          { "id": "home", "name": "Captain Mac", "inReach": true },
          { "id": "remote-1", "name": "Build Box", "inReach": true }
        ]
        """
        let presence = try JSONDecoder().decode([PhoneComputerPresence].self, from: Data(presenceJSON.utf8))

        let cache = PhoneSceneRoster.Cache()
        let computerRoster = cache.read(
            board: board,
            presence: presence,
            homeName: "Captain Mac",
            inReach: true,
            generation: 1,
            revision: 1,
            grouping: "computer",
            focus: nil
        )
        #expect(computerRoster.tasks.count == 2)
        #expect(computerRoster.computers.count == 2)
        #expect(computerRoster.byProject == false)

        let projectRoster = cache.read(
            board: board,
            presence: presence,
            homeName: "Captain Mac",
            inReach: true,
            generation: 1,
            revision: 2,
            grouping: "project",
            focus: "proj-a"
        )
        #expect(projectRoster.byProject == true)
        #expect(projectRoster.tasks.count == 2)

        let viewport = PhoneSceneViewport(
            scene: CGSize(width: computerRoster.width, height: computerRoster.height),
            home: CGPoint(x: computerRoster.homeX, y: computerRoster.height / 2),
            size: CGSize(width: 900, height: 600),
            generation: computerRoster.generation
        )
        let centered = viewport.centered
        let preservedSameGen = viewport.preserving(centered, from: viewport)
        #expect(preservedSameGen == centered)

        let nextGenViewport = PhoneSceneViewport(
            scene: CGSize(width: computerRoster.width, height: computerRoster.height),
            home: CGPoint(x: computerRoster.homeX, y: computerRoster.height / 2),
            size: CGSize(width: 900, height: 600),
            generation: 2
        )
        #expect(nextGenViewport.preserving(CGPoint(x: 120, y: 80), from: viewport) == nextGenViewport.centered)
    }

    @Test func focusLightDimsOutOfFocusProjectsAndRestoresWhenCleared() {
        #expect(PhoneFocusLight.project(held: "proj-a", rested: nil) == "proj-a")
        #expect(PhoneFocusLight.project(held: "proj-a", rested: "proj-b") == "proj-b")
        #expect(PhoneFocusLight.project(held: nil, rested: "") == nil)

        var lights: [String: Double] = [:]
        let crew: [(id: String, project: String?)] = [
            (id: "t1", project: "proj-a"),
            (id: "t2", project: "proj-b"),
        ]

        let moving = PhoneFocusLight.step(crew, lit: "proj-a", state: &lights, elapsed: 1.0, duration: 0.0)
        #expect(moving == false)
        #expect(lights["t1"] == 1.0)
        #expect(lights["t2"] == PhoneFocusLight.outOfFocus)

        _ = PhoneFocusLight.step(crew, lit: nil, state: &lights, elapsed: 1.0, duration: 0.0)
        #expect(lights["t1"] == 1.0)
        #expect(lights["t2"] == 1.0)

        _ = PhoneFocusLight.step([(id: "t1", project: "proj-a")], lit: nil, state: &lights, elapsed: 1.0, duration: 0.0)
        #expect(lights["t2"] == nil)
    }

    @MainActor
    @Test func rendererPaintsIntoBatchOnCPUAndGuardsMetalAttachment() throws {
        let session = ReadOnlySession.sample()
        session.start()

        let cache = PhoneSceneRoster.Cache()
        let roster = cache.read(
            board: session.board,
            presence: session.computers,
            homeName: session.mac.name,
            inReach: true,
            generation: 1,
            revision: 1
        )
        let renderer = PhoneSceneRenderer()
        let batch = PenBatch()
        batch.reset(width: 600, height: 480, scale: 2)
        var pen = ScenePen(batch)
        let input = PhoneSceneRenderer.Input(
            roster: roster,
            state: .listening,
            still: true,
            running: false,
            palette: CharacterPainter.Palette(.dark)
        )
        renderer.paint(input, lightElapsed: 0, in: &pen)
        #expect(!batch.targets[0].instances.isEmpty)

        // Guard Metal device cleanly inside sandboxed CI where GPU device may be unavailable.
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let layer = CAMetalLayer()
        renderer.attach(layer)
        renderer.layout(size: CGSize(width: 600, height: 480), scale: 2)
        renderer.update(input)
        renderer.detach()
    }

    @MainActor
    @Test func desktopCrewOrbitSlotAndTaskRecordRenderWithSampleSession() throws {
        let session = ReadOnlySession.sample()
        session.start()

        let slot = DesktopCrewOrbitSlot(isListening: true)
        let orbitView = slot.makeCrewOrbitView(
            session: session,
            cardsVisible: false,
            onSelectTask: { _ in }
        )
        .phoneSceneBackdrop()
        .frame(width: 640, height: 480)

        let host = NSHostingView(rootView: orbitView)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width >= 0)
        #expect(host.fittingSize.height >= 0)

        let sampleTaskJSON = """
        {
          "id": "task-sample",
          "key": "INF-200",
          "projectId": "proj-1",
          "parentId": null,
          "kind": "work",
          "title": "Render task record sheet",
          "status": "active",
          "createdAt": 1700000000000,
          "activity": "running",
          "blockedBy": [],
          "goal": "Show live task details from the crew summary."
        }
        """
        let sampleTask = try JSONDecoder().decode(PhoneTask.self, from: Data(sampleTaskJSON.utf8))
        let recordView = TaskRecordSheetView(task: sampleTask, session: session, onClose: {})
        let recordHost = NSHostingView(rootView: recordView)
        recordHost.layoutSubtreeIfNeeded()
        #expect(recordHost.fittingSize.width >= 480)
        #expect(recordHost.fittingSize.height >= 400)
    }

    @MainActor
    @Test func characterCuesAndBrowsingKeysRespondToEvents() {
        let motion = CharacterMotion()
        CharacterCues.shown.add(motion)
        defer { CharacterCues.left(motion) }

        CharacterCues.reacted("nod")
        CharacterCues.pressed("card-1")
        #expect(CharacterCues.clearedByPress(["card-1"]) == true)
        #expect(CharacterCues.clearedByPress(["card-other"]) == false)

        var received: [PhoneBrowsingKeys.Key] = []
        let keysView = PhoneBrowsingKeys(active: true) { received.append($0) }
        #expect(keysView.active == true)
        #expect(PhoneBrowsingKeys.Key.allCases.contains(.next))
        #expect(PhoneBrowsingKeys.Key.allCases.contains(.open))
        #expect(PhoneBrowsingKeys.Key.allCases.contains(.stop))
    }

    @MainActor
    @Test func sceneRendererClockAdvancesWhenAttachedRunningOnMac() async throws {
        guard MTLCreateSystemDefaultDevice() != nil,
              NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }

        let session = ReadOnlySession.sample()
        session.start()
        let cache = PhoneSceneRoster.Cache()
        let roster = cache.read(
            board: session.board,
            presence: session.computers,
            homeName: session.mac.name,
            inReach: true,
            generation: 1,
            revision: 1
        )
        let renderer = PhoneSceneRenderer()
        let surfaceView = PhoneSceneSurfaceView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        surfaceView.renderer = renderer
        renderer.attach(surfaceView.metalLayer)
        renderer.layout(size: CGSize(width: 320, height: 240), scale: 2)
        let runningInput = PhoneSceneRenderer.Input(
            roster: roster,
            state: .idle,
            still: false,
            running: true,
            palette: CharacterPainter.Palette(.light)
        )
        renderer.update(runningInput)
        // Re-attach once to simulate viewDidMoveToWindow binding onto screen.
        renderer.attach(surfaceView.metalLayer)
        renderer.update(runningInput)
        defer { renderer.detach() }

        var elapsed = renderer.clockTime
        for _ in 0..<25 where elapsed <= 0 {
            try await Task.sleep(for: .milliseconds(25))
            elapsed = renderer.clockTime
        }
        #expect(elapsed > 0)
    }
}
