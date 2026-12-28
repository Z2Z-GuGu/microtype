import Foundation

/// T3.5: recording/ducking lifecycle across start, stop, cancel, input-source switch,
/// deactivate and process exit — no path may leave audio running or volume ducked.
enum RecordingLifecycleTests {
    static var all: [TestCase] {
        [
            TestCase("Lifecycle.recordingStartAndReleaseStopCleanUp") {
                let h = PipelineHarness(asr: FakeAsr.returning("文本"), config: { $0.llm.enabled = false })
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                expect(h.audio.running, "audio engine is running during recording")
                expect(h.ducker.active, "volume is ducked during recording")
                expectEqual(h.audio.startCount, 1)
                expectEqual(h.ducker.starts.count, 1)

                h.pipeline.triggerReleased()
                expectEqual(h.pipeline.state, .transcribing)
                expect(!h.audio.running, "audio stopped on release")
                expectEqual(h.audio.stopCount, 1)
                expectEqual(h.audio.cancelCount, 0)
                expect(!h.ducker.active, "ducking ends when recording stops")
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expect(!h.ducker.active)
            },

            TestCase("Lifecycle.escapeCancelDuringRecordingStopsAudioAndDucker") {
                let h = PipelineHarness(asr: FakeAsr.returning("不应到达"))
                h.pipeline.triggerPressed()
                expect(h.audio.running)
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expect(!h.audio.running)
                expectEqual(h.audio.cancelCount, 1)
                expectEqual(h.audio.stopCount, 0)
                expect(!h.ducker.active)
                expect(h.ducker.stopCount >= 1)
                expectEqual(h.panel.last, .hide)
                expectEqual(h.pipeline.rawAsr, "")
                expectEqual(h.pipeline.finalText, "")
            },

            TestCase("Lifecycle.cancelForTypingDuringRecordingStopsAudioAndDucker") {
                let h = PipelineHarness(asr: FakeAsr.returning("不应到达"))
                h.pipeline.triggerPressed()
                expect(h.audio.running)
                expect(h.ducker.active)
                h.pipeline.cancelForTyping()
                expectEqual(h.pipeline.state, .idle)
                expect(!h.audio.running)
                expectEqual(h.audio.cancelCount, 1)
                expect(!h.ducker.active)
                expectEqual(h.panel.last, .hide)
                await drainMainActor(rounds: 5)
                expectEqual(h.client.inserted, [], "typing cancellation never inserts dictation")
            },

            TestCase("Lifecycle.cancelForScrollDuringRecordingStopsAudioAndDucker") {
                let h = PipelineHarness(asr: FakeAsr.returning("不应到达"))
                h.pipeline.triggerPressed()
                expect(h.audio.running)
                expect(h.ducker.active)
                h.pipeline.cancelForScroll()
                expectEqual(h.pipeline.state, .idle)
                expect(!h.audio.running)
                expectEqual(h.audio.cancelCount, 1)
                expect(!h.ducker.active)
                expectEqual(h.panel.last, .hide)
                await drainMainActor(rounds: 5)
                expectEqual(h.client.inserted, [])
            },

            TestCase("Lifecycle.cancelForScrollKeepsReadyPreview") {
                let h = PipelineHarness(asr: FakeAsr.returning("待提交"), config: { $0.llm.enabled = false })
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                let eventsBefore = h.panel.events.count
                h.pipeline.cancelForScroll()
                expectEqual(h.pipeline.state, .ready, "scrolling must not dismiss a finished preview")
                expectEqual(h.panel.events.count, eventsBefore)
            },

            TestCase("Lifecycle.escapeCancelDuringTranscribingAndPolishingLeavesNothingActive") {
                let asr = FakeAsr { _, _, _ in
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                    return "迟到"
                }
                let h = PipelineHarness(asr: asr)
                h.recordAndRelease()
                await waitUntil { h.pipeline.state == .transcribing }
                expect(!h.audio.running)
                expect(!h.ducker.active)
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expect(!h.audio.running)
                expect(!h.ducker.active)
                await drainMainActor(rounds: 20)
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.client.inserted, [])

                let llm = FakeLlm { _, _, _, onDelta in
                    onDelta("进行中")
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    return "不应写入"
                }
                let h2 = PipelineHarness(asr: FakeAsr.returning("原文"), llm: llm)
                h2.recordAndRelease()
                await waitUntil { h2.pipeline.state == .polishing }
                expect(!h2.audio.running)
                expect(!h2.ducker.active)
                h2.pipeline.cancel()
                expectEqual(h2.pipeline.state, .idle)
                expect(!h2.audio.running)
                expect(!h2.ducker.active)
                await drainMainActor(rounds: 20)
                expectEqual(h2.client.inserted, [])
            },

            TestCase("Lifecycle.deactivateDuringRecordingCancelsAudioAndRestoresVolume") {
                let h = PipelineHarness(asr: FakeAsr.returning("不应到达"))
                h.pipeline.triggerPressed()
                expect(h.audio.running)
                expect(h.ducker.active)
                h.pipeline.deactivate()
                expectEqual(h.pipeline.state, .idle)
                expect(!h.audio.running)
                expectEqual(h.audio.cancelCount, 1)
                expect(!h.ducker.active)
                expect(h.ducker.stopCount >= 1)
                expectEqual(h.panel.last, .hide)
            },

            TestCase("Lifecycle.deactivateWhileReadyDropsResultWithoutDuckerResidue") {
                let h = PipelineHarness(asr: FakeAsr.returning("待提交"), config: { $0.llm.enabled = false })
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expect(!h.audio.running)
                expect(!h.ducker.active)
                h.pipeline.deactivate()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.pipeline.rawAsr, "")
                expect(!h.ducker.active)
                h.pipeline.commitPolished()
                await drainMainActor()
                expectEqual(h.client.inserted, [])
            },

            TestCase("Lifecycle.processWillExitWhileRecordingRestoresVolumeImmediately") {
                let h = PipelineHarness(asr: FakeAsr.returning("不应到达"))
                h.pipeline.triggerPressed()
                expect(h.audio.running)
                expect(h.ducker.active)
                h.pipeline.processWillExit()
                expectEqual(h.pipeline.state, .idle)
                expect(!h.audio.running)
                expectEqual(h.audio.cancelCount, 1)
                expect(!h.ducker.active)
                expect(h.ducker.stopCount >= 1)
                expectEqual(h.ducker.restoreCount, 1, "process exit forces a synchronous restore")
                expectEqual(h.panel.last, .hide)
                await drainMainActor()
                expectEqual(h.client.inserted, [])
            },

            TestCase("Lifecycle.processWillExitWhileReadyOrPolishingRestoresVolume") {
                let h = PipelineHarness(asr: FakeAsr.returning("待提交"), config: { $0.llm.enabled = false })
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                h.pipeline.processWillExit()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.ducker.restoreCount, 1)
                expect(!h.ducker.active)
                expect(!h.audio.running)
                expectEqual(h.pipeline.finalText, "")
            },

            TestCase("Lifecycle.audioStartFailureLeavesNoDuckerOrAudioState") {
                let h = PipelineHarness(asr: FakeAsr.returning("不应到达"))
                h.audio.startError = .noInputDevice
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .idle)
                expect(!h.audio.running)
                expect(!h.ducker.active)
                expectEqual(h.ducker.starts.count, 0)
                expectEqual(h.ducker.stopCount, 0)
                expectEqual(h.panel.lastError?.message, "没有可用的音频输入设备，请从菜单打开设置授权")
            },

            TestCase("Lifecycle.newRecordingFromReadyStartsFreshSession") {
                let h = PipelineHarness(asr: FakeAsr.returning("第一段"), config: { $0.llm.enabled = false })
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                expect(h.audio.running)
                expect(h.ducker.active)
                expectEqual(h.audio.startCount, 2)
                expectEqual(h.ducker.starts.count, 2)
                expectEqual(h.pipeline.rawAsr, "")
                expectEqual(h.pipeline.finalText, "")
                h.pipeline.cancel()
                expect(!h.audio.running)
                expect(!h.ducker.active)
            },
        ]
    }
}
