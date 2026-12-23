import Foundation

/// Joins text fragments with a single space only where two ASCII word characters would otherwise
/// run together (e.g. English segments from the LLM); CJK fragments stay glued.
enum TextJoiner {
    static func join(_ parts: [String]) -> String {
        var result = ""
        for part in parts where !part.isEmpty {
            if needsSpace(between: result, and: part) {
                result += " "
            }
            result += part
        }
        return result
    }

    static func joinPair(_ left: String, _ right: String) -> String {
        join([left, right])
    }

    private static func needsSpace(between left: String, and right: String) -> Bool {
        guard let last = left.last, let first = right.first else { return false }
        let leftIsWord: Bool = {
            guard last.isASCII else { return false }
            return last.isLetter || last.isNumber || ".,!?;:".contains(last)
        }()
        let rightIsWord = first.isASCII && (first.isLetter || first.isNumber)
        return leftIsWord && rightIsWord
    }
}

/// Removes the raw text that was already committed by streaming partial commits from a fresh
/// (possibly revised) ASR transcript. Comparison ignores punctuation/whitespace and ASCII case
/// so final ASR punctuation changes do not duplicate the committed prefix.
enum CommittedPrefix {
    private static let leadingPunctuation: Set<Character> = ["，", ",", "、", "。", "；", ";", "：", ":", "！", "!", "？", "?"]

    static func strip(_ transcript: String, committed: [String]) -> String {
        guard !committed.isEmpty else { return transcript }
        let prefix = committed.joined()
        guard !prefix.isEmpty else { return transcript }
        if let remainder = remainderAfterMatching(prefix: prefix, in: transcript) {
            return trimLeadingPunctuation(remainder)
        }

        // Fallback: drop roughly as many meaningful characters as were committed, but never
        // swallow an unrelated transcript entirely (keeps the user's text visible).
        let targetCount = prefix.filter { normalized($0) != nil }.count
        let totalCount = transcript.filter { normalized($0) != nil }.count
        guard targetCount < totalCount else { return transcript }
        var count = 0
        var fallbackIndex = transcript.startIndex
        while fallbackIndex < transcript.endIndex && count < targetCount {
            if normalized(transcript[fallbackIndex]) != nil { count += 1 }
            fallbackIndex = transcript.index(after: fallbackIndex)
        }
        return trimLeadingPunctuation(String(transcript[fallbackIndex...]))
    }

    /// Returns the text after `prefix` when `transcript` starts with it, comparing meaningful
    /// characters only (punctuation/whitespace/ASCII case insensitive). Returns nil when the
    /// transcript no longer begins with the prefix (e.g. ASR revised earlier words).
    static func remainderAfterMatching(prefix: String, in transcript: String) -> String? {
        if prefix.isEmpty { return transcript }
        if transcript.hasPrefix(prefix) {
            return String(transcript.dropFirst(prefix.count))
        }
        var transcriptIndex = transcript.startIndex
        var lastMatchedEnd: String.Index?
        for character in prefix {
            guard let target = normalized(character) else { continue }
            var matched = false
            while transcriptIndex < transcript.endIndex {
                let candidate = transcript[transcriptIndex]
                transcriptIndex = transcript.index(after: transcriptIndex)
                guard let value = normalized(candidate) else { continue }
                if value == target {
                    matched = true
                    lastMatchedEnd = transcriptIndex
                    break
                }
                return nil
            }
            if !matched { return nil }
        }
        guard let end = lastMatchedEnd else { return transcript }
        return String(transcript[end...])
    }

    static func trimLeadingPunctuation(_ text: String) -> String {
        var index = text.startIndex
        var skippedPunctuation = false
        while index < text.endIndex {
            let character = text[index]
            if leadingPunctuation.contains(character) {
                skippedPunctuation = true
                index = text.index(after: index)
                continue
            }
            if skippedPunctuation && character.isWhitespace {
                index = text.index(after: index)
                continue
            }
            break
        }
        return String(text[index...])
    }

    static func normalized(_ character: Character) -> Character? {
        if character.isWhitespace { return nil }
        if let scalar = character.unicodeScalars.first {
            let ignored = CharacterSet.punctuationCharacters.union(.symbols)
            if ignored.contains(scalar) { return nil }
        }
        if character.isASCII {
            return Character(String(character).lowercased())
        }
        return character
    }
}

/// Coalescing policy for live LLM polishing during recording: at most one request per
/// `minIntervalMs` (continuous speech is merged into a single request carrying the whole raw
/// transcript), and only once at least `minInitialUnits` of transcript exist (first request) or
/// `minNewUnits` of new meaningful characters accumulated since the previous request.
struct LivePolishPolicy: Equatable, Sendable {
    var minIntervalMs: Double = 2_000
    var minInitialUnits: CGFloat = 3
    var minNewUnits: CGFloat = 3

    static let `default` = LivePolishPolicy()
}

/// Live LLM polish state for one recording session.
///
/// Instead of polishing tiny punctuation-delimited segments, every request sends the **entire**
/// uncommitted raw transcript (all pre-optimization original text) to the LLM. The returned
/// polished text replaces the previously highlighted prefix, so revisions to earlier words are
/// reflected as soon as the next request completes.
/// - `raw`: uncommitted raw transcript (committed raw prefixes stripped).
/// - `polishedRaw` / `polishedText`: last applied LLM result and the raw snapshot it belongs to.
///   The highlighted part is shown only while `raw` still starts with `polishedRaw`.
/// - `committed`: raw segments already inserted into the target app via Space.
struct StreamingPolishState: Equatable, Sendable {
    private(set) var committed: [String] = []
    private(set) var raw: String = ""
    private(set) var polishedRaw: String = ""
    private(set) var polishedText: String = ""
    private(set) var failed = false
    private var lastRequestedRaw: String = ""
    private var lastRequestAtMs: Double = -.infinity

    var committedSegments: [String] { committed }
    var remainingRaw: String { raw }

    /// Uncommitted raw transcript (segments + tail) as currently known.
    var hasOptimizedPrefix: Bool { !display.optimized.isEmpty }

    var display: (optimized: String, pending: String) {
        guard !failed, !polishedRaw.isEmpty, !polishedText.isEmpty,
              let remainder = CommittedPrefix.remainderAfterMatching(prefix: polishedRaw, in: raw)
        else {
            return ("", raw)
        }
        return (polishedText, CommittedPrefix.trimLeadingPunctuation(remainder))
    }

    var optimizedText: String { display.optimized }
    var pendingText: String { display.pending }

    /// Aligns the live state with a fresh partial transcript.
    mutating func ingest(transcript: String, atMs: Double) {
        let remaining = CommittedPrefix.strip(transcript, committed: committed)
        guard remaining != raw else { return }
        raw = remaining
        _ = atMs
    }

    /// Returns the full raw transcript when the coalescing policy allows a new request.
    /// At most one request may be in flight (the caller enforces that by not calling while a
    /// request task is active).
    mutating func nextRequest(nowMs: Double, policy: LivePolishPolicy = .default) -> String? {
        guard !failed, !raw.isEmpty, raw != lastRequestedRaw else { return nil }
        guard nowMs - lastRequestAtMs >= policy.minIntervalMs else { return nil }
        let total = Self.units(raw)
        guard total >= policy.minInitialUnits else { return nil }
        if !lastRequestedRaw.isEmpty,
           let remainder = CommittedPrefix.remainderAfterMatching(prefix: lastRequestedRaw, in: raw) {
            let added = Self.units(remainder)
            guard added >= policy.minNewUnits else { return nil }
        }
        return raw
    }

    mutating func markRequestStarted(raw: String, atMs: Double) {
        lastRequestedRaw = raw
        lastRequestAtMs = atMs
    }

    /// Applies a completed LLM result. Returns false when the transcript was revised so the
    /// result no longer matches the beginning of the current raw text (stale result is dropped,
    /// keeping any older still-matching highlight until the next request refreshes it).
    @discardableResult
    mutating func applyResult(requestRaw: String, text: String) -> Bool {
        guard !failed, !requestRaw.isEmpty else { return false }
        guard CommittedPrefix.remainderAfterMatching(prefix: requestRaw, in: raw) != nil else {
            return false
        }
        polishedRaw = requestRaw
        polishedText = text
        return true
    }

    mutating func markFailed() {
        guard !failed else { return }
        failed = true
        polishedRaw = ""
        polishedText = ""
        lastRequestedRaw = raw
    }

    /// Removes and returns the highlighted prefix for a Space partial commit together with the
    /// raw text it covers; the remaining raw text stays live.
    mutating func takePolishedPrefix() -> (text: String, raws: [String])? {
        let shown = display
        guard !shown.optimized.isEmpty else { return nil }
        let optimized = shown.optimized
        let remainder = shown.pending
        let rawPrefixLength = raw.count - remainder.count
        let rawPrefix = String(raw.prefix(rawPrefixLength))
        committed.append(rawPrefix)
        raw = remainder
        polishedRaw = ""
        polishedText = ""
        lastRequestedRaw = ""
        return (optimized, [rawPrefix])
    }

    /// Release/cancel: stop live streaming but keep the committed raw prefix for final ASR.
    mutating func endLive() {
        raw = ""
        polishedRaw = ""
        polishedText = ""
        failed = false
        lastRequestedRaw = ""
    }

    mutating func reset() {
        committed = []
        raw = ""
        polishedRaw = ""
        polishedText = ""
        failed = false
        lastRequestedRaw = ""
        lastRequestAtMs = -.infinity
    }

    static func remainder(of transcript: String, committed: [String]) -> String {
        CommittedPrefix.strip(transcript, committed: committed)
    }

    static func units(_ text: String) -> CGFloat {
        var total: CGFloat = 0
        for character in text {
            total += unitWidth(character)
        }
        return total
    }

    static func unitWidth(_ character: Character) -> CGFloat {
        if character.isWhitespace { return 0 }
        let scalar = character.unicodeScalars.first?.value ?? 0
        let ignored = CharacterSet.punctuationCharacters.union(.symbols)
        if let first = character.unicodeScalars.first, ignored.contains(first) {
            return 0
        }
        return scalar > 0x2E80 ? 1.0 : 0.56
    }
}
