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

/// Validates and normalizes caret rectangles returned by text clients. Apple explicitly allows
/// reversed rectangles (negative width/height) for right-to-left text, and some clients return
/// zero or off-screen garbage while a window is moving. Invalid rects must never be fed to the
/// panel layout (that lands the panel in a screen corner).
enum CaretGeometry {
    static func normalized(_ rect: NSRect, screenFrames: [NSRect]) -> NSRect? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite else { return nil }
        let standardized = rect.standardized
        guard standardized.height > 0, standardized.width >= 0 else { return nil }
        guard !screenFrames.isEmpty else { return standardized }
        let union = screenFrames.reduce(NSRect.null) { partial, frame in
            partial.isNull ? frame : partial.union(frame)
        }
        let probe = NSPoint(x: standardized.midX, y: standardized.midY)
        let expanded = union.insetBy(dx: -2, dy: -2)
        guard expanded.contains(probe) || standardized.intersects(union) else { return nil }
        return standardized
    }

    /// Last-resort anchor when no text client can report a caret: the pointer location.
    @MainActor
    static func mouseFallback() -> NSRect {
        let point = NSEvent.mouseLocation
        return NSRect(x: point.x, y: point.y, width: 1, height: 18)
    }
}

/// Adapts the IMK client object (`IMKTextInput` / `NSTextInputClient`) to `TextInserting`.
@MainActor
final class ClientBridge: TextInserting {
    /// Strong on purpose: some IMK clients hand over a temporary proxy in `activateServer`,
    /// and a weak reference can vanish before the first hold-key recording starts.
    var client: AnyObject?

    func cursorRect() -> NSRect? {
        let screens = NSScreen.screens.map { $0.frame }
        if let input = client as? IMKTextInput {
            let selected = input.selectedRange()
            let index = selected.location == NSNotFound ? 0 : selected.location
            var candidates: [NSRect] = []
            candidates.append(input.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil))
            if index != 0 {
                candidates.append(input.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil))
            }
            var lineRect = NSRect.zero
            _ = input.attributes(forCharacterIndex: index, lineHeightRectangle: &lineRect)
            candidates.append(lineRect)
            if index != 0 {
                lineRect = .zero
                _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &lineRect)
                candidates.append(lineRect)
            }
            for candidate in candidates {
                if let rect = CaretGeometry.normalized(candidate, screenFrames: screens) { return rect }
            }
        }
        if let textClient = client as? NSTextInputClient {
            let selected = textClient.selectedRange()
            let index = selected.location == NSNotFound ? 0 : selected.location
            var candidates: [NSRect] = []
            candidates.append(textClient.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil))
            if index != 0 {
                candidates.append(textClient.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil))
            }
            for candidate in candidates {
                if let rect = CaretGeometry.normalized(candidate, screenFrames: screens) { return rect }
            }
        }
        return CaretGeometry.mouseFallback()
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
