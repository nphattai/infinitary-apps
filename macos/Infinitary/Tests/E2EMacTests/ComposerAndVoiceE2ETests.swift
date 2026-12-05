import Foundation
import InfinitaryKit
import InfinitaryMacCore
import Testing

@Suite("F14 Composer & Voice STT E2E")
@MainActor
struct ComposerAndVoiceE2ETests {
    // F14-T1-01
    @Test func twentyThousandCharCapAndEightyPercentCounterBadge() async {
        let transport = MockComposerTransport()
        let store = ComposerStore(transport: transport)

        let belowThreshold = String(repeating: "a", count: 15_999)
        store.updateDraft(belowThreshold, start: 15_999, end: 15_999, kind: .step)
        #expect(store.limitBand == .none)
        #expect(store.sendable == true)

        let atThreshold = String(repeating: "a", count: 16_000)
        store.updateDraft(atThreshold, start: 16_000, end: 16_000, kind: .step)
        if case .near(let count, let max) = store.limitBand {
            #expect(count == 16_000)
            #expect(max == 20_000)
        } else {
            Issue.record("Expected .near at 16_000 chars")
        }

        let atMax = String(repeating: "b", count: 20_000)
        store.updateDraft(atMax, start: 20_000, end: 20_000, kind: .step)
        #expect(store.isOverLimit == false)
        #expect(store.sendable == true)
        #expect(await store.submit() == true)
        #expect(transport.sentTurns.count == 1)
    }

    // F14-T1-02
    @Test func pastedTextChipCreatedOverTwentyLinesOrTwoThousandChars() {
        let store = ComposerStore()
        let shortLines = (1...10).map { "line \($0)" }.joined(separator: "\r\n")
        #expect(store.handlePasteText(shortLines) == true)
        #expect(store.pastes.isEmpty)
        #expect(!store.draft.contains("\r"))
        #expect(store.draft.contains("\n"))

        let twentyOneLines = (1...21).map { "row \($0)" }.joined(separator: "\n")
        #expect(store.handlePasteText(twentyOneLines) == true)
        #expect(store.pastes.count == 1)
        #expect(store.pastes.first?.lineCount == 21)

        let longSingleLine = String(repeating: "x", count: 2_001)
        #expect(store.handlePasteText(longSingleLine) == true)
        #expect(store.pastes.count == 2)
        #expect(store.trimmedText.count == store.draft.trimmingCharacters(in: .whitespacesAndNewlines).count)
    }

    // F14-T1-03
    @Test func attachmentsWithinBudgetDeliverCombinedTurn() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f14-t1-03")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let transport = MockComposerTransport()
        let store = ComposerStore(transport: transport)
        store.pictureSetsEnabled = true

        var textURLs: [URL] = []
        for i in 1...4 {
            let url = tmp.appendingPathComponent("note-\(i).txt")
            try "Text file \(i)\n".write(to: url, atomically: true, encoding: .utf8)
            textURLs.append(url)
        }
        await store.ingestFiles(textURLs, allowFolderOffer: false)
        #expect(store.pastes.count == 4)
        if let firstID = store.pastes.first?.id {
            store.removePaste(id: firstID)
        }
        #expect(store.pastes.count == 3)
        await store.ingestFiles([textURLs[0]], allowFolderOffer: false)
        #expect(store.pastes.count == 4)

        // 5 PNGs under 5MB each and <25MB total
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let pngPayload = pngHeader + Data(repeating: 0x00, count: 1_024 * 100)
        var pngURLs: [URL] = []
        for i in 1...5 {
            let url = tmp.appendingPathComponent("shot-\(i).png")
            try pngPayload.write(to: url)
            pngURLs.append(url)
        }
        await store.ingestFiles(pngURLs, allowFolderOffer: false)
        #expect(store.images.count == 5)
        #expect(store.notice == nil)

        store.updateDraft("review", start: 6, end: 6, kind: .step)
        #expect(await store.submit() == true)
        #expect(transport.sentTurns.count == 1)
        #expect(transport.sentTurns.first?.text == "review")
    }

    // F14-T1-04
    @Test func folderDropOffersProjectAndUnsupportedBinaryInsertsPathUndoable() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f14-t1-04")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let pdfURL = tmp.appendingPathComponent("manual.pdf")
        try Data("%PDF-1.4\n\u{00}\u{01}\u{02}".utf8).write(to: pdfURL)

        let folderURL = tmp.appendingPathComponent("my-project", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let transport = MockComposerTransport()
        let store = ComposerStore(transport: transport)
        store.updateDraft("check ", start: 6, end: 6, kind: .step)

        await store.ingestFiles([pdfURL], allowFolderOffer: true)
        #expect(store.pastes.isEmpty)
        #expect(store.images.isEmpty)
        #expect(store.draft.contains(pdfURL.path))
        #expect(store.undo() == true)
        #expect(store.draft == "check ")

        await store.ingestFiles([folderURL], allowFolderOffer: true)
        #expect(transport.offeredFolders == [folderURL.path])
        #expect(store.notice == nil)
    }

    // F14-T1-05
    @Test func recallSetsReplacingWithinSixtySecondsAndEscDemotesToNewTurn() async {
        let transport = MockComposerTransport()
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let store = ComposerStore(transport: transport, clock: { baseDate })

        store.updateDraft("first ask", start: 9, end: 9, kind: .step)
        #expect(await store.submit(askIdGenerator: { "ask-1" }) == true)
        #expect(store.draft.isEmpty)

        let withinWindow = baseDate.addingTimeInterval(15)
        #expect(store.recallLastSent(now: withinWindow) == true)
        #expect(store.draft == "first ask")
        #expect(store.replacingAskId == "ask-1")

        store.dropReplacing()
        #expect(store.replacingAskId == nil)
        #expect(store.draft == "first ask")

        store.draft = ""
        #expect(store.recallLastSent(now: withinWindow) == true)
        #expect(store.replacingAskId == "ask-1")
        store.updateDraft("revised ask", start: 11, end: 11, kind: .step)
        #expect(await store.submit(askIdGenerator: { "ask-2" }) == true)
        #expect(transport.sentTurns.last?.replaces == "ask-1")
    }

    // F14-T1-06
    @Test func shellKillYankUndoRedoAndOpenCodeFenceEnterRules() {
        let killBuffer = ComposerKillBuffer()
        let store = ComposerStore(killBuffer: killBuffer)
        store.updateDraft("one src/app.ts", start: 14, end: 14, kind: .step)

        #expect(store.performKill(.wordBefore, consecutive: false) == true)
        #expect(store.draft == "one ")
        #expect(store.performKill(.wordBefore, consecutive: true) == true)
        #expect(store.draft.isEmpty)
        #expect(killBuffer.text == "one src/app.ts")
        #expect(store.performYank() == true)
        #expect(store.draft == "one src/app.ts")

        store.updateDraft("a\nb", start: 1, end: 1, kind: .step)
        #expect(store.performKill(.lineAfter, consecutive: false) == true)
        #expect(store.draft == "ab")
        #expect(store.undo() == true)
        #expect(store.draft == "a\nb")
        #expect(store.redo() == true)
        #expect(store.draft == "ab")

        let openFence = "```ts\nlet x = 1"
        #expect(ComposerKeys.enterAction(
            composing: false,
            recording: false,
            meta: false,
            ctrl: false,
            shift: false,
            alt: false,
            isRepeat: false,
            text: openFence,
            caret: openFence.utf16.count
        ) == .newline)

        let closedFence = "```ts\nlet x = 1\n```"
        #expect(ComposerKeys.enterAction(
            composing: false,
            recording: false,
            meta: false,
            ctrl: false,
            shift: false,
            alt: false,
            isRepeat: false,
            text: closedFence,
            caret: closedFence.utf16.count
        ) == .send)
    }

    // F14-T1-07
    @Test func fortyEightKHzStereoWavResamplingAndCaretTranscriptInsertion() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f14-t1-07")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wavURL = try WavFixtureGenerator.writePreset(.speechTone48kStereo, in: tmp)

        let parsed = try WavFixtureGenerator.parseWavToMono16k(Data(contentsOf: wavURL))
        #expect(parsed.mono16k.count == 16_000)
        #expect(abs(Double(parsed.rms) - WavFixtureGenerator.spec(for: .speechTone48kStereo).expectedRMS) < 0.01)

        let composer = ComposerStore()
        composer.updateDraft("please now", start: 6, end: 6, kind: .step)

        let controller = VoiceController.makeDefault(
            config: AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true),
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "1",
                "INFINITARY_TEST_AUDIO_WAV": wavURL.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "check the logs",
            ]
        )
        let target = HarnessDictationTarget { transcript in
            composer.applyDictatedTranscript(transcript)
        }
        controller.fieldRegistry.register(target)

        #expect(await controller.startRecording() == true)
        let raw = await controller.acceptRecording(held: true)
        #expect(raw == "check the logs")
        #expect(composer.draft == "please check the logs now")
    }

    // F14-T1-08
    @Test func dictationKeyTapHoldAndShortcutCoexistence() async {
        let machine = DictationKeyStateMachine(targetKey: .metaRight, holdDuration: .milliseconds(250))
        var actions: [DictationKeyAction] = []
        machine.onAction = { actions.append($0) }

        // (a) Quick tap < 250ms starts toggle recording on release
        let t0 = ContinuousClock.now
        #expect(machine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [.command], now: t0) == .none)
        #expect(machine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [], now: t0 + .milliseconds(80)) == .startRecording)

        // (b) Pressing another key < 250ms cancels timer and runs shortcut without recording
        let t1 = ContinuousClock.now
        _ = machine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [.command], now: t1)
        #expect(machine.handleKeyDown(keyCode: 37) == .none) // L key cancels press

        // (c) Holding >= 250ms triggers hold recording, release accepts
        _ = machine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: [.command])
        let holdDeadline = ContinuousClock.now + .seconds(5)
        while !actions.contains(.startRecording), ContinuousClock.now < holdDeadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(actions.contains(.startRecording))
        #expect(machine.handleFlagsChanged(keyCode: DictationKey.metaRight.keyCode, modifierFlags: []) == .acceptRecording(held: true))
    }

    // F14-T2-01
    @Test func overTwentyThousandTypedCharsRefusedWhileChipsDoNotCountAgainstLimit() async {
        let transport = MockComposerTransport()
        let store = ComposerStore(transport: transport)
        for i in 1...4 {
            #expect(store.addPastedTextItem(PastedTextItem(text: String(repeating: "p", count: 2_500), name: "chip-\(i).txt")))
        }
        #expect(store.pastes.count == 4)

        store.updateDraft(String(repeating: "a", count: 20_000), start: 20_000, end: 20_000, kind: .step)
        #expect(store.isOverLimit == false)
        #expect(store.sendable == true)

        store.updateDraft(String(repeating: "a", count: 20_001), start: 20_001, end: 20_001, kind: .step)
        #expect(store.isOverLimit == true)
        #expect(store.sendable == false)
        #expect(await store.submit() == false)
        #expect(store.notice == .tooLong)
        #expect(store.draft.count == 20_001)
    }

    // F14-T2-02
    @Test func pasteBoundariesAndFileCountAndFiveMBCapRefusals() {
        let store = ComposerStore()
        let twentyLines = (1...20).map { "line-\($0)" }.joined(separator: "\n")
        #expect(store.handlePasteText(twentyLines) == true)
        #expect(store.pastes.isEmpty)

        let twoThousandChars = String(repeating: "z", count: 2_000)
        store.draft = ""
        #expect(store.handlePasteText(twoThousandChars) == true)
        #expect(store.pastes.isEmpty)

        for i in 1...4 {
            #expect(store.addPastedTextItem(PastedTextItem(text: "block \(i)", name: nil)) == true)
        }
        #expect(store.addPastedTextItem(PastedTextItem(text: "block 5", name: nil)) == false)
        #expect(store.notice == .filesMax)
        #expect(store.pastes.count == 4)

        let tooBig = PastedTextItem(text: String(repeating: "x", count: ComposerConstants.pasteFileMaxBytes + 1), name: "big.txt")
        #expect(store.addPastedTextItem(tooBig) == false)
        #expect(store.notice == .fileTooBig)
    }

    // F14-T2-03
    @Test func pictureSizeBudgetRefusalsAndFakeExtensionSniffing() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f14-t2-03")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ComposerStore()
        store.pictureSetsEnabled = true

        let tooBigImg = ImageAttachmentItem(mimeType: "image/png", data: Data(repeating: 0x01, count: ComposerConstants.turnImageMaxBytes + 1), name: "huge.png")
        #expect(store.addImageAttachment(tooBigImg) == false)
        #expect(store.notice == .pictureTooBig)

        let chunk = Data(repeating: 0x02, count: 4_900_000)
        for i in 1...5 {
            #expect(store.addImageAttachment(ImageAttachmentItem(mimeType: "image/png", data: chunk, name: "p\(i).png")) == true)
        }
        let sixth = ImageAttachmentItem(mimeType: "image/png", data: Data(repeating: 0x03, count: 1_800_000), name: "p6.png")
        #expect(store.addImageAttachment(sixth) == false)
        #expect(store.notice == .picturesBudget)
        #expect(store.images.count == 5)

        // Binary PDF renamed to fake.png must NOT be classified as image
        let fakePng = tmp.appendingPathComponent("fake.png")
        try Data("%PDF-1.4\n\u{00}\u{01}\u{02}".utf8).write(to: fakePng)
        let inspected = await LocalFileInspector().inspect(url: fakePng, allowFolderOffer: false)
        if case .pathInsertion(let path) = inspected {
            #expect(path == fakePng.path)
        } else {
            Issue.record("Expected fake.png binary to be sniffed as .pathInsertion")
        }
    }

    // F14-T2-04
    @Test func recallGuardsNonEmptyDraftExpiredWindowAndFailedSendRestore() async {
        let transport = MockComposerTransport()
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let store = ComposerStore(transport: transport, clock: { baseDate })

        store.updateDraft("msg", start: 3, end: 3, kind: .step)
        #expect(await store.submit(askIdGenerator: { "ask-guard" }) == true)

        // Non-empty draft blocks recall
        store.updateDraft("x", start: 1, end: 1, kind: .step)
        #expect(store.recallLastSent(now: baseDate) == false)
        store.draft = ""

        // Past 60s restores draft without replacingAskId
        #expect(store.recallLastSent(now: baseDate.addingTimeInterval(61)) == true)
        #expect(store.draft == "msg")
        #expect(store.replacingAskId == nil)

        // Failed send restores draft and sets .notSent
        transport.shouldFailSend = true
        #expect(await store.submit() == false)
        #expect(store.notice == .notSent)
        #expect(store.draft == "msg")
    }

    // F14-T2-05
    @Test func silenceGateBoundsShortHoldAndAsymmetricStereoDownmixAnd120sCap() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f14-t2-05")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let subSilence = try WavFixtureGenerator.writePreset(.silenceSubThreshold, in: tmp)
        let aboveSilence = try WavFixtureGenerator.writePreset(.silenceAboveThreshold, in: tmp)
        let shortHold = try WavFixtureGenerator.writePreset(.shortHold250ms, in: tmp)
        let asymStereo = try WavFixtureGenerator.writePreset(.asymmetricStereo48k, in: tmp)

        // Asymmetric stereo Int16 48k -> 16k mono preserves 0.5*(L+R) via production WavFileAudioCaptureProvider
        let expectedAsymRMS = Float(WavFixtureGenerator.spec(for: .asymmetricStereo48k).expectedRMS)
        let leftOnlySamples = try WavFileAudioCaptureProvider.loadResampled16kMono(url: asymStereo)
        #expect(abs(leftOnlySamples.count - 9_600) <= 64)
        let leftOnlyClip = CapturedAudioClip(samples: leftOnlySamples)
        #expect(leftOnlyClip.isSilent == false)
        #expect(abs(leftOnlyClip.rms - expectedAsymRMS) < 0.015)

        let frames = Int((48_000.0 * 0.6).rounded())
        let zeroSamples = [Float](repeating: 0, count: frames)
        let rightTone = WavFixtureGenerator.generateSineWave(sampleRate: 48_000, amplitude: 0.30, frameCount: frames)
        let rightOnlyData = try WavFixtureGenerator.buildWavData(
            sampleRate: 48_000,
            channels: 2,
            format: .i16,
            left: zeroSamples,
            right: rightTone
        )
        let rightOnlyURL = tmp.appendingPathComponent("asymmetric_right_only_48k.wav")
        try rightOnlyData.write(to: rightOnlyURL, options: .atomic)

        let rightOnlySamples = try WavFileAudioCaptureProvider.loadResampled16kMono(url: rightOnlyURL)
        #expect(abs(rightOnlySamples.count - 9_600) <= 64)
        let rightOnlyClip = CapturedAudioClip(samples: rightOnlySamples)
        #expect(rightOnlyClip.isSilent == false)
        #expect(abs(rightOnlyClip.rms - expectedAsymRMS) < 0.015)

        let rightRecognizer = RecordingSpeechRecognizer(ready: true, response: "right channel heard")
        let rightCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: rightOnlyURL),
            speechRecognizer: rightRecognizer
        )
        #expect(await rightCtrl.startRecording() == true)
        #expect(await rightCtrl.acceptRecording(held: false) == "right channel heard")
        #expect(rightRecognizer.transcribeCalls == 1)

        // Sub-threshold silence dropped before recognizer
        let subRecognizer = RecordingSpeechRecognizer(ready: true, response: "should not appear")
        let subCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: subSilence),
            speechRecognizer: subRecognizer
        )
        #expect(await subCtrl.startRecording() == true)
        #expect(await subCtrl.acceptRecording(held: false) == nil)
        #expect(subRecognizer.transcribeCalls == 0)

        // Above-threshold passes silence gate
        let aboveRecognizer = RecordingSpeechRecognizer(ready: true, response: "heard")
        let aboveCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: aboveSilence),
            speechRecognizer: aboveRecognizer
        )
        #expect(await aboveCtrl.startRecording() == true)
        #expect(await aboveCtrl.acceptRecording(held: false) == "heard")
        #expect(aboveRecognizer.transcribeCalls == 1)

        // Short 250ms hold dropped when held=true, accepted when held=false
        let shortCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: shortHold),
            speechRecognizer: RecordingSpeechRecognizer(ready: true, response: "short")
        )
        #expect(await shortCtrl.startRecording() == true)
        #expect(await shortCtrl.acceptRecording(held: true) == nil)
        #expect(await shortCtrl.startRecording() == true)
        #expect(await shortCtrl.acceptRecording(held: false) == "short")

        // 120s capture ceiling
        let buf = AudioCaptureBuffer()
        buf.beginCapture()
        let over = [Float](repeating: 0.2, count: VoiceAudioConstants.maxCaptureSamples + 500)
        let appendResult = buf.append(over)
        #expect(appendResult.limitReached == true)
        #expect(buf.finishAndClear().count == VoiceAudioConstants.maxCaptureSamples)
    }

    // F14-T2-06
    @Test func hallucinationFilterDropsStockArtifactsAndPreservesGenuineSentences() {
        for phrase in ["Thank you.", "  Blank Audio! ", "Okay", "thanks for watching!", ""] {
            #expect(VoiceTranscriptFilter.isLikelyHallucination(phrase) == true)
        }
        #expect(VoiceTranscriptFilter.isLikelyHallucination("Thank you for checking that.") == false)
        #expect(VoiceTranscriptFilter.isLikelyHallucination("こんにちは") == false)
    }

    // F14-T2-07
    @Test func modelConsentDeclineLeavesModelsDirectoryEmptyAndConfirmFlipsReady() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f14-t2-07")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wav = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)
        let config = AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true)

        let controller = VoiceController.makeDefault(
            config: config,
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "0",
                "INFINITARY_TEST_AUDIO_WAV": wav.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "hello",
            ]
        )
        #expect(await controller.startRecording() == false)
        #expect(controller.voiceNotice == .consent(sizeLabel: "1.6 GB"))

        controller.declineModelDownload()
        #expect(controller.voiceNotice == nil)
        let modelsDir = config.voiceModelCacheDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: modelsDir.path)) ?? []
        #expect(contents.isEmpty)

        #expect(await controller.startRecording() == false)
        controller.confirmModelDownload()
        let readyDeadline = ContinuousClock.now + .seconds(5)
        while !controller.voiceModelReady, ContinuousClock.now < readyDeadline {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.voiceModelReady == true)
    }

    // F14-T2-08
    @Test func dictationCancelPathsMicDenialsAndSpeechRecognizerErrorDouble() async throws {
        let tmp = try MacE2EPaths.makeTempDir(prefix: "e2e-f14-t2-08")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wav = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)

        // Dictation key cancel paths: Esc, non-Esc key during active hold, resignActive
        let machine = DictationKeyStateMachine(targetKey: .altRight)
        _ = machine.handleFlagsChanged(keyCode: DictationKey.altRight.keyCode, modifierFlags: [.option])
        machine.isRecording = true
        #expect(machine.handleKeyDown(keyCode: 53) == .abandonRecording) // Esc

        machine.isRecording = false
        _ = machine.handleFlagsChanged(keyCode: DictationKey.altRight.keyCode, modifierFlags: [.option])
        machine.isRecording = true
        #expect(machine.handleKeyDown(keyCode: 0) == .abandonRecording) // 'a' key during active hold

        machine.isRecording = false
        _ = machine.handleFlagsChanged(keyCode: DictationKey.altRight.keyCode, modifierFlags: [.option])
        machine.isRecording = true
        #expect(machine.handleResignActive() == .abandonRecording)

        // Denied & restricted mic notices
        let deniedCtrl = VoiceController.makeDefault(
            config: AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true),
            environment: ["INFINITARY_MIC_ACCESS": "denied", "INFINITARY_TEST_VOICE_READY": "1"]
        )
        #expect(await deniedCtrl.startRecording() == false)
        #expect(deniedCtrl.voiceNotice == .micOff)

        let restrictedCtrl = VoiceController.makeDefault(
            config: AppLaunchConfig(userDataDirectory: tmp, repoRoot: nil, isolated: true),
            environment: ["INFINITARY_MIC_ACCESS": "restricted", "INFINITARY_TEST_VOICE_READY": "1"]
        )
        #expect(await restrictedCtrl.startRecording() == false)
        #expect(restrictedCtrl.voiceNotice == .micManaged)

        // SpeechRecognizing error-throwing double -> .transcribeFailed
        let failingCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: wav),
            speechRecognizer: ThrowingSpeechRecognizer(ready: true)
        )
        #expect(await failingCtrl.startRecording() == true)
        #expect(await failingCtrl.acceptRecording(held: false) == nil)
        #expect(failingCtrl.voiceNotice == .transcribeFailed)
    }

    // Challenge 1 regression: submitRecording() must NOT submit stale/empty draft on failed, silent, or hallucinated clips.
    @Test func submitRecordingAbortsOnFailedSilentAndHallucinatedClips() async throws {
        @MainActor
        final class RecordingTarget: DictationFieldTarget {
            let fieldID: DictationFieldID = .main
            var draft: String
            var submittedCount = 0

            init(draft: String) {
                self.draft = draft
            }

            func insertDictatedTranscript(_ text: String) {
                draft += (draft.isEmpty ? "" : " ") + text
            }

            func submitDictatedTurn() async {
                submittedCount += 1
            }
        }

        let tmp = try MacE2EPaths.makeTempDir(prefix: "voice-submit-guard")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let speechWav = try WavFixtureGenerator.writePreset(.speechTone16kMono, in: tmp)
        let silentWav = try WavFixtureGenerator.writePreset(.silenceSubThreshold, in: tmp)

        // 1. ThrowingSpeechRecognizer -> transcribeFailed, must NOT submit
        let failTarget = RecordingTarget(draft: "existing draft")
        let failCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: speechWav),
            speechRecognizer: ThrowingSpeechRecognizer(ready: true)
        )
        failCtrl.fieldRegistry.register(failTarget)
        #expect(await failCtrl.startRecording() == true)
        await failCtrl.submitRecording()
        #expect(failCtrl.voiceNotice == .transcribeFailed)
        #expect(failTarget.submittedCount == 0)
        #expect(failTarget.draft == "existing draft")

        // 2. Sub-threshold silent clip -> drops before STT, must NOT submit
        let silentTarget = RecordingTarget(draft: "existing draft")
        let silentRecognizer = RecordingSpeechRecognizer(ready: true, response: "should never transcribe")
        let silentCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: silentWav),
            speechRecognizer: silentRecognizer
        )
        silentCtrl.fieldRegistry.register(silentTarget)
        #expect(await silentCtrl.startRecording() == true)
        await silentCtrl.submitRecording()
        #expect(silentCtrl.voiceNotice == nil)
        #expect(silentRecognizer.transcribeCalls == 0)
        #expect(silentTarget.submittedCount == 0)
        #expect(silentTarget.draft == "existing draft")

        // 3. Hallucination-filtered transcript -> filtered before insert, must NOT submit
        let hallucTarget = RecordingTarget(draft: "existing draft")
        let hallucCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: speechWav),
            speechRecognizer: RecordingSpeechRecognizer(ready: true, response: "Thank you.")
        )
        hallucCtrl.fieldRegistry.register(hallucTarget)
        #expect(await hallucCtrl.startRecording() == true)
        await hallucCtrl.submitRecording()
        #expect(hallucCtrl.voiceNotice == nil)
        #expect(hallucTarget.submittedCount == 0)
        #expect(hallucTarget.draft == "existing draft")

        // 4. Valid non-empty speech transcript -> inserts transcript AND submits once
        let okTarget = RecordingTarget(draft: "")
        let okCtrl = VoiceController(
            micAccess: EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"]),
            audioCapture: WavFileAudioCaptureProvider(wavURL: speechWav),
            speechRecognizer: RecordingSpeechRecognizer(ready: true, response: "deploy telemetry fix")
        )
        okCtrl.fieldRegistry.register(okTarget)
        #expect(await okCtrl.startRecording() == true)
        await okCtrl.submitRecording()
        #expect(okCtrl.voiceNotice == nil)
        #expect(okTarget.submittedCount == 1)
        #expect(okTarget.draft == "deploy telemetry fix")
    }

    // F14-T2-09
    @Test func nonFenceTildeMidLineBackticksHeldEnterAndIMEComposingGuards() {
        let tilde = "~~~js\nconst a = 1"
        #expect(ComposerKeys.isInsideOpenFence(text: tilde, caret: tilde.utf16.count) == false)

        let midLine = "text ```js"
        #expect(ComposerKeys.isInsideOpenFence(text: midLine, caret: midLine.utf16.count) == false)

        #expect(ComposerKeys.enterAction(
            composing: false,
            recording: false,
            meta: false,
            ctrl: false,
            shift: false,
            alt: false,
            isRepeat: true,
            text: "hi",
            caret: 2
        ) == .ignore)

        #expect(ComposerKeys.enterAction(
            composing: true,
            recording: false,
            meta: false,
            ctrl: false,
            shift: false,
            alt: false,
            isRepeat: false,
            text: "hi",
            caret: 2
        ) == .ignore)
    }
}
