import Foundation

enum SilenceGateTests {
    static var all: [TestCase] {
        [
            TestCase("SilenceGate.silenceBeforeSpeechNeverEnds") {
                var gate = SilenceGate(config: GeneralConfig())
                expectEqual(gate.update(db: -60, nowMs: 0), false)
                expectEqual(gate.update(db: -60, nowMs: 500), false)
                expectEqual(gate.update(db: -60, nowMs: 5000), false)
                expectEqual(gate.update(db: -120, nowMs: 600_000), false)
                expectEqual(gate.hasSpoken, false)
            },
            TestCase("SilenceGate.speechThen1200msSilenceEnds") {
                var gate = SilenceGate(config: GeneralConfig())
                expectEqual(gate.update(db: -20, nowMs: 0), false)
                expectEqual(gate.hasSpoken, true)
                expectEqual(gate.update(db: -60, nowMs: 100), false)
                expectEqual(gate.update(db: -60, nowMs: 1199), false)
                expectEqual(gate.update(db: -60, nowMs: 1200), true)
                expectEqual(gate.update(db: -60, nowMs: 1300), true)
            },
            TestCase("SilenceGate.voiceResetsSilenceTimer") {
                var gate = SilenceGate(thresholdDb: -45, silenceMs: 1000)
                expectEqual(gate.update(db: -20, nowMs: 0), false)
                expectEqual(gate.update(db: -60, nowMs: 600), false)
                expectEqual(gate.update(db: -30, nowMs: 900), false)
                expectEqual(gate.update(db: -60, nowMs: 1500), false)
                expectEqual(gate.update(db: -60, nowMs: 1900), true)
            },
            TestCase("SilenceGate.thresholdBoundaryCountsAsSpeech") {
                var gate = SilenceGate(thresholdDb: -45, silenceMs: 1200)
                expectEqual(gate.update(db: -45, nowMs: 50), false)
                expectEqual(gate.hasSpoken, true)
                expectEqual(gate.update(db: -45.001, nowMs: 1249), false)
                expectEqual(gate.update(db: -46, nowMs: 1250), true)
            },
            TestCase("SilenceGate.exactSilenceMsEnds") {
                var gate = SilenceGate(thresholdDb: -45, silenceMs: 1200)
                _ = gate.update(db: -10, nowMs: 100)
                expectEqual(gate.update(db: -50, nowMs: 1299), false)
                expectEqual(gate.update(db: -50, nowMs: 1300), true)
            },
            TestCase("SilenceGate.resetClearsSpeechState") {
                var gate = SilenceGate(thresholdDb: -45, silenceMs: 1200)
                _ = gate.update(db: -10, nowMs: 0)
                gate.reset()
                expectEqual(gate.hasSpoken, false)
                expectEqual(gate.update(db: -60, nowMs: 99_999), false, "after reset, silence must not end")
            },
        ]
    }
}
