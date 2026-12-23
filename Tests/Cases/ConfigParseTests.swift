import Foundation

enum ConfigParseTests {
    static func issuesHaveError(_ issues: [ConfigIssue], key: String? = nil) -> Bool {
        issues.contains { issue in
            guard issue.severity == .error else { return false }
            if let key { return issue.key == key }
            return true
        }
    }

    static var all: [TestCase] {
        [
            TestCase("ConfigParse.defaultFilesAreClean") {
                for file in ConfigFile.allCases {
                    let text = defaultFileText(file)
                    expectNotNil(text, "default \(file.rawValue) should exist")
                    guard let text else { continue }
                    let issues = parseIssues(text: text, file: file)
                    expect(issues.isEmpty, "default \(file.rawValue) should have no issues: \(issues)")
                    expect(validateRoundTrip(text: text, file: file), "\(file.rawValue) roundtrip stable")
                }
            },
            TestCase("ConfigParse.defaultGeneralValues") {
                guard let text = defaultFileText(.general), let config = ConfigCodec.parseGeneral(text).value else {
                    expect(false, "general default parse failed"); return
                }
                expectEqual(config.trigger, "shift")
                expectEqual(config.holdMs, 250)
                expectEqual(config.settingsKey, "v")
                expectEqual(config.commitKey, "space")
                expectEqual(config.cancelKey, "escape")
                expectEqual(config.silenceMs, 1200)
                expectClose(config.silenceDb, -45.0, tolerance: 0.0001)
                expectEqual(config.maxDurationS, 60)
                expectEqual(config.inputDevice, "")
                expectEqual(config.language, "zh")
                expectEqual(config.partialIntervalMs, 900)
                expectClose(config.duckRatio, 0.2, tolerance: 0.0001)
                expectEqual(config.duckRampMs, 500)
            },
            TestCase("ConfigParse.missingFieldsUseDefaults") {
                let g = ConfigCodec.parseGeneral("hold_ms = 300").value
                expectEqual(g?.holdMs, 300)
                expectEqual(g?.trigger, "shift")
                expectEqual(g?.silenceMs, 1200)
                expectEqual(g?.duckRampMs, 500)
                let a = ConfigCodec.parseAsr("model = \"whisper-large-v3\"").value
                expectEqual(a?.model, "whisper-large-v3")
                expectEqual(a?.timeoutS, 60)
                expectEqual(a?.baseUrl, "https://api.openai.com/v1")
                let l = ConfigCodec.parseLlm("model = \"qwen\"").value
                expectEqual(l?.model, "qwen")
                expectEqual(l?.enabled, true)
                expectEqual(l?.maxTokens, 1024)
                expectNil(l?.temperature, "missing temperature stays absent")
                expectEqual(l?.style, "natural")
                let d = ConfigCodec.parseDebug("").value
                expectEqual(d?.enabled, false)
                expectEqual(d?.level, "info")
                expectEqual(d?.panelShowsTiming, true)
            },
            TestCase("ConfigParse.unknownFieldsWarnWithoutCrash") {
                let r = ConfigCodec.parseGeneral("hold_ms = 300\nmystery = 1\nanother = \"x\"")
                expectEqual(r.value?.holdMs, 300)
                let warnings = r.issues.filter { $0.severity == .warning }
                expectEqual(warnings.count, 2)
                expect(warnings.contains { $0.key == "mystery" && $0.message.contains("未知字段") })
                expect(!issuesHaveError(r.issues), "unknown fields must not be errors")
            },
            TestCase("ConfigParse.wrongTypeFallsBackToDefault") {
                let r = ConfigCodec.parseGeneral("hold_ms = \"fast\"\nduck_ratio = true")
                expectEqual(r.value?.holdMs, 250)
                expectClose(r.value?.duckRatio ?? 0, 0.2, tolerance: 0.0001)
                expect(issuesHaveError(r.issues, key: "hold_ms"))
                expect(issuesHaveError(r.issues, key: "duck_ratio"))
            },
            TestCase("ConfigParse.invalidTriggerFallsBackToShift") {
                let r = ConfigCodec.parseGeneral("trigger = \"caps_lock\"")
                expectEqual(r.value?.trigger, "shift")
                expect(issuesHaveError(r.issues, key: "trigger"))
            },
            TestCase("ConfigParse.outOfRangeValuesFallBack") {
                let r = ConfigCodec.parseGeneral("silence_ms = 0\nsilence_db = 3.0\nmax_duration_s = -1\npartial_interval_ms = -5\nduck_ratio = 1.5\nduck_ramp_ms = 0")
                expectEqual(r.value?.silenceMs, 1200)
                expectClose(r.value?.silenceDb ?? 0, -45.0, tolerance: 0.0001)
                expectEqual(r.value?.maxDurationS, 60)
                expectEqual(r.value?.partialIntervalMs, 900)
                expectClose(r.value?.duckRatio ?? 0, 0.2, tolerance: 0.0001)
                expectEqual(r.value?.duckRampMs, 500)
                for key in ["silence_ms", "silence_db", "max_duration_s", "partial_interval_ms", "duck_ratio", "duck_ramp_ms"] {
                    expect(issuesHaveError(r.issues, key: key), "expected error for \(key)")
                }
            },
            TestCase("ConfigParse.syntaxErrorReportsLineAndNoValue") {
                let r = ConfigCodec.parseGeneral("hold_ms = 250\n\nbroken = [")
                expectNil(r.value, "syntax error must yield nil so old config is kept")
                let error = r.issues.first { $0.severity == .error }
                expectNotNil(error)
                expectNotNil(error?.line, "parse error must carry line number")
                expect((error?.line ?? 0) >= 2, "line should point near the broken line, got \(String(describing: error?.line))")
                expectEqual(error?.file, "general.toml")
            },
            TestCase("ConfigParse.asrConfiguredSemantics") {
                let placeholder = ConfigCodec.parseAsr("base_url = \"https://api.openai.com/v1\"\nmodel = \"whisper-1\"\napi_key = \"sk-...\"").value
                expectEqual(placeholder?.isConfigured(env: [:]), false)
                let empty = ConfigCodec.parseAsr("api_key = \"\"").value
                expectEqual(empty?.isConfigured(env: [:]), false)
                let real = ConfigCodec.parseAsr("base_url = \"https://api.groq.com/openai/v1\"\nmodel = \"whisper-large-v3-turbo\"\napi_key = \"gsk_abc\"").value
                expectEqual(real?.isConfigured(env: [:]), true)
                let envBacked = ConfigCodec.parseAsr("api_key = \"sk-...\"\napi_key_env = \"MY_ASR_KEY\"").value
                expectEqual(envBacked?.isConfigured(env: [:]), false)
                expectEqual(envBacked?.isConfigured(env: ["MY_ASR_KEY": "real-key"]), true)
                expectEqual(envBacked?.resolvedAPIKey(env: ["MY_ASR_KEY": "real-key"]), "real-key")
                // api_key_env takes precedence when the env var exists; falls back to api_key otherwise.
                let both = ConfigCodec.parseAsr("api_key = \"inline\"\napi_key_env = \"K\"").value
                expectEqual(both?.resolvedAPIKey(env: ["K": "from-env"]), "from-env")
                expectEqual(both?.resolvedAPIKey(env: [:]), "inline")
            },
            TestCase("ConfigParse.llmTemperatureAndStyle") {
                let withTemp = ConfigCodec.parseLlm("temperature = 0.7").value
                expectEqual(withTemp?.temperature, 0.7)
                let cleared = ConfigCodec.parseLlm("temperature = 0.0").value
                expectEqual(cleared?.temperature, 0.0, "explicit zero must be preserved")
                let intTemp = ConfigCodec.parseLlm("temperature = 1").value
                expectEqual(intTemp?.temperature, 1.0)
                let badStyle = ConfigCodec.parseLlm("style = \"poetic\"")
                expectEqual(badStyle.value?.style, "natural")
                expect(issuesHaveError(badStyle.issues, key: "style"))
                let badType = ConfigCodec.parseLlm("temperature = \"hot\"")
                expectNil(badType.value?.temperature)
                expect(issuesHaveError(badType.issues, key: "temperature"))
                let customTooLong = ConfigCodec.parseLlm("custom_prompt = \"\(String(repeating: "字", count: 2005))\"")
                expect(customTooLong.issues.contains { $0.key == "custom_prompt" && $0.severity == .warning })
                let disabled = ConfigCodec.parseLlm("enabled = false\napi_key = \"sk-real\"").value
                expectEqual(disabled?.isConfigured(env: [:]), false)
                expectEqual(disabled?.mode, .off)
            },
            TestCase("ConfigParse.llmModeTiersAndLegacyEnabled") {
                let defaults = ConfigCodec.parseLlm("model = \"qwen\"")
                expectEqual(defaults.value?.mode, .finalOnly, "missing mode defaults to final tier")
                expectEqual(defaults.value?.enabled, true)
                let off = ConfigCodec.parseLlm("mode = \"off\"\napi_key = \"sk-real\"")
                expectEqual(off.value?.mode, .off)
                expectEqual(off.value?.isConfigured(env: [:]), false)
                let live = ConfigCodec.parseLlm("mode = \"live\"")
                expectEqual(live.value?.mode, .live)
                expectEqual(live.value?.enabled, true)
                // Legacy enabled = false maps to off when mode is absent...
                let legacyOff = ConfigCodec.parseLlm("enabled = false")
                expectEqual(legacyOff.value?.mode, .off)
                // ...but an explicit mode wins over the legacy flag.
                let explicitWins = ConfigCodec.parseLlm("enabled = false\nmode = \"live\"")
                expectEqual(explicitWins.value?.mode, .live)
                let invalid = ConfigCodec.parseLlm("mode = \"frequent\"")
                expectEqual(invalid.value?.mode, .finalOnly)
                expect(issuesHaveError(invalid.issues, key: "mode"))
            },
            TestCase("ConfigParse.replacementsValidation") {
                let valid = ConfigCodec.parseReplacements("""
                [[rule]]
                stage = "asr"
                pattern = "foo"
                replace = "Foo"

                [[rule]]
                stage = "llm"
                regex = "\\\\s+$"
                replace = ""
                """)
                expectEqual(valid.value?.rules.count, 2)
                expect(!issuesHaveError(valid.issues), "valid rules should have no errors: \(valid.issues)")

                let both = ConfigCodec.parseReplacements("""
                [[rule]]
                pattern = "a"
                regex = "a"
                replace = "b"
                """)
                expect(issuesHaveError(both.issues, key: "rule[0]"))
                expect(issuesHaveError(ConfigCodec.parseReplacements("[[rule]]\nreplace = \"x\"").issues, key: "rule[0]"))
                expect(issuesHaveError(ConfigCodec.parseReplacements("[[rule]]\nregex = \"([\"").issues, key: "rule[0]"))
                expect(issuesHaveError(ConfigCodec.parseReplacements("[[rule]]\nstage = \"post\"\npattern = \"x\"").issues, key: "rule[0]"))
                expect(issuesHaveError(ConfigCodec.parseReplacements("[[rule]]\npattern = \"\"\nreplace = \"x\"").issues, key: "rule[0]"))

                let dict = ConfigCodec.parseReplacements("""
                [[rule]]
                stage = "asr"
                pattern = "opentypeless"
                replace = "OpenTypeless"

                [[rule]]
                stage = "asr"
                pattern = "ot"
                replace = "OpenTypeless"

                [[rule]]
                stage = "llm"
                regex = "\\\\bfoo\\\\b"
                replace = "ignored-for-dictionary"
                """).value
                expectEqual(dict?.dictionaryTerms, ["OpenTypeless"])
            },
            TestCase("ConfigParse.roundTripAllDefaultsStable") {
                for file in ConfigFile.allCases {
                    guard let text = defaultFileText(file) else { expect(false, "missing \(file.rawValue)"); continue }
                    guard let once = ConfigCodec.reserialize(text, file: file.rawValue) else {
                        expect(false, "reserialize failed for \(file.rawValue)"); continue
                    }
                    guard let twice = ConfigCodec.reserialize(once, file: file.rawValue) else {
                        expect(false, "second reserialize failed for \(file.rawValue)"); continue
                    }
                    expectEqual(once, twice, "\(file.rawValue) serialize should be idempotent")
                }
            },
        ]
    }
}
