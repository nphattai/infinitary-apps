import Darwin
import Foundation
import InfinitaryKit
import os

/// Polls `<userDataDir>/local-door` on `LocalWindow`'s `[100ms x 100, 250ms, 500ms, 1000ms...]` schedule
/// so `ReadOnlySession.start()` dials immediately without hitting `ReadOnlySession`'s 2s-14s initial backoff.
public enum LocalDoorWaiter {
    public static func delayNanoseconds(forAttempt attempt: Int) -> UInt64 {
        if attempt < 100 { return 100_000_000 }
        if attempt == 100 { return 250_000_000 }
        if attempt == 101 { return 500_000_000 }
        return 1_000_000_000
    }

    public static func waitForDoor(
        in doorDirectory: URL,
        timeout: Duration = .seconds(30),
        reader: @Sendable (URL) -> LocalDoorConfig? = { LocalDoorConfig.read(from: $0) }
    ) async -> LocalDoorConfig? {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var attempt = 0
        while !Task.isCancelled {
            if let config = reader(doorDirectory) {
                return config
            }
            if clock.now >= deadline {
                return nil
            }
            let delay = delayNanoseconds(forAttempt: attempt)
            attempt += 1
            try? await Task.sleep(nanoseconds: delay)
        }
        return nil
    }
}

public enum SidecarState: Equatable, Sendable {
    case idle
    case starting
    case running(pid: Int32)
    case stopping
    case stopped
    case crashed(status: Int32)
    case failed(String)
}

public enum SidecarError: Error, LocalizedError, Sendable {
    case missingRepoRoot
    case missingEntrypoint(URL)
    case doorTimeout

    public var errorDescription: String? {
        switch self {
        case .missingRepoRoot:
            "Repository root could not be located for the Node core sidecar." // i18n-exempt: internal diagnostic
        case .missingEntrypoint(let url):
            "Headless daemon entrypoint missing at \(url.path)." // i18n-exempt: internal diagnostic
        case .doorTimeout:
            "Timed out waiting for Local Door credentials." // i18n-exempt: internal diagnostic
        }
    }
}

/// Launches and supervises the local Node.js 24+ headless core daemon (`out/headless/daemonMain.mjs` or `src/headless/daemon.ts`).
@MainActor @Observable
public final class SidecarSupervisor {
    public private(set) var state: SidecarState = .idle
    public private(set) var recentLogs: [String] = []
    public private(set) var lastDoorConfig: LocalDoorConfig?
    public private(set) var lastExtraEnvironment: [String: String] = [:]
    internal private(set) var launchGeneration: UInt64 = 0

    @ObservationIgnored private nonisolated(unsafe) var childProcess: Process?
    @ObservationIgnored private nonisolated(unsafe) var readyFileURL: URL?
    @ObservationIgnored private nonisolated(unsafe) var closeActivePipes: (@Sendable () -> Void)?
    private var waiterTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var stoppingIntentionally = false
    private let maxLogLines = 80

    private struct PipeHandleBox: @unchecked Sendable {
        let stdout: FileHandle
        let stderr: FileHandle
    }

    internal var trackedProcessIdentifier: Int32? {
        childProcess?.processIdentifier
    }

    internal var trackedReadyFileURL: URL? {
        readyFileURL
    }

    internal var onDidEnterStopping: (@MainActor @Sendable () async -> Void)?
    internal var onStartWaitingForActiveStop: (@MainActor @Sendable () -> Void)?

    public init() {}

    deinit {
        closeActivePipes?()
        if let childProcess, childProcess.isRunning {
            childProcess.terminate()
        }
        if let readyFileURL {
            try? FileManager.default.removeItem(at: readyFileURL)
        }
    }

    public static func resolveEntrypoint(in repoRoot: URL, fileManager: FileManager = .default) throws -> URL {
        let compiled = repoRoot.appendingPathComponent("out/headless/daemonMain.mjs", isDirectory: false)
        if fileManager.fileExists(atPath: compiled.path) {
            return compiled
        }
        let source = repoRoot.appendingPathComponent("src/headless/daemon.ts", isDirectory: false)
        if fileManager.fileExists(atPath: source.path) {
            return source
        }
        throw SidecarError.missingEntrypoint(compiled)
    }

    public func start(
        config: AppLaunchConfig,
        extraEnvironment: [String: String] = [:],
        onDoorReady: (@MainActor @Sendable (LocalDoorConfig) -> Void)? = nil
    ) async throws {
        while let activeStop = stopTask {
            onStartWaitingForActiveStop?()
            await activeStop.value
        }

        if case .running = state { return }
        if case .starting = state { return }

        guard let repoRoot = config.repoRoot else {
            state = .failed(SidecarError.missingRepoRoot.localizedDescription)
            throw SidecarError.missingRepoRoot
        }

        let preservedExtra = lastExtraEnvironment.merging(extraEnvironment) { _, new in new }
        lastExtraEnvironment = preservedExtra
        stoppingIntentionally = false
        launchGeneration &+= 1
        let gen = launchGeneration
        state = .starting

        var resolverEnv = ProcessInfo.processInfo.environment
        resolverEnv["INFINITARY_USER_DATA_DIR"] = config.userDataDirectory.path
        resolverEnv["INFINITARY_REPO_ROOT"] = repoRoot.path
        for (k, v) in preservedExtra {
            resolverEnv[k] = v
        }

        let node: ResolvedNodeBinary
        let entrypoint: URL
        do {
            let envSnapshot = resolverEnv
            node = try await Task.detached(priority: .userInitiated) {
                try NodeBinaryResolver.resolve(environment: envSnapshot)
            }.value
            entrypoint = try Self.resolveEntrypoint(in: repoRoot)
            try FileManager.default.createDirectory(at: config.userDataDirectory, withIntermediateDirectories: true)
        } catch {
            if stoppingIntentionally || launchGeneration != gen {
                if stopTask == nil && launchGeneration == gen {
                    state = .stopped
                }
            } else {
                state = .failed(error.localizedDescription)
            }
            throw error
        }

        if stoppingIntentionally || launchGeneration != gen {
            if stopTask == nil && launchGeneration == gen {
                state = .stopped
            }
            return
        }
        lastDoorConfig = nil
        Self.removeStaleDoorIfDead(in: config.localDoorDirectory)

        let readyFile = config.userDataDirectory.appendingPathComponent("sidecar-ready-\(UUID().uuidString).json", isDirectory: false)
        readyFileURL = readyFile

        var args = [
            entrypoint.path,
            "--user-data-dir", config.userDataDirectory.path,
            "--app-dir", repoRoot.path,
            "--ready-file", readyFile.path,
            "--started-by-command",
        ]
        if config.isolated {
            args.append("--isolated")
        }

        var env = resolverEnv
        for (k, v) in preservedExtra {
            env[k] = v
        }

        let process = Process()
        process.executableURL = node.url
        process.arguments = args
        process.currentDirectoryURL = repoRoot
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let pipes = PipeHandleBox(stdout: stdoutPipe.fileHandleForReading, stderr: stderrPipe.fileHandleForReading)
        let pipeClosed = OSAllocatedUnfairLock(initialState: false)
        let closePipes: @Sendable () -> Void = {
            let shouldClose = pipeClosed.withLock { already -> Bool in
                if already { return false }
                already = true
                return true
            }
            guard shouldClose else { return }
            pipes.stdout.readabilityHandler = nil
            pipes.stderr.readabilityHandler = nil
            try? pipes.stdout.close()
            try? pipes.stderr.close()
        }
        closeActivePipes = closePipes

        attachLogReader(stdoutPipe.fileHandleForReading)
        attachLogReader(stderrPipe.fileHandleForReading)

        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            closePipes()
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.launchGeneration == gen, self.childProcess === finished else { return }
                self.waiterTask?.cancel()
                self.waiterTask = nil
                self.closeActivePipes = nil
                self.childProcess = nil
                self.cleanupReadyFile()
                if self.stoppingIntentionally {
                    self.state = .stopped
                } else {
                    self.state = .crashed(status: status)
                }
            }
        }

        do {
            try process.run()
            childProcess = process
            state = .running(pid: process.processIdentifier)
        } catch {
            closePipes()
            closeActivePipes = nil
            cleanupReadyFile()
            state = .failed(error.localizedDescription)
            throw error
        }

        waiterTask?.cancel()
        let doorDir = config.localDoorDirectory
        waiterTask = Task { [weak self] in
            let door = await LocalDoorWaiter.waitForDoor(in: doorDir, timeout: .seconds(30))
            await MainActor.run {
                guard let self, !Task.isCancelled, self.launchGeneration == gen else { return }
                if let door {
                    self.lastDoorConfig = door
                    onDoorReady?(door)
                } else if case .running = self.state {
                    self.state = .failed(SidecarError.doorTimeout.localizedDescription)
                }
            }
        }
    }

    public func stop(gracePeriod: Duration = .seconds(3)) async {
        if let activeStop = stopTask {
            await activeStop.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.stopTask = nil }
            self.waiterTask?.cancel()
            self.waiterTask = nil
            self.stoppingIntentionally = true
            let targetGeneration = self.launchGeneration
            let targetClosePipes = self.closeActivePipes
            guard let process = self.childProcess else {
                targetClosePipes?()
                self.closeActivePipes = nil
                self.cleanupReadyFile()
                self.lastDoorConfig = nil
                self.state = .stopped
                return
            }
            self.state = .stopping
            if let onDidEnterStopping = self.onDidEnterStopping {
                await onDidEnterStopping()
            }
            let pid = process.processIdentifier
            if process.isRunning {
                kill(pid, SIGTERM)
                let deadline = ContinuousClock.now + gracePeriod
                while process.isRunning, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if process.isRunning {
                    kill(pid, SIGKILL)
                    while process.isRunning {
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                }
            }
            targetClosePipes?()
            guard self.launchGeneration == targetGeneration else { return }
            self.closeActivePipes = nil
            if self.childProcess === process {
                self.childProcess = nil
            }
            self.cleanupReadyFile()
            self.lastDoorConfig = nil
            self.state = .stopped
        }
        stopTask = task
        await task.value
    }

    private static func removeStaleDoorIfDead(in doorDirectory: URL) {
        guard let existing = LocalDoorConfig.read(from: doorDirectory),
              let pid = existing.run?.pid,
              pid > 0 else {
            return
        }
        let alive = kill(Int32(pid), 0) == 0 || errno != ESRCH
        if !alive {
            try? FileManager.default.removeItem(at: doorDirectory)
        }
    }

    private func cleanupReadyFile() {
        if let readyFileURL {
            try? FileManager.default.removeItem(at: readyFileURL)
            self.readyFileURL = nil
        }
    }

    func attachLogReader(_ handle: FileHandle) {
        handle.readabilityHandler = { [weak self] fileHandle in
            let data = fileHandle.availableData
            if data.isEmpty {
                fileHandle.readabilityHandler = nil
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.recentLogs.append(contentsOf: lines)
                if self.recentLogs.count > self.maxLogLines {
                    self.recentLogs.removeFirst(self.recentLogs.count - self.maxLogLines)
                }
            }
        }
    }
}
