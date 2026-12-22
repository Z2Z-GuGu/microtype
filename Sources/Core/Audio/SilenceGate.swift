import Foundation

/// "Has the user spoken yet?" gate: silence only ends a recording after speech was detected,
/// so holding the key without saying anything never auto-stops.
struct SilenceGate: Equatable, Sendable {
    let thresholdDb: Float
    let silenceMs: Double
    private(set) var hasSpoken: Bool = false
    private(set) var lastVoiceTimeMs: Double?

    init(thresholdDb: Float, silenceMs: Double) {
        self.thresholdDb = thresholdDb
        self.silenceMs = silenceMs
    }

    init(config: GeneralConfig) {
        self.init(thresholdDb: Float(config.silenceDb), silenceMs: Double(config.silenceMs))
    }

    /// Feed the current level. Returns true when the recording should end due to silence.
    mutating func update(db: Float, nowMs: Double) -> Bool {
        if db >= thresholdDb {
            hasSpoken = true
            lastVoiceTimeMs = nowMs
            return false
        }
        guard hasSpoken, let last = lastVoiceTimeMs else { return false }
        return nowMs - last >= silenceMs
    }

    mutating func reset() {
        hasSpoken = false
        lastVoiceTimeMs = nil
    }
}
