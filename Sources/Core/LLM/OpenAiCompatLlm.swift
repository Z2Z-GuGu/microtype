import Foundation

/// Error thrown across the attempt boundary; remembers whether any delta had been delivered
/// (a stream that already started must never be retried).
struct LlmAttemptFailure: Error {
    let error: LlmError
    let receivedDelta: Bool

    init(_ error: LlmError, receivedDelta: Bool) {
        self.error = error
        self.receivedDelta = receivedDelta
    }
}

/// OpenAI-compatible chat completion client: `POST {base_url}/chat/completions`, `stream: true`,
/// line-by-line SSE parsing, first-token / total timeouts, 8 MB output cap and single retry for
/// connection / first-packet failures.
@MainActor
final class OpenAiCompatLlm: LlmPolishing {
    static let maxResponseBytes = 8 * 1024 * 1024
    static let endpointSuffix = "/chat/completions"

    private let transport: HttpStreaming
    private let maxOutputBytes: Int
    private let clock: () -> Double

    init(
        transport: HttpStreaming = URLSessionStreamTransport(),
        maxOutputBytes: Int = OpenAiCompatLlm.maxResponseBytes,
        clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.transport = transport
        self.maxOutputBytes = max(1, maxOutputBytes)
        self.clock = clock
    }

    static func makeRequest(text: String, config: LlmConfig, dictionary: [String]) throws -> URLRequest {
        let endpoint: URL
        switch EndpointNormalizer.endpoint(base: config.baseUrl, suffix: endpointSuffix) {
        case .success(let url): endpoint = url
        case .failure(let error): throw LlmError.invalidURL(error.message)
        }
        let key = config.resolvedAPIKey()
        guard AsrConfig.usableKey(key), !config.model.isEmpty else {
            throw LlmError.notConfigured
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = max(1, config.totalTimeoutS)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var payload: [String: Any] = [
            "model": config.model,
            "messages": PromptBuilder.messages(text: text, config: config, dictionary: dictionary),
            "stream": true,
            "max_tokens": config.maxTokens,
        ]
        if let temperature = config.temperature {
            payload["temperature"] = temperature
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return request
    }

    func polish(
        text: String,
        config: LlmConfig,
        dictionary: [String],
        onDelta: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        let request: URLRequest
        do {
            request = try Self.makeRequest(text: text, config: config, dictionary: dictionary)
        } catch let error as LlmError {
            throw error
        } catch {
            throw LlmError.invalidURL(error.localizedDescription)
        }

        var attempt = 0
        while true {
            if Task.isCancelled { throw LlmError.cancelled }
            do {
                return try await runAttempt(request: request, config: config, onDelta: onDelta)
            } catch let failure as LlmAttemptFailure {
                // Connection / first-packet failures are retried once only before any delta.
                if attempt == 0, !failure.receivedDelta, failure.error.isFirstPacketRetryable {
                    attempt += 1
                    continue
                }
                throw failure.error
            }
        }
    }

    private func runAttempt(
        request: URLRequest,
        config: LlmConfig,
        onDelta: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        HttpDump.logRequest(request, category: .llm)
        let response: StreamingHttpResponse
        do {
            response = try await transport.stream(request)
        } catch is CancellationError {
            throw LlmAttemptFailure(.cancelled, receivedDelta: false)
        } catch let error as URLError where error.code == .cancelled {
            throw LlmAttemptFailure(.cancelled, receivedDelta: false)
        } catch let error as URLError where error.code == .timedOut {
            throw LlmAttemptFailure(.firstTokenTimeout, receivedDelta: false)
        } catch {
            throw LlmAttemptFailure(.network(error.localizedDescription), receivedDelta: false)
        }

        HttpDump.logResponse(status: response.status, category: .llm)
        switch response.status {
        case 200...299:
            break
        case 401, 403:
            throw LlmAttemptFailure(.unauthorized(response.status), receivedDelta: false)
        default:
            throw LlmAttemptFailure(.http(response.status), receivedDelta: false)
        }

        let state = LlmAttemptState(startedAt: clock())
        let stream = response.body
        let clock = self.clock
        let maxOutputBytes = self.maxOutputBytes

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                state.attach(continuation)

                let pump = Task { @MainActor in
                    let clock = clock
                    var accumulator = SseAccumulator()
                    var full = ""
                    var fullBytes = 0
                    var truncated = false

                    @MainActor func fail(_ error: LlmError) {
                        state.finish(.failure(LlmAttemptFailure(error, receivedDelta: state.firstDeltaAt != nil)))
                    }

                    @MainActor func handle(_ deltas: [String]) {
                        for delta in deltas where !truncated {
                            if state.firstDeltaAt == nil {
                                state.firstDeltaAt = clock()
                            }
                            let remaining = maxOutputBytes - fullBytes
                            if remaining <= 0 {
                                truncated = true
                                break
                            }
                            if delta.utf8.count <= remaining {
                                full += delta
                                fullBytes += delta.utf8.count
                                onDelta(delta)
                            } else {
                                let piece = Self.prefixUTF8(delta, maxBytes: remaining)
                                if !piece.isEmpty {
                                    full += piece
                                    fullBytes += piece.utf8.count
                                    onDelta(piece)
                                }
                                truncated = true
                            }
                        }
                    }

                    do {
                        for try await chunk in stream {
                            if Task.isCancelled { break }
                            let deltas = try accumulator.feed(chunk)
                            handle(deltas)
                            if truncated || accumulator.isDone { break }
                        }
                        if !truncated && !accumulator.isDone {
                            handle(try accumulator.finish())
                        }
                        if truncated {
                            Log.shared.event(.warn, .llm, "llm_truncated", fields: [
                                ("limit_bytes", String(maxOutputBytes)),
                            ])
                            state.truncated = true
                        }
                        state.finish(.success(full))
                    } catch is CancellationError {
                        fail(.cancelled)
                    } catch let error as URLError where error.code == .cancelled {
                        fail(.cancelled)
                    } catch let error as URLError where error.code == .timedOut {
                        fail(state.firstDeltaAt == nil ? .firstTokenTimeout : .timeout)
                    } catch {
                        fail(.network(error.localizedDescription))
                    }
                }

                let watchdog = Task { @MainActor in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 10_000_000)
                        if Task.isCancelled { return }
                        let now = clock()
                        if state.firstDeltaAt == nil, now - state.startedAt >= config.firstTokenTimeoutS {
                            state.finish(.failure(LlmAttemptFailure(.firstTokenTimeout, receivedDelta: false)))
                            return
                        }
                        if now - state.startedAt >= config.totalTimeoutS {
                            state.finish(.failure(LlmAttemptFailure(.timeout, receivedDelta: state.firstDeltaAt != nil)))
                            return
                        }
                    }
                }
                state.cleanup = {
                    pump.cancel()
                    watchdog.cancel()
                }
            }
        } onCancel: {
            Task { @MainActor in
                state.finish(.failure(LlmAttemptFailure(.cancelled, receivedDelta: state.firstDeltaAt != nil)))
            }
        }
    }

    nonisolated static func prefixUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        var result = ""
        var used = 0
        for character in text {
            let piece = String(character)
            let size = piece.utf8.count
            if used + size > maxBytes { break }
            result.append(character)
            used += size
        }
        return result
    }
}

private extension LlmError {
    /// Only failures before any output reached the caller are eligible for the automatic retry.
    var isFirstPacketRetryable: Bool {
        switch self {
        case .firstTokenTimeout, .timeout, .network:
            return true
        default:
            return false
        }
    }
}

/// Coordinates the one-shot continuation with the pump and watchdog tasks.
@MainActor
private final class LlmAttemptState {
    let startedAt: Double
    var firstDeltaAt: Double?
    var truncated = false
    var cleanup: (() -> Void)?

    private var continuation: CheckedContinuation<String, Error>?
    private var pending: Result<String, LlmAttemptFailure>?
    private var finished = false

    init(startedAt: Double) {
        self.startedAt = startedAt
    }

    func attach(_ continuation: CheckedContinuation<String, Error>) {
        self.continuation = continuation
        if let pending {
            finish(pending)
        }
    }

    func finish(_ result: Result<String, LlmAttemptFailure>) {
        guard !finished else { return }
        guard continuation != nil else {
            if pending == nil { pending = result }
            return
        }
        finished = true
        let cleanup = self.cleanup
        self.cleanup = nil
        let continuation = self.continuation
        self.continuation = nil
        switch result {
        case .success(let text):
            continuation?.resume(returning: text)
        case .failure(let failure):
            continuation?.resume(throwing: failure)
        }
        cleanup?()
    }
}
