import Foundation

/// Silence must never be uploaded to ASR (Whisper-like services hallucinate repeated filler
/// text such as "没有没有没有没有" on silence).
enum SilenceGuardTests {
    static var all: [TestCase] {
        [
            TestCase("AudioActivity.silenceHasNoSpeech") {
                expect(!AudioMath.hasSpeech(pcm: []))
                expect(!AudioMath.hasSpeech(pcm: Array(repeating: 0, count: 16_000)))
                // Constant tiny noise floor around -76 dBFS.
                expect(!AudioMath.hasSpeech(pcm: Array(repeating: 5, count: 16_000), thresholdDb: -45))
            },

            TestCase("AudioActivity.speechBurstIsDetected") {
                // 100 ms of 1 kHz tone at about -30 dBFS followed by silence.
                var pcm = [Int16](repeating: 0, count: 16_000)
                for i in 0..<1_600 {
                    let value = sin(2.0 * Double.pi * 1000.0 * Double(i) / 16_000.0)
                    pcm[i] = Int16((value * 1_000.0).rounded())
                }
                expect(AudioMath.hasSpeech(pcm: pcm, thresholdDb: -45))
                expect(!AudioMath.hasSpeech(pcm: pcm, thresholdDb: -10))
            },

            TestCase("SilenceGuard.partialAndFinalNeverSendSilentAudio") {
                let asr = FakeAsr.returning("不应调用")
                let h = PipelineHarness(asr: asr, config: {
                    $0.general.partialIntervalMs = 20
                    $0.llm.enabled = false
                })
                h.audio.pcm = Array(repeating: 0, count: 16_000)
                h.pipeline.triggerPressed()
                try? await Task.sleep(nanoseconds: 80_000_000)
                await drainMainActor()
                expectEqual(asr.calls.count, 0, "silent partial ticks must not call ASR")
                expectEqual(h.panel.lastPartial, "")
                expectEqual(h.pipeline.state, .recording)

                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(asr.calls.count, 0, "silent final must not call ASR")
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.pipeline.lastFailureMessage, "没有识别到语音")
                expectEqual(h.panel.lastError?.message, "没有识别到语音")
                expectEqual(h.pipeline.finalText, "")
                expectEqual(h.client.inserted, [])
            },

            TestCase("SilenceGuard.quietSpeechAboveThresholdStillTranscribes") {
                let asr = FakeAsr.returning("你好")
                let h = PipelineHarness(asr: asr, config: { $0.llm.enabled = false })
                h.audio.pcm = Array(repeating: 1_000, count: 1_600)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(asr.calls.count, 1)
                expectEqual(h.pipeline.rawAsr, "你好")
            },
        ]
    }
}
