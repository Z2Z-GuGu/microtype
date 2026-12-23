import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

enum AudioCaptureError: Error, Equatable, LocalizedError {
    case permissionDenied
    case noInputDevice
    case deviceUnavailable
    case engineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "没有麦克风权限"
        case .noInputDevice: return "没有可用的音频输入设备"
        case .deviceUnavailable: return "所选输入设备不可用"
        case .engineStartFailed(let message): return "录音启动失败: \(message)"
        }
    }
}

struct AudioRecordingResult: Equatable, Sendable {
    let pcm: [Int16]
    let sampleRate: Double
    let durationMs: Double
    let bytes: Int
}

/// Audio capture contract used by the voice pipeline (real engine or test fake).
@MainActor
protocol AudioCapturing: AnyObject {
    func start(
        config: GeneralConfig,
        onLevel: @escaping @MainActor @Sendable (Float) -> Void,
        onLimitReached: @escaping @MainActor @Sendable () -> Void
    ) throws
    func stop() -> AudioRecordingResult
    func cancel()
    func snapshotPCM() -> [Int16]
}

/// Audio-thread state: owns resampler + PCM buffer and hops level/limit callbacks to the main actor.
final class AudioTapState: @unchecked Sendable {
    let buffer: RecordingBuffer
    let onLevel: @MainActor @Sendable (Float) -> Void
    let onLimitReached: @MainActor @Sendable () -> Void
    private var resampler: StreamingResampler
    private var limitNotified = false
    var onLogLimit: (@Sendable (Double, Int) -> Void)?

    init(
        inputRate: Double,
        maxBytes: Int = RecordingBuffer.defaultMaxBytes,
        onLevel: @escaping @MainActor @Sendable (Float) -> Void,
        onLimitReached: @escaping @MainActor @Sendable () -> Void
    ) {
        self.resampler = StreamingResampler(inputRate: inputRate, outputRate: RecordingBuffer.targetSampleRate)
        self.buffer = RecordingBuffer(sampleRate: RecordingBuffer.targetSampleRate, maxBytes: maxBytes)
        self.onLevel = onLevel
        self.onLimitReached = onLimitReached
    }

    /// Called from the audio tap thread.
    func handle(samples: [Float]) {
        guard !samples.isEmpty else { return }
        let resampled = resampler.process(samples)
        let pcm = AudioMath.pcm16(resampled)
        let overflowedBefore = buffer.hasOverflowed
        _ = buffer.append(pcm)
        let level = AudioMath.dbfs(samples: resampled)
        let levelHandler = onLevel
        DispatchQueue.main.async {
            MainActor.assumeIsolated { levelHandler(level) }
        }
        if !overflowedBefore && buffer.hasOverflowed && !limitNotified {
            limitNotified = true
            let limitHandler = onLimitReached
            let logHandler = onLogLimit
            let seconds = Double(buffer.count) / buffer.sampleRate
            let bytes = buffer.byteCount
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    logHandler?(seconds, bytes)
                    limitHandler()
                }
            }
        }
    }
}

/// AVAudioEngine capture: hardware input → mono → 16 kHz → PCM16 in memory (never written to disk).
@MainActor
final class AudioCaptureEngine: AudioCapturing {
    private var engine: AVAudioEngine?
    private var tapState: AudioTapState?
    private var installedTap = false
    private var activeConfig: GeneralConfig?

    func start(
        config: GeneralConfig,
        onLevel: @escaping @MainActor @Sendable (Float) -> Void,
        onLimitReached: @escaping @MainActor @Sendable () -> Void
    ) throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .authorized else {
            throw status == .denied || status == .restricted ? AudioCaptureError.permissionDenied : .permissionDenied
        }

        if !config.inputDevice.isEmpty {
            guard let deviceID = AudioDevices.inputDeviceID(uid: config.inputDevice) else {
                throw AudioCaptureError.deviceUnavailable
            }
            defaultInputDeviceIDOverride = deviceID
        } else {
            defaultInputDeviceIDOverride = nil
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        if let override = defaultInputDeviceIDOverride {
            var deviceID = override
            let status = AudioUnitSetProperty(
                inputNode.audioUnit!,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard status == noErr else { throw AudioCaptureError.deviceUnavailable }
        }
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioCaptureError.noInputDevice
        }

        // 60 s * 16 kHz * 2 bytes = 1.92 MB; hard cap is 24 MB (about 12.5 minutes of audio).
        let maxDurationBytes = Int(config.maxDurationS) * Int(RecordingBuffer.targetSampleRate) * 2
        let maxBytes = max(0, min(RecordingBuffer.defaultMaxBytes, maxDurationBytes))
        let state = AudioTapState(
            inputRate: format.sampleRate,
            maxBytes: maxBytes,
            onLevel: onLevel,
            onLimitReached: onLimitReached
        )
        state.onLogLimit = { seconds, bytes in
            Log.shared.event(.warn, .audio, "recording_auto_stopped_limit", fields: [
                ("duration_s", String(format: "%.1f", seconds)),
                ("bytes", String(bytes)),
            ])
        }
        self.tapState = state

        let channelCount = max(1, Int(format.channelCount))
        inputNode.installTap(
            onBus: 0,
            bufferSize: 1024,
            format: format,
            block: Self.makeTapBlock(state: state, channelCount: channelCount)
        )
        installedTap = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            installedTap = false
            self.tapState = nil
            throw AudioCaptureError.engineStartFailed(error.localizedDescription)
        }
        self.engine = engine
        self.activeConfig = config
    }

    /// Builds the AVAudioEngine tap block in a nonisolated context. A closure written directly
    /// inside this `@MainActor` class inherits main-actor isolation under Swift 6, and the
    /// runtime executor assertion then traps on the CoreAudio render thread
    /// (`_dispatch_assert_queue_fail` / SIGTRAP) the moment the first buffer arrives.
    nonisolated static func makeTapBlock(
        state: AudioTapState?,
        channelCount: Int
    ) -> (AVAudioPCMBuffer, AVAudioTime) -> Void {
        return { [weak state] buffer, _ in
            guard let state, let channels = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            var mono = [Float](repeating: 0, count: frames)
            if channelCount == 1 {
                mono.withUnsafeMutableBufferPointer { destination in
                    destination.baseAddress!.update(from: channels[0], count: frames)
                }
            } else {
                let scale = 1 / Float(channelCount)
                for channel in 0..<channelCount {
                    let source = channels[channel]
                    for frame in 0..<frames {
                        mono[frame] += source[frame] * scale
                    }
                }
            }
            state.handle(samples: mono)
        }
    }

    private var defaultInputDeviceIDOverride: AudioDeviceID?

    func stop() -> AudioRecordingResult {
        teardownEngine()
        guard let state = tapState else {
            return AudioRecordingResult(pcm: [], sampleRate: RecordingBuffer.targetSampleRate, durationMs: 0, bytes: 0)
        }
        let pcm = state.buffer.snapshot()
        tapState = nil
        let durationMs = Double(pcm.count) / RecordingBuffer.targetSampleRate * 1000.0
        return AudioRecordingResult(pcm: pcm, sampleRate: RecordingBuffer.targetSampleRate, durationMs: durationMs, bytes: pcm.count * 2)
    }

    func cancel() {
        teardownEngine()
        tapState?.buffer.reset()
        tapState = nil
        defaultInputDeviceIDOverride = nil
    }

    func snapshotPCM() -> [Int16] {
        tapState?.buffer.snapshot() ?? []
    }

    private func teardownEngine() {
        if let engine {
            if installedTap {
                engine.inputNode.removeTap(onBus: 0)
                installedTap = false
            }
            engine.stop()
            self.engine = nil
        }
    }
}
