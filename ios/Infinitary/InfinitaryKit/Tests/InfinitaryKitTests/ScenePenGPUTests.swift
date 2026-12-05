import CoreGraphics
import Foundation
import Metal
import SwiftUI
import Testing
@testable import InfinitaryKit
import InfinitaryUI

@MainActor
struct ScenePenGPUTests {
    private static func makeBoard(home: Int, remote: Int) throws -> PhoneBoard {
        var tasks: [[String: Any]] = []
        for i in 1...home {
            tasks.append([
                "id": "h-\(i)",
                "key": "INF-\(i)",
                "projectId": "p",
                "kind": "work",
                "title": "Home \(i)",
                "status": "active",
                "createdAt": Double(i),
                "blockedBy": [String](),
                "activity": i % 2 == 0 ? "running" : "idle",
            ])
        }
        for i in 1...remote {
            tasks.append([
                "id": "r-\(i)",
                "key": "INF-\(100 + i)",
                "projectId": "p",
                "kind": "work",
                "title": "Remote \(i)",
                "status": "active",
                "createdAt": Double(20 + i),
                "blockedBy": [String](),
                "executionDeviceId": "studio",
                "activity": "running",
            ])
        }
        let json: [String: Any] = [
            "seq": 1,
            "tasks": tasks,
            "projects": [["id": "p", "name": "Infinitary"]],
            "links": [[String: Any]](),
        ]
        return try JSONDecoder().decode(PhoneBoard.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func compilesShadersAndAgreesWithCoreGraphicsWithinTolerance() throws {
        // Inside Seatbelt sandbox MTLCreateSystemDefaultDevice() returns nil; guard cleanly.
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let gpu = try #require(ScenePenGPU(device: device))
        let queue = try #require(device.makeCommandQueue())

        let palette = CharacterPainter.Palette(.dark)
        let cache = CharacterPainter.Cache()
        let busyPose = CharacterPose(
            mode: .working,
            progress: 0.4,
            cur: .of(.working),
            heat: 1,
            milliseconds: 2200,
            lid: CharacterTargets.of(.working).lidBase
        )

        try assertAgreement(
            gpu: gpu,
            queue: queue,
            size: CGSize(width: 312, height: 312),
            scale: 2
        ) { pen in
            pen.translateBy(x: 16, y: 16)
            CharacterPainter.draw(busyPose, in: &pen, size: CGSize(width: 280, height: 280), cache: cache, palette: palette, source: "")
        }

        // Crowded scene with warp + supernova + meteors + selection + brackets
        let board = try Self.makeBoard(home: 10, remote: 4)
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
        let warpPose = CharacterPose(mode: .fidget, progress: 0.35, variant: .tunnel, milliseconds: 1000)
        let frame = motion.frame(
            roster: roster,
            now: 2.0,
            settled: false,
            warp: CharacterWarp.frame(warpPose, coreR: 280 * 0.27),
            supernova: CharacterSupernova.frame(
                CharacterPose(mode: .fidget, progress: 0.3, variant: .supernova, milliseconds: 1000),
                coreR: 280 * 0.27
            ),
            meteors: CharacterMeteors.frame(
                CharacterPose(mode: .fidget, progress: 0.4, variant: .shower, milliseconds: 1000),
                coreR: 280 * 0.27,
                home: cache.stormHome
            )
        )
        try assertAgreement(
            gpu: gpu,
            queue: queue,
            size: CGSize(width: 480, height: 480),
            scale: 2
        ) { pen in
            pen.translateBy(x: 240 - roster.homeX, y: 240 - roster.height / 2)
            PhoneCrewPainter.draw(frame, roster: roster, now: 2.0, still: false, in: &pen, palette: palette)
            PhoneCrewPainter.drawMarks(
                frame,
                selection: frame.glyphs.first?.task.id,
                bracketed: frame.glyphs.last.map { ($0.task.id, $0.group) },
                in: &pen,
                palette: palette
            )
        }
    }

    private func assertAgreement(
        gpu: ScenePenGPU,
        queue: MTLCommandQueue,
        size: CGSize,
        scale: CGFloat,
        draw: (inout ScenePen) -> Void
    ) throws {
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        let bytesPerRow = width * 4
        var cgBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let cg = try #require(cgBytes.withUnsafeMutableBytes { raw in
            ScenePen.bitmap(width: width, height: height, data: raw.baseAddress, bytesPerRow: bytesPerRow)
        })
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: scale, y: -scale)
        var cgPen = ScenePen(cg)
        draw(&cgPen)

        let batch = PenBatch()
        batch.reset(width: width, height: height, scale: scale)
        var gpuPen = ScenePen(batch)
        draw(&gpuPen)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: ScenePenGPU.pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(gpu.device.makeTexture(descriptor: descriptor))
        let commands = try #require(queue.makeCommandBuffer())
        gpu.encode(batch, into: texture, slot: ScenePenGPU.Slot(), commands: commands)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.error == nil)

        var gpuBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(
            &gpuBytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )

        var agreeing = 0
        let total = width * height
        for i in stride(from: 0, to: total * 4, by: 4) {
            let maxDiff = max(
                abs(Int(cgBytes[i]) - Int(gpuBytes[i])),
                abs(Int(cgBytes[i + 1]) - Int(gpuBytes[i + 1])),
                abs(Int(cgBytes[i + 2]) - Int(gpuBytes[i + 2])),
                abs(Int(cgBytes[i + 3]) - Int(gpuBytes[i + 3]))
            )
            if maxDiff <= 4 { agreeing += 1 }
        }
        let ratio = Double(agreeing) / Double(total)
        #expect(ratio >= 0.995)
    }
}
