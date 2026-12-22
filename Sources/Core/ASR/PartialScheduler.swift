import Foundation

/// Pacing for incremental pseudo-streaming ASR during recording.
/// At most one partial request may be in flight; ticks arriving while one is outstanding
/// are skipped (no queueing / pile-up).
struct PartialScheduler: Equatable, Sendable {
    let intervalMs: Int
    private(set) var inFlight = false
    private(set) var lastStartMs: Double?

    var isEnabled: Bool { intervalMs > 0 }

    init(intervalMs: Int) {
        self.intervalMs = max(0, intervalMs)
    }

    /// Returns true when a partial request should be started for a tick at `nowMs`.
    /// A returned true marks a request as in flight until `requestFinished()` is called.
    mutating func tick(nowMs: Double) -> Bool {
        guard intervalMs > 0 else { return false }
        guard !inFlight else { return false }
        if let lastStartMs, nowMs - lastStartMs < Double(intervalMs) { return false }
        inFlight = true
        lastStartMs = nowMs
        return true
    }

    /// Marks the in-flight request as finished (success, failure or cancellation).
    mutating func requestFinished() {
        inFlight = false
    }

    mutating func reset() {
        inFlight = false
        lastStartMs = nil
    }
}
