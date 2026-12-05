import AppKit
import Foundation
import InfinitaryKit

public enum DictationFieldID: Hashable, Sendable {
    case main
    case cardReply(String)
    case noteComment(String)
    case crewmateSteer(String)
}

@MainActor
public protocol DictationFieldTarget: AnyObject {
    var fieldID: DictationFieldID { get }
    func insertDictatedTranscript(_ text: String)
    func submitDictatedTurn() async
}

/// Tracks active and mounted dictation targets so M4B secondary fields (`cardReply`, `noteComment`, `crewmateSteer`)
/// plug into `VoiceController` cleanly and unmounting falls back to `.main`.
@MainActor
public final class DictationFieldRegistry {
    private var targets: [DictationFieldID: any DictationFieldTarget] = [:]
    private var targetStack: [DictationFieldID: [any DictationFieldTarget]] = [:]
    public var focusedField: DictationFieldID = .main

    public init() {}

    public func register(_ target: any DictationFieldTarget) {
        var stack = targetStack[target.fieldID] ?? []
        stack.removeAll { $0 === target }
        stack.append(target)
        targetStack[target.fieldID] = stack
        targets[target.fieldID] = target
    }

    public func unregister(_ fieldID: DictationFieldID) {
        unregister(fieldID, target: nil)
    }

    public func unregister(_ fieldID: DictationFieldID, target: (any DictationFieldTarget)?) {
        if let target {
            guard var stack = targetStack[fieldID] else { return }
            let countBefore = stack.count
            stack.removeAll { $0 === target }
            guard stack.count != countBefore else { return }
            if stack.isEmpty {
                targetStack.removeValue(forKey: fieldID)
                targets.removeValue(forKey: fieldID)
                if focusedField == fieldID {
                    focusedField = .main
                }
            } else {
                targetStack[fieldID] = stack
                targets[fieldID] = stack.last
            }
        } else {
            targetStack.removeValue(forKey: fieldID)
            targets.removeValue(forKey: fieldID)
            if focusedField == fieldID {
                focusedField = .main
            }
        }
    }

    public func isTopTarget(_ target: (any DictationFieldTarget)?, for fieldID: DictationFieldID) -> Bool {
        guard let target else { return false }
        return targets[fieldID] === target
    }

    public func target(for fieldID: DictationFieldID) -> (any DictationFieldTarget)? {
        targets[fieldID] ?? targets[.main]
    }
}

public enum VoiceNotice: Equatable, Sendable {
    case consent(sizeLabel: String)
    case downloading(fraction: Double)
    case downloadFailed
    case micAsking
    case micOff
    case micManaged
    case micUnavailable
    case transcribeFailed
}

/// Coordinates Mic access, `AVAudioEngine` / `WavFile` capture, `WhisperKit` model consent/download/transcription,
/// and dictation-key events.
@MainActor @Observable
public final class VoiceController {
    public private(set) var isRecording = false
    public private(set) var isTranscribing = false
    public private(set) var voiceModelReady = false
    public private(set) var voiceNotice: VoiceNotice?
    public private(set) var activeVoiceField: DictationFieldID = .main
    public var dictationEnabled = true {
        didSet {
            if !dictationEnabled {
                abandonRecording()
                if case .consent = voiceNotice { voiceNotice = nil }
                if case .downloading = voiceNotice { voiceNotice = nil }
            }
            keyStateMachine.enabled = dictationEnabled
        }
    }

    public let liveLevel = LiveVoiceLevel()
    public let fieldRegistry = DictationFieldRegistry()
    public let keyStateMachine = DictationKeyStateMachine()

    private enum PendingStartDisposition: Equatable {
        case active
        case accept(held: Bool)
        case abandon
    }

    private let micAccess: any MicAccessProviding
    private let audioCapture: any AudioCaptureProviding
    private let speechRecognizer: any SpeechRecognizing
    @ObservationIgnored private nonisolated(unsafe) var becomeActiveObserver: NSObjectProtocol?
    private var downloadTask: Task<Void, Never>?
    private var isStartingRecording = false
    private var pendingStartDisposition: PendingStartDisposition?
    private var startGeneration: UInt64 = 0

    public init(
        micAccess: any MicAccessProviding,
        audioCapture: any AudioCaptureProviding,
        speechRecognizer: any SpeechRecognizing
    ) {
        self.micAccess = micAccess
        self.audioCapture = audioCapture
        self.speechRecognizer = speechRecognizer

        keyStateMachine.onAction = { [weak self] action in
            self?.handleKeyAction(action)
        }

        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recheckMicAccess()
            }
        }
    }

    deinit {
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
        }
    }

    public static func makeDefault(
        config: AppLaunchConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> VoiceController {
        let mic = EnvMicAccessProvider(environment: environment)

        let capture: any AudioCaptureProviding
        if let wavPath = environment["INFINITARY_TEST_AUDIO_WAV"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !wavPath.isEmpty {
            capture = WavFileAudioCaptureProvider(wavURL: URL(fileURLWithPath: wavPath))
        } else {
            capture = AVAudioEngineCaptureProvider()
        }

        let recognizer: any SpeechRecognizing
        let readyOverride = environment["INFINITARY_TEST_VOICE_READY"] ?? environment["INFINITARY_VOICE_MODEL_READY"]
        let transcriptOverride = environment["INFINITARY_TEST_VOICE_TRANSCRIPT"]
        if readyOverride != nil || transcriptOverride != nil {
            let ready = readyOverride == "1" || (readyOverride == nil && transcriptOverride != nil)
            recognizer = TestSpeechRecognizer(ready: ready, transcript: transcriptOverride ?? "")
        } else {
            recognizer = WhisperKitRecognizer(cacheDirectory: config.voiceModelCacheDirectory)
        }

        return VoiceController(micAccess: mic, audioCapture: capture, speechRecognizer: recognizer)
    }

    public func refreshModelReadiness() async {
        voiceModelReady = await speechRecognizer.isModelReady()
    }

    public func recheckMicAccess() {
        let status = micAccess.authorizationStatus()
        if status == .granted && (voiceNotice == .micOff || voiceNotice == .micAsking) {
            voiceNotice = nil
        }
    }

    public func openMicSystemSettings() {
        micAccess.openSystemSettings()
    }

    public func dismissNotice() {
        voiceNotice = nil
    }

    public func handleKeyAction(_ action: DictationKeyAction) {
        switch action {
        case .none:
            break
        case .startRecording:
            guard dictationEnabled, !isRecording, !isStartingRecording, !isTranscribing else { return }
            let generation = beginQueuedStart()
            Task { @MainActor in await self.startRecording(queuedGeneration: generation) }
        case .acceptRecording(let held):
            Task { @MainActor in _ = await self.acceptRecording(held: held) }
        case .abandonRecording:
            abandonRecording()
        }
    }

    private func beginQueuedStart() -> UInt64 {
        startGeneration &+= 1
        isStartingRecording = true
        pendingStartDisposition = .active
        return startGeneration
    }

    @discardableResult
    public func startRecording() async -> Bool {
        guard dictationEnabled, !isRecording, !isStartingRecording, !isTranscribing else { return false }
        let generation = beginQueuedStart()
        return await startRecording(queuedGeneration: generation)
    }

    private func startRecording(queuedGeneration: UInt64) async -> Bool {
        defer {
            if startGeneration == queuedGeneration {
                isStartingRecording = false
                pendingStartDisposition = nil
            }
        }

        if pendingStartDisposition == .abandon || !dictationEnabled {
            return false
        }

        activeVoiceField = fieldRegistry.focusedField

        let ready = await speechRecognizer.isModelReady()
        voiceModelReady = ready
        if pendingStartDisposition == .abandon || !dictationEnabled || startGeneration != queuedGeneration {
            return false
        }
        if !ready {
            voiceNotice = .consent(sizeLabel: "1.6 GB") // i18n-exempt: size token passed to PhoneMessages.shellVoiceConsent
            return false
        }

        let status = micAccess.authorizationStatus()
        switch status {
        case .notDetermined:
            voiceNotice = .micAsking
            let granted = await micAccess.requestAccess()
            if pendingStartDisposition == .abandon || !dictationEnabled || startGeneration != queuedGeneration {
                if voiceNotice == .micAsking { voiceNotice = nil }
                return false
            }
            if !granted {
                voiceNotice = .micOff
                return false
            }
            voiceNotice = nil
        case .denied:
            voiceNotice = .micOff
            return false
        case .restricted:
            voiceNotice = .micManaged
            return false
        case .unknown:
            voiceNotice = .micUnavailable
            return false
        case .granted:
            break
        }

        if pendingStartDisposition == .abandon || !dictationEnabled || startGeneration != queuedGeneration {
            return false
        }

        do {
            // Capture-before-warm-up ordering
            let levelRef = liveLevel
            try await audioCapture.start(
                onLevel: { level in
                    levelRef.set(level)
                },
                onLimitReached: { [weak self] in
                    Task { @MainActor [weak self] in
                        _ = await self?.acceptRecording(held: false)
                    }
                }
            )

            if pendingStartDisposition == .abandon || !dictationEnabled || startGeneration != queuedGeneration {
                audioCapture.stop()
                liveLevel.set(nil)
                isRecording = false
                keyStateMachine.isRecording = false
                return false
            }

            if case .accept(let held) = pendingStartDisposition {
                audioCapture.beginCapture()
                isRecording = true
                keyStateMachine.isRecording = true
                voiceNotice = nil
                isStartingRecording = false
                pendingStartDisposition = nil
                _ = await acceptRecording(held: held)
                return false
            }

            audioCapture.beginCapture()
            isRecording = true
            keyStateMachine.isRecording = true
            voiceNotice = nil

            let recognizer = speechRecognizer
            Task {
                try? await recognizer.warmUp()
            }
            return true
        } catch {
            audioCapture.stop()
            liveLevel.set(nil)
            isRecording = false
            keyStateMachine.isRecording = false
            if pendingStartDisposition != .abandon {
                voiceNotice = .micUnavailable
            }
            return false
        }
    }

    public func confirmModelDownload() {
        if downloadTask != nil { return }
        voiceNotice = .downloading(fraction: 0)
        let recognizer = speechRecognizer
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil }
            do {
                try await recognizer.downloadModel { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        self?.voiceNotice = .downloading(fraction: fraction)
                    }
                }
                self.voiceModelReady = await recognizer.isModelReady()
                self.voiceNotice = nil
            } catch {
                self.voiceNotice = .downloadFailed
            }
        }
    }

    public func declineModelDownload() {
        voiceNotice = nil
    }

    public func abandonRecording() {
        keyStateMachine.resetActivePress()
        if isStartingRecording {
            pendingStartDisposition = .abandon
            audioCapture.stop()
            liveLevel.set(nil)
            isRecording = false
            return
        }
        guard isRecording else { return }
        audioCapture.stop()
        liveLevel.set(nil)
        isRecording = false
    }

    @discardableResult
    public func acceptRecording(held: Bool) async -> String? {
        if isStartingRecording {
            if pendingStartDisposition == .active {
                pendingStartDisposition = .accept(held: held)
            }
            return nil
        }
        guard isRecording else { return nil }
        isRecording = false
        keyStateMachine.isRecording = false
        liveLevel.set(nil)
        isTranscribing = true
        defer { isTranscribing = false }

        do {
            let clip = try await audioCapture.endCapture()
            if held && clip.samples.count < VoiceAudioConstants.minHeldClipSamples {
                return nil
            }
            if clip.isSilent {
                return nil
            }

            let raw = try await speechRecognizer.transcribe(audio16kMono: clip.samples)
            if VoiceTranscriptFilter.isLikelyHallucination(raw) {
                return nil
            }
            let target = fieldRegistry.target(for: activeVoiceField)
            target?.insertDictatedTranscript(raw)
            return raw
        } catch {
            voiceNotice = .transcribeFailed
            return nil
        }
    }

    public func submitRecording() async {
        guard let transcript = await acceptRecording(held: false),
              !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let target = fieldRegistry.target(for: activeVoiceField)
        await target?.submitDictatedTurn()
    }
}
