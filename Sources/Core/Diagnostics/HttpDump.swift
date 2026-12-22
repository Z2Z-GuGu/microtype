import Foundation

/// Debug-only HTTP dumping with secret redaction (§11.1). Audio/binary bodies are never
/// dumped, only their byte counts. Disabled unless `debug.toml` sets `dump_http = true`.
enum HttpDump {
    static let maxBodyChars = 2048
    static let redacted = "***"

    static func redactAuthorization(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("bearer ") {
            return "Bearer \(redacted)"
        }
        return redacted
    }

    static func sanitizedHeaders(_ headers: [String: String]) -> [String: String] {
        var output: [String: String] = [:]
        for (key, value) in headers {
            switch key.lowercased() {
            case "authorization":
                output[key] = redactAuthorization(value)
            case "x-api-key", "api-key", "x-goog-api-key":
                output[key] = redacted
            case "cookie", "set-cookie":
                output[key] = redacted
            default:
                output[key] = value
            }
        }
        return output
    }

    private static func bodyDescription(data: Data?, contentType: String?) -> String {
        guard let data, !data.isEmpty else { return "" }
        let type = (contentType ?? "").lowercased()
        let isText = type.contains("json") || type.contains("text/") || type.contains("x-www-form-urlencoded")
        guard isText else {
            return "<\(data.count) bytes>"
        }
        guard var text = String(data: data, encoding: .utf8) else {
            return "<\(data.count) bytes>"
        }
        if text.count > maxBodyChars {
            text = String(text.prefix(maxBodyChars)) + "…<\(data.count) bytes>"
        }
        return text
    }

    static func describeRequest(_ request: URLRequest, extraHeaders: [String: String] = [:]) -> String {
        var headerMap: [String: String] = [:]
        for (key, value) in extraHeaders { headerMap[key] = value }
        for (key, value) in request.allHTTPHeaderFields ?? [:] { headerMap[key] = value }
        let headers = sanitizedHeaders(headerMap)
        var lines: [String] = []
        lines.append("\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "")")
        for key in headers.keys.sorted() {
            lines.append("\(key): \(headers[key] ?? "")")
        }
        if let body = request.httpBody, !body.isEmpty {
            let contentType = headers.first { $0.key.lowercased() == "content-type" }?.value
            lines.append("body: \(bodyDescription(data: body, contentType: contentType))")
        }
        return lines.joined(separator: "\n")
    }

    static func describeResponse(status: Int, headers: [String: String] = [:], body: Data? = nil) -> String {
        let sanitized = sanitizedHeaders(headers)
        var lines: [String] = ["HTTP \(status)"]
        for key in sanitized.keys.sorted() {
            lines.append("\(key): \(sanitized[key] ?? "")")
        }
        if let body, !body.isEmpty {
            let contentType = sanitized.first { $0.key.lowercased() == "content-type" }?.value
            lines.append("body: \(bodyDescription(data: body, contentType: contentType))")
        }
        return lines.joined(separator: "\n")
    }

    static func logRequest(_ request: URLRequest, category: LogCategory) {
        guard Log.shared.isHTTPDumpEnabled() else { return }
        let dump = describeRequest(request)
        Log.shared.event(.debug, .diag, "http_dump", fields: [
            ("category", category.rawValue),
            ("direction", "request"),
            ("dump", dump.replacingOccurrences(of: "\n", with: " | ")),
        ])
    }

    static func logResponse(status: Int, headers: [String: String] = [:], body: Data? = nil, category: LogCategory) {
        guard Log.shared.isHTTPDumpEnabled() else { return }
        let dump = describeResponse(status: status, headers: headers, body: body)
        Log.shared.event(.debug, .diag, "http_dump", fields: [
            ("category", category.rawValue),
            ("direction", "response"),
            ("dump", dump.replacingOccurrences(of: "\n", with: " | ")),
        ])
    }
}
