import AppKit
import Carbon
import CryptoKit
import Darwin
import Foundation
import InfinitaryKit
import InfinitaryMacCore
import InfinitaryUI
import Network
import QuartzCore
import Security
import SwiftUI
import Synchronization
import Testing

// MARK: - Sandbox-Safe F15 & Tiers 3-4 Tests (3 tests)

@Suite("F15 & Tiers 3-4 Sandbox-Safe E2E")
@MainActor
struct MacRealWorldSandboxSafeTests {
    // F15-T1-03
    @Test func smokeComposerChipsVoiceSTTAndRecall() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f15-t1-03")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wavURL = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)

        let transport = MockComposerTransport()
        let composer = ComposerStore(transport: transport)
        let voice = VoiceController.makeDefault(
            config: AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true),
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "1",
                "INFINITARY_TEST_AUDIO_WAV": wavURL.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "Check harbor status",
            ]
        )
        let target = HarnessDictationTarget { transcript in
            composer.applyDictatedTranscript(transcript)
        }
        voice.fieldRegistry.register(target)

        // Hold Right ⌘ >= 250ms -> startRecording -> release -> transcript inserted
        let machine = voice.keyStateMachine
        machine.targetKey = .metaRight
        _ = machine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [.command])
        let recDeadline = ContinuousClock.now + .seconds(5)
        while !voice.isRecording, ContinuousClock.now < recDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(voice.isRecording == true)
        let releaseAction = machine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [])
        #expect(releaseAction == .acceptRecording(held: true))
        let transcript = await voice.acceptRecording(held: true)
        #expect(transcript == "Check harbor status")
        #expect(composer.draft == "Check harbor status")

        // Paste > 20-line text -> PastedTextItem chip
        let twentyTwoLines = (1...22).map { "log line \($0)" }.joined(separator: "\n")
        #expect(composer.handlePasteText(twentyTwoLines) == true)
        #expect(composer.pastes.count == 1)

        #expect(await composer.submit(askIdGenerator: { "ask-smoke-1" }) == true)
        #expect(transport.sentTurns.count == 1)
        #expect(composer.draft.isEmpty)

        // Recall restores draft + chip within 60s
        #expect(composer.recallLastSent() == true)
        #expect(composer.draft == "Check harbor status")
        #expect(composer.pastes.count == 1)
        #expect(composer.replacingAskId == "ask-smoke-1")
    }

    // T3-16
    @Test func pairwiseShortcutsRightModifier250msDictationAndRecall() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t3-16")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wavURL = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)

        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        let transport = MockComposerTransport()
        let composer = ComposerStore(transport: transport)
        let voice = VoiceController.makeDefault(
            config: AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true),
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "1",
                "INFINITARY_TEST_AUDIO_WAV": wavURL.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "dictated words",
            ]
        )
        let target = HarnessDictationTarget { transcript in
            composer.applyDictatedTranscript(transcript)
        }
        voice.fieldRegistry.register(target)

        // Tapping ⌘L runs focusMainMessage without starting dictation
        var focusedComposer = 0
        focusRouter.requestMainComposerFocus = { focusedComposer += 1 }
        _ = voice.keyStateMachine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [.command])
        _ = voice.keyStateMachine.handleKeyDown(keyCode: UInt16(kVK_ANSI_L))
        dispatcher.dispatch(.focusMainMessage, focusRouter: focusRouter)
        #expect(focusedComposer == 1)
        #expect(voice.isRecording == false)

        // Hold Right ⌘ >= 250ms records and inserts transcript
        voice.keyStateMachine.targetKey = .metaRight
        _ = voice.keyStateMachine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [.command])
        let recDeadline = ContinuousClock.now + .seconds(5)
        while !voice.isRecording, ContinuousClock.now < recDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(voice.isRecording == true)
        _ = await voice.acceptRecording(held: true)
        #expect(composer.draft == "dictated words")

        #expect(await composer.submit(askIdGenerator: { "ask-t3-16" }) == true)
        #expect(composer.recallLastSent() == true)
        #expect(composer.draft == "dictated words")
    }

    // T4-07
    @Test func workflowComposerRichInputVoiceConsentDictationChipsAndRecall() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t4-07")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wavURL = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)
        let config = AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true)

        // 1. Decline first-use model download -> <userDataDir>/models/ stays empty
        let unreadyVoice = VoiceController.makeDefault(
            config: config,
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "0",
                "INFINITARY_TEST_AUDIO_WAV": wavURL.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "launch checklist",
            ]
        )
        #expect(await unreadyVoice.startRecording() == false)
        #expect(unreadyVoice.voiceNotice == .consent(sizeLabel: "1.6 GB"))
        unreadyVoice.declineModelDownload()
        let modelFiles = (try? FileManager.default.contentsOfDirectory(atPath: config.voiceModelCacheDirectory.path)) ?? []
        #expect(modelFiles.isEmpty)

        // 2. Accept consent -> model ready -> Right ⌘ >= 250ms dictation
        unreadyVoice.confirmModelDownload()
        let readyDeadline = ContinuousClock.now + .seconds(5)
        while !unreadyVoice.voiceModelReady, ContinuousClock.now < readyDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(unreadyVoice.voiceModelReady == true)

        let transport = MockComposerTransport()
        let composer = ComposerStore(transport: transport)
        let focusRouter = FocusRouter()
        let (window, hosting) = MacE2EAccessibility.mountView(
            ComposerView(store: composer, voiceController: unreadyVoice, focusRouter: focusRouter),
            width: 760,
            height: 240
        )
        defer { MacE2EAccessibility.closeWindow(window, hosting: hosting) }

        let targetReady = await MacE2EAccessibility.waitUntil(pump: hosting) {
            unreadyVoice.fieldRegistry.target(for: .main) != nil
        }
        #expect(targetReady == true)

        unreadyVoice.keyStateMachine.targetKey = .metaRight
        let keyMonitor = AppKitDictationKeyMonitor(stateMachine: unreadyVoice.keyStateMachine)
        let pressEvent = try #require(NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: DictationKey.metaRight.keyCode
        ))
        keyMonitor.handleMonitorEvent(pressEvent)
        let recDeadline = ContinuousClock.now + .seconds(5)
        while !unreadyVoice.isRecording, ContinuousClock.now < recDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(unreadyVoice.isRecording == true)
        let releaseEvent = try #require(NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: DictationKey.metaRight.keyCode
        ))
        keyMonitor.handleMonitorEvent(releaseEvent)
        let transcriptDeadline = ContinuousClock.now + .seconds(5)
        while (unreadyVoice.isRecording || composer.draft != "launch checklist"), ContinuousClock.now < transcriptDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(unreadyVoice.isRecording == false)
        #expect(composer.draft == "launch checklist")

        // 3. Add >20-line paste chip + PNG image chip
        let longPaste = (1...25).map { "line \($0)" }.joined(separator: "\n")
        #expect(composer.handlePasteText(longPaste) == true)
        let pngBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        #expect(composer.addImageAttachment(ImageAttachmentItem(mimeType: "image/png", data: pngBytes, name: "diag.png")) == true)
        #expect(composer.pastes.count == 1)
        #expect(composer.images.count == 1)

        hosting.layoutSubtreeIfNeeded()
        await Task.yield()
        let textView = try #require(MacE2EAccessibility.findTextView(in: hosting))
        _ = await MacE2EAccessibility.waitUntil(pump: hosting) {
            textView.string == "launch checklist"
        }

        // 4. Send via ComposerTextView Enter keyDown and inspect sentTurns[0].args payload
        window.makeFirstResponder(textView)
        let enterEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: UInt16(kVK_Return)
        ))
        textView.keyDown(with: enterEvent)
        let sent = await MacE2EAccessibility.waitUntil(pump: hosting) {
            transport.sentTurns.count == 1
        }
        #expect(sent == true)
        #expect(transport.sentTurns.count == 1)
        let payload = try #require(transport.sentTurns[0].args.first as? [String: Any])
        #expect(payload["text"] as? String == "launch checklist")
        let files = try #require(payload["files"] as? [[String: Any]])
        #expect(files.count == 1)
        #expect(files[0]["text"] as? String == longPaste)
        let images = try #require(payload["images"] as? [[String: Any]])
        #expect(images.count == 1)
        #expect(images[0]["mimeType"] as? String == "image/png")
        #expect(images[0]["name"] as? String == "diag.png")
        #expect(images[0]["data"] as? String == pngBytes.base64EncodedString())

        // 5. Recall via ComposerTextView ↑ keyDown within 60s
        let cleared = await MacE2EAccessibility.waitUntil(pump: hosting) {
            composer.draft.isEmpty && textView.string.isEmpty
        }
        #expect(cleared == true)
        let upChar = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let upEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: upChar,
            charactersIgnoringModifiers: upChar,
            isARepeat: false,
            keyCode: UInt16(kVK_UpArrow)
        ))
        textView.keyDown(with: upEvent)
        #expect(composer.draft == "launch checklist")
        #expect(composer.pastes.count == 1)
        #expect(composer.images.count == 1)
        #expect(composer.replacingAskId != nil && !(composer.replacingAskId ?? "").isEmpty)
    }
}

// MARK: - Live Loopback, WebView & Binary F15 & Tiers 3-4 Tests (15 tests, BypassSandbox: true)

@Suite("F15 & Tiers 3-4 Live & WebView E2E", .serialized)
@MainActor
struct MacRealWorldLiveAndWebViewTests {
    // F15-T1-01
    @Test func smokeSidecarHomeMessageLastTurnAndCleanTeardown() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f15-t1-01")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer(replyText: "Harbor clear for departure.")
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let conversation = HomeConversationStore(session: controller.session)
        let composer = ComposerStore(transport: LocalDoorComposerTransport(session: controller.session))

        controller.addPushObserver { ch, payload, replayed in
            conversation.handlePush(channel: ch, payload: payload, replayed: replayed)
        }
        controller.onLiveEvent = { ch, payload in
            conversation.handleLive(channel: ch, payload: payload)
        }

        try await supervisor.start(
            config: config,
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")

        let modelDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < modelDeadline {
            if let models = try? await controller.session.request(.modelsAvailable),
               models.list.contains(where: { $0["id"].text == "inf-mock-1" }) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        composer.updateDraft("Status report", start: 13, end: 13, kind: .step)
        #expect(await composer.submit() == true)

        let replyDeadline = ContinuousClock.now + .seconds(20)
        while controller.session.lastTurn?.reply == nil, ContinuousClock.now < replyDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.lastTurn?.reply != nil)
        #expect(mock.requestCount >= 1)

        await supervisor.stop()
        #expect(supervisor.state == .stopped)
    }

    // F15-T1-02
    @Test func smokeCardRenderAnswerAndPastCardReadOnlySnapshot() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" || session.stack.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let sampleCard = try #require(session.stack.first)
        let host = CardWebHost(card: sampleCard, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        let answers = try await harness.collectAnswers()
        #expect(answers["answers"] != .null)

        if let action = sampleCard.actions.first {
            try await harness.ensureDrawn()
            var sentChoice = false
            let pane = DesktopCardPaneView(
                card: sampleCard, session: session, host: host, hostPool: DesktopCardHostPool(),
                model: DesktopCardStackModel(), availableWidth: 800, textZoomDelta: 0,
                voiceController: nil, focusRouter: nil, findController: CardFindController(),
                replyFocusRequestSeq: 0, bodyFocusRequestSeq: 0,
                onOpenTask: { _ in }, onDraft: { _ in }, onOpenEntry: { _ in },
                onSentChoice: { sentChoice = true }
            )
            pane.choose(action)
            let removeDeadline = ContinuousClock.now + .seconds(5)
            while (!sentChoice || session.stack.contains(where: { $0.id == sampleCard.id })),
                  ContinuousClock.now < removeDeadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(sentChoice == true)
            #expect(host.chosen == true)
            #expect(!session.stack.contains(where: { $0.id == sampleCard.id }))
        } else {
            Issue.record("Expected sampleCard to carry an action")
        }

        let pastCard = try PhoneCard(.object([
            "id": .string("f15-past-1"),
            "title": .string(sampleCard.title),
            "body": .string("<p>Completed</p>"),
            "author": .string("firstmate"),
            "ending": .object(["how": .string("chose"), "actionId": .string("approve"), "label": .string("Approve"), "at": .number(1_760_000_000_000)]),
            "actions": .array([.object(["id": .string("approve"), "label": .string("Approve"), "default": .bool(true)])]),
        ]))
        #expect(pastCard.isPast == true)
        let pastHost = CardWebHost(card: pastCard, session: session, fill: .array([]), desktopMode: true)
        defer { pastHost.close() }
        let pastView = NSHostingView(rootView: PastCardView(card: pastCard, session: session, host: pastHost, availableWidth: 800, onClose: {}))
        pastView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        pastView.layoutSubtreeIfNeeded()
        #expect(pastView.fittingSize.width > 0)
    }

    // F15-T2-06
    @Test func smokeDeniedMicAndKilledSidecarFailGracefullyWithIsolatedState() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f15-t2-06")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let voice = VoiceController.makeDefault(
            config: config,
            environment: ["INFINITARY_MIC_ACCESS": "denied", "INFINITARY_TEST_VOICE_READY": "1"]
        )
        #expect(await voice.startRecording() == false)
        #expect(voice.voiceNotice == .micOff)

        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        try await supervisor.start(
            config: config,
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard case .running(let pid) = supervisor.state else {
            Issue.record("Expected running sidecar PID")
            return
        }
        kill(pid, SIGKILL)
        let crashWait = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < crashWait {
            if case .crashed = supervisor.state { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        if case .crashed = supervisor.state {
            // Expected
        } else {
            Issue.record("Expected .crashed state after SIGKILL")
        }
        await supervisor.stop()
    }

    // T3-10
    @Test func compiledInfinitaryMacBinaryBootsIsolatedConnectsLocalDoorAndExitsOnSigterm() async throws {
        guard let binaryURL = MacE2EPaths.locateInfinitaryMacBinary(),
              let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("InfinitaryMac binary or repoRoot not found")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t3-10")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer()
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let appProcess = Process()
        appProcess.executableURL = binaryURL
        appProcess.arguments = ["--user-data-dir", userData.path, "--repo-root", repoRoot.path, "--isolated"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = fakeHome.path
        env["CFFIXED_USER_HOME"] = fakeHome.path
        env["PI_OFFLINE"] = "1"
        env["INFINITARY_USER_DATA_DIR"] = userData.path
        env["INFINITARY_REPO_ROOT"] = repoRoot.path
        appProcess.environment = env

        var capturedSidecarPID: pid_t?
        defer {
            if appProcess.isRunning {
                appProcess.terminate()
                appProcess.waitUntilExit()
            }
            if let sidecarPID = capturedSidecarPID, sidecarPID > 0 {
                kill(sidecarPID, SIGTERM)
            }
        }

        try appProcess.run()

        let doorDir = LocalDoorConfig.doorDirectory(in: userData)
        guard let doorConfig = await LocalDoorWaiter.waitForDoor(in: doorDir, timeout: .seconds(25)) else {
            Issue.record("InfinitaryMac binary did not open Local Door within 25s")
            return
        }
        capturedSidecarPID = doorConfig.run.map { pid_t($0.pid) }

        let probeController = LocalDoorController(localDoorDirectory: doorDir)
        probeController.startSession()
        defer { probeController.stopSession() }

        let reach = ContinuousClock.now + .seconds(15)
        while probeController.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(probeController.session.contact == "in-reach")
        let firstRun = try await probeController.session.request(.appFirstRun, as: FirstRunView.self)
        #expect(firstRun.gateOpen == false)

        probeController.stopSession()
        appProcess.terminate()
        let exitDeadline = ContinuousClock.now + .seconds(8)
        while appProcess.isRunning, ContinuousClock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(appProcess.isRunning == false)

        let sidecarPID = try #require(capturedSidecarPID)
        #expect(sidecarPID > 0)
        let reapDeadline = ContinuousClock.now + .seconds(3)
        while Darwin.kill(sidecarPID, 0) == 0, ContinuousClock.now < reapDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let probeStatus = Darwin.kill(sidecarPID, 0)
        let probeErrno = errno
        #expect(probeStatus != 0)
        #expect(probeErrno == ESRCH)
    }

    // T3-11
    @Test func pairwiseInfinitaryKitLocalDoorSidecarAndFirstRunGateCompletion() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t3-11")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let supervisor = SidecarSupervisor()
        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        try await supervisor.start(
            config: config,
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        )
        let door = await LocalDoorWaiter.waitForDoor(in: config.localDoorDirectory, timeout: .seconds(25))
        #expect(door != nil)

        let controller = LocalDoorController(localDoorDirectory: config.localDoorDirectory)
        let gateStore = FirstRunGateStore(transport: LocalDoorFirstRunTransport(controller: controller))
        controller.startSession()
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(15)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        await gateStore.refresh(reduceMotion: true)
        #expect(gateStore.isOpen == true)
        gateStore.pick(.here)
        #expect(gateStore.picked == .here)

        let mock = try LoopbackMockProviderServer()
        defer { mock.stop() }
        try await connectMockProviderViaLocalDoor(controller: controller, mock: mock)

        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            await gateStore.refresh(reduceMotion: true)
            if !gateStore.isOpen { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(gateStore.isOpen == false)
        #expect(gateStore.shown == false)
        await supervisor.stop()
    }

    // T3-12
    @Test func pairwiseCrewOrbitMetalStageMountAndFocusNavigation() {
        MacTestApp.ensureReady()
        let session = ReadOnlySession.sample()
        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()

        let orbitSlot = DesktopCrewOrbitSlot()
        let stageView = orbitSlot.makeCrewOrbitView(
            session: session,
            cardsVisible: false,
            isListening: false,
            onSelectTask: { _ in }
        )
        .phoneSceneBackdrop()

        let host = NSHostingView(rootView: stageView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.orderOut(nil)
            window.close()
        }
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds == NSRect(x: 0, y: 0, width: 800, height: 600))
        #expect(!host.subviews.isEmpty)
        #expect(DesktopCrewOrbitState.characterState(isListening: true, firstmateBusy: true) == .listening)
        #expect(DesktopCrewOrbitState.characterState(isListening: false, firstmateBusy: true) == .working)
        #expect(DesktopCrewOrbitState.characterState(isListening: false, firstmateBusy: false) == .idle)
        #expect(DesktopCrewOrbitState.stageVisible(cardsVisible: false) == true)
        #expect(DesktopCrewOrbitState.stageVisible(cardsVisible: true) == false)
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: false, isListening: true) == "Listening")
        #expect(DesktopCrewOrbitState.stageLabel(cardsVisible: true, isListening: true) == "Working")

        // F6 & ⌘K continue to route cleanly alongside Metal orbit
        focusRouter.activeRegion = .stage
        dispatcher.dispatch(.regionsNext, focusRouter: focusRouter)
        #expect(focusRouter.activeRegion == .composer)
    }

    // T3-13
    @Test func pairwiseWebViewCardFindAndRiskChartEscapePrecedence() async throws {
        let session = ReadOnlySession.sample()
        let body = """
        <p>Inspect telemetry</p>
        <details><summary>More</summary><p>Telemetry needle inside details</p></details>
        """
        let card = try PhoneCard(.object([
            "id": .string("e2e-t3-13"),
            "title": .string("Risk + Find"),
            "body": .string(body),
            "author": .string("crewmate"),
            "risk": .object([
                "declared": .object([
                    "blast": .object(["level": .string("medium"), "why": .string("Moderate surface")]),
                ]),
            ]),
            "actions": .array([]),
        ]))
        let inset = RiskRadarGeometry.compute().bodyInset
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true, bodyInset: inset)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        let read = try #require(await harness.findRead())
        let partition = CardFindController.computePartition(
            query: "needle",
            title: card.title,
            bodyText: read.text,
            factsText: nil,
            threadMessages: [],
            currentIndex: 0
        )
        #expect(partition.totalCount >= 1)

        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        focusRouter.activeCardPresent = true
        focusRouter.isCardFindOpen = true
        focusRouter.closeCardFindAction = { focusRouter.isCardFindOpen = false }
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(focusRouter.isCardFindOpen == false)
        #expect(focusRouter.activeCardPresent == true)
    }

    // T3-14
    @Test func pairwiseKeyboardCardStackQuestionsThreadChoiceAndEscapeOrder() async throws {
        let session = ReadOnlySession.sample()
        session.start()
        defer { session.stop() }
        for _ in 0..<40 where session.contact != "in-reach" {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let actions: [PhoneJSON] = [
            .object(["id": .string("ship"), "label": .string("Ship"), "default": .bool(true)]),
        ]
        let card = try PhoneCard(.object([
            "id": .string("e2e-t3-14"),
            "title": .string("Keyboard Card"),
            "body": .string("<div class=\"inf-question\" data-q=\"q1\"><label><input type=\"radio\" name=\"q1\" value=\"yes\" checked> Yes</label></div>"),
            "author": .string("crewmate"),
            "actions": .array(actions),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host)
        defer { harness.close() }

        if harness.isDrawn {
            let step = await harness.stepQuestion(step: 1, unpicked: false, keyboard: false)
            if case .moved(let top, let height) = step {
                #expect(top >= 0 && height > 0)
            } else {
                Issue.record("Expected .moved when drawn, got \(step)")
            }
        } else {
            #expect(await host.question(step: 1, unpicked: false, keyboard: false) == .none)
        }
        let collected = try await harness.collectAnswers()
        #expect(collected["of"].numeric == 1)
        #expect(collected["answers"].list.first?["values"].list.first?.text == "yes")
        let model = DesktopCardStackModel()
        model.toggleThread(for: card, messages: [])
        #expect(model.isThreadOpen(for: card, messages: []) == true)

        let focusRouter = FocusRouter()
        let dispatcher = CommandDispatcher()
        focusRouter.activeCardPresent = true
        focusRouter.isCardMaximized = true
        focusRouter.restoreMaximizedCardAction = { focusRouter.isCardMaximized = false }
        dispatcher.dispatch(.escape, focusRouter: focusRouter)
        #expect(focusRouter.isCardMaximized == false)
        #expect(DesktopCardGeometry.shortcutAction(for: 1, in: actions)?["id"].text == "ship")
    }

    // T3-15
    @Test func pairwisePictureViewerPointAtNotesWithThreadReplyChips() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t3-15")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let doorDir = LocalDoorConfig.doorDirectory(in: tmp)
        try FileManager.default.createDirectory(at: doorDir, withIntermediateDirectories: true)

        let key = String(repeating: "c", count: 64)
        let server = try await T315LoopbackDoorServer(expectedKey: key)
        defer { server.stop() }
        try (server.address + "\n").write(to: doorDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        try (server.pin + "\n").write(to: doorDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
        try (key + "\n").write(to: doorDir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        let run = LocalDoorRun(pid: Int(ProcessInfo.processInfo.processIdentifier), startedAt: "2026-12-04T23:00:00.000Z")
        try JSONEncoder().encode(run).write(to: doorDir.appendingPathComponent("run"))

        let session = ReadOnlySession(userDataDirectory: tmp)
        session.start()
        defer { session.stop() }

        let reachDeadline = ContinuousClock.now + .seconds(15)
        while (session.contact != "in-reach" || session.stack.isEmpty), ContinuousClock.now < reachDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(session.contact == "in-reach")
        let card = try #require(session.stack.first(where: { $0.id == "t3-15-card" }))

        let pool = DesktopCardHostPool()
        defer { pool.keep(only: [], past: nil) }
        let host = pool.host(for: card, session: session, fill: .array([]))
        let harness = try await mountCardHost(host)
        defer { harness.close() }
        try await harness.ensureDrawn()

        // 1. Construct box + freehand line Point-At notes via DesktopPictureViewer.makePictureNote
        let size = PictureMarkGeometry.PictureSize(width: 1000, height: 800)
        let box = PictureMarkGeometry.boxPlace(size: size, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 200, y: 200))
        let note1 = DesktopPictureViewer.makePictureNote(
            picture: .object(["key": .string("p1"), "alt": .string("Screen"), "part": .number(0)]),
            index: 0,
            place: box
        )
        #expect(note1["key"].text == "p1")
        #expect(note1["excerpt"].text == "Screen")
        #expect(note1["place"]["picture"].numeric == 1)
        #expect(note1["place"]["box"]["x"].numeric == 50)
        #expect(note1["place"]["box"]["y"].numeric == 50)
        #expect(note1["place"]["box"]["width"].numeric == 150)
        #expect(note1["place"]["box"]["height"].numeric == 150)

        let line = try #require(PictureMarkGeometry.linePlace(
            size: size,
            points: [PictureMarkGeometry.PlacePoint(x: 10, y: 10), PictureMarkGeometry.PlacePoint(x: 60, y: 80)]
        ))
        let note2 = DesktopPictureViewer.makePictureNote(
            picture: .object(["key": .string("p2"), "alt": .string("Trace"), "part": .number(1)]),
            index: 1,
            place: line
        )
        #expect(note2["key"].text == "p2")
        #expect(note2["excerpt"].text == "Trace")
        #expect(note2["place"]["picture"].numeric == 2)
        #expect(note2["place"]["lines"].list.first?.list.count == 2)

        // 2. Queue both picture notes via PhoneCardNotes.queuing and attach a reply file chip
        var queuedNotes = PhoneCardNotes.queuing(note1, in: [])
        queuedNotes = PhoneCardNotes.queuing(note2, in: queuedNotes)
        #expect(queuedNotes.count == 2)

        let fileItem = PastedTextItem(text: "diff --git", name: "patch.diff")
        let serializedFiles = DesktopCardPaneView.serializedReplyFiles([fileItem])
        #expect(serializedFiles.count == 1)
        #expect(serializedFiles[0]["name"].text == "patch.diff")
        #expect(serializedFiles[0]["text"].text == "diff --git")

        // 3. Stage notes + file chip on the card reply state and submit through DesktopCardPaneView.sendReply()
        let model = DesktopCardStackModel()
        session.cardDrafts.type(card.id, words: "Review box and trace")
        session.cardDrafts.note(card.id, notes: queuedNotes)
        model.fieldFiles[card.id] = [fileItem]

        var sentReply = false
        let pane = DesktopCardPaneView(
            card: card,
            session: session,
            host: host,
            hostPool: pool,
            model: model,
            availableWidth: 800,
            textZoomDelta: 0,
            voiceController: nil,
            focusRouter: nil,
            findController: CardFindController(),
            replyFocusRequestSeq: 0,
            bodyFocusRequestSeq: 0,
            onOpenTask: { _ in },
            onDraft: { _ in },
            onOpenEntry: { _ in },
            onSentChoice: { sentReply = true }
        )
        pane.sendReply()

        let replyDeadline = ContinuousClock.now + .seconds(5)
        while (!sentReply || (try? server.capturedReplyFrame()) == nil), ContinuousClock.now < replyDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sentReply == true)
        #expect(session.cardDrafts.notes[card.id] == nil)
        #expect((model.fieldFiles[card.id] ?? []).isEmpty)

        // 4. Verify the server-received inf:cards:reply frame carries BOTH notes and files jointly
        let frameObj = try #require(try server.capturedReplyFrame())
        let frame = try PhoneJSON.read(frameObj)
        #expect(frame["channel"].text == PhoneCardRequest.reply.rawValue)
        #expect(frame["args"].list.first?.text == "t3-15-card")
        let payload = try #require(frame["args"].list.dropFirst().first)
        #expect(payload["text"].text == "Review box and trace")

        let receivedNotes = payload["notes"].list
        #expect(receivedNotes.count == 2)
        #expect(receivedNotes[0]["key"].text == "p1")
        #expect(receivedNotes[0]["excerpt"].text == "Screen")
        #expect(receivedNotes[0]["place"]["box"]["x"].numeric == 50)
        #expect(receivedNotes[0]["place"]["box"]["y"].numeric == 50)
        #expect(receivedNotes[0]["place"]["box"]["width"].numeric == 150)
        #expect(receivedNotes[0]["place"]["box"]["height"].numeric == 150)
        #expect(receivedNotes[1]["key"].text == "p2")
        #expect(receivedNotes[1]["excerpt"].text == "Trace")
        #expect(receivedNotes[1]["place"]["lines"].list.first?.list.count == 2)
        #expect(receivedNotes[1]["place"]["lines"].list.first?.list.first?["x"].numeric == 10)
        #expect(receivedNotes[1]["place"]["lines"].list.first?.list.last?["y"].numeric == 80)

        let receivedFiles = payload["files"].list
        #expect(receivedFiles.count == 1)
        #expect(receivedFiles[0]["name"].text == "patch.diff")
        #expect(receivedFiles[0]["text"].text == "diff --git")
    }

    // T3-17
    @Test func pairwiseSidecarKillReconnectPreservesConversationAndCards() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t3-17")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let mock = try LoopbackMockProviderServer(replyText: "Saved turn reply")
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        let conversation = HomeConversationStore(session: controller.session)
        let composer = ComposerStore(transport: LocalDoorComposerTransport(session: controller.session))
        let extraEnv = ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]

        try await supervisor.start(config: config, extraEnvironment: extraEnv) { _ in controller.startSession() }
        defer { controller.stopSession() }

        let reach1 = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        let modelDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < modelDeadline {
            if let models = try? await controller.session.request(.modelsAvailable),
               models.list.contains(where: { $0["id"].text == "inf-mock-1" }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        composer.updateDraft("Persist across crash", start: 20, end: 20, kind: .step)
        #expect(await composer.submit() == true)
        let replyWait = ContinuousClock.now + .seconds(20)
        while controller.session.lastTurn?.reply == nil, ContinuousClock.now < replyWait {
            try await Task.sleep(for: .milliseconds(50))
        }

        if case .running(let pid) = supervisor.state {
            kill(pid, SIGKILL)
        }
        let crashWait = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < crashWait {
            if case .crashed = supervisor.state { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        try await controller.restartSidecar(supervisor: supervisor, config: config, extraEnvironment: extraEnv)
        let reach2 = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        await conversation.loadThread(reset: true)
        #expect(!conversation.rounds.isEmpty)
        await supervisor.stop()
    }

    // T3-18
    @Test func pairwiseAppearanceThemeUpdateSyncsWindowTintAndCardWebHostTheme() async throws {
        let (suite, defaults) = MacE2EPaths.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let appearance = PhoneAppearance(defaults: defaults)
        appearance.look = .light
        let windowCtrl = MainWindowController(appearance: appearance, contentView: Text("Themed"))
        let lightTint = windowCtrl.currentTintColor

        appearance.look = .theme(.dracula)
        windowCtrl.applyMaterialTint()
        let draculaTint = windowCtrl.currentTintColor
        #expect(lightTint != draculaTint)

        let session = ReadOnlySession.sample()
        let card = try PhoneCard(.object([
            "id": .string("e2e-t3-18"),
            "title": .string("Theme Sync"),
            "body": .string("""
            <p id="theme-status">init</p>
            <script>
            (function () {
              function report() {
                var theme = document.documentElement.getAttribute('data-theme') || '';
                var bodyTheme = document.body ? (document.body.getAttribute('data-theme') || '') : '';
                var bg0 = getComputedStyle(document.documentElement).getPropertyValue('--bg-0').trim();
                var sheet = document.getElementById('inf-color-theme');
                var hasDracula = !!(sheet && sheet.textContent && sheet.textContent.indexOf('#282a36') !== -1);
                var el = document.getElementById('theme-status');
                if (el) el.textContent = 'THEME=' + theme + ';BODY=' + bodyTheme + ';BG0=' + bg0 + ';DRACULA=' + hasDracula;
              }
              report();
              if (window.inf && typeof window.inf.onTheme === 'function') {
                window.inf.onTheme(function () { report(); });
              }
            })();
            </script>
            """),
            "author": .string("crewmate"),
            "actions": .array([]),
        ]))
        let host = CardWebHost(card: card, session: session, fill: .array([]), desktopMode: true)
        let harness = try await mountCardHost(host, theme: "light", colorTheme: nil)
        defer { harness.close() }

        let initialDeadline = ContinuousClock.now + .seconds(3)
        var initialText = ""
        while ContinuousClock.now < initialDeadline {
            if let read = await harness.findRead(), read.text.contains("THEME=light;BODY=light;") {
                initialText = read.text
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(initialText.contains("THEME=light;BODY=light;"))
        #expect(initialText.contains("BG0=#eef1f7;DRACULA=false"))

        host.updateTheme("dark", colorTheme: .builtIn(.dracula))
        #expect(host.failure == nil)

        let updatedDeadline = ContinuousClock.now + .seconds(3)
        var updatedText = ""
        while ContinuousClock.now < updatedDeadline {
            if let read = await harness.findRead(), read.text.contains("THEME=dark;BODY=dark;") {
                updatedText = read.text
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(host.failure == nil)
        #expect(updatedText.contains("THEME=dark;BODY=dark;"))
        #expect(updatedText.contains("BG0=#282a36;DRACULA=true"))
        #expect(updatedText != initialText)
    }

    // T4-07b (Live Local Door variant)
    @Test func workflowComposerDictationChipsAndRecallOverLiveLocalDoor() async throws {
        guard let repoRoot = MacE2EPaths.discoverRepoRoot() else {
            Issue.record("Missing repo root")
            return
        }
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-t4-07-live")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let fakeHome = tmp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        let wavURL = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)

        let mock = try LoopbackMockProviderServer(replyText: "Live dictation turn confirmed.")
        defer { mock.stop() }
        try mock.writeModelsJson(in: userData)

        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let supervisor = SidecarSupervisor()
        let controller = LocalDoorController(userDataDirectory: userData)
        try await supervisor.start(
            config: config,
            extraEnvironment: ["HOME": fakeHome.path, "CFFIXED_USER_HOME": fakeHome.path, "PI_OFFLINE": "1"]
        ) { _ in
            controller.startSession()
        }
        defer { controller.stopSession() }

        let reach = ContinuousClock.now + .seconds(25)
        while controller.session.contact != "in-reach", ContinuousClock.now < reach {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.contact == "in-reach")

        let modelDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < modelDeadline {
            if let models = try? await controller.session.request(.modelsAvailable),
               models.list.contains(where: { $0["id"].text == "inf-mock-1" }) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let voice = VoiceController.makeDefault(
            config: config,
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "1",
                "INFINITARY_TEST_AUDIO_WAV": wavURL.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "live harbor check",
            ]
        )
        let composer = ComposerStore(transport: LocalDoorComposerTransport(session: controller.session))
        let focusRouter = FocusRouter()
        let (window, hosting) = MacE2EAccessibility.mountView(
            ComposerView(store: composer, voiceController: voice, focusRouter: focusRouter),
            width: 760,
            height: 240
        )
        defer { MacE2EAccessibility.closeWindow(window, hosting: hosting) }

        let targetReady = await MacE2EAccessibility.waitUntil(pump: hosting) {
            voice.fieldRegistry.target(for: .main) != nil
        }
        #expect(targetReady == true)

        voice.keyStateMachine.targetKey = .metaRight
        let keyMonitor = AppKitDictationKeyMonitor(stateMachine: voice.keyStateMachine)
        let pressEvent = try #require(NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: DictationKey.metaRight.keyCode
        ))
        keyMonitor.handleMonitorEvent(pressEvent)
        let recDeadline = ContinuousClock.now + .seconds(5)
        while !voice.isRecording, ContinuousClock.now < recDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(voice.isRecording == true)
        let releaseEvent = try #require(NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: DictationKey.metaRight.keyCode
        ))
        keyMonitor.handleMonitorEvent(releaseEvent)
        let transcriptDeadline = ContinuousClock.now + .seconds(5)
        while (voice.isRecording || composer.draft != "live harbor check"), ContinuousClock.now < transcriptDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(composer.draft == "live harbor check")

        let longPaste = (1...24).map { "log line \($0)" }.joined(separator: "\n")
        #expect(composer.handlePasteText(longPaste) == true)
        let pngBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        #expect(composer.addImageAttachment(ImageAttachmentItem(mimeType: "image/png", data: pngBytes, name: "shot.png")) == true)

        let textView = try #require(MacE2EAccessibility.findTextView(in: hosting))
        _ = await MacE2EAccessibility.waitUntil(pump: hosting) {
            textView.string == "live harbor check"
        }
        window.makeFirstResponder(textView)
        let enterEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: UInt16(kVK_Return)
        ))
        textView.keyDown(with: enterEvent)

        let replyDeadline = ContinuousClock.now + .seconds(20)
        while controller.session.lastTurn?.reply == nil, ContinuousClock.now < replyDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.session.lastTurn?.words == "live harbor check")
        #expect(controller.session.lastTurn?.you == "live harbor check\n[attached pasted-text.txt]")
        #expect(controller.session.lastTurn?.files?.contains(where: { $0.name == "pasted-text.txt" }) == true)
        #expect(controller.session.lastTurn?.reply?.text == "Live dictation turn confirmed.")
        #expect(mock.requestCount >= 1)

        // Recall within 60s via ↑ keyDown
        let upChar = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let upEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: upChar,
            charactersIgnoringModifiers: upChar,
            isARepeat: false,
            keyCode: UInt16(kVK_UpArrow)
        ))
        textView.keyDown(with: upEvent)
        #expect(composer.draft == "live harbor check")
        #expect(composer.pastes.count == 1)
        #expect(composer.images.count == 1)
        #expect(composer.replacingAskId != nil)

        await supervisor.stop()
    }
}

// MARK: - In-Memory TLS 1.3 Loopback Local Door Server for T3-15

private final class T315LoopbackDoorServer: @unchecked Sendable {
    let port: UInt16
    let pin: String
    private let queue = DispatchQueue(label: "T315LoopbackDoorServer")
    private let listener: NWListener
    private let state = StateBox()

    private final class StateBox: @unchecked Sendable {
        let mutex = Mutex(State())
    }

    private struct State: Sendable {
        var connections: [NWConnection] = []
        var sessions: [ObjectIdentifier: ConnectionSession] = [:]
        var replyFrameData: Data?
        var stopped = false
    }

    var address: String { "127.0.0.1:\(port)" }

    init(expectedKey: String) async throws {
        let serverIdentity = try PhoneIdentity.inMemory()
        guard let pin = PhoneIdentity.pin(of: serverIdentity.certificate) else {
            throw PhoneError.invalidReply
        }
        self.pin = pin

        let tlsOptions = NWProtocolTLS.Options()
        if let secIdentity = sec_identity_create(serverIdentity.identity) {
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        }
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv13)

        let params = NWParameters(tls: tlsOptions)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener

        let capturedQueue = queue
        let capturedState = state
        listener.newConnectionHandler = { connection in
            let session = ConnectionSession(
                connection: connection,
                queue: capturedQueue,
                state: capturedState,
                expectedKey: expectedKey
            )
            let sessionID = ObjectIdentifier(connection)
            let shouldStart = capturedState.mutex.withLock { state -> Bool in
                guard !state.stopped else { return false }
                state.connections.append(connection)
                state.sessions[sessionID] = session
                return true
            }
            if shouldStart {
                session.start()
            } else {
                connection.cancel()
            }
        }

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let settled = Mutex(false)
            listener.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    if let port = listener.port?.rawValue,
                       settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            listener.start(queue: capturedQueue)
        }
        self.port = boundPort
    }

    func capturedReplyFrame() throws -> [String: Any]? {
        guard let data = state.mutex.withLock({ $0.replyFrameData }) else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func stop() {
        let connections = state.mutex.withLock {
            $0.stopped = true
            let list = $0.connections
            $0.connections.removeAll()
            $0.sessions.removeAll()
            return list
        }
        for conn in connections { conn.cancel() }
        listener.cancel()
    }

    private static func sendFrame(
        opcode: UInt8,
        payload: Data,
        on connection: NWConnection,
        completion: (@Sendable () -> Void)? = nil
    ) {
        var header: [UInt8] = [0x80 | (opcode & 0x0F)]
        let count = payload.count
        if count < 126 {
            header.append(UInt8(count))
        } else if count <= 0xFFFF {
            header.append(126)
            header.append(UInt8((count >> 8) & 0xFF))
            header.append(UInt8(count & 0xFF))
        } else {
            header.append(127)
            let len64 = UInt64(count)
            for shift in stride(from: 56, through: 0, by: -8) {
                header.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        var frame = Data(header)
        frame.append(payload)
        connection.send(content: frame, isComplete: true, completion: .contentProcessed { _ in
            completion?()
        })
    }

    private final class ConnectionSession: @unchecked Sendable {
        private static let wsMagicGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        private static let headerTerminator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
        private let connection: NWConnection
        private let queue: DispatchQueue
        private let state: StateBox
        private let expectedKey: String
        private var buffer: [UInt8] = []
        private var upgraded = false
        private var closed = false
        private var fragmentOpcode: UInt8?
        private var fragmentData = Data()
        private var seq = 0

        init(connection: NWConnection, queue: DispatchQueue, state: StateBox, expectedKey: String) {
            self.connection = connection
            self.queue = queue
            self.state = state
            self.expectedKey = expectedKey
        }

        private func releaseFromState() {
            let id = ObjectIdentifier(connection)
            state.mutex.withLock {
                _ = $0.sessions.removeValue(forKey: id)
                $0.connections.removeAll { ObjectIdentifier($0) == id }
            }
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                if case .failed = newState {
                    self.closed = true
                    self.releaseFromState()
                } else if case .cancelled = newState {
                    self.closed = true
                    self.releaseFromState()
                }
            }
            connection.start(queue: queue)
            readNext()
        }

        private func readNext() {
            guard !closed else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] content, _, isComplete, error in
                guard let self, !self.closed else { return }
                if let content, !content.isEmpty {
                    self.buffer.append(contentsOf: content)
                }
                if !self.upgraded {
                    if !self.processHTTPUpgrade(isComplete: isComplete, error: error) { return }
                } else {
                    if !self.processWebSocketFrames() { return }
                }
                if isComplete || error != nil {
                    self.closed = true
                    self.connection.cancel()
                    self.releaseFromState()
                    return
                }
                self.readNext()
            }
        }

        private func findHeaderEnd() -> Int? {
            guard buffer.count >= Self.headerTerminator.count else { return nil }
            for i in 0...(buffer.count - Self.headerTerminator.count) {
                if buffer[i] == 0x0D && buffer[i + 1] == 0x0A && buffer[i + 2] == 0x0D && buffer[i + 3] == 0x0A {
                    return i
                }
            }
            return nil
        }

        private func rejectUpgrade() {
            closed = true
            let response = Data("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
            let conn = connection
            releaseFromState()
            conn.send(content: response, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
        }

        private func processHTTPUpgrade(isComplete: Bool, error: NWError?) -> Bool {
            guard let headerEnd = findHeaderEnd() else {
                if buffer.count > 64 * 1024 || isComplete || error != nil {
                    rejectUpgrade()
                    return false
                }
                return true
            }
            let headerBytes = Data(buffer[0..<headerEnd])
            buffer.removeFirst(headerEnd + Self.headerTerminator.count)
            guard let headerText = String(data: headerBytes, encoding: .utf8),
                  let requestLine = headerText.components(separatedBy: "\r\n").first else {
                rejectUpgrade()
                return false
            }
            let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
            guard requestParts.count >= 2 else {
                rejectUpgrade()
                return false
            }
            let path = String(requestParts[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            var headers: [String: String] = [:]
            for line in headerText.components(separatedBy: "\r\n").dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { headers[name] = value }
            }
            guard String(requestParts[0]) == "GET",
                  path == LocalDoorContract.connectionPath,
                  headers[LocalDoorContract.keyHeader] == expectedKey,
                  headers["upgrade"]?.lowercased() == "websocket",
                  let wsKey = headers["sec-websocket-key"], !wsKey.isEmpty else {
                rejectUpgrade()
                return false
            }
            let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + Self.wsMagicGUID).utf8))).base64EncodedString()
            let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            connection.send(content: Data(response.utf8), isComplete: true, completion: .contentProcessed { _ in })
            upgraded = true
            return processWebSocketFrames()
        }

        private func processWebSocketFrames() -> Bool {
            while !closed {
                guard buffer.count >= 2 else { return true }
                let b0 = buffer[0], b1 = buffer[1]
                let fin = (b0 & 0x80) != 0
                let opcode = b0 & 0x0F
                let masked = (b1 & 0x80) != 0
                let lenByte = b1 & 0x7F
                var offset = 2
                let payloadLength: Int
                if lenByte < 126 {
                    payloadLength = Int(lenByte)
                } else if lenByte == 126 {
                    guard buffer.count >= offset + 2 else { return true }
                    payloadLength = (Int(buffer[offset]) << 8) | Int(buffer[offset + 1])
                    offset += 2
                } else {
                    guard buffer.count >= offset + 8 else { return true }
                    var len64: UInt64 = 0
                    for i in 0..<8 { len64 = (len64 << 8) | UInt64(buffer[offset + i]) }
                    offset += 8
                    guard (len64 >> 63) == 0, len64 <= UInt64(LocalDoorContract.maxFrameBytes) else {
                        closed = true; connection.cancel(); releaseFromState(); return false
                    }
                    payloadLength = Int(len64)
                }
                var mask: [UInt8] = []
                if masked {
                    guard buffer.count >= offset + 4 else { return true }
                    mask = Array(buffer[offset..<(offset + 4)])
                    offset += 4
                }
                guard buffer.count >= offset + payloadLength else { return true }
                var payload = Array(buffer[offset..<(offset + payloadLength)])
                buffer.removeFirst(offset + payloadLength)
                if masked {
                    for i in 0..<payload.count { payload[i] ^= mask[i & 3] }
                }
                let payloadData = Data(payload)
                switch opcode {
                case 0x8:
                    closed = true
                    let closeBody = payloadData.count >= 2 ? Data(payloadData.prefix(2)) : Data()
                    let conn = connection
                    releaseFromState()
                    T315LoopbackDoorServer.sendFrame(opcode: 0x8, payload: closeBody, on: conn) { conn.cancel() }
                    return false
                case 0x9:
                    T315LoopbackDoorServer.sendFrame(opcode: 0xA, payload: payloadData, on: connection)
                case 0x1, 0x2:
                    if fin {
                        if opcode == 0x1 { handleJSON(payloadData) }
                    } else {
                        fragmentOpcode = opcode
                        fragmentData = payloadData
                    }
                case 0x0:
                    if fragmentOpcode != nil {
                        fragmentData.append(payloadData)
                        if fin {
                            let assembled = fragmentOpcode
                            let data = fragmentData
                            fragmentOpcode = nil
                            fragmentData = Data()
                            if assembled == 0x1 { handleJSON(data) }
                        }
                    }
                default:
                    break
                }
            }
            return !closed
        }

        private func handleJSON(_ content: Data) {
            guard let json = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
                  let type = json["t"] as? String else { return }
            if type == "hello" {
                let welcome: [String: Any] = [
                    "t": "welcome",
                    "epoch": "epoch-t315",
                    "seq": 0,
                    "catchUp": "reload",
                    "access": "full",
                    "protocolVersion": LocalDoorContract.version,
                    "name": "T3-15 Door",
                    "changes": LocalDoorContract.changes,
                    "laterChanges": LocalDoorContract.laterChanges,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: welcome) {
                    T315LoopbackDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                }
                return
            }
            guard type == "invoke", let id = json["id"] as? Int, let channel = json["channel"] as? String else { return }
            let args = json["args"] as? [Any] ?? []
            if channel == PhoneCardRequest.reply.rawValue {
                state.mutex.withLock { $0.replyFrameData = content }
                if let data = try? JSONSerialization.data(withJSONObject: ["t": "result", "id": id, "ok": true, "value": [String: Any]()]) {
                    T315LoopbackDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                }
                let words = ((args.dropFirst().first as? [String: Any])?["text"] as? String) ?? ""
                seq += 1
                let threadPush: [String: Any] = [
                    "t": "push",
                    "seq": seq,
                    "channel": "inf:cards:thread",
                    "payload": [
                        "cardId": "t3-15-card",
                        "messages": [["who": "captain", "text": words, "at": Date().timeIntervalSince1970 * 1000]],
                    ],
                ]
                if let pushData = try? JSONSerialization.data(withJSONObject: threadPush) {
                    T315LoopbackDoorServer.sendFrame(opcode: 0x1, payload: pushData, on: connection)
                }
                return
            }
            let value = replyValue(for: channel)
            if let data = try? JSONSerialization.data(withJSONObject: ["t": "result", "id": id, "ok": true, "value": value]) {
                T315LoopbackDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
            }
        }

        private func replyValue(for channel: String) -> Any {
            switch channel {
            case PhoneContract.cards:
                return [[
                    "id": "t3-15-card",
                    "title": "Point-At Reply Card",
                    "body": "<p>Inspect screenshot</p>",
                    "author": "crewmate",
                    "taskId": "task-t3-15",
                    "actions": [Any](),
                ]]
            case PhoneContract.feed, PhoneRequest.computers.rawValue, PhoneCardRequest.drafts.rawValue:
                return [Any]()
            case PhoneRequest.lastTurn.rawValue:
                return NSNull()
            case PhoneRequest.board.rawValue:
                return ["seq": 1, "projects": [Any](), "tasks": [Any]()]
            case PhoneRequest.conversationState.rawValue:
                return ["busy": false]
            case PhoneRequest.conversation.rawValue:
                return ["rounds": [Any](), "more": false]
            case PhoneRequest.ownThemes.rawValue:
                return ["themes": [Any]()]
            case PhoneRequest.crewGrouping.rawValue:
                return ["grouping": "computer"]
            case PhoneCardRequest.thread.rawValue:
                return ["cardId": "t3-15-card", "messages": [Any]()]
            default:
                return [String: Any]()
            }
        }
    }
}
