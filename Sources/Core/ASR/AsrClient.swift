import Foundation

protocol HttpTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: HttpTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

/// OpenAI-compatible ASR client: `POST {base_url}/audio/transcriptions` with multipart/form-data.
@MainActor
final class OpenAiCompatAsr: AsrTranscribing {
    static let maxResponseBytes = 8 * 1024 * 1024
    static let endpointSuffix = "/audio/transcriptions"

    private let transport: HttpTransport

    init(transport: HttpTransport = URLSessionTransport()) {
        self.transport = transport
    }

    static func makeRequest(
        wav: Data,
        config: AsrConfig,
        language: String?,
        boundary: String = "MicrotypeBoundary-\(UUID().uuidString)"
    ) throws -> URLRequest {
        let endpoint: URL
        switch EndpointNormalizer.endpoint(base: config.baseUrl, suffix: endpointSuffix) {
        case .success(let url): endpoint = url
        case .failure(let error): throw AsrError.invalidURL(error.message)
        }
        let key = config.resolvedAPIKey()
        guard AsrConfig.usableKey(key), !config.model.isEmpty else {
            throw AsrError.notConfigured
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = max(1, config.timeoutS)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = multipartBody(
            wav: wav,
            model: config.model,
            language: language ?? config.language,
            boundary: boundary
        )
        return request
    }

    static func multipartBody(wav: Data, model: String, language: String, boundary: String) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(contentsOf: "--\(boundary)\r\n".utf8)
            body.append(contentsOf: "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8)
            body.append(contentsOf: value.utf8)
            body.append(contentsOf: "\r\n".utf8)
        }
        field("model", model)
        if !language.isEmpty {
            field("language", language)
        }
        field("response_format", "json")
        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(wav)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        return body
    }

    func transcribe(wav: Data, config: AsrConfig, language: String? = nil) async throws -> String {
        let request: URLRequest
        do {
            request = try Self.makeRequest(wav: wav, config: config, language: language)
        } catch let error as AsrError {
            throw error
        } catch {
            throw AsrError.invalidURL(error.localizedDescription)
        }

        HttpDump.logRequest(request, category: .asr)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            throw AsrError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw AsrError.cancelled
        } catch let error as URLError where error.code == .timedOut {
            throw AsrError.timeout
        } catch let error as URLError {
            throw AsrError.network(error.localizedDescription)
        } catch {
            throw AsrError.network(error.localizedDescription)
        }

        HttpDump.logResponse(status: response.statusCode, headers: response.allHeaderFields as? [String: String] ?? [:], body: data, category: .asr)
        if data.count > Self.maxResponseBytes {
            throw AsrError.tooLarge
        }
        switch response.statusCode {
        case 200...299:
            break
        case 401, 403:
            throw AsrError.unauthorized(response.statusCode)
        default:
            throw AsrError.http(response.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawText = json["text"] as? String else {
            throw AsrError.invalidResponse
        }
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw AsrError.emptyResult
        }
        return text
    }
}
