import AppKit
import Foundation

/// Live streaming polish during recording: whole-transcript coalesced requests, throttling,
/// revision refresh, partial Space commits, fallback commits and failure handling.
enum StreamingPolishTests {
    final class Flag {
        var released = false
        var partial = "语音正在输入的文本，呃"
        var finalText = "语音正在输入的文本，呃，在 APP 聊天窗口"
    }

    static var all: [TestCase] {
        [
            TestCase("CommittedPrefix.matchesPunctuationAndReportsRemainder") {
                expectEqual(
                    CommittedPrefix.remainderAfterMatching(prefix: "语音正在输入的文本，", in: "语音正在输入的文本, 呃"),
                    ", 呃"
                )
                expectEqual(CommittedPrefix.strip("语音正在输入的文本, 呃", committed: ["语音正在输入的文本，"]), "呃")
                expectEqual(CommittedPrefix.strip("语音正在输入的文本，呃", committed: []), "语音正在输入的文本，呃")
                expectNil(
                    CommittedPrefix.remainderAfterMatching(prefix: "第一句话。", in: "第一句改了。第二"),
                    "revised wording no longer matches the old prefix"
                )
            },

            TestCase("StreamingPolishState.fullRawRequestHighlightsAndUpdatesOnGrowth") {
                var state = StreamingPolishState()
                state.ingest(transcript: "第一句话。", atMs: 0)
                expectEqual(state.optimizedText, "")
                expectEqual(state.pendingText, "第一句话。")
                expectEqual(state.nextRequest(nowMs: 0), "第一句话。", "first request carries the whole raw transcript")
                state.markRequestStarted(raw: "第一句话。", atMs: 0)
                expectNil(state.nextRequest(nowMs: 1_000), "same raw and too early")
                expectNil(state.nextRequest(nowMs: 2_000), "same raw is never re-sent")
                expect(state.applyResult(requestRaw: "第一句话。", text: "第一句话。"))
                expectEqual(state.optimizedText, "第一句话。")
                expectEqual(state.pendingText, "")

                // New speech arrives while the previous result is highlighted.
                state.ingest(transcript: "第一句话。第二句话。", atMs: 2_500)
                expectEqual(state.optimizedText, "第一句话。", "already polished prefix stays highlighted")
                expectEqual(state.pendingText, "第二句话。")

                // Within the throttle window no new request is sent even though text grew.
                expectNil(state.nextRequest(nowMs: 1_500), "throttled until minIntervalMs")
                // After the throttle window the request contains the *entire* raw transcript.
                expectEqual(state.nextRequest(nowMs: 2_000), "第一句话。第二句话。")
                state.markRequestStarted(raw: "第一句话。第二句话。", atMs: 2_000)
                expect(state.applyResult(requestRaw: "第一句话。第二句话。", text: "第一句话。第二句话。"))
                expectEqual(state.optimizedText, "第一句话。第二句话。")
                expectEqual(state.pendingText, "")
            },

            TestCase("StreamingPolishState.waitsForEnoughNewCharactersOrInterval") {
                var state = StreamingPolishState()
                state.ingest(transcript: "第一句话。", atMs: 0)
                expectEqual(state.nextRequest(nowMs: 0), "第一句话。")
                state.markRequestStarted(raw: "第一句话。", atMs: 0)
                state.applyResult(requestRaw: "第一句话。", text: "第一句话。")

                state.ingest(transcript: "第一句话。好", atMs: 1_000)
                expectNil(state.nextRequest(nowMs: 2_500), "one new character is not worth a request")

                state.ingest(transcript: "第一句话。好的吧", atMs: 2_600)
                expectEqual(state.nextRequest(nowMs: 2_600), "第一句话。好的吧", "enough new characters trigger one coalesced request")
            },

            TestCase("StreamingPolishState.revisionDropsStaleHighlightAndRefreshesWholeRaw") {
                var state = StreamingPolishState()
                state.ingest(transcript: "第一句话。", atMs: 0)
                expectEqual(state.nextRequest(nowMs: 0), "第一句话。")
                state.markRequestStarted(raw: "第一句话。", atMs: 0)
                expect(state.applyResult(requestRaw: "第一句话。", text: "第一句话。"))
                expectEqual(state.optimizedText, "第一句话。")

                // ASR revises the earlier words: the old highlight can no longer be trusted.
                state.ingest(transcript: "第一句改了。第二", atMs: 500)
                expectEqual(state.optimizedText, "")
                expectEqual(state.pendingText, "第一句改了。第二")
                expect(!state.applyResult(requestRaw: "第一句话。", text: "过期结果"), "stale result is dropped")

                // Throttled until the interval elapses, then the revised full raw is re-sent.
                expectNil(state.nextRequest(nowMs: 1_000))
                expectEqual(state.nextRequest(nowMs: 2_000), "第一句改了。第二")
                state.markRequestStarted(raw: "第一句改了。第二", atMs: 2_000)
                expect(state.applyResult(requestRaw: "第一句改了。第二", text: "第一句改了。第二"))
                expectEqual(state.optimizedText, "第一句改了。第二")
            },

            TestCase("StreamingPolishState.takePolishedPrefixKeepsRemainderLive") {
                var state = StreamingPolishState()
                state.ingest(transcript: "语音正在输入的文本，呃", atMs: 0)
                expectEqual(state.nextRequest(nowMs: 0), "语音正在输入的文本，呃")
                state.markRequestStarted(raw: "语音正在输入的文本，呃", atMs: 0)
                expect(state.applyResult(requestRaw: "语音正在输入的文本，呃", text: "语音正在输入的文本"))

                state.ingest(transcript: "语音正在输入的文本，呃，在 APP 聊天窗口", atMs: 500)
                expectEqual(state.optimizedText, "语音正在输入的文本")
                expectEqual(state.pendingText, "在 APP 聊天窗口")

                let taken = state.takePolishedPrefix()
                expectEqual(taken?.text, "语音正在输入的文本")
                expectEqual(taken?.raws, ["语音正在输入的文本，呃，"])
                expectEqual(state.committedSegments, ["语音正在输入的文本，呃，"])
                expectEqual(state.optimizedText, "")
                expectEqual(state.pendingText, "在 APP 聊天窗口")
                expectNil(state.takePolishedPrefix(), "nothing left to commit")
                expectEqual(
                    CommittedPrefix.strip("语音正在输入的文本，呃，在 APP 聊天窗口", committed: state.committedSegments),
                    "在 APP 聊天窗口",
                    "final ASR strips the committed raw prefix"
                )
            },

            TestCase("StreamingPolishState.failureClearsHighlightAndStopsRequests") {
                var state = StreamingPolishState()
                state.ingest(transcript: "第一句话。第二句话。", atMs: 0)
                expectEqual(state.nextRequest(nowMs: 0), "第一句话。第二句话。")
                state.markRequestStarted(raw: "第一句话。第二句话。", atMs: 0)
                expect(state.applyResult(requestRaw: "第一句话。第二句话。", text: "第一句话。第二句话。"))
                state.markFailed()
                expectEqual(state.optimizedText, "")
                expectEqual(state.pendingText, "第一句话。第二句话。")
                expectNil(state.nextRequest(nowMs: 10_000), "no further live requests after a failure")
            },

            TestCase("PanelControls.hitTestMicAndSettings") {
                let size = NSSize(width: PanelLayout.panelWidth, height: 70)
                expectEqual(PanelControls.control(at: NSPoint(x: 20, y: 20), boxSize: size), .mic)
                expectEqual(PanelControls.control(at: NSPoint(x: size.width - 20, y: 20), boxSize: size), .settings)
                expectNil(PanelControls.control(at: NSPoint(x: 200, y: 20), boxSize: size))
            },

            TestCase("StreamingPolish.throttlesFullRawRequestsAndUpdatesHighlight") {
                let flag = Flag()
                flag.partial = "第一句话。"
                let asr = FakeAsr { _, _, _ in
                    flag.released ? flag.finalText : flag.partial
                }
                let llm = FakeLlm { text, _, _, _ in
                    if text.contains("第二句话") { return "完整润色" }
                    return "首句润色"
                }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .live
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastOptimized == "首句润色" }
                expectEqual(llm.calls.count, 1)
                expectEqual(llm.calls.first?.text, "第一句话。", "first request contains whole raw transcript")

                // Continuous speech grows the transcript rapidly; no extra LLM request fires
                // before the throttle interval even though partial ticks keep arriving.
                h.clock.advance(0.1)
                flag.partial = "第一句话。第二句话。"
                await waitUntil { h.panel.lastPending == "第二句话。" }
                expectEqual(h.panel.lastOptimized, "首句润色", "old highlighted prefix stays while new text is plain")
                try? await Task.sleep(nanoseconds: 90_000_000)
                await drainMainActor()
                expectEqual(llm.calls.count, 1, "continuous speech is coalesced, not sent per partial tick")

                // After the interval one request carries the full raw transcript (both sentences).
                h.clock.advance(1.9)
                await waitUntil { llm.calls.count == 2 }
                expectEqual(llm.calls[1].text, "第一句话。第二句话。", "second request resends full pre-optimization raw text")
                await waitUntil { h.panel.lastOptimized == "完整润色" }
                expectEqual(h.panel.lastPending, "", "entire transcript is now highlighted")

                flag.released = true
                flag.finalText = "第一句话。第二句话。"
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "第一句话。第二句话。")
                expectEqual(h.panel.lastReady?.polished, "完整润色")
                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["完整润色"])
                expectEqual(h.pipeline.state, .idle)
            },

            TestCase("StreamingPolish.livePolishHighlightsThenSpaceCommitsPrefix") {
                let flag = Flag()
                flag.partial = "语音正在输入的文本，呃"
                flag.finalText = "语音正在输入的文本，呃，在 APP 聊天窗口"
                let asr = FakeAsr { _, _, _ in
                    flag.released ? flag.finalText : flag.partial
                }
                let llm = FakeLlm { text, _, _, _ in
                    if text.contains("在 APP") { return "最终润色" }
                    return "语音正在输入的文本"
                }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .live
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastOptimized == "语音正在输入的文本" }
                expectEqual(llm.calls.first?.text, "语音正在输入的文本，呃")
                expectEqual(h.panel.lastPending, "")

                h.clock.advance(0.1)
                flag.partial = "语音正在输入的文本，呃，在 APP 聊天窗口"
                await waitUntil { h.panel.lastPending == "在 APP 聊天窗口" }
                expectEqual(h.pipeline.state, .recording)

                h.pipeline.commitPartialDuringRecording()
                await waitUntil { h.client.inserted == ["语音正在输入的文本"] }
                expectEqual(h.pipeline.state, .recording, "recording continues after a partial commit")
                expectEqual(h.panel.lastOptimized, "", "committed prefix disappears from the panel")
                await waitUntil { h.panel.lastPending == "在 APP 聊天窗口" }

                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "在 APP 聊天窗口", "final ASR strips the committed raw prefix")
                expectEqual(h.panel.lastReady?.polished, "最终润色")
                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["语音正在输入的文本", "最终润色"])
                expectEqual(h.pipeline.state, .idle)
            },

            TestCase("StreamingPolish.spaceWithoutOptimizedTextCommitsEverythingAndEnds") {
                let asr = FakeAsr { _, _, _ in "还没有标点的文本" }
                let llm = FakeLlm { _, _, _, _ in
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return "不应显示"
                }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .live
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastPending == "还没有标点的文本" }
                expectEqual(h.panel.lastOptimized, "")
                h.pipeline.commitPartialDuringRecording()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["还没有标点的文本"], "raw text is inserted whole")
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.panel.last, .hide)
                expectEqual(h.audio.cancelCount, 1)
                expect(!h.ducker.active)
            },

            TestCase("StreamingPolish.spaceBeforeLlmFinishesCommitsRawWhole") {
                let flag = Flag()
                flag.partial = "第一句话。"
                flag.finalText = "第一句话。"
                let asr = FakeAsr { _, _, _ in flag.released ? flag.finalText : flag.partial }
                let llm = FakeLlm { _, _, _, _ in
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return "不应显示"
                }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .live
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { llm.calls.count >= 1 }
                expectEqual(h.panel.lastOptimized, "", "LLM has not returned yet")
                h.pipeline.commitPartialDuringRecording()
                await drainMainActor(rounds: 30)
                expectEqual(h.client.inserted, ["第一句话。"], "not-yet-optimized text is inserted whole")
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.audio.cancelCount, 1)
            },

            TestCase("StreamingPolish.llmFailureDisablesHighlightAndSpaceCommitsRaw") {
                let asr = FakeAsr { _, _, _ in "第一句话。第二句话。" }
                let llm = FakeLlm.failing(LlmError.network("offline"))
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .live
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { llm.calls.count >= 1 && h.panel.lastPending == "第一句话。第二句话。" }
                try? await Task.sleep(nanoseconds: 60_000_000)
                await drainMainActor()
                expectEqual(h.panel.lastOptimized, "", "failed LLM never leaves a highlighted prefix")
                h.pipeline.commitPartialDuringRecording()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["第一句话。第二句话。"])
                expectEqual(h.pipeline.state, .idle)
            },

            TestCase("StreamingPolish.pressingShiftAgainOnVisiblePanelStartsNewRecording") {
                let asr = FakeAsr { _, _, _ in "你好" }
                let h = PipelineHarness(asr: asr, config: { $0.llm.enabled = false })
                h.pipeline.triggerPressed()
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expect(h.panel.visible, "panel stays visible after result is ready")

                // Panel is still visible; pressing Shift again starts a new recording on it.
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                expectEqual(h.audio.startCount, 2)
                expectEqual(h.panel.last, .recording, "existing panel switches back to recording")
                expectEqual(h.client.inserted, [], "previous result was not committed")

                // Releasing Shift stops recording again.
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.audio.stopCount, 2)
                expectEqual(asr.calls.count, 2)

                // While transcribing, pressing Shift cancels the old ASR and starts recording.
                let slowAsr = FakeAsr { _, _, _ in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    return "慢速"
                }
                let h2 = PipelineHarness(asr: slowAsr, config: { $0.llm.enabled = false })
                h2.pipeline.triggerPressed()
                h2.pipeline.triggerReleased()
                expectEqual(h2.pipeline.state, .transcribing)
                h2.pipeline.triggerPressed()
                expectEqual(h2.pipeline.state, .recording, "Shift during transcribing restarts recording")
                expectEqual(h2.audio.startCount, 2)
                expectEqual(h2.panel.last, .recording)
                h2.pipeline.cancel()
            },

            TestCase("StreamingPolish.audioLevelCallbacksDoNotFloodPanelUpdates") {
                let asr = FakeAsr.returning("你好")
                let h = PipelineHarness(
                    asr: asr,
                    config: {
                        $0.general.partialIntervalMs = 0
                        $0.llm.enabled = false
                    }
                )
                h.pipeline.triggerPressed()
                let before = h.panel.events.count
                for _ in 0..<40 {
                    h.audio.emitLevel(db: -30)
                }
                expectEqual(h.panel.events.count, before, "level callbacks only update state; panel refreshes on the ticker")
                h.pipeline.cancel()
            },
        ]
    }
}
