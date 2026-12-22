import Foundation

/// T4.2: release → final ASR → panel → Space / Enter / Esc, using the real OpenAiCompatAsr
/// client on top of a scripted HTTP transport.
enum FinalFlowTests {
    static var all: [TestCase] {
        [
            TestCase("FinalFlow.successShowsReadyThenSpaceCommitsPolished") {
                let transport = FakeHttpTransport.json("你好世界")
                let h = PipelineHarness(transport: transport, config: { $0.llm.enabled = false })
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                expectEqual(h.audio.startCount, 1)
                expectEqual(h.ducker.starts.count, 1)
                expectClose(h.ducker.starts.first?.ratio ?? 0, 0.2, tolerance: 0.0001)
                expectClose(h.ducker.starts.first?.rampMs ?? 0, 500, tolerance: 0.001)
                expectEqual(h.panel.last, .recording)

                h.pipeline.triggerReleased()
                expectEqual(h.pipeline.state, .transcribing)
                expectEqual(h.audio.stopCount, 1)
                expect(h.ducker.stopCount >= 1, "duck must stop when recording ends")
                expect(!h.ducker.active)
                expectEqual(h.panel.last, .transcribing(asr: ""))

                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "你好世界")
                expectEqual(h.pipeline.finalText, "你好世界")
                expectNotNil(h.pipeline.asrMs)
                expectEqual(h.panel.lastReady?.asr, "你好世界")
                expectEqual(h.panel.lastReady?.polished, "你好世界")
                expectEqual(h.panel.lastReady?.polishFailed, false)
                expectEqual(transport.requests.count, 1)
                let body = bodyString(transport.requests[0])
                expect(body.contains("name=\"model\"\r\n\r\nwhisper-test"), "model field present")
                expect(body.contains("name=\"language\"\r\n\r\nzh"), "language field present")
                expect(body.contains("name=\"file\"; filename=\"audio.wav\""), "wav file part present")
                expect(body.contains("RIFF"), "wav header present in multipart body")

                h.pipeline.commitPolished()
                expectEqual(h.pipeline.state, .idle)
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["你好世界"])
                expectEqual(h.client.ranges.first?.location, NSNotFound)
                expectEqual(h.panel.last, .hide)
                expectEqual(h.pipeline.finalText, "")
            },

            TestCase("FinalFlow.enterCommitsRawAsrNotPolishedReplacement") {
                let replacer = ScriptedReplacer()
                replacer.asr = { $0.replacingOccurrences(of: "小猫", with: "小毛") }
                replacer.llm = { $0 + "（润色）" }
                let h = PipelineHarness(
                    transport: .json("小猫"),
                    replacer: replacer,
                    config: { $0.llm.enabled = false }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                // ASR-stage rule ran on the transcript, LLM-stage rule ran on the fallback display text.
                expectEqual(h.pipeline.rawAsr, "小毛")
                expectEqual(h.pipeline.finalText, "小毛（润色）")
                expectEqual(h.panel.lastReady?.asr, "小毛")
                expectEqual(h.panel.lastReady?.polished, "小毛（润色）")

                h.pipeline.commitRaw()
                expectEqual(h.pipeline.state, .idle)
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["小毛"])
            },

            TestCase("FinalFlow.unauthorizedShowsAuthErrorAndDoesNotRetry") {
                let transport = FakeHttpTransport.status(401, body: "{\"error\":\"bad key\"}")
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 1, "401 must not be auto-retried")
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.pipeline.lastFailureMessage, "ASR 鉴权失败：按 v 打开设置")
                expectEqual(h.panel.lastError?.message, "ASR 鉴权失败：按 v 打开设置")
                expectEqual(h.panel.lastError?.canRetry, false)
                expectEqual(h.pipeline.canRetryFromFailed, false)

                // R does nothing without a retryable failure; Esc returns to idle.
                let before = h.panel.events.count
                h.pipeline.retry()
                expectEqual(h.pipeline.state, .failed)
                expectEqual(transport.requests.count, 1)
                expectEqual(h.panel.events.count, before)
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.panel.last, .hide)
                expectEqual(h.client.inserted, [])
            },

            TestCase("FinalFlow.http500ShowsStatusMessage") {
                let transport = FakeHttpTransport.status(500, body: "oops")
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 1)
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.pipeline.lastFailureMessage, "ASR 请求失败（HTTP 500）")
                expectEqual(h.panel.lastError?.canRetry, false, "only timeout/network are retryable")
                expectEqual(h.pipeline.canRetryFromFailed, false)
            },

            TestCase("FinalFlow.timeoutAutoRetriesOnceThenSucceeds") {
                let counter = LockedCounter()
                let transport = FakeHttpTransport { request in
                    if counter.next() == 0 {
                        throw URLError(.timedOut)
                    }
                    let response = HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!
                    return (Data("{\"text\":\"恢复了\"}".utf8), response)
                }
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 2)
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "恢复了")
                expectEqual(h.panel.lastReady?.polished, "恢复了")
            },

            TestCase("FinalFlow.timeoutManualRetryOnlyOnceAndMessageStable") {
                let transport = FakeHttpTransport.failure(URLError(.timedOut))
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 2, "one initial + one automatic retry")
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.pipeline.lastFailureMessage, "ASR 请求超时")
                expectEqual(h.panel.lastError?.message, "ASR 请求超时")
                expectEqual(h.panel.lastError?.canRetry, true)
                expectEqual(h.pipeline.canRetryFromFailed, true)

                h.pipeline.retry()
                expectEqual(h.pipeline.state, .transcribing)
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 3, "manual retry reuses in-memory audio once")
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.pipeline.lastFailureMessage, "ASR 请求超时")
                expectEqual(h.panel.lastError?.message, "ASR 请求超时")
                expectEqual(h.panel.lastError?.canRetry, false)
                expectEqual(h.pipeline.canRetryFromFailed, false)

                let eventsBefore = h.panel.events.count
                h.pipeline.retry()
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.panel.events.count, eventsBefore, "second manual retry is a no-op")
                expectEqual(transport.requests.count, 3)
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.client.inserted, [])
            },

            TestCase("FinalFlow.emptyResultShowsNoSpeechAndNeverCommits") {
                let transport = FakeHttpTransport.json("   \n ")
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 1, "empty result is not retried")
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.pipeline.lastFailureMessage, "没有识别到语音")
                expectEqual(h.panel.lastError?.message, "没有识别到语音")
                expectEqual(h.panel.lastError?.canRetry, false)
                expectEqual(h.pipeline.canRetryFromFailed, false)

                h.pipeline.commitPolished()
                h.pipeline.commitRaw()
                h.pipeline.commitEarlyRaw()
                await drainMainActor()
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.client.inserted, [], "empty result must not insert anything")
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.client.inserted, [])
            },

            TestCase("FinalFlow.escapeDuringTranscribingCancelsRequestAndRestoresVolume") {
                let transport = FakeHttpTransport { _ in
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    throw URLError(.timedOut)
                }
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await waitUntil { h.pipeline.state == .transcribing && transport.requests.count == 1 }
                expectEqual(h.pipeline.state, .transcribing)
                expect(!h.ducker.active, "volume restored as soon as recording stops")

                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.panel.last, .hide)
                await drainMainActor(rounds: 40)
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.client.inserted, [])
                expectEqual(h.panel.errorEvents.count, 0)
            },

            TestCase("FinalFlow.escapeDuringRecordingCancelsAudio") {
                let h = PipelineHarness(transport: .json("不会用到"))
                h.pipeline.triggerPressed()
                expect(h.audio.running)
                expect(h.ducker.active)
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.audio.cancelCount, 1)
                expectEqual(h.audio.stopCount, 0)
                expect(!h.ducker.active)
                expect(h.ducker.stopCount >= 1)
                expectEqual(h.panel.last, .hide)
                await drainMainActor()
                expectEqual(h.client.inserted, [])
            },

            TestCase("FinalFlow.deactivateDropsReadyResultAndHidesPanel") {
                let h = PipelineHarness(transport: .json("待提交文本"), config: { $0.llm.enabled = false })
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.finalText, "待提交文本")

                h.pipeline.deactivate()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.pipeline.finalText, "")
                expectEqual(h.panel.last, .hide)
                expect(!h.ducker.active)
                h.pipeline.commitPolished()
                await drainMainActor()
                expectEqual(h.client.inserted, [])
            },

            TestCase("FinalFlow.secureInputBlocksRecordingWithoutTouchingAudio") {
                let transport = FakeHttpTransport.json("不会用到")
                let h = PipelineHarness(transport: transport, secureInput: true)
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.audio.startCount, 0)
                expectEqual(h.ducker.starts.count, 0)
                expectEqual(h.panel.lastError?.message, "当前为安全输入，已禁用")
                expectEqual(h.panel.lastError?.canRetry, false)
                expectEqual(transport.requests.count, 0)
            },

            TestCase("FinalFlow.audioStartFailureShowsPermissionErrorAndStaysIdle") {
                let transport = FakeHttpTransport.json("不会用到")
                let h = PipelineHarness(transport: transport)
                h.audio.startError = .permissionDenied
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.ducker.starts.count, 0)
                expectEqual(h.ducker.stopCount, 0, "no duck session was started")
                expectEqual(h.panel.lastError?.message, "没有麦克风权限，按 v 打开设置授权")
                expectEqual(h.panel.lastError?.canRetry, false)
                expectEqual(transport.requests.count, 0)
            },

            TestCase("FinalFlow.silenceGateStopsRecordingAutomatically") {
                let h = PipelineHarness(transport: .json("静音结束"), config: { $0.llm.enabled = false })
                h.pipeline.triggerPressed()
                // Voice above threshold marks "has spoken".
                h.clock.advance(0.3)
                h.audio.emitLevel(db: -20)
                expectEqual(h.pipeline.state, .recording)
                // Silence shorter than silence_ms keeps recording.
                h.clock.advance(0.6)
                h.audio.emitLevel(db: -60)
                expectEqual(h.pipeline.state, .recording)
                // Silence reaches 1200 ms: recording ends on its own.
                h.clock.advance(0.7)
                h.audio.emitLevel(db: -60)
                expectEqual(h.pipeline.state, .transcribing)
                expectEqual(h.audio.stopCount, 1)
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "静音结束")
            },

            TestCase("FinalFlow.neverSpokeDoesNotAutoFinish") {
                let h = PipelineHarness(transport: .json("不会用到"))
                h.pipeline.triggerPressed()
                h.clock.advance(5)
                h.audio.emitLevel(db: -70)
                h.audio.emitLevel(db: -70)
                expectEqual(h.pipeline.state, .recording, "silence gate requires prior speech")
                h.pipeline.triggerReleased()
                expectEqual(h.pipeline.state, .transcribing)
                await h.pipeline.waitForCurrentWork()
                h.pipeline.cancel()
            },

            TestCase("FinalFlow.bufferLimitReachedEndsRecording") {
                let h = PipelineHarness(transport: .json("上限"), config: { $0.llm.enabled = false })
                h.pipeline.triggerPressed()
                h.audio.emitLimit()
                expectEqual(h.pipeline.state, .transcribing)
                expectEqual(h.audio.stopCount, 1)
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.rawAsr, "上限")
            },

            TestCase("FinalFlow.spaceDuringPolishingCommitsRawEarlyAndCancelsLlm") {
                let llm = FakeLlm { _, _, _, onDelta in
                    onDelta("润色中")
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    return "润色中完整结果"
                }
                let h = PipelineHarness(transport: .json("早提交原文"), llm: llm)
                h.recordAndRelease()
                await waitUntil {
                    h.pipeline.state == .polishing
                        && h.panel.lastReady?.polished == "润色中"
                }
                expectEqual(h.pipeline.state, .polishing)
                expectEqual(h.pipeline.rawAsr, "早提交原文")

                h.pipeline.commitEarlyRaw()
                expectEqual(h.pipeline.state, .idle)
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["早提交原文"])
                expectEqual(h.panel.last, .hide)
                let readyCount = h.panel.readyEvents.count
                await drainMainActor(rounds: 40)
                expectEqual(h.panel.readyEvents.count, readyCount, "cancelled LLM must not update panel")
                expectEqual(h.pipeline.finalText, "")
                expectEqual(h.client.inserted, ["早提交原文"])
            },

            TestCase("FinalFlow.escapeDuringPolishingCancelsLlmAndDiscards") {
                let llm = FakeLlm { _, _, _, onDelta in
                    onDelta("流式")
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    return "流式完成"
                }
                let h = PipelineHarness(transport: .json("丢弃我"), llm: llm)
                h.recordAndRelease()
                await waitUntil {
                    h.pipeline.state == .polishing && h.panel.lastReady?.polished == "流式"
                }
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.panel.last, .hide)
                let readyCount = h.panel.readyEvents.count
                await drainMainActor(rounds: 40)
                expectEqual(h.client.inserted, [])
                expectEqual(h.panel.readyEvents.count, readyCount, "no panel update after cancel")
            },

            TestCase("FinalFlow.readyStateAllowsImmediateNewRecording") {
                let h = PipelineHarness(
                    transport: .json("第一段"),
                    config: { $0.llm.enabled = false }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)

                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                expectEqual(h.audio.startCount, 2)
                expectEqual(h.pipeline.rawAsr, "")
                expectEqual(h.pipeline.finalText, "")
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.client.inserted, [])
            },
        ]
    }
}
