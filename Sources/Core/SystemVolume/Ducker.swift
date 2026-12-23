import Foundation

/// Schedules one ramp step. The step itself is thread-agnostic: production runs it on the
/// volume queue (never the main thread), while tests can drive it synchronously.
protocol DuckerScheduler: AnyObject {
    func schedule(after seconds: TimeInterval, _ block: @escaping @Sendable () -> Void)
}

/// Runs ramp steps on a given queue. `DispatchQueue.main` preserves the historical behavior
/// used by the CLI self-test; the IME uses a private background queue.
final class DispatchDuckerScheduler: DuckerScheduler {
    private let queue: DispatchQueue

    init(queue: DispatchQueue = .main) {
        self.queue = queue
    }

    func schedule(after seconds: TimeInterval, _ block: @escaping @Sendable () -> Void) {
        if queue === DispatchQueue.main {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { block() }
        } else {
            queue.asyncAfter(deadline: .now() + seconds) { block() }
        }
    }
}

/// Smoothly ducks the default output volume to `v0 * ratio` over `rampMs` (25 steps) while
/// recording, and restores it on every exit path. Never overwrites a manual user volume change.
/// Volume ducking state machine. Not actor-isolated so production can drive every CoreAudio
/// read/write on a private serial queue; all methods must be invoked on that one queue (or on
/// the main thread in deterministic tests/CLI self-test).
final class DuckerSession: @unchecked Sendable {
    enum Phase: String {
        case idle
        case ducking
        case ducked
        case restoring
    }

    static let defaultSteps = 25

    private let volume: VolumeControlling
    private let scheduler: DuckerScheduler
    private let steps: Int

    private(set) var phase: Phase = .idle
    private(set) var device: VolumeDevice?
    private(set) var originalVolume: Float = 0
    private(set) var duckedTarget: Float = 0
    private(set) var lastWrittenVolume: Float = 0
    private(set) var userOverrode = false
    private(set) var isActive = false
    private(set) var generation = 0
    private var activeRampMs: Double = 500

    var isDuckingOrDucked: Bool { phase == .ducking || phase == .ducked }
    var isRestoring: Bool { phase == .restoring }

    init(volume: VolumeControlling = CoreAudioVolume(), scheduler: DuckerScheduler = DispatchDuckerScheduler(), steps: Int = DuckerSession.defaultSteps) {
        self.volume = volume
        self.scheduler = scheduler
        self.steps = max(1, steps)
    }

    private static let tolerance: Float = 0.02

    /// Starts ducking. Returns false (doing nothing) when there is no output device, volume is 0
    /// or muted, or a session is already active.
    @discardableResult
    func start(ratio: Float, rampMs: Double) -> Bool {
        guard !isActive else { return false }
        guard let dev = volume.defaultOutputDevice(), let v0 = volume.readVolume(dev), v0 > 0.001 else {
            Log.shared.event(.info, .volume, "volume_duck_skipped", fields: [("reason", "no_device_or_zero_volume")])
            return false
        }
        let clampedRatio = max(0, min(1, ratio))
        activeRampMs = max(1, rampMs)
        device = dev
        originalVolume = v0
        duckedTarget = v0 * clampedRatio
        lastWrittenVolume = v0
        userOverrode = false
        isActive = true
        phase = .ducking
        generation += 1
        let gen = generation
        Log.shared.event(.info, .volume, "volume_duck_started", fields: [
            ("v0", String(format: "%.4f", v0)),
            ("target", String(format: "%.4f", duckedTarget)),
        ])
        scheduleRamp(generation: gen, from: v0, to: duckedTarget, durationMs: activeRampMs, step: 1, finishing: .ducked)
        return true
    }

    /// Ramps back to the original volume. Idempotent; safe after any failure path.
    func stop() {
        guard isActive, phase != .restoring else { return }
        if userOverrode {
            isActive = false
            phase = .idle
            Log.shared.event(.info, .volume, "volume_restore_skipped_user_override")
            return
        }
        guard let dev = device else {
            isActive = false
            phase = .idle
            return
        }
        guard volume.deviceExists(uid: dev.uid) else {
            isActive = false
            phase = .idle
            Log.shared.event(.warn, .volume, "volume_restore_skipped_device_gone", fields: [("uid", dev.uid)])
            return
        }
        guard let current = volume.readVolume(dev) else {
            isActive = false
            phase = .idle
            Log.shared.event(.warn, .volume, "volume_restore_skipped_device_gone", fields: [("uid", dev.uid)])
            return
        }
        if abs(current - lastWrittenVolume) > Self.tolerance {
            // Someone changed the volume after our last write: keep their value.
            userOverrode = true
            isActive = false
            phase = .idle
            Log.shared.event(.info, .volume, "volume_user_override", fields: [("current", String(format: "%.4f", current))])
            Log.shared.event(.info, .volume, "volume_restore_skipped_user_override")
            return
        }
        phase = .restoring
        generation += 1
        let gen = generation
        scheduleRamp(generation: gen, from: current, to: originalVolume, durationMs: activeRampMs, step: 1, finishing: .restored)
    }

    /// Synchronous restore for process exit / deinit: writes the original volume immediately.
    func restoreImmediately() {
        guard isActive, !userOverrode, let dev = device, let current = volume.readVolume(dev) else {
            isActive = false
            phase = .idle
            return
        }
        if abs(current - lastWrittenVolume) > Self.tolerance {
            userOverrode = true
            isActive = false
            phase = .idle
            Log.shared.event(.info, .volume, "volume_user_override", fields: [("current", String(format: "%.4f", current))])
            return
        }
        generation += 1
        _ = volume.writeVolume(dev, originalVolume)
        lastWrittenVolume = originalVolume
        isActive = false
        phase = .idle
        Log.shared.event(.info, .volume, "volume_restored", fields: [
            ("value", String(format: "%.4f", originalVolume)),
            ("immediate", "1"),
        ])
    }

    private enum RampEnd {
        case ducked
        case restored
    }

    private func scheduleRamp(generation gen: Int, from: Float, to: Float, durationMs: Double, step: Int, finishing: RampEnd) {
        let interval = durationMs / Double(steps) / 1000.0
        scheduler.schedule(after: interval) { [weak self] in
            self?.runStep(generation: gen, from: from, to: to, durationMs: durationMs, step: step, finishing: finishing)
        }
    }

    private func runStep(generation gen: Int, from: Float, to: Float, durationMs: Double, step: Int, finishing: RampEnd) {
        guard gen == generation, isActive, let dev = device else { return }
        guard volume.deviceExists(uid: dev.uid), let current = volume.readVolume(dev) else {
            abandonDeviceGone(dev)
            return
        }
        if abs(current - lastWrittenVolume) > Self.tolerance {
            userOverrode = true
            isActive = false
            phase = .idle
            generation += 1
            Log.shared.event(.info, .volume, "volume_user_override", fields: [("current", String(format: "%.4f", current))])
            return
        }
        let progress = Float(step) / Float(steps)
        let desired = from + (to - from) * progress
        if volume.writeVolume(dev, desired) {
            lastWrittenVolume = desired
        } else {
            // Keep lastWritten synced with reality so a transient failure is not mistaken for a user change.
            lastWrittenVolume = current
            Log.shared.event(.warn, .volume, "volume_write_failed", fields: [("step", String(step))])
        }
        if step < steps {
            scheduleRamp(generation: gen, from: from, to: to, durationMs: durationMs, step: step + 1, finishing: finishing)
        } else {
            switch finishing {
            case .ducked:
                phase = .ducked
                Log.shared.event(.info, .volume, "volume_ducked", fields: [("value", String(format: "%.4f", to))])
            case .restored:
                phase = .idle
                isActive = false
                Log.shared.event(.info, .volume, "volume_restored", fields: [("value", String(format: "%.4f", originalVolume))])
            }
        }
    }

    private func abandonDeviceGone(_ dev: VolumeDevice) {
        isActive = false
        phase = .idle
        generation += 1
        Log.shared.event(.warn, .volume, "volume_device_gone", fields: [("uid", dev.uid)])
    }
}
