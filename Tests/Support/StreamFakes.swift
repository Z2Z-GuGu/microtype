import Foundation

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Double

    init(_ start: Double = 0) {
        storage = start
    }

    var now: Double {
        get {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock(); defer { lock.unlock() }
            storage = newValue
        }
    }

    func advance(_ seconds: Double) {
        lock.lock(); defer { lock.unlock() }
        storage += seconds
    }
}

/// Scriptable streaming transport: each request consumes the next response.
final class FakeStreamTransport: HttpStreaming, @unchecked Sendable {
    enum Step: @unchecked Sendable {
        case text(String)
        case chunk(Data)
        case error(Error)
        case sleep(ms: Int)
    }

    struct Response: @unchecked Sendable {
        var status: Int = 200
        var preflightError: Error?
        var steps: [Step] = []

        static func failure(_ error: Error) -> Response {
            Response(preflightError: error)
        }

        static func status(_ status: Int) -> Response {
            Response(status: status)
        }

        static func text(_ sse: String, status: Int = 200) -> Response {
            Response(status: status, steps: [.text(sse)])
        }

        static func chunks(_ chunks: [Data], status: Int = 200) -> Response {
            Response(status: status, steps: chunks.map { .chunk($0) })
        }

        static func deltas(_ deltas: [String]) -> Response {
            let events = deltas.map { Response.sseEvent($0) }.joined() + "data: [DONE]\n\n"
            return .text(events)
        }

        static func hang(after sse: String = "", ms: Int = 5_000) -> Response {
            var steps: [Step] = []
            if !sse.isEmpty { steps.append(.text(sse)) }
            steps.append(.sleep(ms: ms))
            return Response(status: 200, steps: steps)
        }

        static func sseEvent(_ content: String) -> String {
            let payload = try! JSONSerialization.data(
                withJSONObject: ["choices": [["delta": ["content": content]]]]
            )
            return "data: \(String(decoding: payload, as: UTF8.self))\n\n"
        }
    }

    private let lock = NSLock()
    private let responses: [Response]
    private var requestLog: [URLRequest] = []
    private var nextIndex = 0

    init(responses: [Response]) {
        self.responses = responses
    }

    var requestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return requestLog.count
    }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requestLog
    }

    func stream(_ request: URLRequest) async throws -> StreamingHttpResponse {
        let response: Response = lock.withLock {
            requestLog.append(request)
            let index = min(nextIndex, max(0, responses.count - 1))
            nextIndex += 1
            return responses.isEmpty
                ? Response(status: 200, steps: [.text("data: [DONE]\n\n")])
                : responses[index]
        }
        if let preflightError = response.preflightError {
            throw preflightError
        }
        let steps = response.steps
        let body = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                for step in steps {
                    if Task.isCancelled { break }
                    switch step {
                    case .text(let s):
                        continuation.yield(Data(s.utf8))
                    case .chunk(let d):
                        continuation.yield(d)
                    case .error(let e):
                        continuation.finish(throwing: e)
                        return
                    case .sleep(let ms):
                        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return StreamingHttpResponse(status: response.status, body: body)
    }
}
