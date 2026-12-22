import AppKit
import InputMethodKit

/// Grapheme-safe splitting for long commits (default 2000 characters per chunk).
enum TextChunker {
    static let defaultLimit = 2000

    static func chunks(_ text: String, limit: Int = defaultLimit) -> [String] {
        guard !text.isEmpty else { return [] }
        let safeLimit = max(1, limit)
        guard text.count > safeLimit else { return [text] }
        var result: [String] = []
        var current = String()
        current.reserveCapacity(safeLimit)
        for character in text {
            current.append(character)
            if current.count >= safeLimit {
                result.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Abstraction over the focused client used for caret positioning and text insertion.
@MainActor
protocol TextInserting: AnyObject {
    func cursorRect() -> NSRect?
    func insert(_ text: String, replacementRange: NSRange)
}

struct CommitOutcome: Equatable, Sendable {
    let chunks: Int
    let chars: Int
}

enum TextCommitter {
    /// Inserts text via `insertText(_:replacementRange:)` (replaces selection, otherwise inserts).
    /// Text longer than 2000 characters is split into chunks with a main-actor yield in between.
    @MainActor
    static func commit(text: String, to target: TextInserting?) async -> CommitOutcome {
        let chunks = TextChunker.chunks(text)
        guard let target, !chunks.isEmpty else {
            return CommitOutcome(chunks: 0, chars: text.count)
        }
        for (index, chunk) in chunks.enumerated() {
            target.insert(chunk, replacementRange: NSRange(location: NSNotFound, length: 0))
            if index < chunks.count - 1 {
                await Task.yield()
            }
        }
        return CommitOutcome(chunks: chunks.count, chars: text.count)
    }
}

/// Adapts the IMK client object (`IMKTextInput` / `NSTextInputClient`) to `TextInserting`.
@MainActor
final class ClientBridge: TextInserting {
    weak var client: AnyObject?

    func cursorRect() -> NSRect? {
        if let input = client as? IMKTextInput {
            let selected = input.selectedRange()
            let range = selected.location == NSNotFound ? NSRange(location: NSNotFound, length: 0) : selected
            let rect = input.firstRect(forCharacterRange: range, actualRange: nil)
            return (rect.width > 0 || rect.height > 0) ? rect : nil
        }
        if let textClient = client as? NSTextInputClient {
            let selected = textClient.selectedRange()
            let range = selected.location == NSNotFound ? NSRange(location: NSNotFound, length: 0) : selected
            let rect = textClient.firstRect(forCharacterRange: range, actualRange: nil)
            return (rect.width > 0 || rect.height > 0) ? rect : nil
        }
        return nil
    }

    func insert(_ text: String, replacementRange: NSRange) {
        if let input = client as? IMKTextInput {
            input.insertText(text, replacementRange: replacementRange)
            return
        }
        if let textClient = client as? NSTextInputClient {
            textClient.insertText(text, replacementRange: replacementRange)
        }
    }
}
