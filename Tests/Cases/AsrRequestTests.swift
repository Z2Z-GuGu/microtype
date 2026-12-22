import Foundation

final class FakeHttpTransport: HttpTransport, @unchecked Sendable {
    var handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private(set) var requests: [URLRequest] = []
    private(set) var bodies: [Data] = []

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    static func ok(_ json: String, status: Int = 200) -> FakeHttpTransport {
        FakeHttpTransport { request in
            let data = Data(json.utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            return (data, response)
        }
    }

    static func status(_ status: Int, body: String = "") -> FakeHttpTransport {
        FakeHttpTransport { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }

    static func failure(_ error: Error) -> FakeHttpTransport {
        FakeHttpTransport { _ in throw error }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let body = request.httpBody { bodies.append(body) }
        return try await handler(request)
    }
}

func bodyString(_ request: URLRequest) -> String {
    guard let body = request.httpBody else { return "" }
    return String(decoding: body, as: UTF8.self)
}

enum WavTests {
    static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 { value |= UInt32(data[offset + i]) << (8 * UInt32(i)) }
        return value
    }

    static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    static var all: [TestCase] {
        [
            TestCase("Wav.headerFieldsAreCorrect") {
                let pcm: [Int16] = [0x0102, -1, 32767, -32768]
                let data = WavBuilder.build(pcm: pcm)
                expectEqual(data.count, 44 + 8)
                expectEqual(String(decoding: data[0..<4], as: UTF8.self), "RIFF")
                expectEqual(readUInt32(data, 4), UInt32(36 + 8))
                expectEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
                expectEqual(String(decoding: data[12..<16], as: UTF8.self), "fmt ")
                expectEqual(readUInt32(data, 16), 16)
                expectEqual(readUInt16(data, 20), 1, "PCM format")
                expectEqual(readUInt16(data, 22), 1, "mono")
                expectEqual(readUInt32(data, 24), 16000)
                expectEqual(readUInt32(data, 28), 32000)
                expectEqual(readUInt16(data, 32), 2)
                expectEqual(readUInt16(data, 34), 16)
                expectEqual(String(decoding: data[36..<40], as: UTF8.self), "data")
                expectEqual(readUInt32(data, 40), 8)
                expectEqual(readUInt16(data, 44), 0x0102)
                expectEqual(readUInt16(data, 46), 0xFFFF)
                expectEqual(readUInt16(data, 48), 32767)
                expectEqual(readUInt16(data, 50), 0x8000)
            },
            TestCase("Wav.emptyPcmHas44ByteHeader") {
                let data = WavBuilder.build(pcm: [])
                expectEqual(data.count, 44)
                expectEqual(readUInt32(data, 4), 36)
                expectEqual(readUInt32(data, 40), 0)
            },
            TestCase("Wav.customSampleRate") {
                let data = WavBuilder.build(pcm: [1, 2], sampleRate: 44100)
                expectEqual(readUInt32(data, 24), 44100)
                expectEqual(readUInt32(data, 28), 88200)
                expectEqual(readUInt32(data, 40), 4)
            },
        ]
    }
}

enum AsrRequestTests {
    static let config = AsrConfig(
        baseUrl: "https://api.openai.com/v1",
        model: "whisper-1",
        apiKey: "sk-test-key",
        language: "zh",
        timeoutS: 45
    )

    @MainActor static func expectError(_ result: Result<URL, ConfigURLError>, contains: String? = nil) {
        switch result {
        case .success(let url): expect(false, "expected failure, got \(url)")
        case .failure(let error):
            if let contains { expect(error.message.contains(contains), "error '\(error.message)' should mention '\(contains)'") }
        }
    }

    static var all: [TestCase] {
        [
            TestCase("Endpoint.normalizesThreeBaseUrlShapes") {
                let suffix = "/audio/transcriptions"
                if case .success(let a) = EndpointNormalizer.endpoint(base: "https://api.openai.com/v1", suffix: suffix) {
                    expectEqual(a.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
                } else { expect(false, "v1 base failed") }
                if case .success(let b) = EndpointNormalizer.endpoint(base: "https://api.openai.com/v1/", suffix: suffix) {
                    expectEqual(b.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
                } else { expect(false, "trailing slash base failed") }
                if case .success(let c) = EndpointNormalizer.endpoint(base: "https://api.groq.com/openai/v1/audio/transcriptions", suffix: suffix) {
                    expectEqual(c.absoluteString, "https://api.groq.com/openai/v1/audio/transcriptions")
                } else { expect(false, "already-suffixed base failed") }
                if case .success(let d) = EndpointNormalizer.endpoint(base: "https://host", suffix: suffix) {
                    expectEqual(d.absoluteString, "https://host/audio/transcriptions")
                } else { expect(false, "host-only base failed") }
            },
            TestCase("Endpoint.llmSuffixSharesNormalizer") {
                let suffix = "/chat/completions"
                if case .success(let a) = EndpointNormalizer.endpoint(base: "https://api.deepseek.com/v1", suffix: suffix) {
                    expectEqual(a.absoluteString, "https://api.deepseek.com/v1/chat/completions")
                } else { expect(false, "llm base failed") }
                if case .success(let b) = EndpointNormalizer.endpoint(base: "http://localhost:11434/v1/chat/completions", suffix: suffix) {
                    expectEqual(b.absoluteString, "http://localhost:11434/v1/chat/completions")
                } else { expect(false, "local base failed") }
            },
            TestCase("Endpoint.rejectsCredentialsFragmentAndBadScheme") {
                let suffix = "/audio/transcriptions"
                expectError(EndpointNormalizer.endpoint(base: "https://user:pass@host/v1", suffix: suffix), contains: "账号密码")
                expectError(EndpointNormalizer.endpoint(base: "https://user@host/v1", suffix: suffix), contains: "账号密码")
                expectError(EndpointNormalizer.endpoint(base: "https://host/v1#frag", suffix: suffix), contains: "fragment")
                expectError(EndpointNormalizer.endpoint(base: "ftp://host/v1", suffix: suffix), contains: "http")
                expectError(EndpointNormalizer.endpoint(base: "   ", suffix: suffix))
                expectError(EndpointNormalizer.endpoint(base: "not a url", suffix: suffix))
                expectError(EndpointNormalizer.endpoint(base: "https:///v1", suffix: suffix), contains: "主机名")
            },
            TestCase("AsrRequest.multipartFieldsMatchContract") {
                let wav = WavBuilder.build(pcm: [1, 2, 3, 4])
                let request = try? OpenAiCompatAsr.makeRequest(wav: wav, config: config, language: nil, boundary: "BOUND")
                expectNotNil(request)
                guard let request, let url = request.url, let bodyData = request.httpBody else { return }
                expectEqual(request.httpMethod, "POST")
                expectEqual(url.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
                expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-key")
                expectEqual(request.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=BOUND")
                expectEqual(request.timeoutInterval, 45)
                let body = String(decoding: bodyData, as: UTF8.self)
                expect(body.contains("--BOUND\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n"))
                expect(body.contains("--BOUND\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nzh\r\n"))
                expect(body.contains("--BOUND\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n"))
                expect(body.contains("--BOUND\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n"))
                expect(body.hasSuffix("\r\n--BOUND--\r\n"))
                // Raw WAV bytes are embedded verbatim.
                let marker = Data("Content-Type: audio/wav\r\n\r\n".utf8)
                let range = bodyData.range(of: marker)
                expectNotNil(range)
                if let range {
                    let start = range.upperBound
                    let embedded = bodyData.subdata(in: start..<(start + wav.count))
                    expectEqual(embedded, wav)
                }
            },
            TestCase("AsrRequest.languageOverrideAndEmptyOmitted") {
                let wav = WavBuilder.build(pcm: [0])
                let en = try? OpenAiCompatAsr.makeRequest(wav: wav, config: config, language: "en", boundary: "B")
                expect(bodyString(en!).contains("name=\"language\"\r\n\r\nen\r\n"))
                let empty = try? OpenAiCompatAsr.makeRequest(wav: wav, config: config, language: "", boundary: "B")
                expect(!bodyString(empty!).contains("name=\"language\""), "empty language must be omitted")
            },
            TestCase("AsrRequest.unconfiguredKeyThrowsBeforeNetwork") {
                var placeholder = config
                placeholder.apiKey = "sk-..."
                let wav = WavBuilder.build(pcm: [0])
                do {
                    _ = try OpenAiCompatAsr.makeRequest(wav: wav, config: placeholder, language: "zh", boundary: "B")
                    expect(false, "placeholder key must be rejected")
                } catch let error as AsrError {
                    expectEqual(error, .notConfigured)
                } catch {
                    expect(false, "unexpected error \(error)")
                }
                var badURL = config
                badURL.baseUrl = "ftp://bad/v1"
                do {
                    _ = try OpenAiCompatAsr.makeRequest(wav: wav, config: badURL, language: "zh", boundary: "B")
                    expect(false, "bad url must be rejected")
                } catch let error as AsrError {
                    if case .invalidURL = error { } else { expect(false, "expected invalidURL, got \(error)") }
                } catch {
                    expect(false, "unexpected error \(error)")
                }
            },
            TestCase("AsrClient.parsesSuccessAndTrims") {
                let transport = FakeHttpTransport.ok("{\"text\":\"  你好，世界。\\n\"}")
                let client = OpenAiCompatAsr(transport: transport)
                let wav = WavBuilder.build(pcm: [1, 2])
                let text = try? await client.transcribe(wav: wav, config: config, language: "zh")
                expectEqual(text, "你好，世界。")
                expectEqual(transport.requests.count, 1)
                expectEqual(transport.requests.first?.url?.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
            },
            TestCase("AsrClient.mapsHttpErrors") {
                let wav = WavBuilder.build(pcm: [1])
                let unauthorized = OpenAiCompatAsr(transport: FakeHttpTransport.status(401, body: "{\"error\":\"bad key\"}"))
                do {
                    _ = try await unauthorized.transcribe(wav: wav, config: config, language: nil)
                    expect(false, "expected 401 error")
                } catch let error as AsrError { expectEqual(error, .unauthorized(401)) } catch { expect(false, "unexpected \(error)") }

                let forbidden = OpenAiCompatAsr(transport: FakeHttpTransport.status(403))
                do {
                    _ = try await forbidden.transcribe(wav: wav, config: config, language: nil)
                    expect(false, "expected 403 error")
                } catch let error as AsrError { expectEqual(error, .unauthorized(403)) } catch { expect(false, "unexpected \(error)") }

                let serverError = OpenAiCompatAsr(transport: FakeHttpTransport.status(500, body: "oops"))
                do {
                    _ = try await serverError.transcribe(wav: wav, config: config, language: nil)
                    expect(false, "expected 500 error")
                } catch let error as AsrError { expectEqual(error, .http(500)) } catch { expect(false, "unexpected \(error)") }
            },
            TestCase("AsrClient.mapsNetworkTimeoutAndCancellation") {
                let wav = WavBuilder.build(pcm: [1])
                let timeout = OpenAiCompatAsr(transport: FakeHttpTransport.failure(URLError(.timedOut)))
                do {
                    _ = try await timeout.transcribe(wav: wav, config: config, language: nil)
                    expect(false)
                } catch let error as AsrError { expectEqual(error, .timeout) } catch { expect(false, "unexpected \(error)") }

                let offline = OpenAiCompatAsr(transport: FakeHttpTransport.failure(URLError(.notConnectedToInternet)))
                do {
                    _ = try await offline.transcribe(wav: wav, config: config, language: nil)
                    expect(false)
                } catch let error as AsrError {
                    if case .network = error {} else { expect(false, "expected network, got \(error)") }
                } catch { expect(false, "unexpected \(error)") }

                let cancelled = OpenAiCompatAsr(transport: FakeHttpTransport.failure(CancellationError()))
                do {
                    _ = try await cancelled.transcribe(wav: wav, config: config, language: nil)
                    expect(false)
                } catch let error as AsrError { expectEqual(error, .cancelled) } catch { expect(false, "unexpected \(error)") }
            },
            TestCase("AsrClient.emptyResultAndInvalidResponseAndTooLarge") {
                let wav = WavBuilder.build(pcm: [1])
                let empty = OpenAiCompatAsr(transport: FakeHttpTransport.ok("{\"text\":\"   \"}"))
                do {
                    _ = try await empty.transcribe(wav: wav, config: config, language: nil)
                    expect(false)
                } catch let error as AsrError { expectEqual(error, .emptyResult) } catch { expect(false, "unexpected \(error)") }

                let missing = OpenAiCompatAsr(transport: FakeHttpTransport.ok("{\"result\":\"hi\"}"))
                do {
                    _ = try await missing.transcribe(wav: wav, config: config, language: nil)
                    expect(false)
                } catch let error as AsrError { expectEqual(error, .invalidResponse) } catch { expect(false, "unexpected \(error)") }

                let big = String(repeating: "a", count: OpenAiCompatAsr.maxResponseBytes + 10)
                let tooLarge = OpenAiCompatAsr(transport: FakeHttpTransport { request in
                    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(big.utf8), response)
                })
                do {
                    _ = try await tooLarge.transcribe(wav: wav, config: config, language: nil)
                    expect(false)
                } catch let error as AsrError { expectEqual(error, .tooLarge) } catch { expect(false, "unexpected \(error)") }
            },
            TestCase("AsrError.retryableOnlyTimeoutAndNetwork") {
                expect(AsrError.timeout.isRetryable)
                expect(AsrError.network("x").isRetryable)
                expect(!AsrError.unauthorized(401).isRetryable)
                expect(!AsrError.http(500).isRetryable)
                expect(!AsrError.emptyResult.isRetryable)
                expect(!AsrError.tooLarge.isRetryable)
                expect(!AsrError.cancelled.isRetryable)
            },
        ]
    }
}
