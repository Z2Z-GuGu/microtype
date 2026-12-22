import Foundation

enum LlmError: Error, Equatable, Sendable {
    case notConfigured
    case invalidURL(String)
    case unauthorized(Int)
    case http(Int)
    case timeout
    case firstTokenTimeout
    case network(String)
    case tooLarge
    case invalidResponse
    case cancelled

    var logName: String {
        switch self {
        case .notConfigured: return "not_configured"
        case .invalidURL: return "invalid_url"
        case .unauthorized(let s): return "unauthorized_\(s)"
        case .http(let s): return "http_\(s)"
        case .timeout: return "timeout"
        case .firstTokenTimeout: return "first_token_timeout"
        case .network: return "network"
        case .tooLarge: return "too_large"
        case .invalidResponse: return "invalid_response"
        case .cancelled: return "cancelled"
        }
    }
}

/// Streaming OpenAI-compatible chat completion contract: receives content deltas on the main
/// actor and resolves with the full accumulated text.
@MainActor
protocol LlmPolishing: AnyObject {
    func polish(
        text: String,
        config: LlmConfig,
        dictionary: [String],
        onDelta: @escaping @MainActor (String) -> Void
    ) async throws -> String
}
