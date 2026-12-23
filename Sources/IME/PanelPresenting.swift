import AppKit

/// Panel surface used by the pipeline (real PreviewPanel or a test fake).
@MainActor
protocol PanelPresenting: AnyObject {
    func showRecording(level: Float, duration: Double, at cursorRect: NSRect?)
    func updateRecording(level: Float, duration: Double, optimized: String, pending: String)
    func showTranscribing(asr: String, timings: PanelTimings)
    func showReady(asr: String, polished: String?, polishFailed: Bool, timings: PanelTimings)
    func showError(message: String, canRetry: Bool, timings: PanelTimings)
    func hide()
}

extension PreviewPanel: PanelPresenting {
    func showRecording(level: Float, duration: Double, at cursorRect: NSRect?) {
        let existing = self.cursorRect
        let rect = cursorRect
            ?? ((existing.width > 0 || existing.height > 0) ? existing : CaretGeometry.mouseFallback())
        show(mode: .recording(level: level, duration: duration, optimized: "", pending: ""), at: rect)
    }

    func updateRecording(level: Float, duration: Double, optimized: String, pending: String) {
        update(mode: .recording(level: level, duration: duration, optimized: optimized, pending: pending))
    }

    func showTranscribing(asr: String, timings: PanelTimings) {
        update(mode: .transcribing(asr: asr, timings: timings))
        if !isVisible { orderFrontRegardless() }
    }

    func showReady(asr: String, polished: String?, polishFailed: Bool, timings: PanelTimings) {
        update(mode: .ready(asr: asr, polished: polished, polishFailed: polishFailed, timings: timings))
        if !isVisible { orderFrontRegardless() }
    }

    func showError(message: String, canRetry: Bool, timings: PanelTimings) {
        update(mode: .error(message: message, canRetry: canRetry, timings: timings))
        if !isVisible { orderFrontRegardless() }
    }

    func hide() {
        hidePanel()
    }
}
