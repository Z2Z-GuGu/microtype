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
        canvas = PreviewCanvasView(frame: NSRect(x: 0, y: 0, width: PanelLayout.panelWidth, height: 48))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelLayout.panelWidth, height: 48),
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

/// AppKit drawing for the single rounded text box: plain raw text (no background) and a wide
/// light-green underlines (bottom 2/5 of the glyph line) once the LLM-polished text is shown.
@MainActor
final class PreviewCanvasView: NSView {
    weak var panel: PreviewPanel?
    var mode: PreviewMode = .hidden {
        didSet { needsDisplay = true }
    }

    /// #d8f999
    static let highlightColor = NSColor(srgbRed: 216.0 / 255.0, green: 249.0 / 255.0, blue: 153.0 / 255.0, alpha: 1.0)
    private static let fontSize: CGFloat = 14
    private static let textInset: CGFloat = 14

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        switch mode {
        case .hidden:
            return
        case .recording(let level, let duration, let partial):
            drawRecording(level: level, duration: duration, partial: partial, ctx: ctx)
        case .transcribing(let asr, _):
            drawRoundedBackground(ctx: ctx)
            drawTextBox(text: asr, highlighted: false, color: asr.isEmpty ? .secondaryLabelColor : .labelColor, maxLines: 2)
        case .ready(let asr, let polished, let polishFailed, _):
            drawRoundedBackground(ctx: ctx)
            let hasPolished = (polished?.isEmpty == false)
            let text = hasPolished ? (polished ?? asr) : asr
            let highlighted = hasPolished && !polishFailed && polished != asr
            drawTextBox(text: text, highlighted: highlighted, color: .labelColor, maxLines: 2)
        case .error(let message, let canRetry, _):
            drawRoundedBackground(ctx: ctx)
            drawError(message: message, canRetry: canRetry)
        }
    }

    private func drawRoundedBackground(ctx: CGContext) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.97).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.separatorColor.cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    private func drawRecording(level: Float, duration: Double, partial: String, ctx: CGContext) {
        drawRoundedBackground(ctx: ctx)

        let iconRect = NSRect(x: 14, y: 12, width: 20, height: 20)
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
            NSBezierPath(ovalIn: iconRect.insetBy(dx: 4, dy: 4)).fill()
        }

        let segmentCount = 8
        let segWidth: CGFloat = 10
        let segGap: CGFloat = 3
        let meterX: CGFloat = 42
        let meterY: CGFloat = 16
        let clamped = max(0, min(1, level))
        for index in 0..<segmentCount {
            let fraction = CGFloat(index + 1) / CGFloat(segmentCount)
            let lit = fraction <= CGFloat(clamped) + 0.001
            let rect = NSRect(
                x: meterX + CGFloat(index) * (segWidth + segGap),
                y: meterY,
                width: segWidth,
                height: 12
            )
            let color: NSColor = lit ? (index >= 6 ? .systemOrange : .systemGreen) : .quaternaryLabelColor
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5).fill()
        }

        drawString(
            String(format: "录音 %.1fs", duration),
            at: NSPoint(x: 150, y: 13),
            width: 140,
            font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            color: .labelColor
        )
        drawString(
            "松开结束",
            at: NSPoint(x: bounds.width - 86, y: 14),
            width: 72,
            font: .systemFont(ofSize: 11),
            color: .secondaryLabelColor,
            alignment: .right
        )

        if !partial.isEmpty {
            drawTextBox(
                text: partial,
                highlighted: false,
                color: .labelColor,
                maxLines: 2,
                textRect: NSRect(x: Self.textInset, y: 38, width: bounds.width - Self.textInset * 2, height: 40)
            )
        }
    }

    private func drawTextBox(
        text: String,
        highlighted: Bool,
        color: NSColor,
        maxLines: Int,
        textRect: NSRect? = nil
    ) {
        guard !text.isEmpty else { return }
        let rect = textRect ?? NSRect(
            x: Self.textInset,
            y: 13,
            width: bounds.width - Self.textInset * 2,
            height: bounds.height - 26
        )
        let font = NSFont.systemFont(ofSize: Self.fontSize, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.lineSpacing = 3
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ])

        let storage = NSTextStorage(attributedString: attributed)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: rect.width, height: rect.height))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = maxLines
        container.lineBreakMode = .byTruncatingTail
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let glyphRange = layout.glyphRange(for: container)
        guard glyphRange.length > 0 else { return }

        if highlighted {
            Self.highlightColor.setFill()
            layout.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
                // Wide underline: a background band covering the bottom 2/5 of the text line.
                let bandHeight = usedRect.height * 0.4
                let band = NSRect(
                    x: rect.minX + usedRect.minX,
                    y: rect.minY + usedRect.minY + usedRect.height - bandHeight,
                    width: usedRect.width,
                    height: bandHeight
                )
                NSBezierPath(roundedRect: band, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        layout.drawGlyphs(forGlyphRange: glyphRange, at: NSPoint(x: rect.minX, y: rect.minY))
    }

    private func drawError(message: String, canRetry: Bool) {
        drawString(
            message,
            at: NSPoint(x: Self.textInset, y: 11),
            width: bounds.width - Self.textInset * 2,
            font: .systemFont(ofSize: 13, weight: .medium),
            color: .systemRed
        )
        drawString(
            canRetry ? "R 重试 · Esc 取消" : "Esc 取消",
            at: NSPoint(x: Self.textInset, y: 35),
            width: bounds.width - Self.textInset * 2,
            font: .systemFont(ofSize: 11),
            color: .secondaryLabelColor
        )
    }

    private func drawString(
        _ string: String,
        at point: NSPoint,
        width: CGFloat,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ])
        text.draw(
            with: NSRect(x: point.x, y: point.y, width: width, height: 20),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
    }
}
