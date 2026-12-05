import AVFoundation
import Foundation
import os
import Testing
@testable import InfinitaryMacCore

private enum TestSampleEncoding {
    case float32
    case int16
    case int24
    case int32
}

private enum TestWavHelper {
    static func writeSineWav(
        to url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        durationSeconds: Double,
        amplitude: Float
    ) throws {
        try writeMultiChannelSineWav(
            to: url,
            sampleRate: sampleRate,
            channelAmplitudes: Array(repeating: amplitude, count: Int(channels)),
            durationSeconds: durationSeconds,
            encoding: .float32
        )
    }

    static func writeMultiChannelSineWav(
        to url: URL,
        sampleRate: Double,
        channelAmplitudes: [Float],
        durationSeconds: Double,
        encoding: TestSampleEncoding = .float32
    ) throws {
        let channels = AVAudioChannelCount(channelAmplitudes.count)
        let format: AVAudioFormat
        if channels > 2 {
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
            format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                interleaved: false,
                channelLayout: layout
            )
        } else {
            format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: channels,
                interleaved: false
            )!
        }

        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        for ch in 0..<channelAmplitudes.count {
            let ptr = buffer.floatChannelData![ch]
            let amp = channelAmplitudes[ch]
            for i in 0..<Int(frameCount) {
                ptr[i] = amp * sinf(2.0 * Float.pi * 440.0 * Float(i) / Float(sampleRate))
            }
        }

        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        switch encoding {
        case .float32:
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = true
        case .int16:
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
        case .int24:
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
        case .int32:
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = false
        }
        if channels > 2, let layoutData = format.settings[AVChannelLayoutKey] {
            settings[AVChannelLayoutKey] = layoutData
        }

        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
    }

    static func makeDirectPCMBuffer(
        sampleRate: Double,
        channelAmplitudes: [Float],
        durationSeconds: Double,
        commonFormat: AVAudioCommonFormat,
        interleaved: Bool
    ) -> AVAudioPCMBuffer {
        let channels = AVAudioChannelCount(channelAmplitudes.count)
        let format: AVAudioFormat
        if channels > 2 {
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
            format = AVAudioFormat(
                commonFormat: commonFormat,
                sampleRate: sampleRate,
                interleaved: interleaved,
                channelLayout: layout
            )
        } else {
            format = AVAudioFormat(
                commonFormat: commonFormat,
                sampleRate: sampleRate,
                channels: channels,
                interleaved: interleaved
            )!
        }

        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount

        let chCount = channelAmplitudes.count
        for i in 0..<Int(frameCount) {
            let baseSine = sinf(2.0 * Float.pi * 440.0 * Float(i) / Float(sampleRate))
            for ch in 0..<chCount {
                let sample = max(-0.99, min(0.99, channelAmplitudes[ch] * baseSine))
                switch commonFormat {
                case .pcmFormatFloat32:
                    if interleaved {
                        buffer.floatChannelData![0][i * chCount + ch] = sample
                    } else {
                        buffer.floatChannelData![ch][i] = sample
                    }
                case .pcmFormatInt16:
                    let val = Int16(sample * 32_767.0)
                    if interleaved {
                        buffer.int16ChannelData![0][i * chCount + ch] = val
                    } else {
                        buffer.int16ChannelData![ch][i] = val
                    }
                case .pcmFormatInt32:
                    let val = Int32(Double(sample) * 2_147_483_647.0)
                    if interleaved {
                        buffer.int32ChannelData![0][i * chCount + ch] = val
                    } else {
                        buffer.int32ChannelData![ch][i] = val
                    }
                case .pcmFormatFloat64:
                    let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                    if interleaved {
                        let ptr = abl[0].mData!.assumingMemoryBound(to: Double.self)
                        ptr[i * chCount + ch] = Double(sample)
                    } else {
                        let ptr = abl[ch].mData!.assumingMemoryBound(to: Double.self)
                        ptr[i] = Double(sample)
                    }
                default:
                    break
                }
            }
        }
        return buffer
    }
}

@Suite("F14 Voice STT Pipeline & Test Seams")
struct VoicePipelineTests {
    @Test func hallucinationFilterAndTranscriptInsertionPreserveCJKAndSpacing() {
        #expect(VoiceTranscriptFilter.isLikelyHallucination("Thank you."))
        #expect(VoiceTranscriptFilter.isLikelyHallucination("thanks for watching!"))
        #expect(VoiceTranscriptFilter.isLikelyHallucination("   "))
        #expect(!VoiceTranscriptFilter.isLikelyHallucination("ship the fix"))
        #expect(!VoiceTranscriptFilter.isLikelyHallucination("こんにちは"))
        #expect(!VoiceTranscriptFilter.isLikelyHallucination("部署到生产环境"))

        let mid = VoiceTranscriptFilter.insertVoiceTranscript(current: "hello world", caret: 5, transcript: "there")
        #expect(mid.text == "hello there world")
        #expect(mid.caret == 11)

        let punct = VoiceTranscriptFilter.insertVoiceTranscript(current: "hello, world", caret: 5, transcript: "friend")
        #expect(punct.text == "hello friend, world")

        let emojiInsert = VoiceTranscriptFilter.insertVoiceTranscript(current: "🥳🥳🥳 hello", caret: 7, transcript: "world")
        #expect(emojiInsert.text == "🥳🥳🥳 world hello")
        #expect(emojiInsert.caret == 13)
    }

    @Test func wavProviderFiresOnLimitReachedForOver120SecondWav() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-wav-125s-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let wav125s = tmp.appendingPathComponent("long125s.wav")
        try TestWavHelper.writeSineWav(to: wav125s, sampleRate: 16_000, channels: 1, durationSeconds: 125.0, amplitude: 0.2)

        let limitHits = OSAllocatedUnfairLock<Int>(initialState: 0)
        let provider = WavFileAudioCaptureProvider(wavURL: wav125s)
        try await provider.start(
            onLevel: { _ in },
            onLimitReached: { limitHits.withLock { $0 += 1 } }
        )
        #expect(limitHits.withLock { $0 } == 0)

        provider.beginCapture()
        #expect(limitHits.withLock { $0 } == 1)

        let clip = try await provider.endCapture()
        #expect(clip.samples.count == VoiceAudioConstants.maxCaptureSamples)
    }

    @Test func wavProviderResamples48kStereoAnd16kMonoAndDetectsSilence() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-wav-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let wav48k = tmp.appendingPathComponent("tone48k.wav")
        try TestWavHelper.writeSineWav(to: wav48k, sampleRate: 48_000, channels: 2, durationSeconds: 0.6, amplitude: 0.25)

        let wavSilent = tmp.appendingPathComponent("silent16k.wav")
        try TestWavHelper.writeSineWav(to: wavSilent, sampleRate: 16_000, channels: 1, durationSeconds: 0.6, amplitude: 0.0005)

        let loudProvider = WavFileAudioCaptureProvider(wavURL: wav48k)
        try await loudProvider.start(onLevel: { _ in }, onLimitReached: {})
        loudProvider.beginCapture()
        let loudClip = try await loudProvider.endCapture()
        #expect(loudClip.samples.count >= 9_000)
        #expect(!loudClip.isSilent)
        #expect(loudClip.rms > VoiceAudioConstants.silenceRMSThreshold)

        let silentProvider = WavFileAudioCaptureProvider(wavURL: wavSilent)
        try await silentProvider.start(onLevel: { _ in }, onLimitReached: {})
        silentProvider.beginCapture()
        let silentClip = try await silentProvider.endCapture()
        #expect(silentClip.isSilent)
        #expect(silentClip.rms < VoiceAudioConstants.silenceRMSThreshold)
    }

    @MainActor
    @Test func envSeamsDriveConsentDeniedMicSilenceAndTranscriptInjection() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let wav16k = tmp.appendingPathComponent("speech16k.wav")
        try TestWavHelper.writeSineWav(to: wav16k, sampleRate: 16_000, channels: 1, durationSeconds: 0.6, amplitude: 0.2)

        // 1. Model not ready -> consent notice, no recording starts
        let consentController = VoiceController.makeDefault(
            config: AppLaunchConfig.fromEnvironment(arguments: ["InfinitaryMac", "--user-data-dir", tmp.path]),
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "0",
                "INFINITARY_TEST_AUDIO_WAV": wav16k.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "hello captain",
            ]
        )
        let startedWhenUnready = await consentController.startRecording()
        #expect(startedWhenUnready == false)
        #expect(consentController.voiceNotice == .consent(sizeLabel: "1.6 GB"))

        consentController.confirmModelDownload()
        try await Task.sleep(for: .milliseconds(50))
        #expect(consentController.voiceModelReady == true)
        #expect(consentController.voiceNotice == nil)

        // 2. Denied mic -> micOff notice
        let deniedController = VoiceController.makeDefault(
            config: AppLaunchConfig.fromEnvironment(arguments: ["InfinitaryMac", "--user-data-dir", tmp.path]),
            environment: [
                "INFINITARY_MIC_ACCESS": "denied",
                "INFINITARY_TEST_VOICE_READY": "1",
                "INFINITARY_TEST_AUDIO_WAV": wav16k.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "ignored",
            ]
        )
        #expect(await deniedController.startRecording() == false)
        #expect(deniedController.voiceNotice == .micOff)

        // 3. Full granted pipeline -> inserts transcript into composer
        let composer = ComposerStore()
        let fullController = VoiceController.makeDefault(
            config: AppLaunchConfig.fromEnvironment(arguments: ["InfinitaryMac", "--user-data-dir", tmp.path]),
            environment: [
                "INFINITARY_MIC_ACCESS": "granted",
                "INFINITARY_TEST_VOICE_READY": "1",
                "INFINITARY_TEST_AUDIO_WAV": wav16k.path,
                "INFINITARY_TEST_VOICE_TRANSCRIPT": "deploy the mac app",
            ]
        )
        let target = TestComposerTarget(store: composer)
        fullController.fieldRegistry.register(target)

        #expect(await fullController.startRecording() == true)
        let transcript = await fullController.acceptRecording(held: true)
        #expect(transcript == "deploy the mac app")
        #expect(composer.draft == "deploy the mac app")
    }

    @MainActor
    @Test func releasingOrAbandoningDuringAsyncStartRecordingNeverStaysStuckRecording() async throws {
        let slowCapture = SlowStartAudioCaptureProvider(delay: .milliseconds(100))
        let recognizer = TestSpeechRecognizer(ready: true, transcript: "quick tap")
        let mic = EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"])
        let controller = VoiceController(micAccess: mic, audioCapture: slowCapture, speechRecognizer: recognizer)

        let startTask = Task { await controller.startRecording() }
        try await Task.sleep(for: .milliseconds(25))
        _ = await controller.acceptRecording(held: true)
        let started = await startTask.value
        #expect(started == false)
        #expect(controller.isRecording == false)
        #expect(controller.keyStateMachine.isRecording == false)
        #expect(slowCapture.endCalls == 1)

        // Now test abandonRecording() mid-start
        let slowCapture2 = SlowStartAudioCaptureProvider(delay: .milliseconds(100))
        let controller2 = VoiceController(micAccess: mic, audioCapture: slowCapture2, speechRecognizer: recognizer)
        _ = controller2.keyStateMachine.handleFlagsChanged(keyCode: 61, modifierFlags: [.option])
        let startTask2 = Task { await controller2.startRecording() }
        try await Task.sleep(for: .milliseconds(25))
        controller2.abandonRecording()
        let started2 = await startTask2.value
        #expect(started2 == false)
        #expect(controller2.isRecording == false)
        #expect(controller2.keyStateMachine.isRecording == false)
        #expect(slowCapture2.stopCalls >= 1)
    }

    @MainActor
    @Test func startRecordingCannotReenterWhileAcceptRecordingAwaitsEndCapture() async throws {
        let slowEnd = SlowEndAudioCaptureProvider()
        let recognizer = TestSpeechRecognizer(ready: true, transcript: "hello world")
        let mic = EnvMicAccessProvider(environment: ["INFINITARY_MIC_ACCESS": "granted"])
        let controller = VoiceController(micAccess: mic, audioCapture: slowEnd, speechRecognizer: recognizer)

        #expect(await controller.startRecording() == true)
        #expect(slowEnd.startCalls == 1)

        let acceptTask = Task { await controller.acceptRecording(held: false) }
        await slowEnd.waitUntilEndStarted()

        #expect(controller.isRecording == false)
        #expect(controller.isTranscribing == true)
        #expect(await controller.startRecording() == false)
        controller.handleKeyAction(.startRecording)
        #expect(slowEnd.startCalls == 1)

        slowEnd.resumeEnd(with: .success(CapturedAudioClip(samples: [Float](repeating: 0.2, count: 1_000))))
        let result = await acceptTask.value
        #expect(result == "hello world")
        #expect(controller.isTranscribing == false)

        // Error path during endCapture() also resets isTranscribing cleanly
        #expect(await controller.startRecording() == true)
        let failTask = Task { await controller.acceptRecording(held: false) }
        await slowEnd.waitUntilEndStarted()
        #expect(controller.isTranscribing == true)
        slowEnd.resumeEnd(with: .failure(NSError(domain: "SlowEnd", code: 1)))
        #expect(await failTask.value == nil)
        #expect(controller.isTranscribing == false)
        #expect(controller.voiceNotice == .transcribeFailed)
    }

    @Test func wavProviderDownmixesLeftOnlyRightOnlySymmetricAndMultiChannelWithEqualWeight() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-downmix-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // 48 kHz stereo Int16 & Float32: L-only and R-only must match equal-weight 0.5*(L+R) RMS (~0.106066)
        let cases: [(name: String, rate: Double, amps: [Float], encoding: TestSampleEncoding, expectedRMS: Float)] = [
            ("left_only_48k_f32.wav", 48_000, [0.30, 0.0], .float32, 0.106066),
            ("right_only_48k_f32.wav", 48_000, [0.0, 0.30], .float32, 0.106066),
            ("left_only_48k_i16.wav", 48_000, [0.30, 0.0], .int16, 0.106066),
            ("right_only_48k_i16.wav", 48_000, [0.0, 0.30], .int16, 0.106066),
            ("right_only_48k_i24.wav", 48_000, [0.0, 0.30], .int24, 0.106066),
            ("right_only_48k_i32.wav", 48_000, [0.0, 0.30], .int32, 0.106066),
            ("symmetric_48k_f32.wav", 48_000, [0.30, 0.30], .float32, 0.212132),
            ("mono_16k_f32.wav", 16_000, [0.30], .float32, 0.212132),
            ("mono_48k_f32.wav", 48_000, [0.30], .float32, 0.212132),
            ("right_only_44k_i16.wav", 44_100, [0.0, 0.30], .int16, 0.106066),
            ("right_only_96k_f32.wav", 96_000, [0.0, 0.30], .float32, 0.106066),
            ("right_only_16k_i16.wav", 16_000, [0.0, 0.30], .int16, 0.106066),
            ("four_ch_ch3_only_48k_f32.wav", 48_000, [0.0, 0.0, 0.0, 0.30], .float32, 0.053033),
        ]

        var leftOnlyRMS: Float = 0
        var rightOnlyRMS: Float = 0

        for item in cases {
            let url = tmp.appendingPathComponent(item.name)
            try TestWavHelper.writeMultiChannelSineWav(
                to: url,
                sampleRate: item.rate,
                channelAmplitudes: item.amps,
                durationSeconds: 0.6,
                encoding: item.encoding
            )
            let samples = try WavFileAudioCaptureProvider.loadResampled16kMono(url: url)
            #expect(samples.count >= 9_000, "Expected ~9600 samples for \(item.name), got \(samples.count)")
            #expect(!AudioDSP.isAudioSilent(samples), "Unexpected silence for \(item.name)")
            let rms = AudioDSP.computeRMS(samples)
            #expect(abs(rms - item.expectedRMS) < 0.01, "RMS mismatch for \(item.name): got \(rms), expected \(item.expectedRMS)")

            if item.name == "left_only_48k_f32.wav" { leftOnlyRMS = rms }
            if item.name == "right_only_48k_f32.wav" { rightOnlyRMS = rms }
        }

        #expect(abs(leftOnlyRMS - rightOnlyRMS) < 0.002)
    }

    @Test func audioDSPConvertTo16kMonoFloat32SupportsInterleavedIntFormatsAndFourChannelDiscrete() throws {
        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: VoiceAudioConstants.sampleRate,
            channels: 1,
            interleaved: false
        )!

        let bufferConfigs: [(label: String, rate: Double, amps: [Float], commonFormat: AVAudioCommonFormat, interleaved: Bool, expectedRMS: Float)] = [
            ("48k_stereo_L_only_f32_noninterleaved", 48_000, [0.30, 0.0], .pcmFormatFloat32, false, 0.106066),
            ("48k_stereo_R_only_f32_noninterleaved", 48_000, [0.0, 0.30], .pcmFormatFloat32, false, 0.106066),
            ("48k_stereo_R_only_f32_interleaved", 48_000, [0.0, 0.30], .pcmFormatFloat32, true, 0.106066),
            ("48k_stereo_R_only_i16_interleaved", 48_000, [0.0, 0.30], .pcmFormatInt16, true, 0.106066),
            ("48k_stereo_L_only_i16_noninterleaved", 48_000, [0.30, 0.0], .pcmFormatInt16, false, 0.106066),
            ("48k_stereo_R_only_i32_noninterleaved", 48_000, [0.0, 0.30], .pcmFormatInt32, false, 0.106066),
            ("16k_stereo_R_only_i16_interleaved", 16_000, [0.0, 0.30], .pcmFormatInt16, true, 0.106066),
            ("44k_stereo_R_only_f32_interleaved", 44_100, [0.0, 0.30], .pcmFormatFloat32, true, 0.106066),
            ("96k_stereo_R_only_f32_noninterleaved", 96_000, [0.0, 0.30], .pcmFormatFloat32, false, 0.106066),
            ("48k_4ch_discrete_ch3_only", 48_000, [0.0, 0.0, 0.0, 0.30], .pcmFormatFloat32, false, 0.053033),
            ("48k_stereo_R_only_f64_noninterleaved", 48_000, [0.0, 0.30], .pcmFormatFloat64, false, 0.106066),
            ("48k_mono_i16", 48_000, [0.30], .pcmFormatInt16, false, 0.212132),
        ]

        for cfg in bufferConfigs {
            let buffer = TestWavHelper.makeDirectPCMBuffer(
                sampleRate: cfg.rate,
                channelAmplitudes: cfg.amps,
                durationSeconds: 0.6,
                commonFormat: cfg.commonFormat,
                interleaved: cfg.interleaved
            )

            // 1. Primary path: mono-input AVAudioConverter (as used by AVAudioEngineCaptureProvider)
            let monoInputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: cfg.rate,
                channels: 1,
                interleaved: false
            )!
            let monoConverter = AVAudioConverter(from: monoInputFormat, to: targetFormat)!
            let samplesMonoConv = AudioDSP.convertTo16kMonoFloat32(
                buffer: buffer,
                converter: monoConverter,
                targetFormat: targetFormat
            )
            #expect(!AudioDSP.isAudioSilent(samplesMonoConv), "Silent output for \(cfg.label)")
            let rmsMonoConv = AudioDSP.computeRMS(samplesMonoConv)
            #expect(abs(rmsMonoConv - cfg.expectedRMS) < 0.01, "Mono-converter RMS mismatch for \(cfg.label): \(rmsMonoConv)")

            // 2. External compatibility path: multi-channel AVAudioConverter matching buffer.format
            if let directConverter = AVAudioConverter(from: buffer.format, to: targetFormat) {
                let samplesDirectConv = AudioDSP.convertTo16kMonoFloat32(
                    buffer: buffer,
                    converter: directConverter,
                    targetFormat: targetFormat
                )
                #expect(!AudioDSP.isAudioSilent(samplesDirectConv), "Silent direct-converter output for \(cfg.label)")
                let rmsDirectConv = AudioDSP.computeRMS(samplesDirectConv)
                #expect(abs(rmsDirectConv - cfg.expectedRMS) < 0.01, "Direct-converter RMS mismatch for \(cfg.label): \(rmsDirectConv)")
            }
        }
    }
}

private final class SlowEndAudioCaptureProvider: AudioCaptureProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _startCalls = 0
    private var endStarted = false
    private var endStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var endContinuation: CheckedContinuation<CapturedAudioClip, any Error>?

    var startCalls: Int { lock.withLock { _startCalls } }

    func start(
        onLevel: @escaping @Sendable (Float) -> Void,
        onLimitReached: @escaping @Sendable () -> Void
    ) async throws {
        lock.withLock { _startCalls += 1 }
    }

    func beginCapture() {}

    func waitUntilEndStarted() async {
        await withCheckedContinuation { cont in
            lock.lock()
            if endStarted {
                lock.unlock()
                cont.resume()
            } else {
                endStartWaiters.append(cont)
                lock.unlock()
            }
        }
    }

    func resumeEnd(with result: Result<CapturedAudioClip, any Error>) {
        lock.lock()
        let cont = endContinuation
        endContinuation = nil
        endStarted = false
        lock.unlock()
        switch result {
        case .success(let clip): cont?.resume(returning: clip)
        case .failure(let error): cont?.resume(throwing: error)
        }
    }

    func endCapture() async throws -> CapturedAudioClip {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            endStarted = true
            endContinuation = cont
            let waiters = endStartWaiters
            endStartWaiters.removeAll()
            lock.unlock()
            for w in waiters { w.resume() }
        }
    }

    func stop() {}
}

private final class SlowStartAudioCaptureProvider: AudioCaptureProviding, @unchecked Sendable {
    private let delay: Duration
    private let lock = NSLock()
    private var _endCalls = 0
    private var _stopCalls = 0

    var endCalls: Int { lock.withLock { _endCalls } }
    var stopCalls: Int { lock.withLock { _stopCalls } }

    init(delay: Duration) {
        self.delay = delay
    }

    func start(
        onLevel: @escaping @Sendable (Float) -> Void,
        onLimitReached: @escaping @Sendable () -> Void
    ) async throws {
        try await Task.sleep(for: delay)
    }

    func beginCapture() {}

    func endCapture() async throws -> CapturedAudioClip {
        lock.withLock { _endCalls += 1 }
        return CapturedAudioClip(samples: [Float](repeating: 0.2, count: 1_000))
    }

    func stop() {
        lock.withLock { _stopCalls += 1 }
    }
}

@MainActor
private final class TestComposerTarget: DictationFieldTarget {
    let fieldID: DictationFieldID = .main
    private let store: ComposerStore

    init(store: ComposerStore) { self.store = store }
    func insertDictatedTranscript(_ text: String) { store.applyDictatedTranscript(text) }
    func submitDictatedTurn() async { _ = await store.submit() }
}
