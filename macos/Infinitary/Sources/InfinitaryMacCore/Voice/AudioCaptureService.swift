import AVFoundation
import Foundation
import os

public enum VoiceAudioConstants {
    public static let sampleRate: Double = 16_000
    public static let preRollMs: Int = 300
    public static let preRollSamples: Int = Int(sampleRate) * preRollMs / 1000 // 4_800
    public static let maxCaptureSeconds: Int = 120
    public static let maxCaptureSamples: Int = Int(sampleRate) * maxCaptureSeconds // 1_920_000
    public static let minHeldClipSeconds: Double = 0.4
    public static let minHeldClipSamples: Int = Int(sampleRate * minHeldClipSeconds) // 6_400
    public static let silenceRMSThreshold: Float = 0.006
}

public struct CapturedAudioClip: Equatable, Sendable {
    public let samples: [Float]
    public let rms: Float
    public let isSilent: Bool

    public init(samples: [Float]) {
        self.samples = samples
        let computed = AudioDSP.computeRMS(samples)
        self.rms = computed
        self.isSilent = AudioDSP.isAudioSilent(samples, threshold: VoiceAudioConstants.silenceRMSThreshold)
    }
}

public enum AudioDSP {
    public static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares: Double = 0
        for s in samples {
            let d = Double(s)
            sumSquares += d * d
        }
        return Float(sqrt(sumSquares / Double(samples.count)))
    }

    public static func isAudioSilent(_ samples: [Float], threshold: Float = VoiceAudioConstants.silenceRMSThreshold) -> Bool {
        computeRMS(samples) < threshold
    }

    public static func normalizedLevel(rms: Float) -> Float {
        min(1.0, max(0.0, rms * 4.0))
    }

    /// Downmixes an arbitrary `AVAudioPCMBuffer` to mono `Float32` samples using equal-weight `1/N` channel averaging.
    public static func downmixToMonoSamples(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frameCount = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frameCount > 0, channels > 0 else { return [] }

        if channels == 1 {
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                if let channelData = buffer.floatChannelData {
                    return Array(UnsafeBufferPointer(start: channelData[0], count: frameCount))
                }
            case .pcmFormatInt16:
                if let channelData = buffer.int16ChannelData {
                    let scale: Float = 1.0 / 32_768.0
                    return UnsafeBufferPointer(start: channelData[0], count: frameCount).map { Float($0) * scale }
                }
            case .pcmFormatInt32:
                if let channelData = buffer.int32ChannelData {
                    let scale = 1.0 / 2_147_483_648.0
                    return UnsafeBufferPointer(start: channelData[0], count: frameCount).map { Float(Double($0) * scale) }
                }
            default:
                break
            }
            if let converted = convertToDeinterleavedFloat32SameRateAndChannels(buffer) {
                return downmixDeinterleavedFloat32Samples(converted)
            }
            return []
        }

        let invChannels = 1.0 / Float(channels)
        if !buffer.format.isInterleaved {
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                if buffer.floatChannelData != nil {
                    return downmixDeinterleavedFloat32Samples(buffer)
                }
            case .pcmFormatInt16:
                if let channelData = buffer.int16ChannelData {
                    let scale = invChannels / 32_768.0
                    var out = [Float](repeating: 0, count: frameCount)
                    out.withUnsafeMutableBufferPointer { outBuf in
                        guard let outPtr = outBuf.baseAddress else { return }
                        for ch in 0..<channels {
                            let src = channelData[ch]
                            for i in 0..<frameCount {
                                outPtr[i] += Float(src[i])
                            }
                        }
                        for i in 0..<frameCount {
                            outPtr[i] *= scale
                        }
                    }
                    return out
                }
            case .pcmFormatInt32:
                if let channelData = buffer.int32ChannelData {
                    let scale = Double(invChannels) / 2_147_483_648.0
                    var sums = [Double](repeating: 0, count: frameCount)
                    sums.withUnsafeMutableBufferPointer { sumBuf in
                        guard let sumPtr = sumBuf.baseAddress else { return }
                        for ch in 0..<channels {
                            let src = channelData[ch]
                            for i in 0..<frameCount {
                                sumPtr[i] += Double(src[i])
                            }
                        }
                    }
                    return sums.map { Float($0 * scale) }
                }
            default:
                break
            }
        } else {
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                if let ptr = buffer.floatChannelData?[0] {
                    var out = [Float](repeating: 0, count: frameCount)
                    out.withUnsafeMutableBufferPointer { outBuf in
                        guard let outPtr = outBuf.baseAddress else { return }
                        for i in 0..<frameCount {
                            let base = i * channels
                            var sum: Float = 0
                            for ch in 0..<channels {
                                sum += ptr[base + ch]
                            }
                            outPtr[i] = sum * invChannels
                        }
                    }
                    return out
                }
            case .pcmFormatInt16:
                if let ptr = buffer.int16ChannelData?[0] {
                    let scale = invChannels / 32_768.0
                    var out = [Float](repeating: 0, count: frameCount)
                    out.withUnsafeMutableBufferPointer { outBuf in
                        guard let outPtr = outBuf.baseAddress else { return }
                        for i in 0..<frameCount {
                            let base = i * channels
                            var sum: Float = 0
                            for ch in 0..<channels {
                                sum += Float(ptr[base + ch])
                            }
                            outPtr[i] = sum * scale
                        }
                    }
                    return out
                }
            case .pcmFormatInt32:
                if let ptr = buffer.int32ChannelData?[0] {
                    let scale = Double(invChannels) / 2_147_483_648.0
                    var out = [Float](repeating: 0, count: frameCount)
                    out.withUnsafeMutableBufferPointer { outBuf in
                        guard let outPtr = outBuf.baseAddress else { return }
                        for i in 0..<frameCount {
                            let base = i * channels
                            var sum: Double = 0
                            for ch in 0..<channels {
                                sum += Double(ptr[base + ch])
                            }
                            outPtr[i] = Float(sum * scale)
                        }
                    }
                    return out
                }
            default:
                break
            }
        }

        if let converted = convertToDeinterleavedFloat32SameRateAndChannels(buffer) {
            return downmixDeinterleavedFloat32Samples(converted)
        }
        return []
    }

    /// Downmixes an arbitrary `AVAudioPCMBuffer` to a mono non-interleaved `Float32` buffer at the source sample rate.
    public static func downmixToMonoFloat32(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frameCount = buffer.frameLength
        guard frameCount > 0, buffer.format.channelCount > 0 else { return nil }
        if buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatFloat32,
           !buffer.format.isInterleaved {
            return buffer
        }

        let samples = downmixToMonoSamples(buffer)
        guard !samples.isEmpty,
              let monoFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: buffer.format.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let monoBuffer = AVAudioPCMBuffer(
                  pcmFormat: monoFormat,
                  frameCapacity: AVAudioFrameCount(samples.count)
              ),
              let dst = monoBuffer.floatChannelData?[0]
        else {
            return nil
        }

        monoBuffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                dst.update(from: base, count: samples.count)
            }
        }
        return monoBuffer
    }

    private static func downmixDeinterleavedFloat32Samples(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frameCount = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frameCount > 0, channels > 0, let channelData = buffer.floatChannelData else {
            return []
        }
        if channels == 1 {
            return Array(UnsafeBufferPointer(start: channelData[0], count: frameCount))
        }
        let invChannels = 1.0 / Float(channels)
        var out = [Float](repeating: 0, count: frameCount)
        out.withUnsafeMutableBufferPointer { outBuf in
            guard let outPtr = outBuf.baseAddress else { return }
            for ch in 0..<channels {
                let src = channelData[ch]
                for i in 0..<frameCount {
                    outPtr[i] += src[i]
                }
            }
            for i in 0..<frameCount {
                outPtr[i] *= invChannels
            }
        }
        return out
    }

    private static func convertToDeinterleavedFloat32SameRateAndChannels(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let channels = buffer.format.channelCount
        guard buffer.frameLength > 0, channels > 0 else { return nil }

        let targetFloatFormat: AVAudioFormat?
        if channels <= 2 {
            targetFloatFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: buffer.format.sampleRate,
                channels: channels,
                interleaved: false
            )
        } else {
            let layout = buffer.format.channelLayout
                ?? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))
            targetFloatFormat = layout.flatMap {
                AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: buffer.format.sampleRate,
                    interleaved: false,
                    channelLayout: $0
                )
            }
        }

        guard let floatFormat = targetFloatFormat,
              let formatConverter = AVAudioConverter(from: buffer.format, to: floatFormat),
              let floatBuffer = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: buffer.frameLength)
        else {
            return nil
        }

        final class InputBox: @unchecked Sendable {
            var consumed = false
            let buffer: AVAudioPCMBuffer
            init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let box = InputBox(buffer)
        var error: NSError?
        let status = formatConverter.convert(to: floatBuffer, error: &error) { _, outStatus in
            if box.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            box.consumed = true
            outStatus.pointee = .haveData
            return box.buffer
        }
        guard status != .error, error == nil, floatBuffer.frameLength > 0 else {
            return nil
        }
        return floatBuffer
    }

    /// Converts an arbitrary `AVAudioPCMBuffer` to `16_000 Hz` mono `Float32` samples via equal-weight channel downmixing and `AVAudioConverter`.
    public static func convertTo16kMonoFloat32(
        buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) -> [Float] {
        guard buffer.frameLength > 0, buffer.format.channelCount > 0 else {
            return []
        }

        if buffer.format.channelCount > 1, buffer.format.sampleRate == targetFormat.sampleRate {
            return downmixToMonoSamples(buffer)
        }

        let inputBuffer: AVAudioPCMBuffer
        let activeConverter: AVAudioConverter
        if buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatFloat32,
           !buffer.format.isInterleaved {
            inputBuffer = buffer
            activeConverter = converter
        } else {
            guard let monoBuffer = downmixToMonoFloat32(buffer) else {
                return []
            }
            if monoBuffer.format.sampleRate == targetFormat.sampleRate,
               targetFormat.channelCount == 1,
               targetFormat.commonFormat == .pcmFormatFloat32,
               !targetFormat.isInterleaved,
               let ptr = monoBuffer.floatChannelData?[0] {
                return Array(UnsafeBufferPointer(start: ptr, count: Int(monoBuffer.frameLength)))
            }
            inputBuffer = monoBuffer
            if converter.inputFormat.channelCount == 1,
               converter.inputFormat.sampleRate == monoBuffer.format.sampleRate,
               converter.inputFormat.commonFormat == .pcmFormatFloat32,
               !converter.inputFormat.isInterleaved {
                activeConverter = converter
            } else if let monoConverter = AVAudioConverter(from: monoBuffer.format, to: targetFormat) {
                activeConverter = monoConverter
            } else {
                return []
            }
        }

        let ratio = targetFormat.sampleRate / inputBuffer.format.sampleRate
        let outCapacity = max(1, AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 16)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return []
        }

        final class InputBox: @unchecked Sendable {
            var consumed = false
            let buffer: AVAudioPCMBuffer
            init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let box = InputBox(inputBuffer)
        var error: NSError?
        let status = activeConverter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if box.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            box.consumed = true
            outStatus.pointee = .haveData
            return box.buffer
        }

        guard status != .error, error == nil, let channelData = outputBuffer.floatChannelData else {
            return []
        }
        let count = Int(outputBuffer.frameLength)
        return Array(UnsafeBufferPointer(start: channelData[0], count: count))
    }
}

/// Lock-guarded sample accumulator safe for CoreAudio real-time tap threads under Swift 6 strict concurrency.
public final class AudioCaptureBuffer: @unchecked Sendable {
    private struct State {
        var capturing = false
        var preRoll: [Float] = []
        var captured: [Float] = []
        var limitNotified = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let maxPreRoll: Int
    private let maxCapture: Int

    public init(
        maxPreRoll: Int = VoiceAudioConstants.preRollSamples,
        maxCapture: Int = VoiceAudioConstants.maxCaptureSamples
    ) {
        self.maxPreRoll = maxPreRoll
        self.maxCapture = maxCapture
    }

    public func append(_ samples: [Float]) -> (rms: Float, limitReached: Bool) {
        let rms = AudioDSP.computeRMS(samples)
        let reached = lock.withLock { state -> Bool in
            if !state.capturing {
                state.preRoll.append(contentsOf: samples)
                if state.preRoll.count > maxPreRoll {
                    state.preRoll.removeFirst(state.preRoll.count - maxPreRoll)
                }
                return false
            }
            let remaining = max(0, maxCapture - state.captured.count)
            if remaining > 0 {
                state.captured.append(contentsOf: samples.prefix(remaining))
            }
            if state.captured.count >= maxCapture && !state.limitNotified {
                state.limitNotified = true
                return true
            }
            return false
        }
        return (rms, reached)
    }

    public func beginCapture() {
        lock.withLock { state in
            state.capturing = true
            state.captured = state.preRoll
            if state.captured.count > maxCapture {
                state.captured = Array(state.captured.prefix(maxCapture))
            }
            state.preRoll.removeAll(keepingCapacity: false)
        }
    }

    public func finishAndClear() -> [Float] {
        lock.withLock { state in
            let out = state.capturing ? state.captured : state.preRoll
            state.capturing = false
            state.limitNotified = false
            state.preRoll.removeAll(keepingCapacity: false)
            state.captured.removeAll(keepingCapacity: false)
            return out
        }
    }

    public func clear() {
        _ = finishAndClear()
    }
}

public protocol AudioCaptureProviding: Sendable {
    func start(
        onLevel: @escaping @Sendable (Float) -> Void,
        onLimitReached: @escaping @Sendable () -> Void
    ) async throws
    func beginCapture()
    func endCapture() async throws -> CapturedAudioClip
    func stop()
}

public enum AudioCaptureError: Error, LocalizedError, Sendable {
    case invalidAudioFormat
    case missingTestWav(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidAudioFormat:
            "Microphone audio format is unavailable." // i18n-exempt: internal diagnostic
        case .missingTestWav(let url):
            "Test audio WAV file could not be read at \(url.path)." // i18n-exempt: internal diagnostic
        }
    }
}

/// Live microphone capture via `AVAudioEngine`, resampling to 16 kHz mono Float32 with 300 ms pre-roll and 120 s cap.
public final class AVAudioEngineCaptureProvider: AudioCaptureProviding, @unchecked Sendable {
    private let stateLock = OSAllocatedUnfairLock<EngineState?>(initialState: nil)
    private let buffer = AudioCaptureBuffer()

    private final class EngineState: @unchecked Sendable {
        let engine: AVAudioEngine
        init(engine: AVAudioEngine) { self.engine = engine }
    }

    public init() {}

    public func start(
        onLevel: @escaping @Sendable (Float) -> Void,
        onLimitReached: @escaping @Sendable () -> Void
    ) async throws {
        stop()
        buffer.clear()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        let converterInputFormat: AVAudioFormat?
        if inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32,
           !inputFormat.isInterleaved {
            converterInputFormat = inputFormat
        } else {
            converterInputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: inputFormat.sampleRate,
                channels: 1,
                interleaved: false
            )
        }
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let monoInputFormat = converterInputFormat,
              let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: VoiceAudioConstants.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let converter = AVAudioConverter(from: monoInputFormat, to: targetFormat)
        else {
            throw AudioCaptureError.invalidAudioFormat
        }

        let accumulator = buffer
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { pcmBuffer, _ in
            let chunk = AudioDSP.convertTo16kMonoFloat32(
                buffer: pcmBuffer,
                converter: converter,
                targetFormat: targetFormat
            )
            guard !chunk.isEmpty else { return }
            let result = accumulator.append(chunk)
            onLevel(AudioDSP.normalizedLevel(rms: result.rms))
            if result.limitReached {
                onLimitReached()
            }
        }

        engine.prepare()
        try engine.start()
        stateLock.withLock { $0 = EngineState(engine: engine) }
    }

    public func beginCapture() {
        buffer.beginCapture()
    }

    public func endCapture() async throws -> CapturedAudioClip {
        teardownEngine()
        let samples = buffer.finishAndClear()
        return CapturedAudioClip(samples: samples)
    }

    public func stop() {
        teardownEngine()
        buffer.clear()
    }

    private func teardownEngine() {
        let current = stateLock.withLock { state -> EngineState? in
            let existing = state
            state = nil
            return existing
        }
        if let current {
            current.engine.inputNode.removeTap(onBus: 0)
            current.engine.stop()
        }
    }
}

/// Deterministic `INFINITARY_TEST_AUDIO_WAV` capture provider supporting 16 kHz & 48 kHz mono/stereo WAV resampling.
public final class WavFileAudioCaptureProvider: AudioCaptureProviding, @unchecked Sendable {
    private struct WavState {
        var cachedSamples: [Float]?
        var onLevel: (@Sendable (Float) -> Void)?
        var onLimitReached: (@Sendable () -> Void)?
    }

    private let wavURL: URL
    private let buffer = AudioCaptureBuffer()
    private let stateLock = OSAllocatedUnfairLock<WavState>(initialState: WavState())

    public init(wavURL: URL) {
        self.wavURL = wavURL
    }

    public func start(
        onLevel: @escaping @Sendable (Float) -> Void,
        onLimitReached: @escaping @Sendable () -> Void
    ) async throws {
        buffer.clear()
        let samples = try Self.loadResampled16kMono(url: wavURL)
        stateLock.withLock { state in
            state.cachedSamples = samples
            state.onLevel = onLevel
            state.onLimitReached = onLimitReached
        }

        let chunkSize = 1600 // 100 ms at 16 kHz
        var idx = 0
        while idx < samples.count {
            let end = min(samples.count, idx + chunkSize)
            let slice = Array(samples[idx..<end])
            let res = buffer.append(slice)
            onLevel(AudioDSP.normalizedLevel(rms: res.rms))
            idx = end
        }
    }

    public func beginCapture() {
        let state = stateLock.withLock { $0 }
        guard let samples = state.cachedSamples else {
            buffer.beginCapture()
            return
        }
        buffer.clear()
        buffer.beginCapture()

        let chunkSize = 1600
        var idx = 0
        while idx < samples.count {
            let end = min(samples.count, idx + chunkSize)
            let slice = Array(samples[idx..<end])
            let res = buffer.append(slice)
            state.onLevel?(AudioDSP.normalizedLevel(rms: res.rms))
            if res.limitReached {
                state.onLimitReached?()
                break
            }
            idx = end
        }
    }

    public func endCapture() async throws -> CapturedAudioClip {
        stateLock.withLock { state in
            state.cachedSamples = nil
            state.onLevel = nil
            state.onLimitReached = nil
        }
        let samples = buffer.finishAndClear()
        return CapturedAudioClip(samples: samples)
    }

    public func stop() {
        stateLock.withLock { state in
            state.cachedSamples = nil
            state.onLevel = nil
            state.onLimitReached = nil
        }
        buffer.clear()
    }

    public static func loadResampled16kMono(url: URL) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioCaptureError.missingTestWav(url)
        }
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount)
        else {
            return []
        }
        try file.read(into: inputBuffer)

        if sourceFormat.sampleRate == VoiceAudioConstants.sampleRate,
           sourceFormat.channelCount == 1,
           sourceFormat.commonFormat == .pcmFormatFloat32,
           !sourceFormat.isInterleaved,
           let channelData = inputBuffer.floatChannelData {
            return Array(UnsafeBufferPointer(start: channelData[0], count: Int(inputBuffer.frameLength)))
        }

        if sourceFormat.sampleRate == VoiceAudioConstants.sampleRate,
           sourceFormat.channelCount > 1 {
            return AudioDSP.downmixToMonoSamples(inputBuffer)
        }

        let monoSourceFormat: AVAudioFormat?
        if sourceFormat.channelCount == 1,
           sourceFormat.commonFormat == .pcmFormatFloat32,
           !sourceFormat.isInterleaved {
            monoSourceFormat = sourceFormat
        } else {
            monoSourceFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sourceFormat.sampleRate,
                channels: 1,
                interleaved: false
            )
        }

        guard let converterInputFormat = monoSourceFormat,
              let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: VoiceAudioConstants.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let converter = AVAudioConverter(from: converterInputFormat, to: targetFormat)
        else {
            throw AudioCaptureError.invalidAudioFormat
        }
        return AudioDSP.convertTo16kMonoFloat32(
            buffer: inputBuffer,
            converter: converter,
            targetFormat: targetFormat
        )
    }
}
