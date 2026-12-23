import Foundation

struct ConfigIssue: Equatable, Sendable, CustomStringConvertible {
    enum Severity: String, Sendable {
        case warning
        case error
    }

    let file: String
    let line: Int?
    let key: String?
    let message: String
    let severity: Severity

    var description: String {
        var location = file
        if let line { location += ":\(line)" }
        if let key { location += " [\(key)]" }
        return "\(severity.rawValue): \(location): \(message)"
    }
}

enum ConfigFile: String, CaseIterable, Sendable {
    case general = "general.toml"
    case asr = "asr.toml"
    case llm = "llm.toml"
    case replacements = "replacements.toml"
    case debug = "debug.toml"
}

struct GeneralConfig: Equatable, Sendable {
    var trigger: String = "shift"
    var holdMs: Int = 250
    var settingsKey: String = "v"
    var commitKey: String = "space"
    var cancelKey: String = "escape"
    var silenceMs: Int = 1200
    var silenceDb: Double = -45.0
    var maxDurationS: Int = 60
    var inputDevice: String = ""
    var language: String = "zh"
    var partialIntervalMs: Int = 900
    var duckRatio: Double = 0.2
    var duckRampMs: Int = 500

    static let knownKeys: Set<String> = [
        "trigger", "hold_ms", "settings_key", "commit_key", "cancel_key",
        "silence_ms", "silence_db", "max_duration_s", "input_device", "language",
        "partial_interval_ms", "duck_ratio", "duck_ramp_ms",
    ]

    var triggerSpec: TriggerSpec {
        TriggerSpec.parse(trigger) ?? .modifier(.shift)
    }

    var bindings: KeyBindings {
        KeyBindings(
            trigger: triggerSpec,
            settingsKey: settingsKey,
            commitKey: commitKey,
            cancelKey: cancelKey
        )
    }
}

struct AsrConfig: Equatable, Sendable {
    var baseUrl: String = "https://api.openai.com/v1"
    var model: String = "whisper-1"
    var apiKey: String = ""
    var apiKeyEnv: String = ""
    var language: String = "zh"
    var timeoutS: Double = 60

    static let knownKeys: Set<String> = ["base_url", "model", "api_key", "api_key_env", "language", "timeout_s"]

    func resolvedAPIKey(env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if !apiKeyEnv.isEmpty, let value = env[apiKeyEnv], !value.isEmpty {
            return value
        }
        return apiKey
    }

    /// A key that is empty or the placeholder shipped in the default file counts as unconfigured.
    static func usableKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "sk-..."
    }

    func isConfigured(env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        Self.usableKey(resolvedAPIKey(env: env)) && !baseUrl.isEmpty && !model.isEmpty
    }
}

/// How often the LLM is consulted for a dictation session.
enum LlmMode: String, CaseIterable, Sendable {
    /// Never call the LLM; the ASR transcript is submitted as-is.
    case off = "off"
    /// Call the LLM once after the recording ends and the final ASR result is available.
    case finalOnly = "final"
    /// Call the LLM repeatedly while recording (throttled, whole-transcript requests).
    case live = "live"

    var title: String {
        switch self {
        case .off: return "不使用 LLM（直接用 ASR 原文）"
        case .finalOnly: return "录音结束后调用一次 LLM 优化"
        case .live: return "录音期间频繁调用 LLM 实时润色"
        }
    }
}

struct LlmConfig: Equatable, Sendable {
    /// Default: one LLM pass after release (tier 2).
    var mode: LlmMode = .finalOnly
    var baseUrl: String = "https://api.deepseek.com/v1"
    var model: String = "deepseek-chat"
    var apiKey: String = ""
    var apiKeyEnv: String = ""
    var temperature: Double? = nil
    var maxTokens: Int = 1024
    var firstTokenTimeoutS: Double = 8
    var totalTimeoutS: Double = 30
    var style: String = "natural"
    var customPrompt: String = ""
    var translateTo: String = ""

    static let knownKeys: Set<String> = [
        "mode", "enabled", "base_url", "model", "api_key", "api_key_env", "temperature", "max_tokens",
        "first_token_timeout_s", "total_timeout_s", "style", "custom_prompt", "translate_to",
    ]
    static let styles: Set<String> = ["natural", "concise", "formal", "custom"]

    /// Legacy `enabled` flag (still parsed/honored for old llm.toml files).
    /// `enabled = false` maps to `.off`; `true` keeps the selected mode.
    var enabled: Bool {
        get { mode != .off }
        set {
            if newValue {
                if mode == .off { mode = .finalOnly }
            } else {
                mode = .off
            }
        }
    }

    func resolvedAPIKey(env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if !apiKeyEnv.isEmpty, let value = env[apiKeyEnv], !value.isEmpty {
            return value
        }
        return apiKey
    }

    func isConfigured(env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        enabled && AsrConfig.usableKey(resolvedAPIKey(env: env)) && !baseUrl.isEmpty && !model.isEmpty
    }
}

struct ReplacementRule: Equatable, Sendable {
    var stage: String = "asr"
    var pattern: String? = nil
    var regex: String? = nil
    var replace: String = ""
    var caseSensitive: Bool = false
    var wholeWord: Bool = true

    static let knownKeys: Set<String> = ["stage", "pattern", "regex", "replace", "case_sensitive", "whole_word"]

    /// Returns a human-readable reason when this rule is invalid.
    func validationError() -> String? {
        guard stage == "asr" || stage == "llm" else {
            return "stage 必须为 asr 或 llm（当前为 \"\(stage)\"）"
        }
        if pattern != nil && regex != nil {
            return "pattern 与 regex 不能同时填写"
        }
        if pattern == nil && regex == nil {
            return "必须填写 pattern 或 regex 之一"
        }
        if let regex {
            do {
                _ = try NSRegularExpression(pattern: regex)
            } catch {
                return "regex 无法编译: \(error.localizedDescription)"
            }
        }
        if let pattern, pattern.isEmpty {
            return "pattern 不能为空"
        }
        return nil
    }
}

struct ReplacementsConfig: Equatable, Sendable {
    var rules: [ReplacementRule] = []

    static let knownKeys: Set<String> = ["rule"]

    func validationIssues(file: String = ConfigFile.replacements.rawValue) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        for (index, rule) in rules.enumerated() {
            if let error = rule.validationError() {
                issues.append(ConfigIssue(
                    file: file,
                    line: nil,
                    key: "rule[\(index)]",
                    message: error,
                    severity: .error
                ))
            }
        }
        return issues
    }

    /// Proper nouns injected into the LLM `[DICTIONARY]` section: unique non-empty `replace`
    /// targets of valid literal rules, in file order.
    var dictionaryTerms: [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for rule in rules where rule.pattern != nil && !rule.replace.isEmpty {
            if seen.insert(rule.replace).inserted {
                terms.append(rule.replace)
            }
        }
        return terms
    }
}

struct DebugConfig: Equatable, Sendable {
    var enabled: Bool = false
    var level: String = "info"
    var logDir: String = "~/Library/Logs/Microtype"
    var dumpHttp: Bool = false
    var panelShowsTiming: Bool = true

    static let knownKeys: Set<String> = ["enabled", "level", "log_dir", "dump_http", "panel_shows_timing"]
    static let levels: Set<String> = ["debug", "info", "warn", "error"]
}

struct ConfigSnapshot: Equatable, Sendable {
    var general = GeneralConfig()
    var asr = AsrConfig()
    var llm = LlmConfig()
    var replacements = ReplacementsConfig()
    var debug = DebugConfig()
    var issues: [ConfigIssue] = []

    var warnings: [ConfigIssue] { issues.filter { $0.severity == .warning } }
    var errors: [ConfigIssue] { issues.filter { $0.severity == .error } }
}

struct ParseResult<T> {
    /// nil means the file could not be parsed at all (caller must keep the previous config).
    let value: T?
    let issues: [ConfigIssue]
}
