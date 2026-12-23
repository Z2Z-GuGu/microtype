import AppKit

struct PanelTimings: Equatable, Sendable {
    var recordingDuration: Double = 0
    var asrMs: Double? = nil
    var llmMs: Double? = nil
    var showTiming: Bool = true
}

enum PreviewMode: Equatable, Sendable {
    case hidden
    /// Live recording: `prefix` is text carried over from a previous uncommitted panel
    /// (kept in place while the user dictates more, plain), `optimized` is the LLM-polished
    /// prefix of the new dictation (green band), `pending` is the raw unoptimized in-progress
    /// text (plain, followed by a "_" cursor).
    case recording(level: Float, duration: Double, prefix: String, optimized: String, pending: String)
    case transcribing(asr: String, timings: PanelTimings)
    case ready(asr: String, polished: String?, polishFailed: Bool, timings: PanelTimings)
    case error(message: String, canRetry: Bool, timings: PanelTimings)

    /// The text currently shown in the single rounded box: the polished result when available,
    /// otherwise the raw ASR transcript (plain, without highlight).
    var displayText: String {
        switch self {
        case .hidden:
            return ""
        case .recording(_, _, let prefix, let optimized, let pending):
            return TextJoiner.join([prefix, optimized, pending])
        case .transcribing(let asr, _):
            return asr
        case .ready(let asr, let polished, _, _):
            if let polished, !polished.isEmpty { return polished }
            return asr
        case .error(let message, _, _):
            return message
        }
    }

    /// Every visible panel state keeps the header row (mic / volume meter / settings gear)
    /// and accepts clicks on its controls; only the hidden panel is click-through.
    var showsHeader: Bool { self != .hidden }

    var panelHeight: CGFloat {
        switch self {
        case .hidden:
            return 0
        case .recording(_, _, let prefix, let optimized, let pending):
            let text = TextJoiner.join([prefix, optimized, pending])
            guard !text.isEmpty else { return PanelLayout.recordingHeaderHeight }
            let lines = Self.estimatedLineCount(text + "_")
            return PanelLayout.recordingHeaderHeight + CGFloat(lines) * PanelLayout.textLineHeight
        case .transcribing(let asr, _):
            return Self.textPanelHeight(asr)
        case .ready(let asr, let polished, _, _):
            let text = (polished?.isEmpty == false) ? (polished ?? asr) : asr
            return Self.textPanelHeight(text)
        case .error:
            return PanelLayout.errorHeight
        }
    }

    /// Height with the always-visible header row plus the text lines below it.
    static func textPanelHeight(_ text: String) -> CGFloat {
        guard !text.isEmpty else { return PanelLayout.recordingHeaderHeight }
        let lines = estimatedLineCount(text)
        return PanelLayout.recordingHeaderHeight + CGFloat(lines) * PanelLayout.textLineHeight
    }

    /// Rough line estimate matching the 14 pt font in the panel (24.5 CJK units per line,
    /// capped at eight drawn lines). Used to grow the panel height with long text.
    static func estimatedLineCount(_ text: String) -> Int {
        var units: CGFloat = 0
        var lines = 1
        let maxLines = PanelLayout.maxTextLines
        for character in text {
            if character == "\n" {
                if lines < maxLines { lines += 1 }
                units = 0
                continue
            }
            let scalar = character.unicodeScalars.first?.value ?? 0
            let width: CGFloat = scalar > 0x2E80 ? 1.0 : 0.56
            if units + width > PanelLayout.cjkUnitsPerLine {
                if lines < maxLines { lines += 1 }
                units = width
            } else {
                units += width
            }
        }
        return max(1, lines)
    }
}

/// Pure geometry: places the panel near the cursor, flipping above when there is no room below,
/// clamping into the screen that contains the cursor.
enum PanelLayout {
    /// Width of the visible rounded box (excluding the transparent shadow padding).
    static let panelWidth: CGFloat = 380
    /// Transparent padding around the box so the light shadow is not clipped by the window.
    static let shadowInset: CGFloat = 10
    static let cornerRadius: CGFloat = 12
    static let gap: CGFloat = 8
    static let margin: CGFloat = 8

    static let textInset: CGFloat = 14
    static let textFontSize: CGFloat = 14
    static let textLineHeight: CGFloat = 22
    static let recordingHeaderHeight: CGFloat = 48
    static let errorHeight: CGFloat = 84
    static let textTopInset: CGFloat = 38
    static let maxTextLines = 8
    static let cjkUnitsPerLine: CGFloat = 24.5

    static var windowWidth: CGFloat { panelWidth + shadowInset * 2 }

    static func windowSize(contentHeight: CGFloat) -> NSSize {
        NSSize(width: windowWidth, height: contentHeight + shadowInset * 2)
    }

    static func origin(cursorRect: NSRect, panelSize: NSSize, screenFrames: [NSRect]) -> NSPoint {
        let rect = (cursorRect.origin.x.isFinite && cursorRect.origin.y.isFinite
                    && cursorRect.size.width.isFinite && cursorRect.size.height.isFinite)
            ? cursorRect.standardized
            : NSRect(x: 0, y: 0, width: 1, height: 18)
        let cursor = NSPoint(x: rect.midX, y: rect.midY)
        let containing = screenFrames.first(where: { $0.contains(cursor) })
        let overlapping = screenFrames
            .map { ($0, area($0.intersection(rect))) }
            .filter { $0.1 > 0 }
            .max(by: { $0.1 < $1.1 })?.0
        let screen = containing
            ?? overlapping
            ?? screenFrames.first
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x = rect.midX - panelSize.width / 2
        var y = rect.minY - gap - panelSize.height
        let minX = screen.minX + margin
        let maxX = screen.maxX - panelSize.width - margin
        if maxX >= minX {
            x = min(max(x, minX), maxX)
        }
        // If below the cursor does not fit, flip above.
        if y < screen.minY + margin {
            y = rect.maxY + gap
        }
        let minY = screen.minY + margin
        let maxY = screen.maxY - panelSize.height - margin
        if maxY >= minY {
            y = min(max(y, minY), maxY)
        }
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private static func area(_ rect: NSRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }
}

/// Hit testing for the controls drawn inside the recording box (box-local, flipped coordinates).
enum PanelControl: Equatable, Sendable {
    case mic
    case settings
}

enum PanelControls {
    static let micIconRect = NSRect(x: 12, y: 12, width: 18, height: 18)
    static let micHitRect = NSRect(x: 6, y: 6, width: 30, height: 30)
    static let meterStartX: CGFloat = 40
    static let meterY: CGFloat = 15
    static let segmentWidth: CGFloat = 11
    static let segmentHeight: CGFloat = 11
    static let segmentGap: CGFloat = 4
    static let segmentCount = 8
    static let settingsIconSize: CGFloat = 18

    static func settingsIconRect(boxWidth: CGFloat) -> NSRect {
        NSRect(x: boxWidth - 12 - settingsIconSize, y: 12, width: settingsIconSize, height: settingsIconSize)
    }

    static func settingsHitRect(boxWidth: CGFloat) -> NSRect {
        NSRect(x: boxWidth - 6 - 30, y: 6, width: 30, height: 30)
    }

    static func control(at point: NSPoint, boxSize: NSSize) -> PanelControl? {
        if micHitRect.contains(point) { return .mic }
        if settingsHitRect(boxWidth: boxSize.width).contains(point) { return .settings }
        return nil
    }
}
