import Darwin
import Foundation
import InfinitaryKit
import os
import Testing
@testable import InfinitaryMacCore

nonisolated(unsafe) private var testUsr2SentinelHits: sig_atomic_t = 0
private let testUsr2SentinelHandler: @convention(c) (Int32) -> Void = { _ in
    testUsr2SentinelHits += 1
}

@Suite("F12 Sidecar & Local Door")
struct SidecarAndLocalDoorTests {
    @Test func localDoorWaiterScheduleMatchesLocalWindowAndDetectsDelayedAppearance() async throws {
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 0) == 100_000_000)
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 99) == 100_000_000)
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 100) == 250_000_000)
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 101) == 500_000_000)
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 102) == 1_000_000_000)

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("door-waiter-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let validPin = String(repeating: "A", count: 43)
        let writeTask = Task {
            try await Task.sleep(for: .milliseconds(250))
            try "127.0.0.1:49222".write(to: tmp.appendingPathComponent("address"), atomically: true, encoding: .utf8)
            try validPin.write(to: tmp.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
            try "local-secret-key".write(to: tmp.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        }

        let start = ContinuousClock.now
        let config = await LocalDoorWaiter.waitForDoor(in: tmp, timeout: .seconds(5))
        let elapsed = ContinuousClock.now - start
        _ = try await writeTask.value

        #expect(config?.address == "127.0.0.1:49222")
        #expect(config?.pin == validPin)
        #expect(elapsed < .seconds(2))
    }

    @Test func externalURLValidatorAllowsHttpsAndLoopbackHttpOnly() {
        #expect(ExternalURLValidator.isAllowed(URL(string: "https://example.com/auth")!))
        #expect(ExternalURLValidator.isAllowed(URL(string: "http://127.0.0.1:1455/callback")!))
        #expect(ExternalURLValidator.isAllowed(URL(string: "http://localhost:8080/cb")!))
        #expect(!ExternalURLValidator.isAllowed(URL(string: "http://example.com/insecure")!))
        #expect(!ExternalURLValidator.isAllowed(URL(string: "file:///etc/passwd")!))
        #expect(!ExternalURLValidator.isAllowed(URL(string: "javascript:alert(1)")!))
    }

    @MainActor
    @Test func pushRoutingAvoidsDoubleSignInLaunchNotifiesMultipleObserversAndBuildsValidUpdateAnswer() throws {
        let doorDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("door-controller-\(UUID().uuidString)", isDirectory: true)
        let controller = LocalDoorController(localDoorDirectory: doorDir)

        var openedURLs: [URL] = []
        controller.onOpenExternalURL = { url in
            openedURLs.append(url)
            return true
        }

        var observedChannels: [String] = []
        let observerId = controller.addPushObserver { channel, _, _ in
            observedChannels.append(channel)
        }

        let signInPayload = try JSONDecoder().decode(
            PhoneJSON.self,
            from: Data(#"{"url":"https://example.com/oauth","id":"s1","port":1455}"#.utf8)
        )
        controller.processPush(channel: LocalDoorPush.appSignInPage.rawValue, payload: signInPayload, replayed: false)
        // appSignInPage is handled exclusively by session.onSignInPage, never duplicated in handlePush
        #expect(openedURLs.isEmpty)
        #expect(observedChannels == [LocalDoorPush.appSignInPage.rawValue])

        let openPagePayload = try JSONDecoder().decode(
            PhoneJSON.self,
            from: Data(#"{"url":"https://example.com/docs"}"#.utf8)
        )
        controller.processPush(channel: LocalDoorPush.appOpenPage.rawValue, payload: openPagePayload, replayed: false)
        #expect(openedURLs == [URL(string: "https://example.com/docs")!])

        controller.removePushObserver(observerId)

        let updateAnswer = LocalDoorController.buildUpdateStatusAnswer(currentVersion: "0.1.0")
        let data = try JSONSerialization.data(withJSONObject: updateAnswer)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["kind"] as? String == "update")
        let status = obj?["status"] as? [String: Any]
        #expect(status?["currentVersion"] as? String == "0.1.0")
        #expect(status?["channel"] as? String == "stable")
        #expect(status?["updateAvailable"] as? Bool == false)
        #expect(status?["upgradeCommand"] as? String == "")
        #expect(status?["latestVersion"] is NSNull)
        #expect(status?["releaseUrl"] is NSNull)
    }

    @MainActor
    @Test func liveHeadlessDaemonRoundTripAndCleanTeardown() async throws {
        guard let repoRoot = AppLaunchConfig.discoverRepoRoot(startingAt: [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
            URL(fileURLWithPath: #filePath),
        ]) else {
            Issue.record("Could not discover repo root from \(#filePath)")
            return
        }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("inf-mac-live-sidecar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let isolatedHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: isolatedHome, withIntermediateDirectories: true)

        let config = AppLaunchConfig(
            userDataDirectory: userData,
            repoRoot: repoRoot,
            besideDoor: false,
            noSidecar: false,
            isolated: true
        )
        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)

        var doorConfig: LocalDoorConfig?
        try await supervisor.start(
            config: config,
            extraEnvironment: [
                "HOME": isolatedHome.path,
                "CFFIXED_USER_HOME": isolatedHome.path,
                "PI_OFFLINE": "1",
            ]
        ) { door in
            doorConfig = door
            controller.startSession()
        }

        let deadline = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < deadline {
            if case .crashed(let status) = supervisor.state {
                Issue.record("Sidecar crashed with status \(status): \(supervisor.recentLogs.joined(separator: "\n"))")
                break
            }
            if case .failed(let msg) = supervisor.state {
                Issue.record("Sidecar failed: \(msg)")
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        #expect(doorConfig != nil)
        #expect(controller.session.contact == "in-reach")
        #expect(controller.session.access == "full")

        let firstRun = try await controller.session.request(.appFirstRun, as: FirstRunView.self)
        #expect(firstRun.gateOpen == true)

        let providers = try await controller.session.request(.authProviders, as: [ProviderView].self)
        #expect(!providers.isEmpty)

        _ = try await controller.session.homeRequest(.ownWindowHere)
        _ = try await controller.session.homeRequest(.ownWindowFocused)

        controller.stopSession()
        await supervisor.stop()

        #expect(supervisor.state == .stopped)
        let lockExists = FileManager.default.fileExists(atPath: userData.appendingPathComponent("running.lock").path)
        #expect(!lockExists)
    }

    @MainActor
    @Test func startWhileStoppingSerializesAndStaleTerminationDoesNotCorruptNextGeneration() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidecar-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let repoRoot = tmp.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoRoot.appendingPathComponent("out/headless", isDirectory: true), withIntermediateDirectories: true)
        try Data("console.log('stub');\n".utf8).write(to: repoRoot.appendingPathComponent("out/headless/daemonMain.mjs"))

        // Slow-exiting node shim: traps SIGTERM for ~0.35s so stop() stays in .stopping long enough for concurrent start()
        let slowNode = tmp.appendingPathComponent("slow-node", isDirectory: false)
        try Data("""
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo "v24.10.0"
          exit 0
        fi
        trap 'sleep 0.35; exit 0' TERM
        echo "slow-node ready pid=$$"
        while :; do sleep 0.05; done
        """.utf8).write(to: slowNode)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowNode.path)

        let config = AppLaunchConfig(
            userDataDirectory: userData,
            repoRoot: repoRoot,
            besideDoor: false,
            noSidecar: false,
            isolated: true
        )
        let supervisor = SidecarSupervisor()
        let env = ["INFINITARY_NODE_BINARY": slowNode.path]

        try await supervisor.start(config: config, extraEnvironment: env)
        guard case .running(let pid1) = supervisor.state else {
            Issue.record("Expected running pid1, got \(supervisor.state)")
            return
        }
        defer {
            if kill(pid1, 0) == 0 { kill(pid1, SIGKILL) }
            if let current = supervisor.trackedProcessIdentifier, kill(current, 0) == 0 {
                kill(current, SIGKILL)
            }
        }

        let readyDeadline = ContinuousClock.now + .seconds(5)
        while !supervisor.recentLogs.contains(where: { $0.contains("slow-node ready") }),
              ContinuousClock.now < readyDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(supervisor.recentLogs.contains(where: { $0.contains("slow-node ready") }))

        // Start stop() and pause deterministically in .stopping until start() queues behind activeStop.
        let (enteredStoppingStream, enteredStoppingYield) = AsyncStream<Void>.makeStream()
        let (releaseStopStream, releaseStopYield) = AsyncStream<Void>.makeStream()
        let (startWaitingStream, startWaitingYield) = AsyncStream<Void>.makeStream()

        supervisor.onDidEnterStopping = {
            enteredStoppingYield.yield()
            var iterator = releaseStopStream.makeAsyncIterator()
            _ = await iterator.next()
        }
        supervisor.onStartWaitingForActiveStop = {
            startWaitingYield.yield()
        }
        defer {
            releaseStopYield.finish()
            enteredStoppingYield.finish()
            startWaitingYield.finish()
            supervisor.onDidEnterStopping = nil
            supervisor.onStartWaitingForActiveStop = nil
        }

        let stopTask = Task { await supervisor.stop(gracePeriod: .seconds(2)) }
        let enteredStopping = await Self.waitForSignal(on: enteredStoppingStream, timeout: .seconds(5))
        #expect(enteredStopping == true)
        #expect(supervisor.state == .stopping)

        let startTask = Task { try await supervisor.start(config: config, extraEnvironment: env) }
        let startQueuedOnStop = await Self.waitForSignal(on: startWaitingStream, timeout: .seconds(5))
        #expect(startQueuedOnStop == true)
        #expect(supervisor.state == .stopping)

        releaseStopYield.yield()
        releaseStopYield.finish()

        await stopTask.value
        try await startTask.value

        guard case .running(let pid2) = supervisor.state else {
            Issue.record("Expected running pid2 after serialized stop+start, got \(supervisor.state)")
            return
        }
        #expect(pid2 != pid1)
        #expect(supervisor.trackedProcessIdentifier == pid2)
        #expect(supervisor.trackedReadyFileURL != nil)
        #expect(kill(pid1, 0) != 0 && errno == ESRCH)
        #expect(kill(pid2, 0) == 0)

        // Allow any late terminationHandler tasks from pid1 to settle; pid2 must remain intact.
        try await Task.sleep(for: .milliseconds(150))
        #expect(supervisor.state == .running(pid: pid2))
        #expect(supervisor.trackedProcessIdentifier == pid2)
        #expect(supervisor.trackedReadyFileURL != nil)

        await supervisor.stop(gracePeriod: .seconds(2))
        #expect(supervisor.state == .stopped)
        #expect(supervisor.trackedProcessIdentifier == nil)
        #expect(supervisor.trackedReadyFileURL == nil)
        #expect(kill(pid2, 0) != 0 && errno == ESRCH)
    }

    @MainActor
    @Test func attachLogReaderClearsReadabilityHandlerOnEOFAndCapturesLines() async throws {
        let supervisor = SidecarSupervisor()
        let pipe = Pipe()
        supervisor.attachLogReader(pipe.fileHandleForReading)
        #expect(pipe.fileHandleForReading.readabilityHandler != nil)

        try pipe.fileHandleForWriting.write(contentsOf: Data("line-one\nline-two\n".utf8))
        try pipe.fileHandleForWriting.close()

        let deadline = ContinuousClock.now + .seconds(2)
        while (supervisor.recentLogs.count < 2 || pipe.fileHandleForReading.readabilityHandler != nil)
            && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(supervisor.recentLogs == ["line-one", "line-two"])
        #expect(pipe.fileHandleForReading.readabilityHandler == nil)
        try? pipe.fileHandleForReading.close()
    }

    @MainActor
    @Test func rapidStartStopInterleavingDoesNotDoubleSpawnOrCorruptState() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidecar-rapid-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let repoRoot = tmp.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoRoot.appendingPathComponent("out/headless", isDirectory: true), withIntermediateDirectories: true)
        try Data("console.log('stub');\n".utf8).write(to: repoRoot.appendingPathComponent("out/headless/daemonMain.mjs"))

        let pidLog = tmp.appendingPathComponent("spawned.pids")
        let nodeShim = tmp.appendingPathComponent("node-shim", isDirectory: false)
        try Data("""
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo "v24.10.0"
          exit 0
        fi
        echo $$ >> "\(pidLog.path)"
        trap 'exit 0' TERM
        while :; do sleep 0.05; done
        """.utf8).write(to: nodeShim)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nodeShim.path)

        let config = AppLaunchConfig(
            userDataDirectory: userData,
            repoRoot: repoRoot,
            besideDoor: false,
            noSidecar: false,
            isolated: true
        )
        let supervisor = SidecarSupervisor()
        let env = ["INFINITARY_NODE_BINARY": nodeShim.path]

        defer {
            if let pidsText = try? String(contentsOf: pidLog, encoding: .utf8) {
                for line in pidsText.split(whereSeparator: \.isNewline) {
                    if let pid = Int32(line), pid > 0, kill(pid, 0) == 0 {
                        kill(pid, SIGKILL)
                    }
                }
            }
        }

        // Trigger sequential rapid start -> stop -> start -> stop without stale crashes
        try await supervisor.start(config: config, extraEnvironment: env)
        guard case .running(let firstPid) = supervisor.state else {
            Issue.record("Expected running state for firstPid")
            return
        }
        await supervisor.stop(gracePeriod: .seconds(1))
        #expect(supervisor.state == .stopped)

        try await supervisor.start(config: config, extraEnvironment: env)
        guard case .running(let secondPid) = supervisor.state else {
            Issue.record("Expected running state for secondPid")
            return
        }
        #expect(firstPid != secondPid)

        // Wait past any delayed pipe/terminationHandler callbacks from firstPid
        try await Task.sleep(for: .milliseconds(100))
        #expect(supervisor.state == .running(pid: secondPid))
        #expect(supervisor.trackedProcessIdentifier == secondPid)

        await supervisor.stop(gracePeriod: .seconds(1))
        #expect(supervisor.state == .stopped)
        #expect(supervisor.trackedProcessIdentifier == nil)
        #expect(kill(firstPid, 0) != 0 && errno == ESRCH)
        #expect(kill(secondPid, 0) != 0 && errno == ESRCH)
    }

    private static func waitForSignal(on stream: AsyncStream<Void>, timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                return await iterator.next() != nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}

@Suite("F12 Signal Termination Coordinator", .serialized)
struct SignalTerminationCoordinatorTests {
    @Test func singleFireIdempotencyAndUninstallRestoresPriorSigaction() async throws {
        var originalAction = sigaction()
        sigaction(SIGUSR2, nil, &originalAction)
        defer {
            sigaction(SIGUSR2, &originalAction, nil)
        }

        testUsr2SentinelHits = 0
        var sentinelAction = sigaction()
        sentinelAction.__sigaction_u = __sigaction_u(__sa_handler: testUsr2SentinelHandler)
        sentinelAction.sa_flags = SA_RESTART
        sigemptyset(&sentinelAction.sa_mask)
        sigaction(SIGUSR2, &sentinelAction, nil)

        let received = OSAllocatedUnfairLock<[Int32]>(initialState: [])
        let coordinator = SignalTerminationCoordinator(
            signals: [SIGUSR2],
            onTerminate: { sig in
                received.withLock { $0.append(sig) }
            }
        )
        coordinator.install()
        defer { coordinator.uninstall() }

        // Deliver SIGUSR2 multiple times; coordinator must fire exactly once.
        for _ in 0..<3 {
            kill(getpid(), SIGUSR2)
            try await Task.sleep(for: .milliseconds(25))
        }

        let deadline = ContinuousClock.now + .seconds(2)
        while received.withLock({ $0.count }) < 1 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(coordinator.isTriggered == true)
        #expect(received.withLock { $0 } == [SIGUSR2])
        #expect(testUsr2SentinelHits == 0)

        // Uninstall must restore the prior sigaction handler so subsequent SIGUSR2 hits the sentinel.
        coordinator.uninstall()
        kill(getpid(), SIGUSR2)
        let sentinelDeadline = ContinuousClock.now + .seconds(1)
        while testUsr2SentinelHits == 0 && ContinuousClock.now < sentinelDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(testUsr2SentinelHits >= 1)
        #expect(received.withLock { $0 } == [SIGUSR2])
    }

    @Test func fallbackTimerFiresWhenCallbackStallsAndCancelsWhenUninstalledPromptly() async throws {
        var originalAction = sigaction()
        sigaction(SIGUSR2, nil, &originalAction)
        defer {
            sigaction(SIGUSR2, &originalAction, nil)
        }

        // 1. Stall case: onTerminate does not uninstall -> fallback fires.
        let fallbackHits = OSAllocatedUnfairLock<Int>(initialState: 0)
        let stalledCoordinator = SignalTerminationCoordinator(
            signals: [SIGUSR2],
            fallbackTimeout: 0.08,
            callbackExecutor: { work in
                DispatchQueue.global(qos: .userInitiated).async(execute: work)
            },
            onFallbackTimeout: {
                fallbackHits.withLock { $0 += 1 }
            },
            onTerminate: { _ in
                // Intentionally never uninstalls to simulate hung termination.
            }
        )
        stalledCoordinator.install()
        kill(getpid(), SIGUSR2)

        let stallDeadline = ContinuousClock.now + .seconds(2)
        while fallbackHits.withLock({ $0 }) == 0 && ContinuousClock.now < stallDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        stalledCoordinator.uninstall()
        #expect(fallbackHits.withLock { $0 } == 1)

        // 2. Prompt completion case: uninstall() cancels fallback timer before it fires.
        let promptFallbackHits = OSAllocatedUnfairLock<Int>(initialState: 0)
        let promptTerminated = OSAllocatedUnfairLock<Bool>(initialState: false)
        let promptCoordinator = SignalTerminationCoordinator(
            signals: [SIGUSR2],
            fallbackTimeout: 0.25,
            callbackExecutor: { work in
                DispatchQueue.global(qos: .userInitiated).async(execute: work)
            },
            onFallbackTimeout: {
                promptFallbackHits.withLock { $0 += 1 }
            },
            onTerminate: { _ in
                promptTerminated.withLock { $0 = true }
            }
        )
        promptCoordinator.install()
        kill(getpid(), SIGUSR2)

        let termDeadline = ContinuousClock.now + .seconds(2)
        while !promptTerminated.withLock({ $0 }) && ContinuousClock.now < termDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        promptCoordinator.uninstall()
        try await Task.sleep(for: .milliseconds(350))
        #expect(promptTerminated.withLock { $0 } == true)
        #expect(promptFallbackHits.withLock { $0 } == 0)
    }

    @Test func childProcessResetsSignalDispositionToDefaultAcrossExec() async throws {
        var originalAction = sigaction()
        sigaction(SIGUSR2, nil, &originalAction)
        defer {
            sigaction(SIGUSR2, &originalAction, nil)
        }

        let coordinator = SignalTerminationCoordinator(
            signals: [SIGUSR2],
            onTerminate: { _ in }
        )
        coordinator.install()
        defer { coordinator.uninstall() }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer {
            if child.isRunning {
                kill(child.processIdentifier, SIGKILL)
                child.waitUntilExit()
            }
        }

        try await Task.sleep(for: .milliseconds(50))
        kill(child.processIdentifier, SIGUSR2)
        child.waitUntilExit()

        #expect(child.terminationReason == .uncaughtSignal)
        #expect(child.terminationStatus == SIGUSR2)
    }

    @Test func terminateProcessSynchronouslyReapsCooperativeProcessAndRemovesLockFile() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sync-reap-term-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let lockFile = tmpDir.appendingPathComponent("running.lock", isDirectory: false)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let pid = child.processIdentifier
        defer {
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
                var status: Int32 = 0
                _ = waitpid(pid, &status, 0)
            }
        }
        try "\(pid)\n".write(to: lockFile, atomically: true, encoding: .utf8)

        let clock = ContinuousClock()
        let startedAt = clock.now
        SignalTerminationCoordinator.terminateProcessSynchronously(
            pid: pid,
            gracePeriodSeconds: 2.5,
            lockFileURL: lockFile
        )
        let elapsed = clock.now - startedAt

        #expect(elapsed < .seconds(1))
        #expect(kill(pid, 0) != 0)
        #expect(errno == ESRCH)
        var reapStatus: Int32 = 0
        #expect(waitpid(pid, &reapStatus, WNOHANG) == -1)
        #expect(errno == ECHILD)
        #expect(!FileManager.default.fileExists(atPath: lockFile.path))
    }

    @Test func terminateProcessSynchronouslyEscalatesToSIGKILLForStubbornProcessAndRemovesLockFile() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sync-reap-kill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let lockFile = tmpDir.appendingPathComponent("running.lock", isDirectory: false)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "trap '' TERM; while :; do sleep 0.1; done"]
        try child.run()
        let pid = child.processIdentifier
        defer {
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
                var status: Int32 = 0
                _ = waitpid(pid, &status, 0)
            }
        }
        try "\(pid)\n".write(to: lockFile, atomically: true, encoding: .utf8)

        // Allow /bin/sh to install `trap '' TERM` before sending SIGTERM.
        try await Task.sleep(for: .milliseconds(80))

        let clock = ContinuousClock()
        let startedAt = clock.now
        SignalTerminationCoordinator.terminateProcessSynchronously(
            pid: pid,
            gracePeriodSeconds: 0.2,
            lockFileURL: lockFile
        )
        let elapsed = clock.now - startedAt

        #expect(elapsed < .milliseconds(1500))
        #expect(kill(pid, 0) != 0)
        #expect(errno == ESRCH)
        var reapStatus: Int32 = 0
        #expect(waitpid(pid, &reapStatus, WNOHANG) == -1)
        #expect(errno == ECHILD)
        #expect(!FileManager.default.fileExists(atPath: lockFile.path))
    }
}
