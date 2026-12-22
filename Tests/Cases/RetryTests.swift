import Foundation

/// T4.4: panel error hints, manual `R` retry (one extra attempt reusing in-memory audio).
enum RetryTests {
    static var all: [TestCase] {
        [
            TestCase("Retry.timeoutOffersRetryAfterAutomaticRetryExhausted") {
                let transport = FakeHttpTransport.failure(URLError(.timedOut))
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 2, "initial attempt + one automatic retry")
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.panel.lastError?.message, "ASR 请求超时")
                expectEqual(h.panel.lastError?.canRetry, true)
                expectEqual(h.pipeline.canRetryFromFailed, true)
            },

            TestCase("Retry.manualRetryReusesSameAudioAndOnlySucceedsOnce") {
                let transport = FakeHttpTransport.failure(URLError(.notConnectedToInternet))
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 2)
                expectEqual(h.panel.lastError?.message, "ASR 网络错误")
                expectEqual(h.panel.lastError?.canRetry, true)
                let firstBodies = transport.bodies

                h.pipeline.retry()
                expectEqual(h.pipeline.state, .transcribing)
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 3)
                expectEqual(transport.bodies.count, 3)
                let wav = WavBuilder.build(pcm: h.audio.pcm)
                expectEqual(transport.bodies[2].count, firstBodies[0].count, "same WAV payload size")
                expectNotNil(transport.bodies[2].range(of: wav), "retry reuses the exact in-memory WAV bytes")
                expectNotNil(firstBodies[1].range(of: wav))
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.panel.lastError?.message, "ASR 网络错误", "message stays the same after retry fails")
                expectEqual(h.panel.lastError?.canRetry, false)
                expectEqual(h.pipeline.canRetryFromFailed, false)

                let eventCount = h.panel.events.count
                h.pipeline.retry()
                await drainMainActor()
                expectEqual(h.pipeline.state, .failed)
                expectEqual(transport.requests.count, 3, "no second manual retry")
                expectEqual(h.panel.events.count, eventCount)
            },

            TestCase("Retry.manualRetryCanSucceedAfterAutoRetriesFail") {
                let counter = LockedCounter()
                let transport = FakeHttpTransport { request in
                    if counter.next() < 2 {
                        throw URLError(.timedOut)
                    }
                    let response = HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!
                    return (Data("{\"text\":\"重试成功\"}".utf8), response)
                }
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 2)
                expectEqual(h.pipeline.state, .failed)
                expectEqual(h.panel.lastError?.canRetry, true)

                h.pipeline.retry()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 3)
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "重试成功")
                expectEqual(h.panel.lastReady?.polished, "重试成功")
                expectNil(h.pipeline.lastFailureMessage)
                expectEqual(h.pipeline.canRetryFromFailed, false)
            },

            TestCase("Retry.nonRetryableErrorsNeverOfferManualRetry") {
                let cases: [(FakeHttpTransport, String)] = [
                    (.status(401), "ASR 鉴权失败：按 v 打开设置"),
                    (.status(403), "ASR 鉴权失败：按 v 打开设置"),
                    (.status(500), "ASR 请求失败（HTTP 500）"),
                    (.json("   "), "没有识别到语音"),
                    (.ok("not json"), "ASR 响应格式错误"),
                ]
                for (transport, expected) in cases {
                    let h = PipelineHarness(transport: transport)
                    h.recordAndRelease()
                    await h.pipeline.waitForCurrentWork()
                    expectEqual(transport.requests.count, 1, "non-retryable error must not auto-retry")
                    expectEqual(h.pipeline.state, .failed)
                    expectEqual(h.panel.lastError?.message, expected)
                    expectEqual(h.panel.lastError?.canRetry, false)
                    expectEqual(h.pipeline.canRetryFromFailed, false)
                    h.pipeline.retry()
                    await drainMainActor()
                    expectEqual(transport.requests.count, 1, "R does nothing for non-retryable errors")
                    expectEqual(h.pipeline.state, .failed)
                }
            },

            TestCase("Retry.escapeFromFailedReturnsIdleWithoutNewRequest") {
                let transport = FakeHttpTransport.failure(URLError(.timedOut))
                let h = PipelineHarness(transport: transport)
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(transport.requests.count, 2)
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.panel.last, .hide)
                expectNil(h.pipeline.lastFailureMessage)
                expectEqual(h.pipeline.canRetryFromFailed, false)
                await drainMainActor()
                expectEqual(transport.requests.count, 2)
                expectEqual(h.client.inserted, [])
            },
        ]
    }
}
