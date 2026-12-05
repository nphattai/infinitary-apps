import Darwin
import Foundation
import InfinitaryKit
import InfinitaryMacCore
import InfinitaryUI
import SwiftUI
import Testing

@Suite("F12 Sidecar & Gate Sandbox-Safe E2E")
@MainActor
struct SidecarAndGateSandboxSafeE2ETests {
    // F12-T1-04
    @Test func firstRunGateThreeChoiceNavigationAndBackFlow() {
        let store = FirstRunGateStore()
        store.applyFirstRun(FirstRunView(gateOpen: true), reduceMotion: true)
        #expect(store.shown == true)
        #expect(store.picked == nil)
        #expect(store.effectiveChoice == nil)

        for choice in [GateChoice.here, .another, .running] {
            store.pick(choice)
            #expect(store.picked == choice)
            #expect(store.effectiveChoice == choice)
            store.pick(nil)
            #expect(store.picked == nil)
        }

        let host = NSHostingView(rootView: FirstRunGateView(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 820, height: 640)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)

        store.pick(.running)
        store.joinPasteMode = true
        host.layoutSubtreeIfNeeded()
        #expect(store.joinPasteMode == true)
        store.pick(nil)
        #expect(store.joinPasteMode == false)
    }

    // F12-T2-01
    @Test func composerDisabledAndDictationBlockedWhileGated() {
        let composer = ComposerStore()
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let keyMachine = DictationKeyStateMachine()

        composer.isFirstRunGateOpen = true
        composer.updateDraft("cannot send", start: 11, end: 11, kind: .step)
        #expect(composer.sendable == false)
        #expect(composer.placeholder(transcribing: false, dictationEnabled: true) == "connect a subscription first")

        composer.hasFreshCheck = true
        #expect(composer.placeholder(transcribing: false, dictationEnabled: true) == "check your connection first")

        focusRouter.setGateOpen(true)
        dispatcher.dispatch(.focusMainMessage, focusRouter: focusRouter)
        #expect(dispatcher.lastNotice == "Connect a subscription first.")

        keyMachine.mainInputHeld = true
        #expect(keyMachine.handleFlagsChanged(keyCode: DictationKey.altRight.keyCode, modifierFlags: [.option]) == .none)
    }

    // F12-T2-02
    @Test func partialLocalDoorFilesMismatchedRunAndExternalURLGuard() throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-door-partial")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let doorDir = LocalDoorConfig.doorDirectory(in: tmp)
        try FileManager.default.createDirectory(at: doorDir, withIntermediateDirectories: true)

        let validPin = String(repeating: "A", count: 43)
        try "127.0.0.1:48123".write(to: doorDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        try validPin.write(to: doorDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
        try #"{"pid":12345,"startedAt":"2026-12-04T00:00:00Z"}"#.write(
            to: doorDir.appendingPathComponent("run"),
            atomically: true,
            encoding: .utf8
        )

        // Missing key -> not ready
        #expect(LocalDoorConfig.read(from: doorDir) == nil)

        // Add key -> valid config with matching run
        try "secret-door-key".write(to: doorDir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        let readValid = LocalDoorConfig.read(from: doorDir)
        #expect(readValid?.address == "127.0.0.1:48123")
        #expect(readValid?.run?.pid == 12_345)

        // Invalid non-loopback address rejected
        try "192.168.1.10:48123".write(to: doorDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        #expect(LocalDoorConfig.read(from: doorDir) == nil)

        // Invalid pin length rejected
        try "127.0.0.1:48123".write(to: doorDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        try "short".write(to: doorDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
        #expect(LocalDoorConfig.read(from: doorDir) == nil)

        // ExternalURLValidator allows https & loopback http only
        #expect(ExternalURLValidator.isAllowed(URL(string: "https://example.com/auth")!) == true)
        #expect(ExternalURLValidator.isAllowed(URL(string: "http://127.0.0.1:8080/cb")!) == true)
        #expect(ExternalURLValidator.isAllowed(URL(string: "http://example.com/insecure")!) == false)
        #expect(ExternalURLValidator.isAllowed(URL(string: "file:///etc/passwd")!) == false)
    }

    // F12-T2-04
    @Test func unroutableAccountAndFreshCheckFailureKeepGateOpen() async {
        let transport = MockFirstRunTransport()
        let failingAccount = AccountView(
            id: "acc-custom-1",
            providerId: "custom",
            kind: "api_key",
            label: "Custom Endpoint",
            enabled: true,
            connected: false
        )
        let fresh = FreshCheck(
            accountId: "acc-custom-1",
            label: "Custom Endpoint",
            models: ["model-alpha"]
        )
        transport.accounts = [failingAccount]
        transport.firstRun = FirstRunView(gateOpen: true, freshCheck: fresh)
        transport.customCheck = CustomApiCheckView(
            accountId: "acc-custom-1",
            label: "Custom Endpoint",
            models: [CustomApiModelCheck(id: "model-alpha", failure: "Connection refused")]
        )

        let store = FirstRunGateStore(transport: transport)
        await store.refresh(reduceMotion: true)
        #expect(store.isOpen == true)
        #expect(store.accounts.count == 1)
        #expect(store.firstRun.freshCheck?.accountId == "acc-custom-1")
        #expect(store.effectiveChoice == nil)

        await store.recheckFresh(fresh)
        #expect(transport.recheckedIDs == ["acc-custom-1"])
        #expect(store.freshCheckError?.contains("Connection refused") == true)
        #expect(store.isOpen == true)
    }

    // F12-T2-05
    @Test func narrowStageAndMidDissolveReopenResetGateCleanly() async {
        let store = FirstRunGateStore()
        store.applyFirstRun(FirstRunView(gateOpen: true), reduceMotion: false)
        store.pick(.another)

        let narrowHost = NSHostingView(rootView: FirstRunGateView(store: store))
        narrowHost.frame = NSRect(x: 0, y: 0, width: 600, height: 680)
        narrowHost.layoutSubtreeIfNeeded()
        #expect(narrowHost.fittingSize.width > 0)

        // Closing transitions to dissolving before 700ms finishes
        store.applyFirstRun(FirstRunView(gateOpen: false), reduceMotion: false)
        #expect(store.dissolving == true)
        #expect(store.shown == true)

        // Reopening mid-dissolve cancels dissolve and restores shown
        store.applyFirstRun(FirstRunView(gateOpen: true), reduceMotion: false)
        #expect(store.dissolving == false)
        #expect(store.shown == true)

        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.shown == true)
    }

    // F12-T2-06
    @Test func nodeBinaryMinimumVersionAndMissingEntrypointFailures() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-node-resolve")
        defer { try? FileManager.default.removeItem(at: tmp) }

        #expect(NodeBinaryResolver.minimumMajor == 24)
        let fakeNode = tmp.appendingPathComponent("node-old")
        try "#!/bin/sh\necho v20.11.0\n".write(to: fakeNode, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeNode.path)

        #expect(throws: NodeBinaryResolverError.self) {
            _ = try NodeBinaryResolver.resolve(
                environment: ["INFINITARY_NODE_BINARY": fakeNode.path],
                realHomeOverride: tmp,
                probeVersion: { _ in "v20.11.0" }
            )
        }

        let resolved24 = try NodeBinaryResolver.resolve(
            environment: ["INFINITARY_NODE_BINARY": fakeNode.path],
            realHomeOverride: tmp,
            probeVersion: { _ in "v24.23.0" }
        )
        #expect(resolved24.version.major == 24)

        // Missing repo root fails cleanly without spawning or looping
        let supervisor = SidecarSupervisor()
        let config = AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true)
        await #expect(throws: SidecarError.self) {
            try await supervisor.start(config: config)
        }
        if case .failed = supervisor.state {
            // Expected
        } else {
            Issue.record("Expected SidecarSupervisor.state == .failed when repoRoot is nil")
        }
    }

    // F12-T2-07
    @Test func ephemeralInMemoryIdentityAndIsolatedAppConfigTouchZeroUserState() throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-isolated-cfg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)

        let identity = try PhoneIdentity.inMemory()
        let pin = PhoneIdentity.pin(of: identity.certificate)
        #expect(pin?.count == 43)

        let config = AppLaunchConfig.fromEnvironment(
            arguments: ["InfinitaryMac", "--user-data-dir", userData.path, "--isolated"],
            environment: [
                "HOME": fakeHome.path,
                "CFFIXED_USER_HOME": fakeHome.path,
            ],
            currentDirectory: tmp,
            bundleURL: tmp
        )
        #expect(config.userDataDirectory == userData.standardizedFileURL)
        #expect(config.localDoorDirectory == userData.appendingPathComponent("local-door", isDirectory: true).standardizedFileURL)
        #expect(config.isolated == true)
        #expect(config.defaultsSuiteName != nil)
        #expect(config.voiceModelCacheDirectory == userData.appendingPathComponent("models/whisperkit", isDirectory: true).standardizedFileURL)
    }
}

@Suite("F12 Sidecar & Gate Live Loopback E2E", .serialized)
@MainActor
struct SidecarAndGateLiveE2ETests {
    // F12-T1-01
    @Test func isolatedSidecarLaunchAndCleanSigtermQuitReaping() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Could not locate repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f12-t1-01")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        let fakePi = fakeHome.appendingPathComponent(".pi", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakePi, withIntermediateDirectories: true)
        let sentinel = fakePi.appendingPathComponent("sentinel.txt")
        try "keep".write(to: sentinel, atomically: true, encoding: .utf8)

        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let supervisor = SidecarSupervisor()
        let localDoor = LocalDoorController(userDataDirectory: userData)

        try await supervisor.start(
            config: config,
            extraEnvironment: [
                "HOME": fakeHome.path,
                "CFFIXED_USER_HOME": fakeHome.path,
                "PI_OFFLINE": "1",
            ]
        ) { _ in
            localDoor.startSession()
        }

        let deadline = ContinuousClock.now + .seconds(25)
        while localDoor.session.contact != "in-reach", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(localDoor.session.contact == "in-reach")
        #expect(FileManager.default.fileExists(atPath: config.localDoorDirectory.appendingPathComponent("key").path))

        localDoor.stopSession()
        await supervisor.stop()
        #expect(supervisor.state == .stopped)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "keep")
    }

    // F12-T1-02
    @Test func localDoorWaiterBackoffPollingAndMacOSHelloAdmission() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f12-t1-02")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let doorDir = LocalDoorConfig.doorDirectory(in: tmp)
        try FileManager.default.createDirectory(at: doorDir, withIntermediateDirectories: true)

        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 0) == 100_000_000)
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 100) == 250_000_000)
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 101) == 500_000_000)
        #expect(LocalDoorWaiter.delayNanoseconds(forAttempt: 102) == 1_000_000_000)

        let validPin = String(repeating: "B", count: 43)
        try "127.0.0.1:49001".write(to: doorDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        try validPin.write(to: doorDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)

        Task {
            try? await Task.sleep(for: .milliseconds(350))
            try? "delayed-key".write(to: doorDir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        }
        let waited = await LocalDoorWaiter.waitForDoor(in: doorDir, timeout: .seconds(5))
        #expect(waited?.key == "delayed-key")

        // Verify live hello admission over Local Door
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let liveData = tmp.appendingPathComponent("live", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: liveData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: liveData)
        try await supervisor.start(
            config: AppLaunchConfig(userDataDirectory: liveData, repoRoot: repoRoot, isolated: true),
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer {
            controller.stopSession()
        }

        let deadline = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")
        #expect(controller.session.access == "full")
        let presence = try await controller.session.homeRequest(.presenceGet)
        #expect(presence != .null)
        await supervisor.stop()
    }

    // F12-T1-03
    @Test func sidecarMidSessionSigkillCrashDetectionAndExplicitRestartRecovery() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f12-t1-03")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer(replyText: "Recovered reply")
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let extraEnv = ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]

        try await supervisor.start(config: config, extraEnvironment: extraEnv) { _ in
            controller.startSession()
        }

        let reach1 = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")

        guard case .running(let pid) = supervisor.state else {
            Issue.record("Expected running sidecar PID")
            return
        }
        kill(pid, SIGKILL)

        let crashDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < crashDeadline {
            if case .crashed = supervisor.state { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        if case .crashed = supervisor.state {
            // Expected
        } else {
            Issue.record("Expected .crashed state after SIGKILL, got \(supervisor.state)")
        }

        try await controller.restartSidecar(supervisor: supervisor, config: config, extraEnvironment: extraEnv)
        let reach2 = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")

        controller.stopSession()
        await supervisor.stop()
        #expect(supervisor.state == .stopped)
    }

    // F12-T1-05
    @Test func mockProviderCompletionDissolvesGateAndUnlocksComposer() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f12-t1-05")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let gateStore = FirstRunGateStore(transport: LocalDoorFirstRunTransport(controller: controller))
        let composer = ComposerStore(transport: LocalDoorComposerTransport(session: controller.session))

        try await supervisor.start(
            config: AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true),
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        await gateStore.refresh(reduceMotion: true)
        #expect(gateStore.isOpen == true)
        composer.isFirstRunGateOpen = gateStore.isOpen
        #expect(composer.sendable == false)

        // Connect MockProvider via Local Door and verify gate closes and dissolves over 700ms
        let mock = try LoopbackMockProviderServer()
        defer { mock.stop() }
        try await connectMockProviderViaLocalDoor(controller: controller, mock: mock)

        let closeDeadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < closeDeadline {
            await gateStore.refresh(reduceMotion: false)
            if !gateStore.isOpen { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(gateStore.isOpen == false)
        #expect(gateStore.dissolving == true || gateStore.shown == false)

        try await Task.sleep(for: .milliseconds(850))
        #expect(gateStore.shown == false)
        #expect(gateStore.picked == nil)
        composer.isFirstRunGateOpen = gateStore.isOpen
        composer.updateDraft("Ready to sail", start: 13, end: 13, kind: .step)
        #expect(composer.sendable == true)

        await supervisor.stop()
    }

    // F12-T1-06
    @Test func preSeededMockProviderProfileSkipsFirstRunGate() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f12-t1-06")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer()
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let gateStore = FirstRunGateStore(transport: LocalDoorFirstRunTransport(controller: controller))

        try await supervisor.start(
            config: AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true),
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        await gateStore.refresh(reduceMotion: true)
        #expect(gateStore.isOpen == false)
        #expect(gateStore.shown == false)

        await supervisor.stop()
    }

    // F12-T2-03
    @Test func gateIsDerivedRemovingLastRoutableModelReopensGateAfresh() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f12-t2-03")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer()
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let gateStore = FirstRunGateStore(transport: LocalDoorFirstRunTransport(controller: controller))

        try await supervisor.start(
            config: AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true),
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        await gateStore.refresh(reduceMotion: true)
        #expect(gateStore.isOpen == false)

        // Remove providers in models.json -> gate reopens afresh with picked == nil
        let emptyModels = userData.appendingPathComponent("auth/models.json", isDirectory: false)
        try #"{"providers":{}}"#.write(to: emptyModels, atomically: true, encoding: .utf8)
        _ = try? await controller.session.request(.quotaRefresh)

        let reopenDeadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < reopenDeadline {
            await gateStore.refresh(reduceMotion: true)
            if gateStore.isOpen { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(gateStore.isOpen == true)
        #expect(gateStore.shown == true)
        #expect(gateStore.picked == nil)

        await supervisor.stop()
    }
}
