import Foundation

/// T5.3: streaming polish flow — progressive display, success, failure fallback,
/// early Space commit, empty/punctuation fallback, skip when disabled/unconfigured.
enum PolishFlowTests {
    static var all: [TestCase] {
        [
            TestCase("PolishFlow.streamsDeltasThenCommitsPolishedText") {
                let llm = FakeLlm { _, _, _, onDelta in
                    onDelta("润色")
                    try await Task.sleep(nanoseconds: 60_000_000)
                    onDelta("完成")
                    return "润色完成"
                }
                let h = PipelineHarness(asr: FakeAsr.returning("原始转写"), llm: llm)
                h.recordAndRelease()
                await waitUntil {
                    h.pipeline.state == .polishing && h.panel.lastReady?.polished == "润色"
                }
                expectEqual(h.panel.lastReady?.asr, "原始转写")
                expectEqual(h.panel.lastReady?.polishFailed, false)
                expectNotNil(h.pipeline.llmFirstTokenMs)
                expectEqual(h.pipeline.rawAsr, "原始转写")

                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.finalText, "润色完成")
                expectEqual(h.pipeline.polishedText, "润色完成")
                expectEqual(h.panel.lastReady?.asr, "原始转写")
                expectEqual(h.panel.lastReady?.polished, "润色完成")
                expectEqual(h.panel.lastReady?.polishFailed, false)
                expectNotNil(h.pipeline.llmTotalMs)
                expectEqual(llm.calls.count, 1)
                expectEqual(llm.calls.first?.text, "原始转写")

                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["润色完成"])
                expectEqual(h.pipeline.state, .idle)
            },

            TestCase("PolishFlow.passesDictionaryFromLiteralReplacementRules") {
                var rules = ReplacementsConfig()
                rules.rules = [
                    ReplacementRule(stage: "asr", pattern: "microtype", replace: "Microtype"),
                    ReplacementRule(stage: "llm", pattern: "micro type", replace: "Microtype"),
                ]
                let llm = FakeLlm.streaming(["润色"])
                let h = PipelineHarness(
                    asr: FakeAsr.returning("用microtype"),
                    llm: llm,
                    replacer: Replacer(rules: rules.rules),
                    config: { $0.replacements = rules }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(llm.calls.count, 1)
                expectEqual(llm.calls.first?.text, "用Microtype")
                expectEqual(llm.calls.first?.dictionary, ["Microtype"])
                expectEqual(h.pipeline.state, .ready)
            },

            TestCase("PolishFlow.llmFailureFallsBackToAsrTextWithBadge") {
                let llm = FakeLlm.failing(LlmError.network("offline"))
                let h = PipelineHarness(asr: FakeAsr.returning("回退原文"), llm: llm)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "回退原文")
                expectEqual(h.pipeline.finalText, "回退原文")
                expectEqual(h.pipeline.polishedText, "回退原文")
                expectEqual(h.panel.lastReady?.asr, "回退原文")
                expectEqual(h.panel.lastReady?.polished, "回退原文")
                expectEqual(h.panel.lastReady?.polishFailed, true)
                expectNotNil(h.pipeline.llmTotalMs)

                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["回退原文"])
            },

            TestCase("PolishFlow.failureAfterPartialDeltasFallsBackToAsrText") {
                let llm = FakeLlm { _, _, _, onDelta in
                    onDelta("半截润色")
                    await Task.yield()
                    throw LlmError.timeout
                }
                let h = PipelineHarness(asr: FakeAsr.returning("完整原文"), llm: llm)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.finalText, "完整原文")
                expectEqual(h.panel.lastReady?.polished, "完整原文")
                expectEqual(h.panel.lastReady?.polishFailed, true)
                let displayed = h.panel.readyEvents.map { $0.polished ?? "" }
                expect(displayed.contains("半截润色"), "streamed deltas were shown before failure")
            },

            TestCase("PolishFlow.emptyAndPunctuationOnlyOutputsFallBackToAsrText") {
                for output in ["", "   \n", "。。。！？"] {
                    let llm = FakeLlm { _, _, _, _ in output }
                    let h = PipelineHarness(asr: FakeAsr.returning("原文保留"), llm: llm)
                    h.recordAndRelease()
                    await h.pipeline.waitForCurrentWork()
                    expectEqual(h.pipeline.state, .ready)
                    expectEqual(h.pipeline.finalText, "原文保留", "output \(output.debugDescription)")
                    expectEqual(h.pipeline.polishedText, "原文保留")
                    expectEqual(h.panel.lastReady?.polished, "原文保留")
                    expectEqual(h.panel.lastReady?.polishFailed, false)
                }
            },

            TestCase("PolishFlow.disabledLlmSkipsRequestAndAppliesLlmStageRules") {
                let replacer = ScriptedReplacer()
                replacer.llm = { $0 + "（规则）" }
                let llm = FakeLlm.streaming(["不应调用"])
                let h = PipelineHarness(
                    asr: FakeAsr.returning("原文"),
                    llm: llm,
                    replacer: replacer,
                    config: { $0.llm.enabled = false }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(llm.calls.count, 0)
                expectEqual(h.pipeline.finalText, "原文（规则）")
                expectEqual(h.panel.lastReady?.polished, "原文（规则）")
                expectEqual(h.panel.lastReady?.polishFailed, false)
                expectEqual(replacer.stages, [.asr, .llm])
            },

            TestCase("PolishFlow.unconfiguredLlmSkipsRequest") {
                let llm = FakeLlm.streaming(["不应调用"])
                let h = PipelineHarness(
                    asr: FakeAsr.returning("原文"),
                    llm: llm,
                    config: { $0.llm.apiKey = "sk-..." }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(llm.calls.count, 0)
                expectEqual(h.pipeline.finalText, "原文")
            },

            TestCase("PolishFlow.enterWhilePolishingCommitsRawAsrAndCancelsLlm") {
                let llm = FakeLlm { _, _, _, onDelta in
                    onDelta("进行中")
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    return "不应显示"
                }
                let h = PipelineHarness(asr: FakeAsr.returning("原文快提"), llm: llm)
                h.recordAndRelease()
                await waitUntil { h.pipeline.state == .polishing && h.pipeline.rawAsr == "原文快提" }
                h.pipeline.commitEarlyRaw()
                await h.pipeline.waitForCurrentWork()
                await drainMainActor(rounds: 30)
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.client.inserted, ["原文快提"])
                expectEqual(h.panel.last, .hide)
                expectEqual(h.pipeline.finalText, "")
            },

            TestCase("LlmTier.defaultConfigIsFinalOnly") {
                expectEqual(LlmConfig().mode, .finalOnly)
                expectEqual(LlmConfig().enabled, true)
            },

            TestCase("LlmTier.offNeverCallsLlmEvenWithPartialPreview") {
                let flag = StreamingPolishTests.Flag()
                flag.partial = "第一句话。"
                flag.finalText = "第一句话。"
                let asr = FakeAsr { _, _, _ in flag.released ? flag.finalText : flag.partial }
                let llm = FakeLlm { _, _, _, _ in "不应调用" }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .off
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastPending == "第一句话。" }
                try? await Task.sleep(nanoseconds: 60_000_000)
                await drainMainActor()
                expectEqual(llm.calls.count, 0, "off tier never calls LLM while recording")
                expectEqual(h.panel.lastOptimized, "", "no highlighted optimized text in off tier")
                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(llm.calls.count, 0, "off tier never calls LLM after release")
                expectEqual(h.pipeline.rawAsr, "第一句话。")
                expectEqual(h.pipeline.finalText, "第一句话。")
                expectEqual(h.panel.lastReady?.polished, "第一句话。")
                expectEqual(h.panel.lastReady?.polishFailed, false)
                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["第一句话。"])
            },

            TestCase("LlmTier.finalOnlyCallsOnceAfterRelease") {
                let flag = StreamingPolishTests.Flag()
                flag.partial = "第一句话。"
                flag.finalText = "第一句话。"
                let asr = FakeAsr { _, _, _ in flag.released ? flag.finalText : flag.partial }
                let llm = FakeLlm { text, _, _, _ in "润色：" + text }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .finalOnly
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastPending == "第一句话。" }
                // Let several partial ticks pass: the final tier must stay silent while recording.
                try? await Task.sleep(nanoseconds: 80_000_000)
                await drainMainActor()
                expectEqual(llm.calls.count, 0, "final tier does not call LLM during recording")
                expectEqual(h.panel.lastOptimized, "")
                flag.released = true
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(llm.calls.count, 1, "final tier makes exactly one LLM call")
                expectEqual(llm.calls.first?.text, "第一句话。")
                expectEqual(h.pipeline.finalText, "润色：第一句话。")
                expectEqual(h.panel.lastReady?.polished, "润色：第一句话。")
                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["润色：第一句话。"])
            },

            TestCase("LlmTier.liveCallsDuringRecording") {
                let flag = StreamingPolishTests.Flag()
                flag.partial = "第一句话。"
                flag.finalText = "第一句话。"
                let asr = FakeAsr { _, _, _ in flag.released ? flag.finalText : flag.partial }
                let llm = FakeLlm { text, _, _, _ in "实时润色" }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: {
                        $0.general.partialIntervalMs = 15
                        $0.llm.mode = .live
                    }
                )
                h.pipeline.triggerPressed()
                await waitUntil { llm.calls.count >= 1 && h.panel.lastOptimized == "实时润色" }
                expectEqual(h.pipeline.state, .recording, "live tier calls LLM during recording")
                expectEqual(llm.calls.first?.text, "第一句话。")
                h.pipeline.cancel()
                await h.pipeline.waitForCurrentWork()
            },

            TestCase("PolishFlow.punctuationHelperBoundaries") {
                expectEqual(VoicePipeline.isPunctuationOnly("..."), true)
                expectEqual(VoicePipeline.isPunctuationOnly("。！？，"), true)
                expectEqual(VoicePipeline.isPunctuationOnly(""), false)
                expectEqual(VoicePipeline.isPunctuationOnly("   "), false, "whitespace-only is handled as empty before this helper")
                expectEqual(VoicePipeline.isPunctuationOnly("好。"), false)
            },
        ]
    }
}
