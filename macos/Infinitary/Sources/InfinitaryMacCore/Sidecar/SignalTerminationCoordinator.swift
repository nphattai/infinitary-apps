import Darwin
import Foundation
import os

private let noOpSignalHandler: @convention(c) (Int32) -> Void = { _ in }

/// Installs `sigaction` no-op handlers + strongly-retained `DispatchSourceSignal` monitors so
/// `SIGTERM`/`SIGINT` trigger single-fire idempotent teardown on `@MainActor` (or a test executor)
/// while child `Process` spawns inherit `SIG_DFL` across `exec`.
public final class SignalTerminationCoordinator: @unchecked Sendable {
    private struct SavedSignalAction {
        let signal: Int32
        var previousAction: sigaction
    }

    private struct State {
        var isInstalled = false
        var isTriggered = false
        var sources: [any DispatchSourceSignal] = []
        var savedActions: [SavedSignalAction] = []
        var fallbackTimer: (any DispatchSourceTimer)?
    }

    private let signals: [Int32]
    private let fallbackTimeout: TimeInterval?
    private let signalQueue: DispatchQueue
    private let callbackExecutor: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let onFallbackTimeout: (@Sendable () -> Void)?
    private let onTerminate: @Sendable (Int32) -> Void
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public var isTriggered: Bool {
        stateLock.withLock { $0.isTriggered }
    }

    public init(
        signals: [Int32] = [SIGTERM, SIGINT],
        fallbackTimeout: TimeInterval? = nil,
        signalQueue: DispatchQueue = DispatchQueue(label: "com.getinfinitary.mac.signal", qos: .userInitiated),
        callbackExecutor: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil,
        onFallbackTimeout: (@Sendable () -> Void)? = nil,
        onTerminate: @escaping @Sendable (Int32) -> Void
    ) {
        self.signals = signals
        self.fallbackTimeout = fallbackTimeout
        self.signalQueue = signalQueue
        self.callbackExecutor = callbackExecutor ?? { work in
            Task { @MainActor in
                work()
            }
        }
        self.onFallbackTimeout = onFallbackTimeout
        self.onTerminate = onTerminate
    }

    deinit {
        uninstall()
    }

    public func install() {
        var newSources: [any DispatchSourceSignal] = []
        var saved: [SavedSignalAction] = []

        let shouldInstall = stateLock.withLock { state -> Bool in
            guard !state.isInstalled else { return false }
            state.isInstalled = true
            state.isTriggered = false
            return true
        }
        guard shouldInstall else { return }

        for sig in signals {
            var action = sigaction()
            action.__sigaction_u = __sigaction_u(__sa_handler: noOpSignalHandler)
            action.sa_flags = SA_RESTART
            sigemptyset(&action.sa_mask)

            var previous = sigaction()
            sigaction(sig, &action, &previous)
            saved.append(SavedSignalAction(signal: sig, previousAction: previous))

            let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
            source.setEventHandler { [weak self] in
                self?.handleSignal(sig)
            }
            newSources.append(source)
        }

        let finalSaved = saved
        let finalSources = newSources
        let installedAfterCheck = stateLock.withLock { state -> Bool in
            guard state.isInstalled else { return false }
            state.savedActions = finalSaved
            state.sources = finalSources
            return true
        }

        if installedAfterCheck {
            for source in finalSources {
                source.resume()
            }
        } else {
            for source in finalSources {
                source.cancel()
            }
            for item in finalSaved {
                var action = item.previousAction
                sigaction(item.signal, &action, nil)
            }
        }
    }

    public func uninstall() {
        let snapshot = stateLock.withLock { state -> ([any DispatchSourceSignal], [SavedSignalAction], (any DispatchSourceTimer)?) in
            let sources = state.sources
            let saved = state.savedActions
            let timer = state.fallbackTimer
            state.isInstalled = false
            state.sources.removeAll()
            state.savedActions.removeAll()
            state.fallbackTimer = nil
            return (sources, saved, timer)
        }

        snapshot.2?.cancel()
        for source in snapshot.0 {
            source.cancel()
        }
        for item in snapshot.1 {
            var action = item.previousAction
            sigaction(item.signal, &action, nil)
        }
    }

    public func cancelFallbackTimer() {
        let timer = stateLock.withLock { state -> (any DispatchSourceTimer)? in
            let existing = state.fallbackTimer
            state.fallbackTimer = nil
            return existing
        }
        timer?.cancel()
    }

    private func handleSignal(_ sig: Int32) {
        let shouldFire = stateLock.withLock { state -> Bool in
            guard state.isInstalled, !state.isTriggered else { return false }
            state.isTriggered = true
            let sources = state.sources
            state.sources.removeAll()
            for source in sources {
                source.cancel()
            }

            if let fallbackTimeout, fallbackTimeout > 0, let onFallbackTimeout {
                let timer = DispatchSource.makeTimerSource(queue: signalQueue)
                timer.schedule(deadline: .now() + fallbackTimeout)
                timer.setEventHandler { [weak self] in
                    self?.cancelFallbackTimer()
                    onFallbackTimeout()
                }
                state.fallbackTimer = timer
                timer.resume()
            }
            return true
        }

        guard shouldFire else { return }
        callbackExecutor { [onTerminate] in
            onTerminate(sig)
        }
    }

    /// Synchronously terminates and reaps `pid` with a `SIGTERM` grace period followed by `SIGKILL`,
    /// then removes `lockFileURL` if provided. Safe to invoke directly inside `applicationWillTerminate`.
    public static func terminateProcessSynchronously(
        pid: Int32,
        gracePeriodSeconds: TimeInterval = 2.5,
        lockFileURL: URL? = nil
    ) {
        guard pid > 0 else { return }

        if isProcessAliveOrReap(pid) {
            _ = kill(pid, SIGTERM)
            let clock = ContinuousClock()
            let graceDuration = Duration.seconds(max(0, gracePeriodSeconds))
            let deadline = clock.now + graceDuration
            var exited = !isProcessAliveOrReap(pid)

            while !exited && clock.now < deadline {
                usleep(25_000)
                exited = !isProcessAliveOrReap(pid)
            }

            if !exited {
                _ = kill(pid, SIGKILL)
                let killDeadline = clock.now + .milliseconds(500)
                exited = !isProcessAliveOrReap(pid)
                while !exited && clock.now < killDeadline {
                    usleep(25_000)
                    exited = !isProcessAliveOrReap(pid)
                }
            }
        }

        if let lockFileURL {
            try? FileManager.default.removeItem(at: lockFileURL)
        }
    }

    private static func isProcessAliveOrReap(_ pid: Int32) -> Bool {
        var waitStatus: Int32 = 0
        var reaped: pid_t
        repeat {
            reaped = waitpid(pid, &waitStatus, WNOHANG)
        } while reaped == -1 && errno == EINTR

        if reaped > 0 {
            return false
        }
        return kill(pid, 0) == 0
    }
}
