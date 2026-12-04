import Foundation

extension ReadOnlySession {
    /// INF-2668: 2, 4, 8 s and so on between failed rounds, each up to a quarter longer at random, never past
    /// `longestWait`. A reopen or a change of network still ends the wait at once.
    static func wait(after attempt: Int, random: Double = Double.random(in: 1...1.25)) -> Duration {
        let doubling = pow(2, Double(min(max(attempt, 1), 5)))
        return .milliseconds(Int(min(longestWait, doubling * random) * 1000))
    }

    struct Dialed: @unchecked Sendable {
        let address: String
        let transport: PinnedTransport?
        let socket: any PhoneSocket
    }

    enum Dial: Sendable {
        case opened(Dialed)
        case failed(status: Int?)
        case timedOut
    }

    struct Attempt: Sendable {
        let address: String
        let transport: PinnedTransport
        let delay: Duration
    }

    nonisolated static func open(_ attempt: Attempt) async -> Dial {
        if attempt.delay > .zero { try? await Task.sleep(for: attempt.delay) }
        if Task.isCancelled { attempt.transport.close(); return .failed(status: nil) }
        guard let socket = try? attempt.transport.socket(at: attempt.address) else {
            attempt.transport.close(); return .failed(status: nil)
        }
        do {
            try await attempt.transport.opened()
            return .opened(Dialed(address: attempt.address, transport: attempt.transport, socket: socket))
        } catch {
            return .failed(status: (socket.response as? HTTPURLResponse)?.statusCode)
        }
    }
}
