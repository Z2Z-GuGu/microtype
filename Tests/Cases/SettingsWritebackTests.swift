import Foundation

/// T6.1: settings writeback edits only the target fields, preserving order and comments.
enum SettingsWritebackTests {
    static let generalSample = """
    # 通用设置（保留我的注释）

    trigger = "shift" # 长按触发
    hold_ms = 250
    commit_key = "space"
    cancel_key = "escape"
    silence_ms = 1200 # 停顿阈值
    silence_db = -45.0
    max_duration_s = 60
    input_device = ""
    language = "zh"

    # 实时预览
    partial_interval_ms = 900
    duck_ratio = 0.2
    duck_ramp_ms = 500
    """

    static let asrSample = """
    # ASR 服务
    base_url = "https://api.openai.com/v1" # endpoint
    model = "whisper-1"
    api_key = "sk-..."
    language = "zh"
    timeout_s = 60
    """

    static let llmSample = """
    # LLM 服务
    enabled = true
    base_url = "https://api.deepseek.com/v1"
    model = "deepseek-chat"
    api_key = "sk-old"
    temperature = 0.3 # 采样温度
    max_tokens = 1024
    first_token_timeout_s = 8
    total_timeout_s = 30
    style = "natural"
    custom_prompt = ""
    translate_to = ""
    """

    static let replacementsSample = """
    # 替换规则（保留注释）
    [[rule]]
    stage = "asr"
    pattern = "opentypeless"
    replace = "OpenTypeless" # 品牌名
    case_sensitive = false
    whole_word = true

    [[rule]]
    stage = "asr"
    regex = "(呃|嗯)"
    replace = ""
    case_sensitive = false
    whole_word = false
    """

    static let debugSample = """
    # 调试
    enabled = false
    level = "info"
    log_dir = "~/Library/Logs/Microtype"
    dump_http = false
    panel_shows_timing = true
    """

    static func changedLines(_ before: String, _ after: String) -> [String] {
        let a = before.components(separatedBy: "\n")
        let b = after.components(separatedBy: "\n")
        var changed: [String] = []
        let common = min(a.count, b.count)
        for i in 0..<common where a[i] != b[i] {
            changed.append("\(a[i]) -> \(b[i])")
        }
        if b.count > a.count { changed += b[common...].map { "+ \($0)" } }
        if a.count > b.count { changed += a[common...].map { "- \($0)" } }
        return changed
    }

    static var all: [TestCase] {
        [
            TestCase("SettingsWriteback.generalChangesOnlyTargetLinesAndKeepsComments") {
                let old = ConfigCodec.parseGeneral(generalSample).value!
                var new = old
                new.holdMs = 300
                new.duckRatio = 0.35
                new.language = "en"
                let updated = SettingsWriteback.updateGeneral(original: generalSample, old: old, new: new)
                let changed = changedLines(generalSample, updated)
                expectEqual(changed.count, 3, "only three lines change: \(changed)")
                expectEqual(changed[0], "hold_ms = 250 -> hold_ms = 300")
                expectEqual(changed[1], "language = \"zh\" -> language = \"en\"")
                expectEqual(changed[2], "duck_ratio = 0.2 -> duck_ratio = 0.35")
                expect(updated.contains("# 通用设置（保留我的注释）"))
                expect(updated.contains("trigger = \"shift\" # 长按触发"), "inline comment untouched")
                expect(updated.contains("silence_ms = 1200 # 停顿阈值"))
                let parsed = ConfigCodec.parseGeneral(updated)
                expect(parsed.value == new, "reparsed value equals edited config")
                expect(parsed.issues.isEmpty, "no issues after writeback")
            },

            TestCase("SettingsWriteback.generalInlineCommentPreservedOnEditedLine") {
                let old = ConfigCodec.parseGeneral(generalSample).value!
                var new = old
                new.silenceMs = 1500
                let updated = SettingsWriteback.updateGeneral(original: generalSample, old: old, new: new)
                expect(updated.contains("silence_ms = 1500 # 停顿阈值"))
                expectEqual(changedLines(generalSample, updated).count, 1)
            },

            TestCase("SettingsWriteback.missingTopLevelKeyIsInsertedBeforeRuleBlocks") {
                let minimal = "# only\nhold_ms = 250\n\n[[rule]]\nstage = \"asr\"\npattern = \"a\"\nreplace = \"b\"\n"
                let old = ConfigCodec.parseGeneral(minimal).value!
                var new = old
                new.language = "en"
                let updated = SettingsWriteback.updateGeneral(original: minimal, old: old, new: new)
                expect(updated.contains("hold_ms = 250"))
                expect(updated.contains("language = \"en\""))
                let rangeLang = updated.range(of: "language = \"en\"")!
                let rangeRule = updated.range(of: "[[rule]]")!
                expect(rangeLang.lowerBound < rangeRule.lowerBound, "new top-level key must precede [[rule]]")
                let parsed = ConfigCodec.parseGeneral(updated)
                expectEqual(parsed.value?.language, "en")
                expect(!parsed.issues.contains { $0.severity == .error })
            },

            TestCase("SettingsWriteback.legacySettingsKeyRemovedOnSave") {
                let legacy = "trigger = \"shift\"\nsettings_key = \"v\"\nhold_ms = 250\n"
                let old = ConfigCodec.parseGeneral(legacy).value!
                var new = old
                new.holdMs = 300
                let updated = SettingsWriteback.updateGeneral(original: legacy, old: old, new: new)
                expect(!updated.contains("settings_key"), "retired settings_key line is removed")
                expect(updated.contains("hold_ms = 300"))
                let parsed = ConfigCodec.parseGeneral(updated)
                expect(parsed.issues.isEmpty, "no warnings after cleanup: \(parsed.issues)")
            },

            TestCase("SettingsWriteback.asrEscapesStringsAndRoundTrips") {
                let old = ConfigCodec.parseAsr(asrSample).value!
                var new = old
                new.apiKey = "sk-\"quoted\"\\key"
                new.baseUrl = "https://asr.example.test/v1"
                new.timeoutS = 12.5
                let updated = SettingsWriteback.updateAsr(original: asrSample, old: old, new: new)
                let changed = changedLines(asrSample, updated)
                expectEqual(changed.count, 3)
                let parsed = ConfigCodec.parseAsr(updated)
                expect(parsed.value == new)
                expect(parsed.issues.isEmpty)
                expect(updated.contains("api_key = \"sk-\\\"quoted\\\"\\\\key\""))
                expect(updated.contains("# ASR 服务"))
            },

            TestCase("SettingsWriteback.llmTemperatureOmittedRemovesKeyAndRestores") {
                let old = ConfigCodec.parseLlm(llmSample).value!
                var new = old
                new.temperature = nil
                let removed = SettingsWriteback.updateLlm(original: llmSample, old: old, new: new)
                expect(!removed.contains("temperature ="), "nil temperature removes the key")
                expectEqual(removed, llmSample.replacingOccurrences(of: "temperature = 0.3 # 采样温度\n", with: ""))
                let removedParsed = ConfigCodec.parseLlm(removed)
                expectEqual(removedParsed.value?.temperature, nil)
                expect(removedParsed.issues.isEmpty)

                var restored = old
                restored.temperature = 0.7
                let added = SettingsWriteback.updateLlm(original: removed, old: new, new: restored)
                expect(added.contains("temperature = 0.7"))
                expectEqual(ConfigCodec.parseLlm(added).value?.temperature, 0.7)

                var multiline = old
                multiline.customPrompt = "第一行\n第二行 \"引号\" \\ 反斜杠"
                multiline.style = "custom"
                multiline.translateTo = "en"
                let promptText = SettingsWriteback.updateLlm(original: llmSample, old: old, new: multiline)
                let promptParsed = ConfigCodec.parseLlm(promptText)
                expectEqual(promptParsed.value?.customPrompt, multiline.customPrompt)
                expectEqual(promptParsed.value?.style, "custom")
                expectEqual(promptParsed.value?.translateTo, "en")
                expect(promptParsed.issues.isEmpty)
            },

            TestCase("SettingsWriteback.llmModeSwitchWritesModeAndDropsLegacyEnabled") {
                let old = ConfigCodec.parseLlm(llmSample).value!
                expectEqual(old.mode, .finalOnly)
                var new = old
                new.mode = .live
                let updated = SettingsWriteback.updateLlm(original: llmSample, old: old, new: new)
                expect(updated.contains("mode = \"live\""))
                expect(!updated.contains("enabled ="), "legacy flag removed once explicit mode is written")
                expect(updated.contains("# LLM 服务"), "comments stay")
                let parsed = ConfigCodec.parseLlm(updated)
                expectEqual(parsed.value, new)
                expect(parsed.issues.isEmpty)
                // Switching to off then back to final keeps a single source of truth.
                var off = new
                off.mode = .off
                let offText = SettingsWriteback.updateLlm(original: updated, old: new, new: off)
                expect(offText.contains("mode = \"off\""))
                expect(!offText.contains("enabled ="))
                let offParsed = ConfigCodec.parseLlm(offText)
                expectEqual(offParsed.value?.mode, .off)
                expectEqual(offParsed.value?.isConfigured(env: [:]), false)
                var final = off
                final.mode = .finalOnly
                let finalText = SettingsWriteback.updateLlm(original: offText, old: off, new: final)
                expect(finalText.contains("mode = \"final\""))
                expectEqual(ConfigCodec.parseLlm(finalText).value, final)
            },

            TestCase("SettingsWriteback.debugTogglesAndRoundTrips") {
                let old = ConfigCodec.parseDebug(debugSample).value!
                var new = old
                new.enabled = true
                new.level = "debug"
                new.dumpHttp = true
                new.logDir = "/tmp/mt logs"
                let updated = SettingsWriteback.updateDebug(original: debugSample, old: old, new: new)
                expectEqual(changedLines(debugSample, updated).count, 4)
                let parsed = ConfigCodec.parseDebug(updated)
                expect(parsed.value == new)
                expect(parsed.issues.isEmpty)
                expect(updated.contains("# 调试"))
            },

            TestCase("SettingsWriteback.replacementsMinimalFieldDiff") {
                let oldConfig = ConfigCodec.parseReplacements(replacementsSample).value!
                var newRules = oldConfig.rules
                newRules[0].replace = "OpenTypeless!"
                let updated = SettingsWriteback.updateReplacements(original: replacementsSample, old: oldConfig.rules, new: newRules)
                let changed = changedLines(replacementsSample, updated)
                expectEqual(changed, ["replace = \"OpenTypeless\" # 品牌名 -> replace = \"OpenTypeless!\" # 品牌名"])
                let parsed = ConfigCodec.parseReplacements(updated)
                expectEqual(parsed.value?.rules, newRules)
                expect(parsed.issues.isEmpty)
            },

            TestCase("SettingsWriteback.replacementsSwitchPatternToRegex") {
                let oldConfig = ConfigCodec.parseReplacements(replacementsSample).value!
                var newRules = oldConfig.rules
                newRules[0].pattern = nil
                newRules[0].regex = "open(type)?less"
                newRules[0].wholeWord = false
                let updated = SettingsWriteback.updateReplacements(original: replacementsSample, old: oldConfig.rules, new: newRules)
                expect(!updated.contains("pattern = \"opentypeless\""))
                expect(updated.contains("regex = \"open(type)?less\""))
                expect(updated.contains("whole_word = false"))
                expect(updated.contains("# 替换规则（保留注释）"))
                let parsed = ConfigCodec.parseReplacements(updated)
                expectEqual(parsed.value?.rules, newRules)
                expect(parsed.issues.isEmpty)
            },

            TestCase("SettingsWriteback.replacementsAddAndRemoveRules") {
                let oldConfig = ConfigCodec.parseReplacements(replacementsSample).value!
                var withExtra = oldConfig.rules
                withExtra.append(ReplacementRule(stage: "llm", pattern: "小猫", replace: "猫咪", caseSensitive: false, wholeWord: true))
                let appended = SettingsWriteback.updateReplacements(original: replacementsSample, old: oldConfig.rules, new: withExtra)
                let changed = changedLines(replacementsSample, appended)
                expect(changed.contains { $0.hasPrefix("+ [[rule]]") }, "rule block appended: \(changed)")
                expect(appended.contains("# 替换规则（保留注释）"))
                let parsedAdded = ConfigCodec.parseReplacements(appended)
                expectEqual(parsedAdded.value?.rules, withExtra)
                expect(parsedAdded.issues.isEmpty)

                let removed = SettingsWriteback.updateReplacements(original: replacementsSample, old: oldConfig.rules, new: [oldConfig.rules[0]])
                expect(removed.contains("pattern = \"opentypeless\""))
                expect(!removed.contains("regex = \"(呃|嗯)\""))
                expect(removed.contains("# 替换规则（保留注释）"))
                let parsedRemoved = ConfigCodec.parseReplacements(removed)
                expectEqual(parsedRemoved.value?.rules, [oldConfig.rules[0]])
                expect(parsedRemoved.issues.isEmpty)
            },

            TestCase("SettingsWriteback.ruleUnknownIndexIsNoOp") {
                let sample = "[[rule]]\nstage = \"asr\"\npattern = \"a\"\nreplace = \"b\"\n"
                expectEqual(TomlEditor.setValue(sample, target: .rule(index: 5, key: "replace"), literal: "\"c\""), sample)
                expectEqual(TomlEditor.removeValue(sample, target: .rule(index: 5, key: "replace")), sample)
                expectEqual(TomlEditor.removeRule(sample, index: 3), sample)
            },

            TestCase("SettingsWriteback.ruleKeyInsertedInsideCorrectBlock") {
                let sample = "[[rule]]\nstage = \"asr\"\npattern = \"a\"\n\n[[rule]]\nstage = \"llm\"\nreplace = \"x\"\n"
                let updated = TomlEditor.setValue(sample, target: .rule(index: 1, key: "pattern"), literal: "\"b\"")
                let lines = updated.components(separatedBy: "\n")
                let headers = lines.indices.filter { lines[$0] == "[[rule]]" }
                expectEqual(headers.count, 2)
                let insertIndex = lines.firstIndex(of: "pattern = \"b\"")!
                expect(insertIndex > headers[1], "inserted into the second rule block")
                expectEqual(lines.filter { $0.hasPrefix("pattern = ") }.count, 2)
                let parsed = ConfigCodec.parseReplacements(updated)
                expectEqual(parsed.value?.rules.count, 2)
                expectEqual(parsed.value?.rules[1].pattern, "b")
                expectEqual(parsed.value?.rules[0].pattern, "a")
            },
        ]
    }
}
