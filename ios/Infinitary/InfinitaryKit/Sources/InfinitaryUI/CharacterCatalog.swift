import Foundation

/// Geometry and timing generated from the desktop owners. Decoded once, never in a drawing callback.
public struct CharacterCatalog: Decodable, Sendable {
    public struct Solid: Decodable, Sendable { public let v: [[Double]]; public let e: [[Int]]; public let ink: [Double]; public let nodes: Int? }
    public struct Plane: Decodable, Sendable { public let radius: Double; public let capacity: Int; public let inclination: Double; public let node: Double; public let speedDegPerSec: Double; public let phase: Double }
    public struct Star: Decodable, Sendable { public let x: Double; public let y: Double; public let mag: Double; public let white: Bool?; public let nebula: Bool? }
    public struct Constellation: Decodable, Sendable { public let scale: Double; public let offset: [Double]; public let stars: [Star]; public let slots: [Int]; public let order: [Int]; public let lines: [[Int]]; public let gaze: [Double] }
    public let orbit: [String: Double]
    public let remoteTrip: [String: Double]
    public let program: [String: Double]
    public let dependency: [String: Double]
    public let firstmateID: String
    public let targets: [String: CharacterTargets]
    public let durations: [String: Double]
    public let fidgets: [String: Double]
    public let solids: [String: Solid]
    /// The high solid's edges in the order a program's gem gains them as its parts finish.
    public let gemWires: [[Int]]
    public let planes: [Plane]
    /// The growing ring's lone-crewmate radius and a remote computer's share of home's size.
    public let ring: [String: Double]
    public let constellations: [String: Constellation]
    public let galaxy: [String: Double]
    public let algol: [String: Double]
    public let flicker: [String: Double]
    /// The cinch while the first mate shortens its conversation (INF-3011): the captain's settings and the look's constants.
    public let cinch: [String: Double]
    /// The waiting-on-you beacon (INF-1543): ring share, breath light, swell, halo, wire strength and breath period.
    public let captain: [String: Double]
    /// The background-wait ring (INF-676, INF-1777): banked strength, ring share, arc sweep and rate, and its dashes.
    public let wait: [String: Double]
    /// The paired arcs approved for a pending batch status, from the desktop owner.
    public let batch: [String: Double]
    /// The light a crewmate of another project keeps while one project is lit (focusLight.ts, OUT_OF_FOCUS_LIGHT).
    public let focus: [String: Double]
    public struct Saturn: Decodable, Sendable {
        public let q: Double; public let tilt: Double; public let globe: Double; public let ringA: Double; public let ringB: Double
        public let spinA: Double; public let spinB: Double; public let spinBelt: Double; public let streamlines: [[Double]]
    }
    public let saturn: Saturn
    /// The warp fidgets (INF-1755): settings, schedule, travel table and stars.
    public let warp: CharacterWarp.Data
    /// The supernova fidget: the captain's settings, its schedule, and every spark, ray, shard and flight.
    public let supernova: CharacterSupernova.Data
    /// The meteor fidgets: the captain's settings, their schedule, and every meteor, piece, star and grain of dust.
    public let meteors: CharacterMeteors.Data
    /// The fixed stars (INF-3634): the captain's staged look and the constellation's tables, from the desktop owner
    /// (fixedStars.ts); PhoneFixedStars places them.
    public struct FixedStars: Decodable, Sendable {
        public let clearOfOrbitPx, edgePx, rays, sideRay, rayWidth, glow, light: Double
        public let twinkle, twinkleLight, twinkleLength, twinkleRate, lift: Double
        public let joined: Bool
        public let joinLight, joinGap, depth, placeRate, blendRate: Double
        public let corners, rho, jitter: [Double]
        public let stepDeg, narrowStepDeg, roomPx, reachDeg: Double
    }
    public let fixedStars: FixedStars
    public static let shared: CharacterCatalog = {
        // A generated package resource, checked alongside the theme and contract at the phone gate.
        let url = Bundle.module.url(forResource: "PhoneSceneData.generated", withExtension: "json")
            ?? Bundle.main.url(forResource: "PhoneSceneData.generated", withExtension: "json")!
        return try! JSONDecoder().decode(CharacterCatalog.self, from: Data(contentsOf: url))
    }()
}
