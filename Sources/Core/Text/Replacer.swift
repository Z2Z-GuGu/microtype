import Foundation

struct ReplacementRuleError: Error, Equatable, CustomStringConvertible {
    let index: Int
    let message: String

    var description: String { "rule[\(index)]: \(message)" }
}

/// Applies `replacements.toml` rules in file order with a total time budget (default 20ms).
/// Rules are precompiled into regular expressions; invalid rules are rejected and reported
/// (never silently dropped without a log line).
final class Replacer: TextReplacing {
    struct CompiledRule {
        let stage: ReplacementStage
        let regex: NSRegularExpression
        let replace: String
        let isRegex: Bool

        func apply(to text: String) -> String {
            let ns = text as NSString
            let full = NSRange(location: 0, length: ns.length)
            let matches = regex.matches(in: text, options: [], range: full)
            guard !matches.isEmpty else { return text }
            var result = ""
            result.reserveCapacity(ns.length)
            var cursor = 0
            for match in matches {
                let range = match.range
                if range.location < cursor { continue }
                result += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
                if isRegex {
                    result += regex.replacementString(for: match, in: text, offset: 0, template: replace)
                } else {
                    result += replace
                }
                cursor = range.location + range.length
            }
            if cursor < ns.length {
                result += ns.substring(from: cursor)
            }
            return result
        }
    }

    /// Literal-word boundaries treat ASCII word characters as the word body, so a pattern
    /// embedded next to CJK text ("用microtype输入") still counts as a whole word while
    /// "microtypes" does not.
    static let wholeWordPrefix = "(?<![A-Za-z0-9_])"
    static let wholeWordSuffix = "(?![A-Za-z0-9_])"

    private(set) var rules: [CompiledRule] = []
    private let budgetMs: Double
    private let now: () -> Double

    init(
        rules: [ReplacementRule] = [],
        budgetMs: Double = 20,
        now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.budgetMs = budgetMs
        self.now = now
        update(rules: rules)
    }

    /// Recompiles all rules. Returns the errors for invalid rules (valid rules stay active).
    @discardableResult
    func update(rules newRules: [ReplacementRule]) -> [ReplacementRuleError] {
        var compiled: [CompiledRule] = []
        var errors: [ReplacementRuleError] = []
        for (index, rule) in newRules.enumerated() {
            do {
                compiled.append(try Self.compile(rule))
            } catch let error as ReplacementRuleError {
                let failure = ReplacementRuleError(index: index, message: error.message)
                errors.append(failure)
                Log.shared.event(.error, .text, "replacement_rule_invalid", fields: [
                    ("index", String(index)),
                    ("message", error.message),
                ])
            } catch {
                let failure = ReplacementRuleError(index: index, message: error.localizedDescription)
                errors.append(failure)
                Log.shared.event(.error, .text, "replacement_rule_invalid", fields: [
                    ("index", String(index)),
                ])
            }
        }
        self.rules = compiled
        return errors
    }

    static func compile(_ rule: ReplacementRule) throws -> CompiledRule {
        if let error = rule.validationError() {
            throw ReplacementRuleError(index: 0, message: error)
        }
        let stage = ReplacementStage(rawValue: rule.stage) ?? .asr
        let pattern: String
        let isRegex: Bool
        if let regex = rule.regex {
            pattern = regex
            isRegex = true
        } else if let literal = rule.pattern {
            let escaped = NSRegularExpression.escapedPattern(for: literal)
            pattern = rule.wholeWord
                ? wholeWordPrefix + escaped + wholeWordSuffix
                : escaped
            isRegex = false
        } else {
            throw ReplacementRuleError(index: 0, message: "必须填写 pattern 或 regex 之一")
        }
        let options: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
        do {
            let regex = try NSRegularExpression(pattern: pattern, options: options)
            return CompiledRule(stage: stage, regex: regex, replace: rule.replace, isRegex: isRegex)
        } catch {
            throw ReplacementRuleError(index: 0, message: "regex 无法编译: \(error.localizedDescription)")
        }
    }

    func apply(_ text: String, stage: ReplacementStage) -> String {
        guard !text.isEmpty, !rules.isEmpty else { return text }
        let started = now()
        var result = text
        for (index, rule) in rules.enumerated() where rule.stage == stage {
            if budgetMs > 0, (now() - started) * 1000.0 > budgetMs {
                Log.shared.event(.warn, .text, "replacer_budget_exceeded", fields: [
                    ("stage", stage.rawValue),
                    ("skipped_from_rule", String(index)),
                    ("budget_ms", String(format: "%.0f", budgetMs)),
                ])
                break
            }
            result = rule.apply(to: result)
        }
        return result
    }
}
