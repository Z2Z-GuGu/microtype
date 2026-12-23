import Foundation
import os

enum AppInfo {
    static let version = "0.1.0"
    static let bundleIdentifier = "com.microtype.inputmethod.microtype"
    static let connectionName = bundleIdentifier + "_Connection"
    static let subsystem = "com.microtype.ime"
}

enum LogCategory: String, CaseIterable, Sendable {
    case ime, asr, llm, audio, volume, config, text, diag
}

enum LogLevel: Int, Comparable, Sendable {
    case debug = 0, info = 1, warn = 2, error = 3

    init?(name: String) {
        switch name.lowercased() {
        case "debug": self = .debug
        case "info": self = .info
        case "warn", "warning": self = .warn
        case "error": self = .error
        default: return nil
        }
    }

    static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String {
        switch self {
        case .debug: return "debug"
        case .info: return "info"
        case .warn: return "warn"
        case .error: return "error"
        }
    }
}

struct LogEvent: Sendable {
    let time: Date
    let category: String
    let name: String
    let level: LogLevel
    let message: String
    let durationMs: Double?
    let error: String?
}

/// Unified logger (os_log) + in-memory ring buffer used by the debug page.
/// Never logs user text content or audio bytes; only lengths, durations and status codes.
final class Log: @unchecked Sendable {
    static let shared = Log()

    private let lock = NSLock()
    private var minLevel: LogLevel = .info
    private var httpDumpEnabled = false
    private var ring: [LogEvent] = []
    private let maxRing = 20
    private var osLoggers: [String: Logger] = [:]
    private var runId: String? = ProcessInfo.processInfo.environment["MICROTYPE_RUN_ID"]
    private var mirrorURL: URL? = ProcessInfo.processInfo.environment["MICROTYPE_EVENT_LOG"].flatMap { URL(fileURLWithPath: $0) }

    private init() {}

    func setRunId(_ id: String?) {
        lock.lock(); runId = id; lock.unlock()
    }

    func setMirror(_ url: URL?) {
        lock.lock(); mirrorURL = url; lock.unlock()
    }


    func setLevel(_ level: LogLevel) {
        lock.lock(); minLevel = level; lock.unlock()
    }

    func setHTTPDump(_ enabled: Bool) {
        lock.lock(); httpDumpEnabled = enabled; lock.unlock()
    }

    func isHTTPDumpEnabled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return httpDumpEnabled
    }

    func currentLevel() -> LogLevel {
        lock.lock(); defer { lock.unlock() }
        return minLevel
    }

    private func osLogger(_ category: String) -> Logger {
        lock.lock(); defer { lock.unlock() }
        if let existing = osLoggers[category] { return existing }
        let logger = Logger(subsystem: AppInfo.subsystem, category: category)
        osLoggers[category] = logger
        return logger
    }

    /// Emits an event. Message format: `event=<name> key=value ...` (publicly visible in Console).
    func event(
        _ level: LogLevel,
        _ category: LogCategory,
        _ name: String,
        fields: [(String, String)] = [],
        durationMs: Double? = nil,
        error: String? = nil
    ) {
        guard level >= currentLevel() else { return }
        var parts = ["event=\(name)"]
        for (key, value) in fields {
            let safe = value.replacingOccurrences(of: " ", with: "_")
            parts.append("\(key)=\(safe)")
        }
        if let durationMs {
            parts.append(String(format: "duration_ms=%.1f", durationMs))
        }
        if let error {
            parts.append("error=\(error.replacingOccurrences(of: " ", with: "_"))")
        }
        lock.lock()
        let currentRun = runId
        let mirror = mirrorURL
        lock.unlock()
        if let currentRun {
            parts.append("run=\(currentRun)")
        }
        let message = parts.joined(separator: " ")

        let logger = osLogger(category.rawValue)
        let osLevel: OSLogType
        switch level {
        case .debug: osLevel = .debug
        case .info: osLevel = .info
        case .warn: osLevel = .error
        case .error: osLevel = .fault
        }
        logger.log(level: osLevel, "\(message, privacy: .public)")
        if let mirror {
            let stamp = ISO8601DateFormatter().string(from: Date())
            let line = "\(stamp) \(message)\n"
            if let data = line.data(using: .utf8) {
                if let handle = try? FileHandle(forWritingTo: mirror) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                } else {
                    try? data.write(to: mirror)
                }
            }
        }

        let record = LogEvent(
            time: Date(),
            category: category.rawValue,
            name: name,
            level: level,
            message: message,
            durationMs: durationMs,
            error: error
        )
        lock.lock()
        ring.append(record)
        if ring.count > maxRing { ring.removeFirst(ring.count - maxRing) }
        lock.unlock()
    }

    func recentEvents() -> [LogEvent] {
        lock.lock(); defer { lock.unlock() }
        return ring
    }

    func clearRecentEvents() {
        lock.lock(); ring.removeAll(); lock.unlock()
    }
}
