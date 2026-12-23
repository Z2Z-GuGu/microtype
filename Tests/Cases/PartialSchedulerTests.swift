import Foundation

/// T4.3: incremental pseudo-streaming preview during recording.
enum PartialSchedulerTests {
    final class Flag {
        var released = false
    }

    static var all: [TestCase] {
        [
            TestCase("PartialScheduler.disabledIntervalNeverFires") {
                var scheduler = PartialScheduler(intervalMs: 0)
                expect(!scheduler.isEnabled)
                expect(!scheduler.tick(nowMs: 0))
                scheduler.requestFinished()
                expect(!scheduler.tick(nowMs: 10_000))
                expect(!scheduler.inFlight)
            },

            TestCase("PartialScheduler.firstTickFiresThenRespectsInterval") {
                var scheduler = PartialScheduler(intervalMs: 900)
                expect(scheduler.isEnabled)
                expect(scheduler.tick(nowMs: 0), "first eligible tick starts a request")
                expect(scheduler.inFlight)
                expectEqual(scheduler.lastStartMs, 0)
                scheduler.requestFinished()
                expect(!scheduler.tick(nowMs: 300))
                expect(!scheduler.tick(nowMs: 899), "must wait a full interval after the request started")
                expect(scheduler.tick(nowMs: 900))
            },

            TestCase("PartialScheduler.skipsTicksWhileRequestInFlight") {
                var scheduler = PartialScheduler(intervalMs: 100)
                expect(scheduler.tick(nowMs: 0))
                expect(!scheduler.tick(nowMs: 100), "in-flight request blocks new ticks")
                expect(!scheduler.tick(nowMs: 250))
                expectEqual(scheduler.lastStartMs, 0, "skipped ticks do not move the schedule")
                scheduler.requestFinished()
                expect(scheduler.tick(nowMs: 300), "eligible again once in-flight completes")
                expectEqual(scheduler.lastStartMs, 300)
            },

            TestCase("PartialScheduler.rapidTicksDoNotPileUpAndResetClearsState") {
                var scheduler = PartialScheduler(intervalMs: 100)
                expect(scheduler.tick(nowMs: 0))
                scheduler.requestFinished()
                for ms in stride(from: 10.0, to: 100.0, by: 10.0) {
                    expect(!scheduler.tick(nowMs: ms), "tick at \(ms) is too early")
                }
                expect(scheduler.tick(nowMs: 100))
                expect(scheduler.inFlight)
                scheduler.reset()
                expect(!scheduler.inFlight)
                expectNil(scheduler.lastStartMs)
                expect(scheduler.tick(nowMs: 150), "after reset the next tick may fire immediately")
            },

            TestCase("PartialScheduler.partialPreviewShownDuringRecordingAndFinalOverrides") {
                let flag = Flag()
                let asr = FakeAsr { _, _, _ in flag.released ? "最终完整文本" : "部分文本" }
                let h = PipelineHarness(asr: asr, config: { $0.general.partialIntervalMs = 20 })
                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastPartial == "部分文本" }
                expectEqual(h.pipeline.state, .recording)
                expectEqual(h.pipeline.rawAsr, "")
                expect(h.pipeline.partialText == "部分文本", "partial text is stored for display only")
                expect(h.audio.stopCount == 0)
                expect(asr.calls.count >= 1)
                expect(asr.calls[0].bytes > 44, "partial request uploads a WAV with header")

                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "最终完整文本")
                expectEqual(h.pipeline.finalText, "最终完整文本")
                expectEqual(h.panel.lastReady?.asr, "最终完整文本")
                expectEqual(h.panel.lastReady?.polished, "最终完整文本")
                expectEqual(h.client.inserted, [], "nothing is committed until Space/Enter")
            },

            TestCase("PartialScheduler.zeroIntervalDisablesPartialRequests") {
                let asr = FakeAsr { _, _, _ in "最终" }
                let h = PipelineHarness(asr: asr, config: { $0.general.partialIntervalMs = 0 })
                h.pipeline.triggerPressed()
                try? await Task.sleep(nanoseconds: 60_000_000)
                expectEqual(asr.calls.count, 0, "no partial request when partial_interval_ms = 0")
                expectEqual(h.panel.lastPartial, "")
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(asr.calls.count, 1, "only the final request is sent")
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "最终")
            },

            TestCase("PartialScheduler.atMostOneRequestInFlightNoPileUp") {
                let flag = Flag()
                let asr = FakeAsr { _, _, _ in
                    if flag.released { return "最终" }
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    return "慢速部分"
                }
                let h = PipelineHarness(asr: asr, config: { $0.general.partialIntervalMs = 5 })
                h.pipeline.triggerPressed()
                try? await Task.sleep(nanoseconds: 50_000_000)
                expectEqual(asr.calls.count, 1, "ticks during an in-flight partial must be skipped")

                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "最终")
                expectEqual(asr.calls.count, 2, "cancelled slow partial + final request")
            },

            TestCase("PartialScheduler.stalePartialAfterFinalIsIgnored") {
                let flag = Flag()
                let asr = FakeAsr { _, _, _ in
                    if flag.released { return "最终结果" }
                    // Ignores cancellation so it returns late (out-of-order response).
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    return "过期的部分"
                }
                let h = PipelineHarness(asr: asr, config: { $0.general.partialIntervalMs = 10 })
                h.pipeline.triggerPressed()
                await waitUntil { asr.calls.count >= 1 }
                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "最终结果")

                // Let the late partial response arrive after the final result.
                try? await Task.sleep(nanoseconds: 130_000_000)
                await drainMainActor()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "最终结果")
                expectEqual(h.pipeline.finalText, "最终结果")
                expectEqual(h.panel.lastReady?.asr, "最终结果")
                let leaked = h.panel.events.contains { event in
                    switch event {
                    case .updateRecording(_, _, _, let optimized, let pending): return optimized + pending == "过期的部分"
                    case .transcribing(let asr): return asr == "过期的部分"
                    case .ready(let asr, let polished, _): return asr == "过期的部分" || polished == "过期的部分"
                    default: return false
                    }
                }
                expect(!leaked, "stale partial response must never reach the panel")
                expectEqual(h.pipeline.rawAsr, "最终结果")
            },

            TestCase("PartialScheduler.partialFailureIsSilentAndFinalStillWorks") {
                let flag = Flag()
                let asr = FakeAsr { _, _, _ in
                    if flag.released { return "最终文本" }
                    throw AsrError.network("partial offline")
                }
                let h = PipelineHarness(asr: asr, config: { $0.general.partialIntervalMs = 20 })
                h.pipeline.triggerPressed()
                await waitUntil { asr.calls.count >= 1 }
                try? await Task.sleep(nanoseconds: 30_000_000)
                expectEqual(h.pipeline.state, .recording, "partial failures never end recording")
                expectEqual(h.panel.errorEvents.count, 0, "partial failures are silent")
                expectEqual(h.panel.lastPartial, "")

                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "最终文本")
                expectEqual(h.panel.errorEvents.count, 0)
            },
        ]
    }
}
