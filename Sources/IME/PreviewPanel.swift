import AppKit

/// Floating, non-activating panel shown next to the caret. It never becomes key window, so the
/// target application keeps focus (Space/Enter/Esc are intercepted by the IME's `handle`).
@MainActor
final class PreviewPanel: NSPanel {
    private(set) var mode: PreviewMode = .hidden
    private(set) var cursorRect: NSRect = .zero
    private let canvas: PreviewCanvasView
    /// Injectable for tests; defaults to the visible frames of all screens.
    var screenFramesProvider: () -> [NSRect] = {
        NSScreen.screens.map { $0.visibleFrame }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        canvas = PreviewCanvasView(frame: NSRect(x: 0, y: 0, width: PanelLayout.panelWidth, height: 112))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelLayout.panelWidth, height: 112),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        contentView = canvas
        canvas.panel = self
    }

    func show(mode: PreviewMode, at cursorRect: NSRect) {
        self.cursorRect = cursorRect
        apply(mode)
        if mode != .hidden {
            orderFrontRegardless()
        }
    }

    func update(mode: PreviewMode) {
        apply(mode)
    }

    func hidePanel() {
        apply(.hidden)
    }

    private func apply(_ newMode: PreviewMode) {
        mode = newMode
        if newMode == .hidden {
            orderOut(nil)
            return
        }
        let size = NSSize(width: PanelLayout.panelWidth, height: newMode.panelHeight)
        let origin = PanelLayout.origin(cursorRect: cursorRect, panelSize: size, screenFrames: screenFramesProvider())
        setFrame(NSRect(origin: origin, size: size), display: true)
        canvas.frame = NSRect(origin: .zero, size: size)
        canvas.mode = newMode
        canvas.needsDisplay = true
        if isVisible { orderFrontRegardless() }
    }
}

/// AppKit drawing for the three-section preview: recording / blue-backed ASR / unbounded polish.
@MainActor
final class PreviewCanvasView: NSView {
    weak var panel: PreviewPanel?
    var mode: PreviewMode = .hidden {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        switch mode {
        case .hidden:
            return
        case .recording(let level, let duration, let partial):
            drawRecording(level: level, duration: duration, partial: partial, ctx: ctx)
        case .transcribing(let asr, let timings):
            drawTextSections(asr: asr, polished: nil, polishFailed: false, placeholderPolish: nil, timings: timings, errorMessage: nil, canRetry: false)
        case .ready(let asr, let polished, let polishFailed, let timings):
            let placeholder: String? = (polished == nil && !polishFailed) ? "润色中…" : nil
            drawTextSections(asr: asr, polished: polished, polishFailed: polishFailed, placeholderPolish: placeholder, timings: timings, errorMessage: nil, canRetry: false)
        case .error(let message, let canRetry, let timings):
            drawTextSections(asr: "", polished: nil, polishFailed: false, placeholderPolish: nil, timings: timings, errorMessage: message, canRetry: canRetry)
        }
    }

    private func drawRoundedBackground(_ rect: NSRect, ctx: CGContext) {
        let path = CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.97).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.separatorColor.cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    private func drawRecording(level: Float, duration: Double, partial: String, ctx: CGContext) {
        drawRoundedBackground(bounds, ctx: ctx)

        // Microphone icon (SF Symbol, fallback: filled circle).
        let iconRect = NSRect(x: 16, y: bounds.height - 44, width: 28, height: 28)
        if let image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "录音") {
            let tinted = NSImage(size: iconRect.size, flipped: false) { rect in
                image.draw(in: rect)
                NSColor.systemRed.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: iconRect)
        } else {
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: iconRect.insetBy(dx: 6, dy: 6)).fill()
        }

        // Level meter: 10 segments, lit according to level (0...1).
        let segmentCount = 10
        let meterX: CGFloat = 56
        let meterY: CGFloat = bounds.height - 40
        let segWidth: CGFloat = 14
        let segGap: CGFloat = 4
        let clamped = max(0, min(1, level))
        for index in 0..<segmentCount {
            let fraction: CGFloat = CGFloat(index + 1) / CGFloat(segmentCount)
            let lit: Bool = fraction <= CGFloat(clamped) + 0.001
            let x: CGFloat = meterX + CGFloat(index) * (segWidth + segGap)
            let rect = NSRect(x: x, y: meterY, width: segWidth, height: 14)
            let color: NSColor
            if lit {
                color = index >= 8 ? NSColor.systemOrange : NSColor.systemGreen
            } else {
                color = NSColor.quaternaryLabelColor
            }
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        }

        drawString(String(format: "录音 %.1fs", duration), at: NSPoint(x: 56, y: bounds.height - 64), width: 200, font: .monospacedDigitSystemFont(ofSize: 13, weight: .medium), color: .labelColor)
        drawString("松开结束 · Esc 取消", at: NSPoint(x: bounds.width - 196, y: bounds.height - 40), width: 184, font: .systemFont(ofSize: 11), color: .secondaryLabelColor, alignment: .right)

        // Live partial transcript (blue-backed section) during incremental preview.
        if !partial.isEmpty {
            let box = NSRect(x: 8, y: 6, width: bounds.width - 16, height: 36)
            NSColor.systemBlue.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.labelColor,
            ]
            NSAttributedString(string: partial, attributes: attrs).draw(
                with: box.insetBy(dx: 6, dy: 5),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
        }
    }

    private func drawTextSections(
        asr: String,
        polished: String?,
        polishFailed: Bool,
        placeholderPolish: String?,
        timings: PanelTimings,
        errorMessage: String?,
        canRetry: Bool
    ) {
        let ctx = NSGraphicsContext.current!.cgContext
        drawRoundedBackground(bounds, ctx: ctx)

        let contentWidth = bounds.width - 24
        var top: CGFloat = bounds.height - 12

        if let errorMessage {
            let text = NSAttributedString(string: errorMessage, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.systemRed,
            ])
            text.draw(with: NSRect(x: 12, y: top - 40, width: contentWidth, height: 40), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            top -= 46
        } else {
            // Section 1: ASR text with blue background (or "识别中…" while waiting).
            let asrDisplay = asr.isEmpty ? (placeholderPolish ?? "识别中…") : asr
            let asrAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: asr.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ]
            let asrText = NSAttributedString(string: asrDisplay, attributes: asrAttrs)
            let asrHeight: CGFloat = 36
            let asrRect = NSRect(x: 8, y: top - asrHeight, width: bounds.width - 16, height: asrHeight)
            NSColor.systemBlue.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: asrRect, xRadius: 6, yRadius: 6).fill()
            asrText.draw(with: asrRect.insetBy(dx: 6, dy: 5), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            top -= asrHeight + 6

            // Section 2: polished text (no background) or status placeholder.
            if let polished, !polished.isEmpty {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingTail
                let polishedText = NSAttributedString(string: polished, attributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: paragraph,
                ])
                let rect = NSRect(x: 8, y: top - 34, width: contentWidth, height: 34)
                polishedText.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                top -= 38
            } else if let placeholderPolish {
                drawString(placeholderPolish, at: NSPoint(x: 10, y: top - 22), width: contentWidth, font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
                top -= 26
            }
        }

        // Bottom status / timing row.
        var statusParts: [String] = []
        if timings.showTiming {
            if let asrMs = timings.asrMs { statusParts.append(String(format: "ASR %.0fms", asrMs)) }
            if let llmMs = timings.llmMs { statusParts.append(String(format: "LLM %.0fms", llmMs)) }
        }
        if polishFailed { statusParts.append("润色失败") }
        if errorMessage != nil {
            statusParts.append(canRetry ? "R 重试 · Esc 取消" : "Esc 取消")
        } else {
            statusParts.append("Space 提交 · Enter 原文 · Esc 取消")
        }
        drawString(statusParts.joined(separator: " · "), at: NSPoint(x: 12, y: 8), width: contentWidth, font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    }

    private func drawString(_ string: String, at point: NSPoint, width: CGFloat, font: NSFont, color: NSColor, alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ])
        text.draw(with: NSRect(x: point.x, y: point.y, width: width, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
