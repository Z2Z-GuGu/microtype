import Foundation

/// T5.4: replacement rules — literal/regex, two stages, ordering, 20ms budget, validation.
enum ReplacerTests {
    static func literal(_ pattern: String, _ replace: String, stage: String = "asr", caseSensitive: Bool = false, wholeWord: Bool = true) -> ReplacementRule {
        ReplacementRule(stage: stage, pattern: pattern, replace: replace, caseSensitive: caseSensitive, wholeWord: wholeWord)
    }

    static func regex(_ regex: String, _ replace: String, stage: String = "asr", caseSensitive: Bool = false, wholeWord: Bool = true) -> ReplacementRule {
        ReplacementRule(stage: stage, regex: regex, replace: replace, caseSensitive: caseSensitive, wholeWord: wholeWord)
    }

    static var all: [TestCase] {
        [
            TestCase("Replacer.literalWholeWordAndCaseInsensitive") {
                let replacer = Replacer(rules: [literal("microtype", "Microtype")])
                expectEqual(replacer.apply("i love microtype", stage: .asr), "i love Microtype")
                expectEqual(replacer.apply("MICROTYPE", stage: .asr), "Microtype")
                expectEqual(replacer.apply("microtypes", stage: .asr), "microtypes", "whole_word blocks partial word")
                expectEqual(replacer.apply("concatenate", stage: .asr), "concatenate")
                expectEqual(replacer.apply("用microtype输入", stage: .asr), "用Microtype输入", "CJK neighbors are word boundaries")
                expectEqual(replacer.apply("micro-type", stage: .asr), "micro-type")
                expectEqual(replacer.apply("microtype, microtype.", stage: .asr), "Microtype, Microtype.")
            },

            TestCase("Replacer.caseSensitiveAndWholeWordDisabled") {
                let sensitive = Replacer(rules: [literal("Foo", "Bar", caseSensitive: true)])
                expectEqual(sensitive.apply("Foo foo FOO", stage: .asr), "Bar foo FOO")

                let looseWord = Replacer(rules: [literal("cat", "dog", wholeWord: false)])
                expectEqual(looseWord.apply("concatenate cat", stage: .asr), "condogenate dog")
            },

            TestCase("Replacer.literalTreatsReplacementDollarLiterally") {
                let replacer = Replacer(rules: [literal("x", "$1\\n")])
                expectEqual(replacer.apply("x x", stage: .asr), "$1\\n $1\\n")
            },

            TestCase("Replacer.regexWithCaptureGroupsAndAlternation") {
                let cleanup = Replacer(rules: [regex("(呃|嗯|那个)", "", wholeWord: false)])
                expectEqual(cleanup.apply("嗯我觉得那个不错", stage: .asr), "我觉得不错")

                let date = Replacer(rules: [regex("(\\d{4})-(\\d{2})-(\\d{2})", "$3/$2/$1")])
                expectEqual(date.apply("日期 2026-12-22 结束", stage: .asr), "日期 22/12/2026 结束")
            },

            TestCase("Replacer.stagesAreIsolated") {
                let replacer = Replacer(rules: [
                    literal("A", "ASR", stage: "asr"),
                    literal("A", "LLM", stage: "llm"),
                ])
                expectEqual(replacer.apply("A", stage: .asr), "ASR")
                expectEqual(replacer.apply("A", stage: .llm), "LLM")
                expectEqual(replacer.apply("ASR", stage: .llm), "ASR", "asr-stage rule does not rerun on llm stage")
            },

            TestCase("Replacer.rulesRunInFileOrderWithoutBacktracking") {
                let chain = Replacer(rules: [
                    literal("a", "b", wholeWord: false),
                    literal("b", "c", wholeWord: false),
                ])
                expectEqual(chain.apply("a", stage: .asr), "c", "later rules see earlier output")

                let noBacktrack = Replacer(rules: [
                    literal("b", "c", wholeWord: false),
                    literal("a", "b", wholeWord: false),
                ])
                expectEqual(noBacktrack.apply("a", stage: .asr), "b", "earlier rules are not revisited")

                let nonOverlapping = Replacer(rules: [literal("aa", "a", wholeWord: false)])
                expectEqual(nonOverlapping.apply("aaaa", stage: .asr), "aa", "a single rule never re-matches its own output")
            },

            TestCase("Replacer.invalidRulesReportedAndSkipped") {
                let both = ReplacementRule(stage: "asr", pattern: "a", regex: "a", replace: "b")
                expect(both.validationError()?.contains("不能同时") == true)
                let badRegex = ReplacementRule(stage: "asr", regex: "([", replace: "b")
                expect(badRegex.validationError()?.contains("regex") == true)
                let badStage = ReplacementRule(stage: "wat", pattern: "a", replace: "b")
                expect(badStage.validationError()?.contains("stage") == true)

                let valid = literal("ok", "OK")
                let replacer = Replacer(rules: [both, badRegex, valid])
                expectEqual(replacer.rules.count, 1, "only the valid rule stays active")
                let errors = replacer.update(rules: [both, badRegex, valid, badStage])
                expectEqual(errors.count, 3)
                expectEqual(replacer.rules.count, 1)
                expectEqual(replacer.apply("ok", stage: .asr), "OK", "valid rule still applies")
            },

            TestCase("Replacer.emptyInputAndNoRulesAreNoOps") {
                let replacer = Replacer(rules: [literal("a", "b", wholeWord: false)])
                expectEqual(replacer.apply("", stage: .asr), "")
                expectEqual(replacer.apply("", stage: .llm), "")
                let empty = Replacer()
                expectEqual(empty.apply("unchanged", stage: .asr), "unchanged")
            },

            TestCase("Replacer.budgetStopsRemainingRulesAfter20ms") {
                var ticks = 0
                // apply() calls now() once at start, then before each rule: 0ms, 5ms, 25ms, ...
                let times: [Double] = [0.0, 0.005, 0.025, 0.030]
                let replacer = Replacer(
                    rules: [
                        literal("a", "1", wholeWord: false),
                        literal("a", "2", wholeWord: false),
                        literal("a", "3", wholeWord: false),
                    ],
                    budgetMs: 20,
                    now: {
                        let value = times[min(ticks, times.count - 1)]
                        ticks += 1
                        return value
                    }
                )
                // Rule 0 runs at 5ms (<=20ms); rule 1 check at 25ms breaks before running rule 1/2.
                expectEqual(replacer.apply("a", stage: .asr), "1")
            },

            TestCase("Replacer.updateReplacesActiveRuleSet") {
                let replacer = Replacer(rules: [literal("a", "1", wholeWord: false)])
                expectEqual(replacer.apply("a", stage: .asr), "1")
                let errors = replacer.update(rules: [literal("a", "2", stage: "llm", wholeWord: false)])
                expect(errors.isEmpty)
                expectEqual(replacer.apply("a", stage: .asr), "a")
                expectEqual(replacer.apply("a", stage: .llm), "2")
            },
        ]
    }
}
