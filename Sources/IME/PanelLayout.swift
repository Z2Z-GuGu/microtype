import AppKit

struct PanelTimings: Equatable, Sendable {
    var recordingDuration: Double = 0
    var asrMs: Double? = nil
    var llmMs: Double? = nil
    var showTiming: Bool = true
}

enum PreviewMode: Equatable, Sendable {
    case hidden
    case recording(level: Float, duration: Double, partial: String)
    case transcribing(asr: String, timings: PanelTimings)
    case ready(asr: String, polished: String?, polishFailed: Bool, timings: PanelTimings)
    case error(message: String, canRetry: Bool, timings: PanelTimings)

    /// The text currently shown in the single rounded box: the polished result when available,
    /// otherwise the raw ASR transcript (plain, without highlight).
    var displayText: String {
        switch self {
        case .hidden:
            return ""
        case .recording(_, _, let partial):
            return partial
        case .transcribing(let asr, _):
            return asr
        case .ready(let asr, let polished, _, _):
            if let polished, !polished.isEmpty { return polished }
            return asr
        case .error(let message, _, _):
            return message
        }
    }

    var panelHeight: CGFloat {
        switch self {
        case .hidden:
            return 0
        case .recording(_, _, let partial):
            return partial.isEmpty ? 56 : 86
        case .transcribing(let asr, _):
            return Self.textPanelHeight(asr)
        case .ready(let asr, let polished, _, _):
            let text = (polished?.isEmpty == false) ? (polished ?? asr) : asr
            return Self.textPanelHeight(text)
        case .error:
            return 64
        }
    }

    static func textPanelHeight(_ text: String) -> CGFloat {
        guard !text.isEmpty else { return 48 }
        return estimatedLineCount(text) <= 1 ? 48 : 70
    }

    /// Rough line estimate matching the 14 pt font in the 380 pt wide panel (24.5 CJK units
    /// per line, max two lines drawn). Used only to pick the panel height.
    static func estimatedLineCount(_ text: String) -> Int {
        var units: CGFloat = 0
        var lines = 1
        for character in text {
            if character == "\n" {
                if lines < 2 { lines += 1 }
                units = 0
                continue
            }
            let scalar = character.unicodeScalars.first?.value ?? 0
            let width: CGFloat = scalar > 0x2E80 ? 1.0 : 0.56
            if units + width > 24.5 {
                if lines < 2 { lines += 1 }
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
    static let panelWidth: CGFloat = 380
    static let gap: CGFloat = 8
    static let margin: CGFloat = 8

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
