import Foundation

struct StreamingHttpResponse: Sendable {
    let status: Int
    let body: AsyncThrowingStream<Data, Error>
}

/// Streaming HTTP contract so SSE can be tested with scripted chunks and timed errors.
protocol HttpStreaming: Sendable {
    func stream(_ request: URLRequest) async throws -> StreamingHttpResponse
}

/// Private wrapper so `URLSession.AsyncBytes` can be moved into the producing task.
private final class ByteSourceBox: @unchecked Sendable {
    let bytes: URLSession.AsyncBytes
    init(_ bytes: URLSession.AsyncBytes) { self.bytes = bytes }
}

/// Real HTTP implementation backed by `URLSession.bytes(for:)`; yields raw chunks as they arrive.
struct URLSessionStreamTransport: HttpStreaming {
    func stream(_ request: URLRequest) async throws -> StreamingHttpResponse {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        let box = ByteSourceBox(bytes)
        let body = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    var chunk = Data()
                    chunk.reserveCapacity(2048)
                    for try await byte in box.bytes {
                        if Task.isCancelled { break }
                        chunk.append(byte)
                        if chunk.count >= 1024 {
                            continuation.yield(chunk)
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return StreamingHttpResponse(status: http.statusCode, body: body)
    }
}
