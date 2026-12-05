#if DEBUG
import Foundation
import SwiftUI

private struct CharacterEvidenceSource: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    public var characterEvidenceSource: String {
        get { self[CharacterEvidenceSource.self] }
        set { self[CharacterEvidenceSource.self] = newValue }
    }
}

/// Observe only the named visible Canvas and drawing scope, never another window or its nested painter.
/// Release builds contain neither this buffer nor its drawing calls.
public final class CharacterFrameMetrics: @unchecked Sendable {
    public static let shared = CharacterFrameMetrics()
    public init() {}
    public enum Drawing: Sendable, Equatable { case character, scene }
    public struct Frame: Sendable {
        public let timestamp: Double
        public let work: Double
        public let mode: String
        public let heat: Double
        public let rotation: Double
    }
    private let lock = NSLock()
    private var source: String?
    private var drawing: Drawing = .character
    private var frames: [Frame] = []

    public func start(source: String, drawing: Drawing = .character) {
        lock.lock(); defer { lock.unlock() }
        frames = []; self.source = source; self.drawing = drawing
    }
    public func record(start: Double, source: String, mode: String, heat: Double, rotation: Double, drawing: Drawing = .character) {
        let end = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        if self.source == source && self.drawing == drawing {
            frames.append(Frame(timestamp: start, work: end - start, mode: mode, heat: heat, rotation: rotation))
        }
    }
    /// How many frames the named drawing has recorded since `start`, without ending the reading.
    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return frames.count
    }
    public func finish() -> [Frame] {
        lock.lock(); defer { lock.unlock() }
        source = nil
        let result = frames; frames = []
        return result
    }
}
#endif
