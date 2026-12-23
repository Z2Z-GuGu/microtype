import Foundation
import TOMLKit

/// Typed reader for one TOML table. Missing keys silently return defaults; wrong types produce
/// an error issue and fall back to the default; unknown keys are reported separately as warnings.
struct TomlReader {
    let table: TOMLTable
    let file: String
    var issues: [ConfigIssue] = []

    private mutating func typeError(_ key: String, _ expected: String) {
        issues.append(ConfigIssue(
            file: file,
            line: nil,
            key: key,
            message: "字段类型应为\(expected)，已使用默认值",
            severity: .error
        ))
    }

    mutating func string(_ key: String, default def: String) -> String {
        guard let value = table[key] else { return def }
        if let s = value.string { return s }
        typeError(key, "字符串")
        return def
    }

    mutating func int(_ key: String, default def: Int) -> Int {
        guard let value = table[key] else { return def }
        if let i = value.int { return i }
        typeError(key, "整数")
        return def
    }

    mutating func double(_ key: String, default def: Double) -> Double {
        guard let value = table[key] else { return def }
        if let d = value.double { return d }
        if let i = value.int { return Double(i) }
        typeError(key, "数字")
        return def
    }

    mutating func optionalDouble(_ key: String) -> Double? {
        guard let value = table[key] else { return nil }
        if let d = value.double { return d }
        if let i = value.int { return Double(i) }
        typeError(key, "数字")
        return nil
    }

    mutating func bool(_ key: String, default def: Bool) -> Bool {
        guard let value = table[key] else { return def }
        if let b = value.bool { return b }
        typeError(key, "布尔值")
        return def
    }

    mutating func warnUnknownKeys(known: Set<String>, prefix: String = "") {
        for key in table.keys where !known.contains(key) {
            issues.append(ConfigIssue(
                file: file,
                line: nil,
                key: prefix + key,
                message: "未知字段，已忽略",
                severity: .warning
            ))
        }
    }
}

enum TableParseResult {
    case success(TOMLTable)
    case failure(ConfigIssue)
}

enum ConfigCodec {
    static func parseTable(_ text: String, file: String) -> TableParseResult {
        do {
            return .success(try TOMLTable(string: text))
        } catch let error as TOMLParseError {
            return .failure(ConfigIssue(
                file: file,
                line: error.source.begin.line,
                key: nil,
                message: "TOML 解析失败: \(error.description)",
                severity: .error
            ))
        } catch {
            return .failure(ConfigIssue(
                file: file,
                line: nil,
                key: nil,
                message: "TOML 解析失败: \(error.localizedDescription)",
                severity: .error
            ))
        }
    }

    private static func issue(_ file: String, _ key: String, _ message: String) -> ConfigIssue {
        ConfigIssue(file: file, line: nil, key: key, message: message, severity: .error)
    }

    // MARK: general.toml

    static func parseGeneral(_ text: String, file: String = ConfigFile.general.rawValue) -> ParseResult<GeneralConfig> {
        switch parseTable(text, file: file) {
        case .failure(let issue):
            return ParseResult(value: nil, issues: [issue])
        case .success(let table):
            var reader = TomlReader(table: table, file: file)
            var config = GeneralConfig()
            config.trigger = reader.string("trigger", default: config.trigger)
            config.holdMs = reader.int("hold_ms", default: config.holdMs)
            config.settingsKey = reader.string("settings_key", default: config.settingsKey)
            config.commitKey = reader.string("commit_key", default: config.commitKey)
            config.cancelKey = reader.string("cancel_key", default: config.cancelKey)
            config.silenceMs = reader.int("silence_ms", default: config.silenceMs)
            config.silenceDb = reader.double("silence_db", default: config.silenceDb)
            config.maxDurationS = reader.int("max_duration_s", default: config.maxDurationS)
            config.inputDevice = reader.string("input_device", default: config.inputDevice)
            config.language = reader.string("language", default: config.language)
            config.partialIntervalMs = reader.int("partial_interval_ms", default: config.partialIntervalMs)
            config.duckRatio = reader.double("duck_ratio", default: config.duckRatio)
            config.duckRampMs = reader.int("duck_ramp_ms", default: config.duckRampMs)
            reader.warnUnknownKeys(known: GeneralConfig.knownKeys)

            var issues = reader.issues
            if TriggerSpec.parse(config.trigger) == nil {
                issues.append(self.issue(file, "trigger", "不支持的触发键 \"\(config.trigger)\"，已回退为 shift"))
                config.trigger = "shift"
            }
            if config.holdMs < 0 {
                issues.append(self.issue(file, "hold_ms", "hold_ms 不能为负，已回退为 250"))
                config.holdMs = 250
            }
            if config.settingsKey.isEmpty {
                issues.append(self.issue(file, "settings_key", "settings_key 不能为空，已回退为 v"))
                config.settingsKey = "v"
            }
            if config.silenceMs <= 0 {
                issues.append(self.issue(file, "silence_ms", "silence_ms 必须大于 0，已回退为 1200"))
                config.silenceMs = 1200
            }
            if config.silenceDb > 0 {
                issues.append(self.issue(file, "silence_db", "silence_db 应为非正数（dBFS），已回退为 -45.0"))
                config.silenceDb = -45.0
            }
            if config.maxDurationS <= 0 {
                issues.append(self.issue(file, "max_duration_s", "max_duration_s 必须大于 0，已回退为 60"))
                config.maxDurationS = 60
            }
            if config.partialIntervalMs < 0 {
                issues.append(self.issue(file, "partial_interval_ms", "partial_interval_ms 不能为负，已回退为 900"))
                config.partialIntervalMs = 900
            }
            if config.duckRatio < 0 || config.duckRatio > 1 {
                issues.append(self.issue(file, "duck_ratio", "duck_ratio 必须在 0~1 之间，已回退为 0.2"))
                config.duckRatio = 0.2
            }
            if config.duckRampMs <= 0 {
                issues.append(self.issue(file, "duck_ramp_ms", "duck_ramp_ms 必须大于 0，已回退为 500"))
                config.duckRampMs = 500
            }
            return ParseResult(value: config, issues: issues)
        }
    }

    // MARK: asr.toml

    static func parseAsr(_ text: String, file: String = ConfigFile.asr.rawValue) -> ParseResult<AsrConfig> {
        switch parseTable(text, file: file) {
        case .failure(let issue):
            return ParseResult(value: nil, issues: [issue])
        case .success(let table):
            var reader = TomlReader(table: table, file: file)
            var config = AsrConfig()
            config.baseUrl = reader.string("base_url", default: config.baseUrl)
            config.model = reader.string("model", default: config.model)
            config.apiKey = reader.string("api_key", default: config.apiKey)
            config.apiKeyEnv = reader.string("api_key_env", default: config.apiKeyEnv)
            config.language = reader.string("language", default: config.language)
            config.timeoutS = reader.double("timeout_s", default: config.timeoutS)
            reader.warnUnknownKeys(known: AsrConfig.knownKeys)

            var issues = reader.issues
            if config.timeoutS <= 0 {
                issues.append(self.issue(file, "timeout_s", "timeout_s 必须大于 0，已回退为 60"))
                config.timeoutS = 60
            }
            return ParseResult(value: config, issues: issues)
        }
    }

    // MARK: llm.toml

    static func parseLlm(_ text: String, file: String = ConfigFile.llm.rawValue) -> ParseResult<LlmConfig> {
        switch parseTable(text, file: file) {
        case .failure(let issue):
            return ParseResult(value: nil, issues: [issue])
        case .success(let table):
            var reader = TomlReader(table: table, file: file)
            var config = LlmConfig()
            let legacyEnabled = reader.table["enabled"]?.bool
            _ = reader.bool("enabled", default: true)
            let modeText = reader.string("mode", default: "")
            if !modeText.isEmpty {
                if let mode = LlmMode(rawValue: modeText) {
                    config.mode = mode
                } else {
                    reader.issues.append(ConfigIssue(
                        file: file,
                        line: nil,
                        key: "mode",
                        message: "mode 必须为 off/final/live，已回退为 final",
                        severity: .error
                    ))
                    config.mode = .finalOnly
                }
            } else if legacyEnabled == false {
                config.mode = .off
            }
            config.baseUrl = reader.string("base_url", default: config.baseUrl)
            config.model = reader.string("model", default: config.model)
            config.apiKey = reader.string("api_key", default: config.apiKey)
            config.apiKeyEnv = reader.string("api_key_env", default: config.apiKeyEnv)
            config.temperature = reader.optionalDouble("temperature")
            config.maxTokens = reader.int("max_tokens", default: config.maxTokens)
            config.firstTokenTimeoutS = reader.double("first_token_timeout_s", default: config.firstTokenTimeoutS)
            config.totalTimeoutS = reader.double("total_timeout_s", default: config.totalTimeoutS)
            config.style = reader.string("style", default: config.style)
            config.customPrompt = reader.string("custom_prompt", default: config.customPrompt)
            config.translateTo = reader.string("translate_to", default: config.translateTo)
            reader.warnUnknownKeys(known: LlmConfig.knownKeys)

            var issues = reader.issues
            if !LlmConfig.styles.contains(config.style) {
                issues.append(self.issue(file, "style", "style 必须为 natural/concise/formal/custom，已回退为 natural"))
                config.style = "natural"
            }
            if config.maxTokens <= 0 {
                issues.append(self.issue(file, "max_tokens", "max_tokens 必须大于 0，已回退为 1024"))
                config.maxTokens = 1024
            }
            if config.firstTokenTimeoutS <= 0 {
                issues.append(self.issue(file, "first_token_timeout_s", "first_token_timeout_s 必须大于 0，已回退为 8"))
                config.firstTokenTimeoutS = 8
            }
            if config.totalTimeoutS <= 0 {
                issues.append(self.issue(file, "total_timeout_s", "total_timeout_s 必须大于 0，已回退为 30"))
                config.totalTimeoutS = 30
            }
            if config.customPrompt.count > 2000 {
                issues.append(ConfigIssue(
                    file: file, line: nil, key: "custom_prompt",
                    message: "custom_prompt 超过 2000 字，使用时会截断到 2000 字",
                    severity: .warning
                ))
            }
            return ParseResult(value: config, issues: issues)
        }
    }

    // MARK: replacements.toml

    static func parseReplacements(_ text: String, file: String = ConfigFile.replacements.rawValue) -> ParseResult<ReplacementsConfig> {
        switch parseTable(text, file: file) {
        case .failure(let issue):
            return ParseResult(value: nil, issues: [issue])
        case .success(let table):
            var issues: [ConfigIssue] = []
            for key in table.keys where key != "rule" {
                issues.append(ConfigIssue(file: file, line: nil, key: key, message: "未知字段，已忽略", severity: .warning))
            }
            var config = ReplacementsConfig()
            if let ruleValue = table["rule"] {
                guard let array = ruleValue.array else {
                    issues.append(self.issue(file, "rule", "rule 必须是 [[rule]] 表数组"))
                    return ParseResult(value: config, issues: issues)
                }
                for (index, element) in array.enumerated() {
                    guard let ruleTable = element.table else {
                        issues.append(self.issue(file, "rule[\(index)]", "规则必须是表"))
                        continue
                    }
                    var reader = TomlReader(table: ruleTable, file: file)
                    var rule = ReplacementRule()
                    rule.stage = reader.string("stage", default: rule.stage)
                    if ruleTable["pattern"] != nil {
                        let value = reader.string("pattern", default: "")
                        rule.pattern = ruleTable["pattern"]?.string != nil ? value : nil
                    }
                    if ruleTable["regex"] != nil {
                        let value = reader.string("regex", default: "")
                        rule.regex = ruleTable["regex"]?.string != nil ? value : nil
                    }
                    rule.replace = reader.string("replace", default: rule.replace)
                    rule.caseSensitive = reader.bool("case_sensitive", default: rule.caseSensitive)
                    rule.wholeWord = reader.bool("whole_word", default: rule.wholeWord)
                    reader.warnUnknownKeys(known: ReplacementRule.knownKeys, prefix: "rule[\(index)].")
                    issues += reader.issues
                    if let error = rule.validationError() {
                        issues.append(self.issue(file, "rule[\(index)]", error))
                    }
                    config.rules.append(rule)
                }
            }
            return ParseResult(value: config, issues: issues)
        }
    }

    // MARK: debug.toml

    static func parseDebug(_ text: String, file: String = ConfigFile.debug.rawValue) -> ParseResult<DebugConfig> {
        switch parseTable(text, file: file) {
        case .failure(let issue):
            return ParseResult(value: nil, issues: [issue])
        case .success(let table):
            var reader = TomlReader(table: table, file: file)
            var config = DebugConfig()
            config.enabled = reader.bool("enabled", default: config.enabled)
            config.level = reader.string("level", default: config.level)
            config.logDir = reader.string("log_dir", default: config.logDir)
            config.dumpHttp = reader.bool("dump_http", default: config.dumpHttp)
            config.panelShowsTiming = reader.bool("panel_shows_timing", default: config.panelShowsTiming)
            reader.warnUnknownKeys(known: DebugConfig.knownKeys)

            var issues = reader.issues
            if !DebugConfig.levels.contains(config.level.lowercased()) {
                issues.append(self.issue(file, "level", "level 必须为 debug/info/warn/error，已回退为 info"))
                config.level = "info"
            }
            return ParseResult(value: config, issues: issues)
        }
    }

    /// Structural parse → TOMLKit serialize → parse, returning the re-serialized text.
    static func reserialize(_ text: String, file: String) -> String? {
        guard case .success(let table) = parseTable(text, file: file) else { return nil }
        return table.convert(to: .toml, options: [.indentations])
    }
}
