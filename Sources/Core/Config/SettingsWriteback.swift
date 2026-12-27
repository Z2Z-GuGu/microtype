import Foundation

/// Writes settings changes back to TOML text as minimal line edits (target fields only).
enum SettingsWriteback {
    // MARK: Primitives

    private static func write(_ text: inout String, target: TomlTarget, old: String, new: String) {
        guard old != new else { return }
        text = TomlEditor.setValue(text, target: target, literal: TomlEditor.formatString(new))
    }

    private static func write(_ text: inout String, target: TomlTarget, old: Int, new: Int) {
        guard old != new else { return }
        text = TomlEditor.setValue(text, target: target, literal: String(new))
    }

    private static func write(_ text: inout String, target: TomlTarget, old: Bool, new: Bool) {
        guard old != new else { return }
        text = TomlEditor.setValue(text, target: target, literal: new ? "true" : "false")
    }

    private static func write(_ text: inout String, target: TomlTarget, old: Double, new: Double) {
        guard old != new else { return }
        text = TomlEditor.setValue(text, target: target, literal: TomlEditor.formatDouble(new))
    }

    private static func writeOptionalDouble(_ text: inout String, target: TomlTarget, old: Double?, new: Double?) {
        guard old != new else { return }
        if let new {
            text = TomlEditor.setValue(text, target: target, literal: TomlEditor.formatDouble(new))
        } else {
            text = TomlEditor.removeValue(text, target: target)
        }
    }

    // MARK: Files

    static func updateGeneral(original: String, old: GeneralConfig, new: GeneralConfig) -> String {
        var text = original
        // Clean up the retired settings_key field while rewriting the file.
        text = TomlEditor.removeValue(text, target: .top("settings_key"))
        write(&text, target: .top("trigger"), old: old.trigger, new: new.trigger)
        write(&text, target: .top("hold_ms"), old: old.holdMs, new: new.holdMs)
        write(&text, target: .top("commit_key"), old: old.commitKey, new: new.commitKey)
        write(&text, target: .top("cancel_key"), old: old.cancelKey, new: new.cancelKey)
        write(&text, target: .top("silence_ms"), old: old.silenceMs, new: new.silenceMs)
        write(&text, target: .top("silence_db"), old: old.silenceDb, new: new.silenceDb)
        write(&text, target: .top("max_duration_s"), old: old.maxDurationS, new: new.maxDurationS)
        write(&text, target: .top("input_device"), old: old.inputDevice, new: new.inputDevice)
        write(&text, target: .top("language"), old: old.language, new: new.language)
        write(&text, target: .top("partial_interval_ms"), old: old.partialIntervalMs, new: new.partialIntervalMs)
        write(&text, target: .top("duck_ratio"), old: old.duckRatio, new: new.duckRatio)
        write(&text, target: .top("duck_ramp_ms"), old: old.duckRampMs, new: new.duckRampMs)
        return text
    }

    static func updateAsr(original: String, old: AsrConfig, new: AsrConfig) -> String {
        var text = original
        write(&text, target: .top("base_url"), old: old.baseUrl, new: new.baseUrl)
        write(&text, target: .top("model"), old: old.model, new: new.model)
        write(&text, target: .top("api_key"), old: old.apiKey, new: new.apiKey)
        write(&text, target: .top("api_key_env"), old: old.apiKeyEnv, new: new.apiKeyEnv)
        write(&text, target: .top("language"), old: old.language, new: new.language)
        write(&text, target: .top("timeout_s"), old: old.timeoutS, new: new.timeoutS)
        return text
    }

    static func updateLlm(original: String, old: LlmConfig, new: LlmConfig) -> String {
        var text = original
        if old.mode != new.mode {
            text = TomlEditor.setValue(text, target: .top("mode"), literal: TomlEditor.formatString(new.mode.rawValue))
            // Drop the legacy flag once the explicit mode is written so the file has a
            // single source of truth.
            text = TomlEditor.removeValue(text, target: .top("enabled"))
        }
        write(&text, target: .top("base_url"), old: old.baseUrl, new: new.baseUrl)
        write(&text, target: .top("model"), old: old.model, new: new.model)
        write(&text, target: .top("api_key"), old: old.apiKey, new: new.apiKey)
        write(&text, target: .top("api_key_env"), old: old.apiKeyEnv, new: new.apiKeyEnv)
        writeOptionalDouble(&text, target: .top("temperature"), old: old.temperature, new: new.temperature)
        write(&text, target: .top("max_tokens"), old: old.maxTokens, new: new.maxTokens)
        write(&text, target: .top("first_token_timeout_s"), old: old.firstTokenTimeoutS, new: new.firstTokenTimeoutS)
        write(&text, target: .top("total_timeout_s"), old: old.totalTimeoutS, new: new.totalTimeoutS)
        write(&text, target: .top("style"), old: old.style, new: new.style)
        write(&text, target: .top("custom_prompt"), old: old.customPrompt, new: new.customPrompt)
        write(&text, target: .top("translate_to"), old: old.translateTo, new: new.translateTo)
        return text
    }

    static func updateDebug(original: String, old: DebugConfig, new: DebugConfig) -> String {
        var text = original
        write(&text, target: .top("enabled"), old: old.enabled, new: new.enabled)
        write(&text, target: .top("level"), old: old.level, new: new.level)
        write(&text, target: .top("log_dir"), old: old.logDir, new: new.logDir)
        write(&text, target: .top("dump_http"), old: old.dumpHttp, new: new.dumpHttp)
        write(&text, target: .top("panel_shows_timing"), old: old.panelShowsTiming, new: new.panelShowsTiming)
        return text
    }

    static func updateReplacements(original: String, old: [ReplacementRule], new: [ReplacementRule]) -> String {
        var text = original
        let common = min(old.count, new.count)
        for index in 0..<max(0, common) {
            let before = old[index]
            let after = new[index]
            if before == after { continue }

            if before.stage != after.stage {
                text = TomlEditor.setValue(text, target: .rule(index: index, key: "stage"), literal: TomlEditor.formatString(after.stage))
            }
            // Literal <-> regex switches remove the old key and add the new one.
            let wantsLiteral = after.pattern != nil
            if wantsLiteral {
                if before.regex != nil {
                    text = TomlEditor.removeValue(text, target: .rule(index: index, key: "regex"))
                }
                if before.pattern != after.pattern, let pattern = after.pattern {
                    text = TomlEditor.setValue(text, target: .rule(index: index, key: "pattern"), literal: TomlEditor.formatString(pattern))
                }
            } else if let regex = after.regex {
                if before.pattern != nil {
                    text = TomlEditor.removeValue(text, target: .rule(index: index, key: "pattern"))
                }
                if before.regex != regex {
                    text = TomlEditor.setValue(text, target: .rule(index: index, key: "regex"), literal: TomlEditor.formatString(regex))
                }
            }
            if before.replace != after.replace {
                text = TomlEditor.setValue(text, target: .rule(index: index, key: "replace"), literal: TomlEditor.formatString(after.replace))
            }
            if before.caseSensitive != after.caseSensitive {
                text = TomlEditor.setValue(text, target: .rule(index: index, key: "case_sensitive"), literal: after.caseSensitive ? "true" : "false")
            }
            if before.wholeWord != after.wholeWord {
                text = TomlEditor.setValue(text, target: .rule(index: index, key: "whole_word"), literal: after.wholeWord ? "true" : "false")
            }
        }
        if new.count > common {
            for rule in new[common...] {
                text = TomlEditor.appendRule(text, rule: rule)
            }
        } else if old.count > new.count {
            for index in stride(from: old.count - 1, through: new.count, by: -1) {
                text = TomlEditor.removeRule(text, index: index)
            }
        }
        return text
    }
}
