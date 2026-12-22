import Foundation

enum AsrError: Error, Equatable, Sendable {
    case notConfigured
    case invalidURL(String)
    case unauthorized(Int)
    case http(Int)
    case timeout
    case network(String)
    case emptyResult
    case tooLarge
    case invalidResponse
    case cancelled

    /// Retryable final-request failures: timeout and transient network errors only.
    var isRetryable: Bool {
        switch self {
        case .timeout, .network: return true
        default: return false
        }
    }

    var logName: String {
        switch self {
        case .notConfigured: return "not_configured"
        case .invalidURL: return "invalid_url"
        case .unauthorized(let status): return "unauthorized_\(status)"
        case .http(let status): return "http_\(status)"
        case .timeout: return "timeout"
        case .network: return "network"
        case .emptyResult: return "empty_result"
        case .tooLarge: return "too_large"
        case .invalidResponse: return "invalid_response"
        case .cancelled: return "cancelled"
        }
    }

    var userMessage: String {
        switch self {
        case .notConfigured: return "ASR 未配置：按 v 打开设置填写服务"
        case .invalidURL: return "ASR 地址无效：按 v 打开设置"
        case .unauthorized: return "ASR 鉴权失败：按 v 打开设置"
        case .http(let status): return "ASR 请求失败（HTTP \(status)）"
        case .timeout: return "ASR 请求超时"
        case .network: return "ASR 网络错误"
        case .emptyResult: return "没有识别到语音"
        case .tooLarge: return "ASR 响应过大"
        case .invalidResponse: return "ASR 响应格式错误"
        case .cancelled: return "已取消"
        }
    }
}

/// OpenAI-compatible batch transcription contract (`POST {base}/audio/transcriptions`).
@MainActor
protocol AsrTranscribing: AnyObject {
    func transcribe(wav: Data, config: AsrConfig, language: String?) async throws -> String
}

enum EndpointNormalizer {
    /// Accepts a base URL like `https://host/v1` (optionally already ending in `suffix`) and
    /// returns the full endpoint URL. Rejects credentials, fragments and non-http(s) schemes.
    static func endpoint(base: String, suffix: String) -> Result<URL, ConfigURLError> {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(ConfigURLError("base_url 为空")) }
        guard !trimmed.contains("#") else { return .failure(ConfigURLError("base_url 不能包含 #fragment")) }
        guard var components = URLComponents(string: trimmed) else {
            return .failure(ConfigURLError("base_url 不是合法 URL"))
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return .failure(ConfigURLError("base_url 必须使用 http 或 https"))
        }
        guard let host = components.host, !host.isEmpty else {
            return .failure(ConfigURLError("base_url 缺少主机名"))
        }
        if components.user != nil || components.password != nil {
            return .failure(ConfigURLError("base_url 不能包含账号密码"))
        }
        if components.fragment != nil {
            return .failure(ConfigURLError("base_url 不能包含 #fragment"))
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix(suffix) {
            path += suffix
        }
        components.path = path
        components.query = components.query // preserve explicit query if any
        guard let url = components.url else {
            return .failure(ConfigURLError("base_url 无法生成请求地址"))
        }
        return .success(url)
    }
}

struct ConfigURLError: Error, Equatable, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}
