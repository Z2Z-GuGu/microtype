import AppKit
import Foundation

/// Live streaming polish during recording: segmentation, committed-prefix stripping, partial
/// Space commits, fallback commits, and revision alignment.
enum StreamingPolishTests {
    final class Flag {
        var released = false
        var partial = "语音正在输入的文本，呃"
        var finalText = "语音正在输入的文本，呃，在 APP 聊天窗口"
    }

    static var all: [TestCase] {
        [
            TestCase("SegmentSplitter.splitsOnPunctuationAndKeepsTail") {
                let first = SegmentSplitter.split("语音正在输入的文本，呃，在 APP 聊天窗口")
                expectEqual(first.segments, ["语音正在输入的文本，"])
                expectEqual(first.tail, "呃，在 APP 聊天窗口")

                let strong = SegmentSplitter.split("第一句话。第二句话！还在说")
                expectEqual(strong.segments, ["第一句话。", "第二句话！"])
                expectEqual(strong.tail, "还在说")

                let shortWeak = SegmentSplitter.split("呃，好的")
                expectEqual(shortWeak.segments, [], "short clause before a comma stays in the tail")
                expectEqual(shortWeak.tail, "呃，好的")
            },

            TestCase("CommittedPrefix.stripsExactAndPunctuationRevisedPrefix") {
                expectEqual(CommittedPrefix.strip("语音正在输入的文本，呃", committed: ["语音正在输入的文本，"]), "呃")
                expectEqual(CommittedPrefix.strip("语音正在输入的文本, 呃", committed: ["语音正在输入的文本，"]), "呃")
                expectEqual(CommittedPrefix.strip("语音正在输入的文本，呃", committed: []), "语音正在输入的文本，呃")
                expectEqual(CommittedPrefix.strip("别的文本", committed: ["语音正在输入的文本"]), "别的文本")
            },

            TestCase("StreamingPolishState.polishesPrefixAndCommitsIt") {
                var state = StreamingPolishState()
                state.ingest(transcript: "语音正在输入的文本，呃", allowSegmentation: true)
                expectEqual(state.optimizedText, "")
                expectEqual(state.pendingText, "语音正在输入的文本，呃")
                let segment = state.nextPendingToPolish()
                expectEqual(segment?.raw, "语音正在输入的文本，")
                expectNil(state.nextPendingToPolish(), "only one segment may be polished at a time")
                expectEqual(state.optimizedText, "", "still not highlighted until LLM finishes")
                expect(state.markPolished(id: segment!.id, text: "语音正在输入的文本"))
                expectEqual(state.optimizedText, "语音正在输入的文本")
                expectEqual(state.pendingText, "呃")

                let taken = state.takePolishedPrefix()
                expectEqual(taken?.text, "语音正在输入的文本")
                expectEqual(taken?.raws, ["语音正在输入的文本，"])
                expectEqual(state.committedSegments, ["语音正在输入的文本，"])
                expectEqual(state.optimizedText, "")
                expectEqual(state.pendingText, "呃")
                expectNil(state.takePolishedPrefix(), "nothing left to commit")
            },

            TestCase("StreamingPolishState.realignsWhenPartialTranscriptRevises") {
                var state = StreamingPolishState()
                state.ingest(transcript: "第一句话。第二", allowSegmentation: true)
                let segment = state.nextPendingToPolish()!
                state.markPolished(id: segment.id, text: "第一句话。")
                expectEqual(state.optimizedText, "第一句话。")

                // The ASR revises the first sentence: the old polished segment no longer matches.
                state.ingest(transcript: "第一句话改了。第二", allowSegmentation: true)
                expectEqual(state.optimizedText, "", "stale polish is dropped")
                expectEqual(state.pendingText, "第一句话改了。第二")
                let revised = state.nextPendingToPolish()
                expectEqual(revised?.raw, "第一句话改了。")
                expect(!state.markPolished(id: segment.id, text: "过期结果"), "stale LLM result is ignored")
                expectEqual(state.optimizedText, "")
            },

            TestCase("StreamingPolishState.failureFallsBackToWholeRaw") {
                var state = StreamingPolishState()
                state.ingest(transcript: "第一句话。第二句话。", allowSegmentation: true)
                let first = state.nextPendingToPolish()!
                state.markPolished(id: first.id, text: "第一句话。")
                expectEqual(state.optimizedText, "第一句话。")
                state.markFailed()
                expectEqual(state.optimizedText, "")
                expectEqual(state.pendingText, "第一句话。第二句话。")
                expectNil(state.takePolishedPrefix())
            },

            TestCase("PanelControls.hitTestMicAndSettings") {
                let size = NSSize(width: PanelLayout.panelWidth, height: 70)
                expectEqual(PanelControls.control(at: NSPoint(x: 20, y: 20), boxSize: size), .mic)
                expectEqual(PanelControls.control(at: NSPoint(x: size.width - 20, y: 20), boxSize: size), .settings)
                expectNil(PanelControls.control(at: NSPoint(x: 200, y: 20), boxSize: size))
            },

            TestCase("StreamingPolish.livePolishHighlightsThenSpaceCommitsPrefix") {
                let flag = Flag()
                flag.partial = "语音正在输入的文本，呃"
                flag.finalText = "语音正在输入的文本，呃，在 APP 聊天窗口"
                let asr = FakeAsr { _, _, _ in
                    flag.released ? flag.finalText : flag.partial
                }
                let llm = FakeLlm { text, _, _, _ in
                    if text == "语音正在输入的文本，" { return "语音正在输入的文本" }
                    return "最终润色"
                }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: { $0.general.partialIntervalMs = 20 }
                )
                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastOptimized == "语音正在输入的文本" }
                expectEqual(h.panel.lastPending, "呃")
                expectEqual(h.panel.lastPartial, "语音正在输入的文本呃")
                expectEqual(h.pipeline.state, .recording)
                expectEqual(llm.calls.first?.text, "语音正在输入的文本，")

                h.pipeline.commitPartialDuringRecording()
                await waitUntil { h.client.inserted == ["语音正在输入的文本"] }
                expectEqual(h.pipeline.state, .recording, "recording continues after a partial commit")
                expectEqual(h.panel.lastOptimized, "", "committed prefix disappears from the panel")
                await waitUntil { h.panel.lastPending == "呃" }

                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "呃，在 APP 聊天窗口", "final ASR strips the committed raw prefix")
                expectEqual(h.panel.lastReady?.polished, "最终润色")
                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["语音正在输入的文本", "最终润色"])
                expectEqual(h.pipeline.state, .idle)
            },

            TestCase("StreamingPolish.spaceWithoutOptimizedTextCommitsEverythingAndEnds") {
                let asr = FakeAsr { _, _, _ in "还没有标点的文本" }
                let llm = FakeLlm.streaming(["不应调用"])
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: { $0.general.partialIntervalMs = 20 }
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
                expectEqual(llm.calls.count, 0)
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
                    config: { $0.general.partialIntervalMs = 20 }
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
                    config: { $0.general.partialIntervalMs = 20 }
                )
                h.pipeline.triggerPressed()
                await waitUntil { llm.calls.count >= 1 && h.panel.lastPending == "第一句话。第二句话。" }
                expectEqual(h.panel.lastOptimized, "", "failed LLM never leaves a highlighted prefix")
                h.pipeline.commitPartialDuringRecording()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["第一句话。第二句话。"])
                expectEqual(h.pipeline.state, .idle)
            },
        ]
    }
}
