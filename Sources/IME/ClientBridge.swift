import AppKit
import ApplicationServices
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

/// Appends one line per caret lookup to `~/Library/Logs/Microtype/caret.log` so positioning
/// problems in real host apps can be diagnosed from the raw client replies.
enum CaretTrace {
    private static let url: URL = AppPaths.logDir().appendingPathComponent("caret.log")

    static func write(_ parts: [String]) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber, size.intValue > 128 * 1024 {
            try? FileManager.default.removeItem(at: url)
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        let data = Data(("\(stamp) app=\(app) " + parts.joined(separator: " ") + "\n").utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        } else {
            try? data.write(to: url)
        }
    }
}

/// Fallback caret provider: queries the system-wide focused UI element through Accessibility
/// (`AXSelectedTextRange` + `AXBoundsForRange`). Used only when the IMK client cannot report a
/// usable caret rect. Returns nil quickly when Accessibility permission is not granted; every
/// call has a short messaging timeout so a hung target app cannot stall the IME.
enum AccessibilityCaret {
    static let messagingTimeout: Float = 0.12

    static func caretRect(screenFrames: [NSRect]) -> NSRect? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, messagingTimeout)
        guard let focusedValue = copyAttribute(system, kAXFocusedUIElementAttribute),
              CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return nil }
        let focused = unsafeDowncast(focusedValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focused, messagingTimeout)
        let elementFrame = frame(of: focused)
        guard let rangeValue = copyAttribute(focused, kAXSelectedTextRangeAttribute),
              let range = cfRange(from: rangeValue) else { return nil }
        let caretEnd = range.location + max(0, range.length)
        var probes: [CFRange] = [
            CFRange(location: caretEnd, length: 0),
            CFRange(location: max(0, caretEnd - 1), length: 1),
            CFRange(location: range.location, length: max(1, range.length)),
        ]
        if caretEnd == 0 {
            probes = [CFRange(location: 0, length: 1), CFRange(location: 0, length: 0)]
        }
        for probe in probes {
            guard let axRect = boundsForRange(focused, range: probe) else { continue }
            let cocoa = cocoaRect(fromAX: axRect)
            guard let valid = CaretGeometry.normalized(cocoa, screenFrames: screenFrames) else { continue }
            if isCaretLike(valid, probe: probe, elementFrame: elementFrame) {
                return valid
            }
        }
        return nil
    }

    /// A caret probe may include one character, so its rect must look like a single line
    /// fragment, not the whole text field/view frame that empty fields and web areas often
    /// return for range (0, 1). Anchoring to such a frame lands the panel at the window's
    /// top-left corner.
    static func isCaretLike(_ rect: NSRect, probe: CFRange, elementFrame: NSRect?) -> Bool {
        guard rect.height >= 4, rect.height <= 120 else { return false }
        let maxWidth: CGFloat = probe.length <= 1 ? 80 : 600
        guard rect.width >= 0, rect.width <= maxWidth else { return false }
        if let frame = elementFrame, frame.width > 1, frame.height > 1 {
            let nearLeft = abs(rect.minX - frame.minX) < 2
            let nearTop = abs(rect.maxY - frame.maxY) < 3
            let fullWidth = abs(rect.width - frame.width) < 4
            let fullHeight = abs(rect.height - frame.height) < 4
            if (nearLeft && nearTop && fullWidth) || (fullWidth && fullHeight) {
                return false
            }
        }
        return true
    }

    private static func frame(of element: AXUIElement) -> NSRect? {
        if let value = copyAttribute(element, "AXFrame"), let rect = cgRect(from: value) {
            return cocoaRect(fromAX: rect)
        }
        guard let positionValue = copyAttribute(element, "AXPosition"),
              let sizeValue = copyAttribute(element, "AXSize"),
              let origin = cgPoint(from: positionValue),
              let size = cgSize(from: sizeValue) else { return nil }
        return cocoaRect(fromAX: CGRect(origin: origin, size: size))
    }

    private static func cgPoint(from value: CFTypeRef) -> CGPoint? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func cgSize(from value: CFTypeRef) -> CGSize? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }

    /// Converts Quartz global display coordinates (origin top-left of the primary display,
    /// y grows downward) into Cocoa screen coordinates (origin bottom-left).
    static func cocoaRect(fromAX rect: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        return NSRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value else { return nil }
        return value
    }

    private static func boundsForRange(_ element: AXUIElement, range: CFRange) -> CGRect? {
        var mutableRange = range
        guard let parameter = AXValueCreate(.cfRange, &mutableRange) else { return nil }
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            parameter,
            &value
        )
        guard status == .success, let value else { return nil }
        return cgRect(from: value)
    }

    private static func cfRange(from value: CFTypeRef) -> CFRange? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        return range
    }

    private static func cgRect(from value: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgRect else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(axValue, .cgRect, &rect) else { return nil }
        return rect
    }
}

/// Adapts the IMK client object (`IMKTextInput` / `NSTextInputClient`) to `TextInserting`.
@MainActor
final class ClientBridge: TextInserting {
    /// Strong on purpose: some IMK clients hand over a temporary proxy in `activateServer`,
    /// and a weak reference can vanish before the first hold-key recording starts.
    var client: AnyObject?

    /// Index used as the insertion caret. For a non-empty selection macOS inserts at the end;
    /// never silently fall back to index 0 (start of the document), which lands the panel far
    /// from the caret in long text fields.
    static func candidateIndices(selected: NSRange) -> [Int] {
        guard selected.location != NSNotFound else { return [0] }
        let end = selected.location + max(0, selected.length)
        guard selected.length > 0 else { return [selected.location] }
        return [end, selected.location]
    }

    /// Accepts rects that are usable even if the client reported a zero-height insertion point
    /// at a valid screen location (common for web/Electron clients). Rejects degenerate garbage
    /// such as `{{1.6e-314, 1624}, {1.6e-314, -1}}`, which some IMK clients return for
    /// `firstRect` while still answering the line-height query correctly; treating that as a
    /// valid caret parks the panel at the left edge of the screen.
    static func usable(_ rect: NSRect, screenFrames: [NSRect]) -> NSRect? {
        if let normalized = CaretGeometry.normalized(rect, screenFrames: screenFrames),
           normalized.height >= 4, normalized.height <= 120, normalized.width <= 200 {
            return normalized
        }
        // Only repair a literally zero-height layout point; tiny/negative-height rects are
        // broken replies, not caret positions.
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.size.height == 0, rect.size.width >= 0,
              !(rect.origin.x == 0 && rect.origin.y == 0) else { return nil }
        let standardized = rect.standardized
        let repaired = NSRect(
            x: standardized.minX,
            y: standardized.minY,
            width: max(1, standardized.width),
            height: 18
        )
        guard repaired.width <= 200 else { return nil }
        return CaretGeometry.normalized(repaired, screenFrames: screenFrames)
    }

    func cursorRect() -> NSRect? {
        let screens = NSScreen.screens.map { $0.frame }
        var trace: [String] = []
        trace.append("client=\(client.map { String(describing: type(of: $0)) } ?? "nil")")
        var found: (rect: NSRect, source: String)?
        var selectedLocation = NSNotFound

        if let input = client as? IMKTextInput {
            let selected = input.selectedRange()
            selectedLocation = selected.location
            trace.append("imk=1 selected=\(NSStringFromRange(selected))")
            // IMKTextInput's character index is relative to the inline (marked) session.
            // Microtype never sets marked text, so index 0 means "the current selection"
            // (Apple's documented behavior, also what Squirrel and fcitx5 query). Passing
            // document offsets here returns data for unrelated positions, so always ask
            // index 0 first.
            var lineRect = NSRect.zero
            _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &lineRect)
            trace.append("attrs0=\(NSStringFromRect(lineRect))")
            if let rect = Self.usable(lineRect, screenFrames: screens) {
                found = (rect, "imk_attributes")
            }
            if found == nil {
                imk: for index in Self.candidateIndices(selected: selected) {
                    let range = NSRange(location: index, length: 0)
                    let first = input.firstRect(forCharacterRange: range, actualRange: nil)
                    trace.append("firstRect[\(index)]=\(NSStringFromRect(first))")
                    if let rect = Self.usable(first, screenFrames: screens) {
                        found = (rect, "imk_firstRect")
                        break imk
                    }
                    // Some clients only answer a non-empty range query.
                    let charRange = NSRange(location: index, length: 1)
                    let firstChar = input.firstRect(forCharacterRange: charRange, actualRange: nil)
                    trace.append("firstRect1[\(index)]=\(NSStringFromRect(firstChar))")
                    if let rect = Self.usable(firstChar, screenFrames: screens) {
                        found = (rect, "imk_firstRect1")
                        break imk
                    }
                }
            }
        } else {
            trace.append("imk=0")
        }
        if found == nil {
            if let textClient = client as? NSTextInputClient {
                let selected = textClient.selectedRange()
                selectedLocation = selected.location
                trace.append("textclient=1 selected=\(NSStringFromRange(selected))")
                for index in Self.candidateIndices(selected: selected) {
                    let range = NSRange(location: index, length: 0)
                    let rect = textClient.firstRect(forCharacterRange: range, actualRange: nil)
                    trace.append("tcFirstRect[\(index)]=\(NSStringFromRect(rect))")
                    if let valid = Self.usable(rect, screenFrames: screens) {
                        found = (valid, "textclient")
                        break
                    }
                }
            } else {
                trace.append("textclient=0")
            }
        }

        // When the client reports the caret at index 0, its query can return the view/field
        // origin (panel lands at the window's top-left) especially in empty fields; typing any
        // character makes it work. Cross-check those (and oversized "caret" rects) against a
        // tightly validated Accessibility caret rect.
        let suspicious = found.map { $0.rect.width > 60 || $0.rect.height > 60 } ?? true
        let wantAX = found == nil || suspicious || selectedLocation == 0 || selectedLocation == NSNotFound
        if wantAX {
            trace.append("axTrusted=\(AXIsProcessTrusted() ? 1 : 0)")
            if let ax = AccessibilityCaret.caretRect(screenFrames: screens) {
                trace.append("ax=\(NSStringFromRect(ax)) imk=\(found.map { NSStringFromRect($0.rect) } ?? "nil")")
                let differs = found.map {
                    abs($0.rect.minX - ax.minX) > 40 || abs($0.rect.minY - ax.minY) > 40
                } ?? true
                if found == nil || suspicious || (selectedLocation == 0 && differs) {
                    CaretTrace.write(trace + ["source=accessibility", "rect=\(NSStringFromRect(ax))"])
                    Log.shared.event(.debug, .ime, "caret_source", fields: [("source", "accessibility")])
                    return ax
                }
            }
        }
        if let found {
            CaretTrace.write(trace + ["source=\(found.source)", "rect=\(NSStringFromRect(found.rect))"])
            Log.shared.event(.debug, .ime, "caret_source", fields: [("source", found.source)])
            return found.rect
        }
        let fallback = CaretGeometry.mouseFallback()
        trace.append("mouse=\(NSStringFromRect(fallback))")
        CaretTrace.write(trace + ["source=mouse_fallback", "rect=\(NSStringFromRect(fallback))"])
        Log.shared.event(.debug, .ime, "caret_source", fields: [("source", "mouse_fallback")])
        return fallback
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
