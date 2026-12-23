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
        onLimitReached: @escaping @MainActor @Sendable () -> Void,
        onStartFailed: @escaping @MainActor @Sendable (AudioCaptureError) -> Void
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

/// One running capture: the AVAudioEngine and its tap state. Torn down on the audio queue.
private final class AudioSession: @unchecked Sendable {
    let engine: AVAudioEngine
    let state: AudioTapState
    let tapInstalled: Bool

    init(engine: AVAudioEngine, state: AudioTapState, tapInstalled: Bool) {
        self.engine = engine
        self.state = state
        self.tapInstalled = tapInstalled
    }

    func teardown() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
        }
        // Checking isRunning avoids exceptions when the engine failed before starting.
        if engine.isRunning {
            engine.stop()
        }
    }
}

/// Thread-safe registry of the single active capture. Only ever touched briefly; the heavy
/// CoreAudio work happens on the capture queue so it can never block the main thread.
private final class AudioCaptureRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var session: AudioSession?

    /// Invalidates any in-flight setup and detaches the previous session for teardown.
    func begin() -> (generation: UInt64, previous: AudioSession?) {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        let previous = session
        session = nil
        return (generation, previous)
    }

    func isCurrent(_ gen: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == gen
    }

    /// Registers the session only if this setup was not cancelled/replaced meanwhile.
    func install(_ newSession: AudioSession, ifGeneration gen: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard generation == gen else { return false }
        session = newSession
        return true
    }

    /// Invalidates pending setup and returns the live session (if any).
    func takeAndInvalidate() -> AudioSession? {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        let current = session
        session = nil
        return current
    }

    func snapshot() -> AudioTapState? {
        lock.lock()
        defer { lock.unlock() }
        return session?.state
    }
}

/// AVAudioEngine capture: hardware input → mono → 16 kHz → PCM16 in memory (never written to disk).
///
/// Every CoreAudio call (permission check, device lookup/override, engine creation, tap install,
/// engine start/stop/removeTap) runs on a dedicated serial queue. The input method's main thread
/// only flips a generation counter and takes a PCM snapshot, so a wedged HAL/Bluetooth device can
/// never freeze the IME event stream or block input-source switching.
@MainActor
final class AudioCaptureEngine: AudioCapturing {
    private let registry: AudioCaptureRegistry
    private let queue: DispatchQueue

    init() {
        self.registry = AudioCaptureRegistry()
        self.queue = DispatchQueue(label: "com.microtype.audio.capture", qos: .userInitiated)
    }

    func start(
        config: GeneralConfig,
        onLevel: @escaping @MainActor @Sendable (Float) -> Void,
        onLimitReached: @escaping @MainActor @Sendable () -> Void,
        onStartFailed: @escaping @MainActor @Sendable (AudioCaptureError) -> Void
    ) throws {
        let registry = self.registry
        let queue = self.queue
        let (generation, previous) = registry.begin()
        if let previous {
            queue.async { previous.teardown() }
        }
        queue.async {
            Self.setupOnQueue(
                registry: registry,
                generation: generation,
                config: config,
                onLevel: onLevel,
                onLimitReached: onLimitReached,
                onStartFailed: onStartFailed
            )
        }
    }

    private nonisolated static func setupOnQueue(
        registry: AudioCaptureRegistry,
        generation: UInt64,
        config: GeneralConfig,
        onLevel: @escaping @MainActor @Sendable (Float) -> Void,
        onLimitReached: @escaping @MainActor @Sendable () -> Void,
        onStartFailed: @escaping @MainActor @Sendable (AudioCaptureError) -> Void
    ) {
        func fail(_ error: AudioCaptureError) {
            guard registry.isCurrent(generation) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onStartFailed(error) }
            }
        }
        func current() -> Bool {
            registry.isCurrent(generation)
        }

        guard current() else { return }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .authorized else {
            fail(.permissionDenied)
            return
        }
        guard current() else { return }

        var overrideID: AudioDeviceID?
        if !config.inputDevice.isEmpty {
            guard let deviceID = AudioDevices.inputDeviceID(uid: config.inputDevice) else {
                fail(.deviceUnavailable)
                return
            }
            overrideID = deviceID
        }
        guard current() else { return }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        if let overrideID {
            guard let audioUnit = inputNode.audioUnit else {
                fail(.deviceUnavailable)
                return
            }
            var deviceID = overrideID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard status == noErr else {
                fail(.deviceUnavailable)
                return
            }
        }
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            fail(.noInputDevice)
            return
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

        let channelCount = max(1, Int(format.channelCount))
        inputNode.installTap(
            onBus: 0,
            bufferSize: 1024,
            format: format,
            block: Self.makeTapBlock(state: state, channelCount: channelCount)
        )
        let session = AudioSession(engine: engine, state: state, tapInstalled: true)
        guard current() else {
            session.teardown()
            return
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            session.teardown()
            fail(.engineStartFailed(error.localizedDescription))
            return
        }
        if !registry.install(session, ifGeneration: generation) {
            // Cancelled or replaced while the engine was starting.
            session.teardown()
        }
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

    func stop() -> AudioRecordingResult {
        guard let session = registry.takeAndInvalidate() else {
            return AudioRecordingResult(pcm: [], sampleRate: RecordingBuffer.targetSampleRate, durationMs: 0, bytes: 0)
        }
        let pcm = session.state.buffer.snapshot()
        let queue = self.queue
        queue.async { session.teardown() }
        let durationMs = Double(pcm.count) / RecordingBuffer.targetSampleRate * 1000.0
        return AudioRecordingResult(pcm: pcm, sampleRate: RecordingBuffer.targetSampleRate, durationMs: durationMs, bytes: pcm.count * 2)
    }

    func cancel() {
        guard let session = registry.takeAndInvalidate() else { return }
        session.state.buffer.reset()
        let queue = self.queue
        queue.async { session.teardown() }
    }

    func snapshotPCM() -> [Int16] {
        registry.snapshot()?.buffer.snapshot() ?? []
    }
}
