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

/// Pulls input buffers from a HAL output unit that has only its input bus enabled.
/// `AudioUnitRender` is called from the realtime callback into preallocated storage, then the
/// mono mix is handed to `AudioTapState` just like the old AVAudioEngine tap did.
private final class HALInputRenderer: @unchecked Sendable {
    private let unit: AudioUnit
    private let state: AudioTapState
    private let channelCount: Int
    private let maxFrames: Int
    private let storage: UnsafeMutablePointer<Float>
    private let ablRaw: UnsafeMutableRawPointer
    private let abl: UnsafeMutableAudioBufferListPointer
    private var loggedFailureStatus: OSStatus?

    init(unit: AudioUnit, state: AudioTapState, channelCount: Int, maxFrames: Int) {
        self.unit = unit
        self.state = state
        self.channelCount = channelCount
        self.maxFrames = maxFrames
        let total = channelCount * maxFrames
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: total)
        storage.initialize(repeating: 0, count: total)
        self.storage = storage
        let byteCount = AudioBufferList.sizeInBytes(maximumBuffers: channelCount)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<AudioBufferList>.alignment)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
        self.ablRaw = raw
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        list.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(channelCount)
        self.abl = list
    }

    deinit {
        storage.deinitialize(count: channelCount * maxFrames)
        storage.deallocate()
        ablRaw.deallocate()
    }

    func render(
        actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timestamp: UnsafePointer<AudioTimeStamp>,
        frames: UInt32
    ) -> OSStatus {
        let count = Int(frames)
        guard count > 0, count <= maxFrames else { return noErr }
        let byteSize = UInt32(count * MemoryLayout<Float>.size)
        for channel in 0..<channelCount {
            abl[channel] = AudioBuffer(
                mNumberChannels: 1,
                mDataByteSize: byteSize,
                mData: storage + channel * maxFrames
            )
        }
        let status = AudioUnitRender(unit, actionFlags, timestamp, 1, frames, abl.unsafeMutablePointer)
        guard status == noErr else {
            if loggedFailureStatus != status {
                loggedFailureStatus = status
                Log.shared.event(.error, .audio, "audio_render_failed", fields: [
                    ("status", String(status)),
                    ("frames", String(frames)),
                ])
            }
            return noErr
        }
        if channelCount == 1 {
            state.handle(samples: Array(UnsafeBufferPointer(start: storage, count: count)))
        } else {
            var mono = [Float](repeating: 0, count: count)
            let scale = 1 / Float(channelCount)
            for channel in 0..<channelCount {
                let source = UnsafeBufferPointer(start: storage + channel * maxFrames, count: count)
                for index in 0..<count {
                    mono[index] += source[index] * scale
                }
            }
            state.handle(samples: mono)
        }
        return noErr
    }
}

/// C callback for `kAudioOutputUnitProperty_SetInputCallback`. Must be a top-level function so it has
/// no actor isolation or captured context.
private func halInputCallback(
    inRefCon: UnsafeMutableRawPointer,
    ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    inTimeStamp: UnsafePointer<AudioTimeStamp>,
    inBusNumber: UInt32,
    inNumberFrames: UInt32,
    ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    let renderer = Unmanaged<HALInputRenderer>.fromOpaque(inRefCon).takeUnretainedValue()
    return renderer.render(actionFlags: ioActionFlags, timestamp: inTimeStamp, frames: inNumberFrames)
}

/// One running capture: the HAL input unit and its renderer. Torn down on its own capture queue.
private final class AudioSession: @unchecked Sendable {
    let unit: AudioUnit
    let state: AudioTapState
    let renderer: HALInputRenderer
    let queue: DispatchQueue

    init(unit: AudioUnit, state: AudioTapState, renderer: HALInputRenderer, queue: DispatchQueue) {
        self.unit = unit
        self.state = state
        self.renderer = renderer
        self.queue = queue
    }

    func teardown() {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        _ = renderer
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

    /// Invalidates a setup that has not produced a session yet. Returns true when this call
    /// actually killed that generation (used by the setup watchdog).
    func invalidatePending(_ gen: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard generation == gen, session == nil else { return false }
        generation &+= 1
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

/// HAL input capture: hardware input → mono → 16 kHz → PCM16 in memory (never written to disk).
///
/// Uses a bare `kAudioUnitSubType_HALOutput` unit with the output bus disabled instead of
/// AVAudioEngine. AVAudioEngine builds a default aggregate device (input+output) and races with
/// an explicit `kAudioOutputUnitProperty_CurrentDevice` override on Bluetooth headsets; that race
/// can leave the unit unusable (`Error setting device on iounit` / `nope` = 1852797029) and even
/// wedge `engine.start()` forever, which previously left every later recording with zero audio.
///
/// Every CoreAudio call (permission check, device lookup, unit creation, property setup,
/// initialize/start/stop/dispose) runs on a dedicated serial queue. The input method's main
/// thread only flips a generation counter and takes a PCM snapshot.
@MainActor
final class AudioCaptureEngine: AudioCapturing {
    private let registry: AudioCaptureRegistry
    private var queue: DispatchQueue
    private var setupTimeoutTask: Task<Void, Never>?

    /// If a device/HAL call still hangs, the capture queue is abandoned and replaced after this
    /// delay so the next recording is not permanently blocked.
    private static let setupTimeoutSeconds: Double = 4.0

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
            previous.queue.async { previous.teardown() }
        }
        setupTimeoutTask?.cancel()
        setupTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.setupTimeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard registry.invalidatePending(generation) else { return }
            Log.shared.event(.warn, .audio, "audio_setup_timeout", fields: [
                ("generation", String(generation)),
            ])
            // The old serial queue is stuck inside a CoreAudio call and can never run again.
            self.queue = DispatchQueue(label: "com.microtype.audio.capture", qos: .userInitiated)
            onStartFailed(.engineStartFailed("音频设备响应超时"))
        }
        queue.async {
            Self.setupOnQueue(
                registry: registry,
                queue: queue,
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
        queue: DispatchQueue,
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

        let deviceID: AudioDeviceID
        if !config.inputDevice.isEmpty {
            guard let id = AudioDevices.inputDeviceID(uid: config.inputDevice) else {
                fail(.deviceUnavailable)
                return
            }
            deviceID = id
        } else {
            guard let id = AudioDevices.defaultInputDeviceID() else {
                fail(.noInputDevice)
                return
            }
            deviceID = id
        }
        guard current() else { return }

        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            fail(.engineStartFailed("找不到 HAL 输入单元"))
            return
        }
        var unitRef: AudioUnit?
        let createStatus = AudioComponentInstanceNew(component, &unitRef)
        guard createStatus == noErr, let unit = unitRef else {
            fail(.engineStartFailed("创建输入单元失败 (\(createStatus))"))
            return
        }

        var initialized = false
        func disposeUnit() {
            if initialized {
                AudioUnitUninitialize(unit)
                initialized = false
            }
            AudioComponentInstanceDispose(unit)
        }
        func abort(_ error: AudioCaptureError) {
            disposeUnit()
            fail(error)
        }

        // Input bus 1 is enabled, output bus 0 disabled: the unit never opens an output path and
        // therefore never creates AVAudioEngine's default input+output aggregate device.
        var enableInput: UInt32 = 1
        var disableOutput: UInt32 = 0
        var st = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,
            &enableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard st == noErr else {
            abort(.engineStartFailed("启用输入总线失败 (\(st))"))
            return
        }
        st = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,
            &disableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard st == noErr else {
            abort(.engineStartFailed("关闭输出总线失败 (\(st))"))
            return
        }
        var device = deviceID
        st = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard st == noErr else {
            abort(.deviceUnavailable)
            return
        }
        guard current() else {
            disposeUnit()
            return
        }

        // The client side (output scope, bus 1) reports the unit's default canonical format
        // (44.1 kHz stereo). The hardware input format lives on the input scope of the same bus
        // and must drive the client format we install; a mismatch makes AudioUnitRender fail.
        var hardwareFormat = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let formatStatus = AudioUnitGetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            1,
            &hardwareFormat,
            &formatSize
        )
        let fallbackRate = formatStatus == noErr && hardwareFormat.mSampleRate > 0 && hardwareFormat.mSampleRate.isFinite
            ? nil
            : AudioDevices.nominalSampleRate(deviceID)
        let fallbackChannels = formatStatus == noErr && hardwareFormat.mChannelsPerFrame > 0
            ? 0
            : AudioDevices.inputChannelCount(deviceID)
        guard let resolved = AudioCaptureFormat.resolve(
            hardwareRate: formatStatus == noErr ? hardwareFormat.mSampleRate : 0,
            hardwareChannels: formatStatus == noErr ? Int(hardwareFormat.mChannelsPerFrame) : 0,
            fallbackRate: fallbackRate,
            fallbackChannels: fallbackChannels
        ) else {
            abort(.noInputDevice)
            return
        }
        let sampleRate = resolved.sampleRate
        let channelCount = resolved.channelCount

        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: UInt32(MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(channelCount),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        st = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output,
            1,
            &clientFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard st == noErr else {
            abort(.engineStartFailed("设置输入格式失败 (\(st))"))
            return
        }

        let maxFrames = 4096
        var maxFramesValue = UInt32(maxFrames)
        _ = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_MaximumFramesPerSlice,
            kAudioUnitScope_Global,
            0,
            &maxFramesValue,
            UInt32(MemoryLayout<UInt32>.size)
        )

        // 60 s * 16 kHz * 2 bytes = 1.92 MB; hard cap is 24 MB (about 12.5 minutes of audio).
        let maxDurationBytes = Int(config.maxDurationS) * Int(RecordingBuffer.targetSampleRate) * 2
        let maxBytes = max(0, min(RecordingBuffer.defaultMaxBytes, maxDurationBytes))
        let state = AudioTapState(
            inputRate: sampleRate,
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

        let renderer = HALInputRenderer(
            unit: unit,
            state: state,
            channelCount: channelCount,
            maxFrames: maxFrames
        )
        var callback = AURenderCallbackStruct(
            inputProc: halInputCallback,
            inputProcRefCon: Unmanaged.passUnretained(renderer).toOpaque()
        )
        st = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_SetInputCallback,
            kAudioUnitScope_Global,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard st == noErr else {
            abort(.engineStartFailed("安装输入回调失败 (\(st))"))
            return
        }
        guard current() else {
            disposeUnit()
            return
        }

        st = AudioUnitInitialize(unit)
        guard st == noErr else {
            abort(.engineStartFailed("初始化输入单元失败 (\(st))"))
            return
        }
        initialized = true
        st = AudioOutputUnitStart(unit)
        guard st == noErr else {
            abort(.engineStartFailed("启动输入单元失败 (\(st))"))
            return
        }

        let session = AudioSession(unit: unit, state: state, renderer: renderer, queue: queue)
        if registry.install(session, ifGeneration: generation) {
            Log.shared.event(.info, .audio, "audio_capture_started", fields: [
                ("device", String(deviceID)),
                ("rate", String(format: "%.0f", sampleRate)),
                ("ch", String(channelCount)),
            ])
        } else {
            // Cancelled, replaced or timed out while the unit was starting.
            session.teardown()
        }
    }

    /// Builds a tap-style block in a nonisolated context. Kept for the pure buffer-processing
    /// tests; the live capture path uses `HALInputRenderer`.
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
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil
        guard let session = registry.takeAndInvalidate() else {
            return AudioRecordingResult(pcm: [], sampleRate: RecordingBuffer.targetSampleRate, durationMs: 0, bytes: 0)
        }
        let pcm = session.state.buffer.snapshot()
        session.queue.async { session.teardown() }
        let durationMs = Double(pcm.count) / RecordingBuffer.targetSampleRate * 1000.0
        return AudioRecordingResult(pcm: pcm, sampleRate: RecordingBuffer.targetSampleRate, durationMs: durationMs, bytes: pcm.count * 2)
    }

    func cancel() {
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil
        guard let session = registry.takeAndInvalidate() else { return }
        session.state.buffer.reset()
        session.queue.async { session.teardown() }
    }

    func snapshotPCM() -> [Int16] {
        registry.snapshot()?.buffer.snapshot() ?? []
    }
}
