import Foundation
import InfinitaryMacCore

public enum WavSampleFormat: String, Sendable, Equatable {
    case f32
    case i16

    var formatTag: UInt16 {
        switch self {
        case .f32: 3
        case .i16: 1
        }
    }

    var bitsPerSample: UInt16 {
        switch self {
        case .f32: 32
        case .i16: 16
        }
    }
}

public enum WavPresetID: String, CaseIterable, Sendable, Equatable {
    case speechTone48kStereo = "speech_tone_48k_stereo"
    case speechTone16kMono = "speech_tone_16k_mono"
    case silenceSubThreshold = "silence_sub_threshold"
    case silenceAboveThreshold = "silence_above_threshold"
    case shortHold250ms = "short_hold_250ms"
    case longClip120sBoundary = "long_clip_120s_boundary"
    case asymmetricStereo48k = "asymmetric_stereo_48k"
}

public struct WavPresetSpec: Sendable, Equatable {
    public let id: WavPresetID
    public let filename: String
    public let sampleRate: Int
    public let channels: Int
    public let format: WavSampleFormat
    public let durationSeconds: Double
    public let expectedRMS: Double
    public let expectedMono16kFrames: Int
    public let expectedSilent: Bool
}

public struct ParsedWavResult: Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let format: WavSampleFormat
    public let bitsPerSample: UInt16
    public let frameCount: Int
    public let rawMono: [Float]
    public let mono16k: [Float]
    public let rms: Float
}

public enum WavFixtureError: Error, Sendable {
    case invalidSampleRate(Int)
    case invalidChannelCount(Int)
    case channelLengthMismatch(Int, Int)
    case malformedContainer(String)
}

/// Deterministic 44-byte RIFF/WAVE PCM fixture generator matching `tests/hybrid-e2e/helpers/wavFixtures.ts`.
public enum WavFixtureGenerator {
    public static let riffHeaderBytes = 44
    public static let whisperSampleRate = 16_000
    public static let overCapFrames = VoiceAudioConstants.maxCaptureSamples + 160

    public static func spec(for id: WavPresetID) -> WavPresetSpec {
        switch id {
        case .speechTone48kStereo:
            WavPresetSpec(
                id: id,
                filename: "\(id.rawValue).wav",
                sampleRate: 48_000,
                channels: 2,
                format: .f32,
                durationSeconds: 1.0,
                expectedRMS: 0.25 / sqrt(2.0),
                expectedMono16kFrames: 16_000,
                expectedSilent: false
            )
        case .speechTone16kMono:
            WavPresetSpec(
                id: id,
                filename: "\(id.rawValue).wav",
                sampleRate: whisperSampleRate,
                channels: 1,
                format: .f32,
                durationSeconds: 1.0,
                expectedRMS: 0.25 / sqrt(2.0),
                expectedMono16kFrames: 16_000,
                expectedSilent: false
            )
        case .silenceSubThreshold:
            WavPresetSpec(
                id: id,
                filename: "\(id.rawValue).wav",
                sampleRate: 48_000,
                channels: 1,
                format: .f32,
                durationSeconds: 1.0,
                expectedRMS: 0.005 / sqrt(2.0),
                expectedMono16kFrames: 16_000,
                expectedSilent: true
            )
        case .silenceAboveThreshold:
            WavPresetSpec(
                id: id,
                filename: "\(id.rawValue).wav",
                sampleRate: 48_000,
                channels: 1,
                format: .f32,
                durationSeconds: 1.0,
                expectedRMS: 0.012 / sqrt(2.0),
                expectedMono16kFrames: 16_000,
                expectedSilent: false
            )
        case .shortHold250ms:
            WavPresetSpec(
                id: id,
                filename: "\(id.rawValue).wav",
                sampleRate: whisperSampleRate,
                channels: 1,
                format: .f32,
                durationSeconds: 0.25,
                expectedRMS: 0.25 / sqrt(2.0),
                expectedMono16kFrames: 4_000,
                expectedSilent: false
            )
        case .longClip120sBoundary:
            WavPresetSpec(
                id: id,
                filename: "\(id.rawValue).wav",
                sampleRate: whisperSampleRate,
                channels: 1,
                format: .f32,
                durationSeconds: Double(VoiceAudioConstants.maxCaptureSeconds),
                expectedRMS: 0.20 / sqrt(2.0),
                expectedMono16kFrames: VoiceAudioConstants.maxCaptureSamples,
                expectedSilent: false
            )
        case .asymmetricStereo48k:
            WavPresetSpec(
                id: id,
                filename: "\(id.rawValue).wav",
                sampleRate: 48_000,
                channels: 2,
                format: .i16,
                durationSeconds: 0.6,
                expectedRMS: 0.15 / sqrt(2.0),
                expectedMono16kFrames: 9_600,
                expectedSilent: false
            )
        }
    }

    public static func generateSineWave(
        sampleRate: Int,
        frequencyHz: Double = 440.0,
        amplitude: Float,
        frameCount: Int
    ) -> [Float] {
        guard sampleRate > 0, frameCount > 0 else { return [] }
        let angular = 2.0 * Double.pi * frequencyHz / Double(sampleRate)
        var samples = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            samples[i] = amplitude * Float(sin(angular * Double(i)))
        }
        return samples
    }

    public static func resampleLinear(
        _ input: [Float],
        inputRate: Int,
        outputRate: Int
    ) -> [Float] {
        guard inputRate > 0, outputRate > 0 else { return [] }
        if inputRate == outputRate { return input }
        let ratio = Double(inputRate) / Double(outputRate)
        let outLength = Int((Double(input.count) / ratio).rounded())
        var out = [Float](repeating: 0, count: outLength)
        for i in 0..<outLength {
            let pos = Double(i) * ratio
            let idx = Int(floor(pos))
            let frac = Float(pos - Double(idx))
            let a = idx < input.count ? input[idx] : 0
            let b = (idx + 1) < input.count ? input[idx + 1] : a
            out[i] = a + (b - a) * frac
        }
        return out
    }

    public static func buildWavData(
        sampleRate: Int,
        channels: Int,
        format: WavSampleFormat,
        left: [Float],
        right: [Float]? = nil
    ) throws -> Data {
        guard sampleRate > 0 else { throw WavFixtureError.invalidSampleRate(sampleRate) }
        guard channels == 1 || channels == 2 else { throw WavFixtureError.invalidChannelCount(channels) }
        let rightChannel = right ?? left
        if channels == 2 && left.count != rightChannel.count {
            throw WavFixtureError.channelLengthMismatch(left.count, rightChannel.count)
        }

        let frameCount = left.count
        let bitsPerSample = format.bitsPerSample
        let blockAlign = UInt16(channels) * (bitsPerSample / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataByteSize = UInt32(frameCount) * UInt32(blockAlign)

        var data = Data(capacity: riffHeaderBytes + Int(dataByteSize))
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(36 &+ dataByteSize, to: &data)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(16, to: &data)
        appendUInt16LE(format.formatTag, to: &data)
        appendUInt16LE(UInt16(channels), to: &data)
        appendUInt32LE(UInt32(sampleRate), to: &data)
        appendUInt32LE(byteRate, to: &data)
        appendUInt16LE(blockAlign, to: &data)
        appendUInt16LE(bitsPerSample, to: &data)
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(dataByteSize, to: &data)

        for i in 0..<frameCount {
            let lSample = clampSample(left[i])
            if format == .f32 {
                appendFloat32LE(lSample, to: &data)
                if channels == 2 {
                    appendFloat32LE(clampSample(rightChannel[i]), to: &data)
                }
            } else {
                appendInt16LE(Int16((Double(lSample) * 32_767.0).rounded()), to: &data)
                if channels == 2 {
                    let rSample = clampSample(rightChannel[i])
                    appendInt16LE(Int16((Double(rSample) * 32_767.0).rounded()), to: &data)
                }
            }
        }
        return data
    }

    public static func buildPreset(_ preset: WavPresetID, overCap: Bool = false) throws -> Data {
        switch preset {
        case .speechTone48kStereo:
            let tone = generateSineWave(sampleRate: 48_000, amplitude: 0.25, frameCount: 48_000)
            return try buildWavData(sampleRate: 48_000, channels: 2, format: .f32, left: tone, right: tone)
        case .speechTone16kMono:
            let tone = generateSineWave(sampleRate: whisperSampleRate, amplitude: 0.25, frameCount: whisperSampleRate)
            return try buildWavData(sampleRate: whisperSampleRate, channels: 1, format: .f32, left: tone)
        case .silenceSubThreshold:
            let tone = generateSineWave(sampleRate: 48_000, amplitude: 0.005, frameCount: 48_000)
            return try buildWavData(sampleRate: 48_000, channels: 1, format: .f32, left: tone)
        case .silenceAboveThreshold:
            let tone = generateSineWave(sampleRate: 48_000, amplitude: 0.012, frameCount: 48_000)
            return try buildWavData(sampleRate: 48_000, channels: 1, format: .f32, left: tone)
        case .shortHold250ms:
            let tone = generateSineWave(sampleRate: whisperSampleRate, amplitude: 0.25, frameCount: 4_000)
            return try buildWavData(sampleRate: whisperSampleRate, channels: 1, format: .f32, left: tone)
        case .longClip120sBoundary:
            let frames = overCap ? overCapFrames : VoiceAudioConstants.maxCaptureSamples
            let tone = generateSineWave(sampleRate: whisperSampleRate, amplitude: 0.20, frameCount: frames)
            return try buildWavData(sampleRate: whisperSampleRate, channels: 1, format: .f32, left: tone)
        case .asymmetricStereo48k:
            let frames = Int((48_000.0 * 0.6).rounded())
            let left = generateSineWave(sampleRate: 48_000, amplitude: 0.30, frameCount: frames)
            let right = [Float](repeating: 0, count: frames)
            return try buildWavData(sampleRate: 48_000, channels: 2, format: .i16, left: left, right: right)
        }
    }

    @discardableResult
    public static func writePreset(_ preset: WavPresetID, in directory: URL, overCap: Bool = false) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(spec(for: preset).filename, isDirectory: false)
        let data = try buildPreset(preset, overCap: overCap)
        try data.write(to: url, options: .atomic)
        return url
    }

    public static func parseWavToMono16k(_ data: Data) throws -> ParsedWavResult {
        guard data.count >= riffHeaderBytes else {
            throw WavFixtureError.malformedContainer("Too short: \(data.count)")
        }
        guard String(data: data[0..<4], encoding: .ascii) == "RIFF",
              String(data: data[8..<12], encoding: .ascii) == "WAVE" else {
            throw WavFixtureError.malformedContainer("Missing RIFF/WAVE header")
        }

        var formatTag: UInt16 = 0
        var channels = 0
        var sampleRate = 0
        var bitsPerSample: UInt16 = 0
        var dataRange: Range<Int>?

        var at = 12
        while at + 8 <= data.count {
            let chunkID = String(data: data[at..<(at + 4)], encoding: .ascii) ?? ""
            let chunkSize = Int(readUInt32LE(data, at: at + 4))
            let content = at + 8
            guard content + chunkSize <= data.count else {
                throw WavFixtureError.malformedContainer("Chunk \(chunkID) overflows")
            }
            if chunkID == "fmt " {
                guard chunkSize >= 16 else { throw WavFixtureError.malformedContainer("Short fmt") }
                formatTag = readUInt16LE(data, at: content)
                channels = Int(readUInt16LE(data, at: content + 2))
                sampleRate = Int(readUInt32LE(data, at: content + 4))
                bitsPerSample = readUInt16LE(data, at: content + 14)
            } else if chunkID == "data" {
                dataRange = content..<(content + chunkSize)
            }
            at = content + chunkSize + (chunkSize % 2)
        }

        guard let range = dataRange else {
            throw WavFixtureError.malformedContainer("Missing data chunk")
        }
        guard channels == 1 || channels == 2 else {
            throw WavFixtureError.invalidChannelCount(channels)
        }
        let format: WavSampleFormat
        if formatTag == 3 && bitsPerSample == 32 {
            format = .f32
        } else if formatTag == 1 && bitsPerSample == 16 {
            format = .i16
        } else {
            throw WavFixtureError.malformedContainer("Unsupported format \(formatTag)/\(bitsPerSample)")
        }

        let blockAlign = channels * Int(bitsPerSample / 8)
        let frameCount = range.count / blockAlign
        var rawMono = [Float](repeating: 0, count: frameCount)
        var pos = range.lowerBound
        for i in 0..<frameCount {
            if format == .f32 {
                let l = readFloat32LE(data, at: pos)
                pos += 4
                if channels == 2 {
                    let r = readFloat32LE(data, at: pos)
                    pos += 4
                    rawMono[i] = 0.5 * (l + r)
                } else {
                    rawMono[i] = l
                }
            } else {
                let l = Float(readInt16LE(data, at: pos)) / 32_768.0
                pos += 2
                if channels == 2 {
                    let r = Float(readInt16LE(data, at: pos)) / 32_768.0
                    pos += 2
                    rawMono[i] = 0.5 * (l + r)
                } else {
                    rawMono[i] = l
                }
            }
        }
        let mono16k = resampleLinear(rawMono, inputRate: sampleRate, outputRate: whisperSampleRate)
        return ParsedWavResult(
            sampleRate: sampleRate,
            channels: channels,
            format: format,
            bitsPerSample: bitsPerSample,
            frameCount: frameCount,
            rawMono: rawMono,
            mono16k: mono16k,
            rms: AudioDSP.computeRMS(mono16k)
        )
    }

    private static func clampSample(_ v: Float) -> Float {
        min(1.0, max(-1.0, v))
    }

    private static func appendUInt16LE(_ v: UInt16, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ v: UInt32, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendInt16LE(_ v: Int16, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendFloat32LE(_ v: Float, to data: inout Data) {
        var bits = v.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readInt16LE(_ data: Data, at offset: Int) -> Int16 {
        Int16(bitPattern: readUInt16LE(data, at: offset))
    }

    private static func readFloat32LE(_ data: Data, at offset: Int) -> Float {
        Float(bitPattern: readUInt32LE(data, at: offset))
    }
}
