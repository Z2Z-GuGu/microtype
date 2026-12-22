import Foundation

enum ReplacementStage: String, Sendable {
    case asr
    case llm
}

/// Applies `replacements.toml` rules to ASR or LLM output.
protocol TextReplacing: AnyObject {
    func apply(_ text: String, stage: ReplacementStage) -> String
}

/// Used until the real rule engine is wired (and when no rules are configured).
final class NoopReplacer: TextReplacing {
    func apply(_ text: String, stage: ReplacementStage) -> String { text }
}
