import Foundation
import SwiftUI
import Testing
@testable import InfinitaryKit
import InfinitaryUI

@MainActor
struct SceneGeometryAndPaletteTests {
    private static func makeBoard(
        crewCount: Int = 4,
        remoteCount: Int = 2,
        pinnedFirst: Int = 0
    ) throws -> PhoneBoard {
        var tasks: [[String: Any]] = []
        for i in 1...crewCount {
            var task: [String: Any] = [
                "id": "home-\(i)",
                "key": "INF-\(i)",
                "projectId": i % 2 == 0 ? "p-app" : "p-core",
                "kind": "work",
                "title": "Home crew \(i)",
                "status": "active",
                "createdAt": Double(i),
                "blockedBy": [String](),
                "activity": i == 1 ? "running" : "idle",
            ]
            if i <= pinnedFirst {
                task["pinnedAt"] = Double(100 + i)
            }
            tasks.append(task)
        }
        if remoteCount > 0 {
            for i in 1...remoteCount {
                tasks.append([
                    "id": "studio-\(i)",
                    "key": "INF-\(100 + i)",
                    "projectId": "p-app",
                    "kind": "work",
                    "title": "Remote crew \(i)",
                    "status": "active",
                    "createdAt": Double(10 + i),
                    "blockedBy": [String](),
                    "executionDeviceId": "studio",
                    "activity": "running",
                ])
            }
        }
        let json: [String: Any] = [
            "seq": 1,
            "tasks": tasks,
            "projects": [
                ["id": "p-core", "name": "Core", "repo": ["name": "core"]],
                ["id": "p-app", "name": "App", "repo": ["name": "app"]],
            ],
            "links": [[String: Any]](),
        ]
        return try JSONDecoder().decode(PhoneBoard.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func catalogDecodesFromBundleModule() {
        let catalog = CharacterCatalog.shared
        #expect(!catalog.planes.isEmpty)
        #expect(catalog.solids["low"] != nil)
        #expect(catalog.solids["high"] != nil)
        #expect(!catalog.gemWires.isEmpty)
        #expect(catalog.targets["idle"] != nil)
        #expect(catalog.targets["working"] != nil)
        #expect(catalog.targets["listening"] != nil)
        #expect(!catalog.fidgets.isEmpty)
        #expect(!catalog.warp.travel.isEmpty)
        #expect(!catalog.supernova.sparks.isEmpty)
        #expect(!catalog.meteors.skyStars.isEmpty)
        #expect(!catalog.fixedStars.corners.isEmpty)
        #expect(catalog.dependency["radiusPx"] != nil)
        #expect(catalog.cinch["inMs"] != nil)
    }

    @Test func characterMachineStateTransitionsAndEmotes() {
        var machine = CharacterMachine(now: 0, random: { 0.25 })
        #expect(machine.mode == .idle)

        machine.setInputs(listening: false, busy: true, now: 1.0)
        #expect(machine.update(now: 1.0).mode == .working)

        // Reply emote during busy is held until busy ends
        let requestedNod = machine.request(.nod, now: 1.5)
        #expect(requestedNod)
        #expect(machine.update(now: 1.5).mode == .working)

        machine.setInputs(listening: false, busy: false, now: 2.0)
        #expect(machine.update(now: 2.0).mode == .nod)

        // Listening interrupts emotes
        machine.setInputs(listening: true, busy: false, now: 2.2)
        #expect(machine.update(now: 2.2).mode == .listening)
        let clearedWhileListening = machine.stageCleared(now: 2.3)
        #expect(!clearedWhileListening)

        // Leaving listening returns to idle and allows stageCleared fidget
        machine.setInputs(listening: false, busy: false, now: 3.0)
        #expect(machine.update(now: 3.0).mode == .idle)
        let clearedInIdle = machine.stageCleared(now: 3.1)
        #expect(clearedInIdle)
        #expect(machine.update(now: 3.1).mode == .fidget)
    }

    @Test func characterReplyCinchWarpSupernovaAndMeteorsMath() {
        let reply = CharacterReply.frame(.nod, 0.2)
        #expect(reply.pitch < 0)
        #expect(reply.glow > 0)

        let cinchIn = CharacterCinch.frame(100, endedAt: nil)
        #expect(cinchIn?.phase == .in)
        let cinchStill = CharacterCinch.still(true)
        #expect(cinchStill?.phase == .hold)
        #expect(CharacterCinch.still(false) == nil)

        #expect(CharacterWarp.isWarp(.tunnel))
        #expect(CharacterWarp.isWarp(.sphere))
        #expect(CharacterWarp.isWarp(.corkscrew))
        #expect(!CharacterWarp.isWarp(.roll))
        let warpPose = CharacterPose(mode: .fidget, progress: 0.4, variant: .tunnel, milliseconds: 1000)
        let warpFrame = CharacterWarp.frame(warpPose, coreR: 280 * 0.27)
        #expect(warpFrame != nil)
        #expect(CharacterWarp.travel(0.5) > CharacterWarp.travel(0))

        #expect(CharacterSupernova.collapse(0.1) >= 0)
        #expect(CharacterSupernova.front(0.5) > 0)
        let novaPose = CharacterPose(mode: .fidget, progress: 0.35, variant: .supernova, milliseconds: 1000)
        #expect(CharacterSupernova.frame(novaPose, coreR: 280 * 0.27) != nil)

        #expect(CharacterMeteors.isMeteor(.shower))
        #expect(CharacterMeteors.isMeteor(.storm))
        #expect(CharacterMeteors.isMeteor(.fireball))
        let meteorPose = CharacterPose(mode: .fidget, progress: 0.4, variant: .shower, milliseconds: 1000)
        #expect(CharacterMeteors.frame(meteorPose, coreR: 280 * 0.27, home: [Double](repeating: 0, count: 32)) != nil)
    }

    @Test func crewGroupsFixedStarsFocusLightAndRosterMotion() throws {
        let board = try Self.makeBoard(crewCount: 5, remoteCount: 2, pinnedFirst: 2)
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
            revision: 1,
            grouping: "computer",
            focus: "p-app"
        )
        #expect(roster.computers.count == 2)
        let home = try #require(roster.computers.first { $0.id == "home" })
        #expect(home.pinned.count == 2)
        #expect(home.sky.points.count == 2)

        let grouped = PhoneCrewGroups.read(
            board: board,
            tasks: roster.tasks,
            presence: presence,
            grouping: "project",
            focus: "p-app"
        )
        #expect(grouped != nil)
        #expect(grouped?.plan.middle == "p-app")

        var lightState: [String: Double] = [:]
        _ = PhoneFocusLight.step(
            [("a", "p-app"), ("b", "p-core")],
            lit: "p-app",
            state: &lightState,
            elapsed: 0.05,
            duration: 0.2
        )
        #expect(lightState["a"] == 1)
        #expect((lightState["b"] ?? 1) < 1)

        let moving = PhoneFocusLight.step(
            [("a", "p-app"), ("b", "p-core")],
            lit: "p-core",
            state: &lightState,
            elapsed: 0.05,
            duration: 0.2
        )
        #expect(moving)
        #expect((lightState["a"] ?? 1) < 1)
        #expect((lightState["b"] ?? 0) > PhoneFocusLight.outOfFocus)

        let motion = PhoneSceneMotion()
        let frame = motion.frame(roster: roster, now: 1.0, settled: true)
        #expect(frame.glyphs.count == 7)
        let pinnedGlyphs = frame.glyphs.filter { $0.star > 0.5 }
        #expect(pinnedGlyphs.count == 2)

        // Warp riders return to their seats when warp ends
        let seconds = CharacterCatalog.shared.fidgets["tunnel"]! / 1000
        let warpPose = CharacterPose(mode: .fidget, progress: 0.5, variant: .tunnel, milliseconds: 500)
        let warpFrame = CharacterWarp.frame(warpPose, coreR: 280 * 0.27)
        let midWarp = motion.frame(roster: roster, now: 2.0, settled: false, warp: warpFrame)
        #expect(midWarp.glyphs.count == 7)
        let postWarp = motion.frame(roster: roster, now: 2.0 + seconds + 1.0, settled: true)
        #expect(postWarp.glyphs.count == 7)
    }

    @Test func paletteResolvesSchemesBuiltInAndOwnThemes() {
        let dark = CharacterPainter.Palette(.dark)
        let light = CharacterPainter.Palette(.light)
        #expect(dark.bg.r != light.bg.r || dark.bg.g != light.bg.g || dark.bg.b != light.bg.b)
        #expect(light.boost > dark.boost)

        for theme in PhoneColorTheme.allCases {
            let palette = CharacterPainter.Palette(theme.isDark ? .dark : .light, theme: theme)
            #expect(palette.theme == .builtIn(theme))
        }

        let own = PhoneOwnTheme(
            id: "own-scene-test",
            name: "Scene",
            base: "dark",
            tokens: ["--bg-0": "#05070a", "--wire": "#33aaff", "--accent": "#ffaa33"]
        )
        PhoneOwnPalettes.keep([own])
        defer { PhoneOwnPalettes.keep([]) }

        let entry = PhoneOwnPalettes.entry(id: "own-scene-test")
        #expect(entry != nil)
        var env = EnvironmentValues()
        env.colorScheme = .dark
        env.phoneColorTheme = entry?.key
        let ownPalette = CharacterPainter.Palette(env)
        #expect(ownPalette.theme == entry.map(PhoneDrawnTheme.own))
    }
}
