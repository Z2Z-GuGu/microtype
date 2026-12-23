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

    var panelHeight: CGFloat {
        switch self {
        case .hidden:
            return 0
        case .recording(_, _, let partial):
            return partial.isEmpty ? 84 : 112
        case .transcribing(let asr, _):
            return Self.hasSecondSection(asr: asr, polished: nil) ? 112 : 84
        case .ready(let asr, let polished, _, _):
            return Self.hasSecondSection(asr: asr, polished: polished) ? 112 : 88
        case .error:
            return 88
        }
    }

    private static func hasSecondSection(asr: String, polished: String?) -> Bool {
        if let polished, !polished.isEmpty { return true }
        return !asr.isEmpty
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
