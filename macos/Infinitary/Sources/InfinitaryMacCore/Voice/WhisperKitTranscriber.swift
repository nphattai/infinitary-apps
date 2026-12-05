import CoreML
import Foundation
import os
import WhisperKit

public protocol SpeechRecognizing: Sendable {
    func isModelReady() async -> Bool
    func downloadModel(onProgress: @escaping @Sendable (Double) -> Void) async throws
    func warmUp() async throws
    func transcribe(audio16kMono: [Float]) async throws -> String
    func release() async
}

/// Filters Whisper stock hallucinations (`src/shared/voiceRecognizer.ts`) and inserts dictated text cleanly.
public enum VoiceTranscriptFilter {
    public static let stockHallucinations: Set<String> = [
        "",
        "you",
        "thank you",
        "thanks",
        "thank you very much",
        "thanks for watching",
        "thank you for watching",
        "please subscribe",
        "subscribe",
        "bye",
        "bye bye",
        "okay",
        "ok",
        "music",
        "applause",
        "blank audio",
        "blankaudio",
    ]

    public static func normalizeForHallucinationCheck(_ text: String) -> String {
        let lower = text.lowercased()
        let replaced = lower.replacingOccurrences(
            of: #"[^\p{L}\p{N} ]+"#,
            with: " ",
            options: .regularExpression
        )
        let collapsed = replaced
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isLikelyHallucination(_ text: String) -> Bool {
        let normalized = normalizeForHallucinationCheck(text)
        return stockHallucinations.contains(normalized)
    }

    public static func insertVoiceTranscript(
        current: String,
        caret: Int?,
        transcript: String
    ) -> (text: String, caret: Int) {
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let idx = ComposerKeys.utf16Index(in: current, offset: caret ?? current.utf16.count)
        let alignedCaret = current.utf16.distance(from: current.startIndex, to: idx)
        guard !words.isEmpty else {
            return (current, alignedCaret)
        }

        let before = String(current[..<idx])
        let after = String(current[idx...])

        let lead: String
        if let lastChar = before.last, !lastChar.isWhitespace, !"([{".contains(lastChar) {
            lead = " "
        } else {
            lead = ""
        }

        let trail: String
        if let firstChar = after.first, !firstChar.isWhitespace, !".,;:!?)]}".contains(firstChar) {
            trail = " "
        } else if after.isEmpty {
            trail = ""
        } else {
            trail = ""
        }

        let inserted = "\(lead)\(words)\(trail)"
        let nextText = before + inserted + after
        return (nextText, before.utf16.count + inserted.utf16.count)
    }
}

/// CoreML/Metal WhisperKit speech recognizer with explicit download, language auto-detect, and 180s idle unload.
public actor WhisperKitRecognizer: SpeechRecognizing {
    private final class PipelineBox: @unchecked Sendable {
        let kit: WhisperKit
        init(_ kit: WhisperKit) { self.kit = kit }
    }

    public static let defaultVariant = "openai_whisper-large-v3_turbo"
    public static let defaultRepo = "argmaxinc/whisperkit-coreml"
    public static let idleUnloadSeconds: UInt64 = 180

    private let modelVariant: String
    private let modelRepo: String
    private let cacheDirectory: URL
    private let idleTimeout: Duration

    private var pipeBox: PipelineBox?
    private var modelFolderURL: URL?
    private var downloadTask: Task<URL, Error>?
    private var idleTask: Task<Void, Never>?

    public init(
        modelVariant: String = WhisperKitRecognizer.defaultVariant,
        modelRepo: String = WhisperKitRecognizer.defaultRepo,
        cacheDirectory: URL,
        idleTimeout: Duration = .seconds(WhisperKitRecognizer.idleUnloadSeconds)
    ) {
        self.modelVariant = modelVariant
        self.modelRepo = modelRepo
        self.cacheDirectory = cacheDirectory
        self.idleTimeout = idleTimeout
    }

    public func isModelReady() async -> Bool {
        if let folder = modelFolderURL, FileManager.default.fileExists(atPath: folder.path) {
            return true
        }
        if let found = findDownloadedModelFolder() {
            modelFolderURL = found
            return true
        }
        return false
    }

    public func downloadModel(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        if let existing = findDownloadedModelFolder() {
            modelFolderURL = existing
            onProgress(1.0)
            return
        }
        if let active = downloadTask {
            _ = try await active.value
            return
        }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let variant = self.modelVariant
        let repo = self.modelRepo
        let base = self.cacheDirectory

        let task = Task<URL, Error> {
            try await WhisperKit.download(
                variant: variant,
                downloadBase: base,
                from: repo,
                progressCallback: { progress in
                    onProgress(progress.fractionCompleted)
                }
            )
        }
        downloadTask = task
        defer { downloadTask = nil }

        let folder = try await task.value
        modelFolderURL = folder
        onProgress(1.0)
    }

    public func warmUp() async throws {
        idleTask?.cancel()
        idleTask = nil
        _ = try await ensurePipeline()
        scheduleIdleUnload()
    }

    public func transcribe(audio16kMono: [Float]) async throws -> String {
        idleTask?.cancel()
        idleTask = nil
        let box = try await ensurePipeline()
        let options = DecodingOptions(
            task: .transcribe,
            language: nil,
            detectLanguage: true,
            skipSpecialTokens: true
        )
        let results: [TranscriptionResult] = try await box.kit.transcribe(
            audioArray: audio16kMono,
            decodeOptions: options
        )
        scheduleIdleUnload()
        let raw = results
            .map(\.text)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw
    }

    public func release() async {
        idleTask?.cancel()
        idleTask = nil
        pipeBox = nil
    }

    private func ensurePipeline() async throws -> PipelineBox {
        if let pipeBox { return pipeBox }
        guard let folder = modelFolderURL ?? findDownloadedModelFolder() else {
            throw NSError(
                domain: "InfinitaryMac.WhisperKit",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Speech model is not downloaded yet."]
            )
        }
        modelFolderURL = folder
        let computeOptions = ModelComputeOptions(
            melCompute: .cpuAndGPU,
            audioEncoderCompute: .cpuAndNeuralEngine,
            textDecoderCompute: .cpuAndNeuralEngine
        )
        let config = WhisperKitConfig(
            model: modelVariant,
            modelRepo: modelRepo,
            modelFolder: folder.path,
            computeOptions: computeOptions,
            verbose: false,
            load: true,
            download: false
        )
        let kit = try await WhisperKit(config)
        let box = PipelineBox(kit)
        pipeBox = box
        return box
    }

    private func scheduleIdleUnload() {
        idleTask?.cancel()
        let timeout = idleTimeout
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self?.release()
        }
    }

    private func findDownloadedModelFolder() -> URL? {
        let fm = FileManager.default
        let expected = cacheDirectory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(modelRepo, isDirectory: true)
            .appendingPathComponent(modelVariant, isDirectory: true)
        if fm.fileExists(atPath: expected.appendingPathComponent("MelSpectrogram.mlmodelc").path) {
            return expected
        }
        let direct = cacheDirectory.appendingPathComponent(modelVariant, isDirectory: true)
        if fm.fileExists(atPath: direct.appendingPathComponent("MelSpectrogram.mlmodelc").path) {
            return direct
        }
        return nil
    }
}

/// Deterministic test recognizer honoring `INFINITARY_TEST_VOICE_READY=0|1` and `INFINITARY_TEST_VOICE_TRANSCRIPT`.
public final class TestSpeechRecognizer: SpeechRecognizing, @unchecked Sendable {
    private struct State {
        var ready: Bool
        var transcript: String
        var receivedSamplesCount: Int = 0
        var downloadCalls: Int = 0
        var warmUpCalls: Int = 0
        var releaseCalls: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(ready: Bool, transcript: String) {
        self.lock = OSAllocatedUnfairLock(initialState: State(ready: ready, transcript: transcript))
    }

    public var receivedSamplesCount: Int { lock.withLock { $0.receivedSamplesCount } }
    public var downloadCalls: Int { lock.withLock { $0.downloadCalls } }
    public var warmUpCalls: Int { lock.withLock { $0.warmUpCalls } }
    public var releaseCalls: Int { lock.withLock { $0.releaseCalls } }

    public func isModelReady() async -> Bool {
        lock.withLock { $0.ready }
    }

    public func downloadModel(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        onProgress(0.5)
        lock.withLock {
            $0.downloadCalls += 1
            $0.ready = true
        }
        onProgress(1.0)
    }

    public func warmUp() async throws {
        lock.withLock { $0.warmUpCalls += 1 }
    }

    public func transcribe(audio16kMono: [Float]) async throws -> String {
        lock.withLock {
            $0.receivedSamplesCount = audio16kMono.count
            return $0.transcript
        }
    }

    public func release() async {
        lock.withLock { $0.releaseCalls += 1 }
    }
}
