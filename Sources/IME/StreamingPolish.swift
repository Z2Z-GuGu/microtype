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

/// Splits a live transcript into speakable chunks that are stable enough to send to the LLM:
/// strong sentence punctuation always ends a chunk; comma-like punctuation ends a chunk only
/// after enough text has accumulated. The remaining unfinished suffix stays as `tail`.
enum SegmentSplitter {
    static let strongBoundaries: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "\n"]
    static let weakBoundaries: Set<Character> = ["，", ",", "、", "：", ":"]
    static let minWeakUnits: CGFloat = 4

    static func split(_ text: String) -> (segments: [String], tail: String) {
        var segments: [String] = []
        var current = ""
        var units: CGFloat = 0
        for character in text {
            current.append(character)
            if character == "\n" {
                if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    segments.append(current)
                }
                current = ""
                units = 0
                continue
            }
            if strongBoundaries.contains(character) {
                if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    segments.append(current)
                }
                current = ""
                units = 0
                continue
            }
            if weakBoundaries.contains(character) {
                if units >= minWeakUnits {
                    if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        segments.append(current)
                    }
                    current = ""
                    units = 0
                }
                continue
            }
            units += unitWidth(character)
        }
        return (segments, current)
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

/// Removes the raw text that was already committed by streaming partial commits from a fresh
/// (possibly revised) ASR transcript. Comparison ignores punctuation/whitespace and ASCII case
/// so final ASR punctuation changes do not duplicate the committed prefix.
enum CommittedPrefix {
    private static let leadingPunctuation: Set<Character> = ["，", ",", "、", "。", "；", ";", "：", ":", "！", "!", "？", "?"]

    static func strip(_ transcript: String, committed: [String]) -> String {
        guard !committed.isEmpty else { return transcript }
        let prefix = committed.joined()
        guard !prefix.isEmpty else { return transcript }
        if transcript.hasPrefix(prefix) {
            return trimLeadingPunctuation(String(transcript.dropFirst(prefix.count)))
        }

        var index = transcript.startIndex
        var matched = true
        for character in prefix {
            guard let target = normalized(character) else { continue }
            var found = false
            while index < transcript.endIndex {
                let candidate = transcript[index]
                index = transcript.index(after: index)
                guard let value = normalized(candidate) else { continue }
                if value == target {
                    found = true
                    break
                }
                matched = false
                break
            }
            if !matched || !found {
                matched = false
                break
            }
        }
        if matched {
            return trimLeadingPunctuation(String(transcript[index...]))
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

struct PolishSegment: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case pending
        case polishing
        case polished
    }

    let id: Int
    var raw: String
    var polished: String?
    var status: Status
}

/// Live recording state for incremental LLM polishing:
/// - `committed` holds raw segments already inserted into the target app via Space.
/// - `segments` are complete chunks aligned to the latest partial transcript.
/// - `tail` is the still-growing unfinished suffix (displayed plain, with the "_" cursor).
struct StreamingPolishState: Equatable, Sendable {
    private(set) var committed: [String] = []
    private(set) var segments: [PolishSegment] = []
    private(set) var tail: String = ""
    private(set) var failed = false
    private var nextID = 1

    var committedSegments: [String] { committed }

    /// Uncommitted raw transcript (segments + tail) as currently known.
    var remainingRaw: String {
        segments.map(\.raw).joined() + tail
    }

    /// Number of leading segments whose LLM result is complete (contiguous prefix only).
    var polishedPrefixCount: Int {
        guard !failed else { return 0 }
        var count = 0
        for segment in segments {
            if segment.status == .polished, let polished = segment.polished, !polished.isEmpty {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    var optimizedText: String {
        let count = polishedPrefixCount
        guard count > 0 else { return "" }
        return TextJoiner.join(segments.prefix(count).map { $0.polished ?? $0.raw })
    }

    var pendingText: String {
        if failed { return remainingRaw }
        let count = polishedPrefixCount
        guard count < segments.count || !tail.isEmpty else { return "" }
        return segments.dropFirst(count).map(\.raw).joined() + tail
    }

    var display: (optimized: String, pending: String) {
        (optimizedText, pendingText)
    }

    /// Aligns existing polished segments with a fresh partial transcript and extracts new
    /// complete segments for the LLM queue.
    mutating func ingest(transcript: String, allowSegmentation: Bool) {
        if failed || !allowSegmentation {
            let remaining = CommittedPrefix.strip(transcript, committed: committed)
            segments = []
            tail = remaining
            return
        }
        let remaining = CommittedPrefix.strip(transcript, committed: committed)
        var matched: [PolishSegment] = []
        var cursor = remaining.startIndex
        for segment in segments {
            if remaining[cursor...].hasPrefix(segment.raw) {
                matched.append(segment)
                cursor = remaining.index(cursor, offsetBy: segment.raw.count)
            } else {
                break
            }
        }
        if matched.count != segments.count {
            segments = matched
        }
        let rest = String(remaining[cursor...])
        let split = SegmentSplitter.split(rest)
        for raw in split.segments {
            segments.append(PolishSegment(id: nextID, raw: raw, polished: nil, status: .pending))
            nextID += 1
        }
        tail = split.tail
    }

    /// Marks the next unpolished segment as in flight and returns it (at most one at a time).
    mutating func nextPendingToPolish() -> PolishSegment? {
        guard !failed, !segments.contains(where: { $0.status == .polishing }) else { return nil }
        guard let index = segments.firstIndex(where: { $0.status == .pending }) else { return nil }
        segments[index].status = .polishing
        return segments[index]
    }

    /// Applies a completed LLM result. Returns false when the segment was revised away.
    @discardableResult
    mutating func markPolished(id: Int, text: String) -> Bool {
        guard !failed, let index = segments.firstIndex(where: { $0.id == id }) else { return false }
        segments[index].polished = text
        segments[index].status = .polished
        return true
    }

    mutating func markFailed() {
        guard !failed else { return }
        let remaining = remainingRaw
        failed = true
        segments = []
        tail = remaining
    }

    /// Removes and returns the contiguous polished prefix for a Space partial commit.
    mutating func takePolishedPrefix() -> (text: String, raws: [String])? {
        let count = polishedPrefixCount
        guard count > 0 else { return nil }
        let taken = Array(segments.prefix(count))
        segments.removeFirst(count)
        committed.append(contentsOf: taken.map(\.raw))
        return (TextJoiner.join(taken.map { $0.polished ?? $0.raw }), taken.map(\.raw))
    }

    /// Release/cancel: stop live streaming but keep the committed raw prefix for final ASR.
    mutating func endLive() {
        segments = []
        tail = ""
        failed = false
    }

    mutating func reset() {
        committed = []
        segments = []
        tail = ""
        failed = false
        nextID = 1
    }

    static func remainder(of transcript: String, committed: [String]) -> String {
        CommittedPrefix.strip(transcript, committed: committed)
    }
}
