import Foundation

/// T5.1: SSE client — request shape, chunk splitting, multi-line data, blank lines,
/// interruption, 8 MB cap, timeouts, first-packet retry and status mapping.
enum SseTests {
    static func llmConfig(
        firstTokenTimeoutS: Double = 8,
        totalTimeoutS: Double = 30,
        temperature: Double? = 0.3
    ) -> LlmConfig {
        var config = LlmConfig()
        config.enabled = true
        config.baseUrl = "https://llm.example.test/v1"
        config.model = "llm-test"
        config.apiKey = "sk-test"
        config.temperature = temperature
        config.maxTokens = 256
        config.firstTokenTimeoutS = firstTokenTimeoutS
        config.totalTimeoutS = totalTimeoutS
        return config
    }

    static var all: [TestCase] {
        [
            TestCase("SseTests.requestShapeAndTemperatureOmittedWhenNil") {
                var config = llmConfig(temperature: nil)
                let request = try OpenAiCompatLlm.makeRequest(text: "转写原文", config: config, dictionary: ["Microtype"])
                expectEqual(request.url?.absoluteString, "https://llm.example.test/v1/chat/completions")
                expectEqual(request.httpMethod, "POST")
                expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
                expectEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                expectEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                expectEqual(body?["model"] as? String, "llm-test")
                expectEqual(body?["stream"] as? Bool, true)
                expectEqual(body?["max_tokens"] as? Int, 256)
                expectNil(body?["temperature"], "nil temperature must be omitted from the payload")
                let messages = body?["messages"] as? [[String: String]]
                expectEqual(messages?.count, 2)
                expectEqual(messages?[0]["role"], "system")
                expectEqual(messages?[1]["role"], "user")
                expectEqual(messages?[1]["content"], "转写原文")
                expect(messages?[0]["content"]?.contains("[SAFETY_AND_FIDELITY]") == true)
                expect(messages?[0]["content"]?.contains("- Microtype") == true, "dictionary injected")

                config.temperature = 0.2
                let warmed = try OpenAiCompatLlm.makeRequest(text: "x", config: config, dictionary: [])
                let warmBody = try JSONSerialization.jsonObject(with: warmed.httpBody ?? Data()) as? [String: Any]
                expectEqual((warmBody?["temperature"] as? NSNumber)?.doubleValue, 0.2)

                var placeholder = config
                placeholder.apiKey = "sk-..."
                do {
                    _ = try OpenAiCompatLlm.makeRequest(text: "x", config: placeholder, dictionary: [])
                    expect(false, "placeholder key must throw notConfigured")
                } catch let error as LlmError {
                    expectEqual(error, .notConfigured)
                }
                var badURL = config
                badURL.baseUrl = "https://user:pass@host/v1"
                do {
                    _ = try OpenAiCompatLlm.makeRequest(text: "x", config: badURL, dictionary: [])
                    expect(false, "credentials URL must be rejected")
                } catch let error as LlmError {
                    guard case .invalidURL = error else {
                        expect(false, "expected invalidURL, got \(error)")
                        return
                    }
                }
            },

            TestCase("SseTests.splitChunksAcrossUTF8BoundariesAndLines") {
                let events = "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\n"
                    + "data: {\"choices\":[{\"delta\":{\"content\":\"，世界\"}}]}\n\n"
                    + "data: [DONE]\n\n"
                    + "data: {\"choices\":[{\"delta\":{\"content\":\"忽略\"}}]}\n\n"
                let data = Data(events.utf8)
                var accumulator = SseAccumulator()
                var deltas: [String] = []
                for byte in data {
                    deltas += try accumulator.feed(Data([byte]))
                }
                expectEqual(deltas, ["你好", "，世界"])
                expect(accumulator.isDone)
                expectEqual(try accumulator.finish(), [])
                let trailing = try accumulator.feed(Data("data: {\"choices\":[{\"delta\":{\"content\":\"x\"}}]}\n\n".utf8))
                expect(trailing.isEmpty)
            },

            TestCase("SseTests.multilineDataCommentsAndCRLF") {
                let stream = ": keep-alive\r\n\r\n"
                    + "event: message\r\nid: 42\r\n"
                    + "data: {\"choices\":[{\"delta\":\r\n"
                    + "data: {\"content\":\"多行\"}}]}\r\n\r\n"
                    + "\r\ndata: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\r\n\r\n"
                    + "data: {\"choices\":[{\"delta\":{\"content\":\"第二\"}}]}\r\n\r\n"
                var accumulator = SseAccumulator()
                let deltas = try accumulator.feed(Data(stream.utf8))
                expectEqual(deltas, ["多行", "第二"])
                expect(!accumulator.isDone)
            },

            TestCase("SseTests.blankLinesRoleOnlyEmptyContentAndDone") {
                let stream = "\n\n   \n: comment\n\n"
                    + "data: \n\n"
                    + "data: {\"choices\":[{\"delta\":{\"content\":\"\"}}]}\n\n"
                    + "data: {\"choices\":[{\"delta\":{}}]}\n\n"
                    + "data: {\"choices\":[]}\n\n"
                    + "data: not-json\n\n"
                    + "data: [DONE]\n\n"
                var accumulator = SseAccumulator()
                var deltas = try accumulator.feed(Data(stream.utf8))
                deltas += try accumulator.finish()
                expectEqual(deltas, [])
                expect(accumulator.isDone)
            },

            TestCase("SseTests.interruptedEOFReturnsAccumulatedText") {
                let stream = "data: {\"choices\":[{\"delta\":{\"content\":\"前半\"}}]}\n\n"
                    + "data: {\"choices\":[{\"delta\":{\"content\":\"结尾\"}}]}" // no newline, no [DONE]
                var accumulator = SseAccumulator()
                var deltas = try accumulator.feed(Data(stream.utf8))
                deltas += try accumulator.finish()
                expectEqual(deltas, ["前半", "结尾"])
                expect(!accumulator.isDone)
            },

            TestCase("SseTests.streamErrorMidwayThrowsNetworkWithoutRetry") {
                let transport = FakeStreamTransport(responses: [
                    .init(status: 200, steps: [
                        .text(FakeStreamTransport.Response.sseEvent("半截")),
                        .error(URLError(.networkConnectionLost)),
                    ]),
                ])
                let llm = OpenAiCompatLlm(transport: transport)
                var received: [String] = []
                do {
                    _ = try await llm.polish(
                        text: "x",
                        config: llmConfig(),
                        dictionary: [],
                        onDelta: { delta in received.append(delta) }
                    )
                    expect(false, "mid-stream error must throw")
                } catch let error as LlmError {
                    guard case .network = error else {
                        expect(false, "expected network error, got \(error)")
                        return
                    }
                }
                expectEqual(received, ["半截"])
                expectEqual(transport.requestCount, 1, "streams that already produced deltas are not retried")
            },

            TestCase("SseTests.cleanEOFWithoutDoneReturnsAccumulated") {
                let transport = FakeStreamTransport(responses: [
                    .text("data: {\"choices\":[{\"delta\":{\"content\":\"完整\"}}]}\n\n"),
                ])
                let llm = OpenAiCompatLlm(transport: transport)
                let text = try await llm.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { _ in })
                expectEqual(text, "完整")
                expectEqual(transport.requestCount, 1)
            },

            TestCase("SseTests.emptyStreamReturnsEmptyString") {
                let transport = FakeStreamTransport(responses: [.text("data: [DONE]\n\n")])
                let llm = OpenAiCompatLlm(transport: transport)
                let text = try await llm.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { _ in })
                expectEqual(text, "")
            },

            TestCase("SseTests.outputCapTruncatesAtUTF8Boundary") {
                let transport = FakeStreamTransport(responses: [.deltas(["123456", "789012345"])])
                let llm = OpenAiCompatLlm(transport: transport, maxOutputBytes: 10)
                var deltas: [String] = []
                let text = try await llm.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { deltas.append($0) })
                expectEqual(text, "1234567890")
                expectEqual(deltas.joined(), "1234567890")
                expect(text.utf8.count <= 10)

                let multibyte = FakeStreamTransport(responses: [.deltas(["你a", "好", "!"])])
                let capped = OpenAiCompatLlm(transport: multibyte, maxOutputBytes: 4)
                var pieces: [String] = []
                let short = try await capped.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { pieces.append($0) })
                expectEqual(short, "你a", "multibyte character that does not fit is dropped whole")
                expectEqual(pieces, ["你a"])
                expect(short.utf8.count <= 4)
            },

            TestCase("SseTests.httpErrorsMapAndAreNotRetried") {
                for (status, expected): (Int, LlmError) in [(401, .unauthorized(401)), (403, .unauthorized(403)), (500, .http(500)), (429, .http(429))] {
                    let transport = FakeStreamTransport(responses: [.status(status)])
                    let llm = OpenAiCompatLlm(transport: transport)
                    do {
                        _ = try await llm.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { _ in })
                        expect(false, "status \(status) should throw")
                    } catch let error as LlmError {
                        expectEqual(error, expected)
                    }
                    expectEqual(transport.requestCount, 1, "HTTP status errors are not retried")
                }
            },

            TestCase("SseTests.connectionFailureRetriesOnceBeforeHeaders") {
                let transport = FakeStreamTransport(responses: [
                    .failure(URLError(.cannotConnectToHost)),
                    .deltas(["恢复"]),
                ])
                let llm = OpenAiCompatLlm(transport: transport)
                var deltas: [String] = []
                let text = try await llm.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { deltas.append($0) })
                expectEqual(text, "恢复")
                expectEqual(deltas, ["恢复"])
                expectEqual(transport.requestCount, 2)
            },

            TestCase("SseTests.connectionFailureTwiceThrowsNetworkAfterSingleRetry") {
                let transport = FakeStreamTransport(responses: [
                    .failure(URLError(.cannotConnectToHost)),
                    .failure(URLError(.cannotConnectToHost)),
                    .deltas(["不应到达"]),
                ])
                let llm = OpenAiCompatLlm(transport: transport)
                do {
                    _ = try await llm.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { _ in })
                    expect(false, "second failure should throw")
                } catch let error as LlmError {
                    guard case .network = error else {
                        expect(false, "expected network, got \(error)")
                        return
                    }
                }
                expectEqual(transport.requestCount, 2, "only one automatic retry")
            },

            TestCase("SseTests.firstTokenTimeoutRetriesOnceBeforeAnyDelta") {
                let clock = TestClock(0)
                let transport = FakeStreamTransport(responses: [
                    .hang(ms: 5_000),
                    .deltas(["好"]),
                ])
                let llm = OpenAiCompatLlm(transport: transport, clock: { clock.now })
                let config = llmConfig(firstTokenTimeoutS: 1, totalTimeoutS: 10)
                let task = Task { @MainActor in
                    try await llm.polish(text: "x", config: config, dictionary: [], onDelta: { _ in })
                }
                await waitUntil { transport.requestCount == 1 }
                clock.advance(1.5)
                let text = try await task.value
                expectEqual(text, "好")
                expectEqual(transport.requestCount, 2, "first-packet timeout is retried once")
            },

            TestCase("SseTests.firstTokenTimeoutTwiceThrowsWithoutMoreRetries") {
                let clock = TestClock(0)
                let transport = FakeStreamTransport(responses: [
                    .hang(ms: 5_000),
                    .hang(ms: 5_000),
                    .deltas(["不应到达"]),
                ])
                let llm = OpenAiCompatLlm(transport: transport, clock: { clock.now })
                let config = llmConfig(firstTokenTimeoutS: 1, totalTimeoutS: 10)
                let task = Task { @MainActor in
                    try await llm.polish(text: "x", config: config, dictionary: [], onDelta: { _ in })
                }
                await waitUntil { transport.requestCount == 1 }
                clock.advance(1.5)
                await waitUntil { transport.requestCount == 2 }
                clock.advance(1.5)
                do {
                    _ = try await task.value
                    expect(false, "should throw firstTokenTimeout")
                } catch let error as LlmError {
                    expectEqual(error, .firstTokenTimeout)
                }
                expectEqual(transport.requestCount, 2)
            },

            TestCase("SseTests.totalTimeoutAfterFirstDeltaThrowsAndDoesNotRetry") {
                let clock = TestClock(0)
                let transport = FakeStreamTransport(responses: [
                    .hang(after: FakeStreamTransport.Response.sseEvent("部分"), ms: 5_000),
                ])
                let llm = OpenAiCompatLlm(transport: transport, clock: { clock.now })
                let config = llmConfig(firstTokenTimeoutS: 10, totalTimeoutS: 1)
                var received: [String] = []
                let task = Task { @MainActor in
                    try await llm.polish(text: "x", config: config, dictionary: [], onDelta: { delta in
                        received.append(delta)
                    })
                }
                await waitUntil { received == ["部分"] }
                clock.advance(1.5)
                do {
                    _ = try await task.value
                    expect(false, "should throw timeout")
                } catch let error as LlmError {
                    expectEqual(error, .timeout)
                }
                expectEqual(transport.requestCount, 1, "no retry after output started")
            },

            TestCase("SseTests.callerCancellationStopsStream") {
                let transport = FakeStreamTransport(responses: [.hang(ms: 5_000)])
                let llm = OpenAiCompatLlm(transport: transport)
                let task = Task { @MainActor in
                    try await llm.polish(text: "x", config: llmConfig(), dictionary: [], onDelta: { _ in })
                }
                await waitUntil { transport.requestCount == 1 }
                task.cancel()
                do {
                    _ = try await task.value
                    expect(false, "cancelled polish must throw")
                } catch let error as LlmError {
                    expectEqual(error, .cancelled)
                }
                expectEqual(transport.requestCount, 1, "cancellation is not retried")
            },
        ]
    }
}
