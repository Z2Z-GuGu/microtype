import AppKit

/// Floating, non-activating panel shown next to the caret. It never becomes key window, so the
/// target application keeps focus (Space/Enter/Esc are intercepted by the IME's `handle`).
/// The header row (mic / volume meter / settings) stays visible in every panel state; the mic
/// opens the input source menu and the gear opens settings.
@MainActor
final class PreviewPanel: NSPanel {
    /// Overlay behavior used while the panel is visible: every Space (including other apps'
    /// full-screen Spaces) and above normal app content at `.screenSaver` level.
    static let overlayBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces,
        .canJoinAllApplications,
        .fullScreenAuxiliary,
        .ignoresCycle,
    ]
    /// Mutually exclusive with `.canJoinAllSpaces`. Used briefly when a previously ordered panel
    /// is still bound to another Space, to pull it into the active one when ordered front.
    static let activeSpaceBehavior: NSWindow.CollectionBehavior = [
        .moveToActiveSpace,
        .canJoinAllApplications,
        .fullScreenAuxiliary,
        .ignoresCycle,
    ]

    private(set) var mode: PreviewMode = .hidden
    private(set) var cursorRect: NSRect = .zero
    private let canvas: PreviewCanvasView

    /// Injectable for tests; defaults to the visible frames of all screens.
    var screenFramesProvider: () -> [NSRect] = {
        NSScreen.screens.map { $0.visibleFrame }
    }
    /// Returns the popup items and current UID when the mic icon is clicked.
    var inputDeviceMenuProvider: (() -> (choices: [InputDeviceChoice], selectedUID: String))?
    var onInputDeviceSelected: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    /// Fired when the panel transitions between hidden and visible (used to arm global Esc).
    var onVisibilityChange: ((Bool) -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        let initialSize = PanelLayout.windowSize(contentHeight: PanelLayout.recordingHeaderHeight)
        canvas = PreviewCanvasView(frame: NSRect(origin: .zero, size: initialSize))
        super.init(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        // macOS 26 keeps full-screen app content above `.floating`/`.statusBar` windows. A
        // non-activating panel at screen-saver level with `.canJoinAllSpaces`,
        // `.canJoinAllApplications` and `.fullScreenAuxiliary` stays visible over another app's
        // full-screen Space without forcing that app out of full screen.
        level = .screenSaver
        collectionBehavior = Self.overlayBehavior
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        contentView = canvas
        canvas.panel = self
        canvas.onMicClick = { [weak self] in self?.showInputDeviceMenu() }
        canvas.onGearClick = { [weak self] in self?.onOpenSettings?() }
    }

    func show(mode: PreviewMode, at cursorRect: NSRect) {
        self.cursorRect = cursorRect
        apply(mode, force: true)
    }

    func update(mode: PreviewMode) {
        apply(mode)
    }

    func hidePanel() {
        apply(.hidden)
    }

    private func apply(_ newMode: PreviewMode, force: Bool = false) {
        let oldMode = mode
        mode = newMode
        if newMode == .hidden {
            if oldMode != .hidden {
                orderOut(nil)
                onVisibilityChange?(false)
            }
            return
        }
        let size = PanelLayout.windowSize(contentHeight: newMode.panelHeight)
        // The panel is refreshed at 20 Hz while recording, but levels are quantized to the 8
        // meter segments and text only changes when ASR/LLM produce new output. Bail out before
        // touching AppKit or querying screens when nothing visible changed.
        if !force, oldMode == newMode, isVisible, canvas.frame.size == size {
            return
        }
        ignoresMouseEvents = false
        let origin = PanelLayout.origin(cursorRect: cursorRect, panelSize: size, screenFrames: screenFramesProvider())
        let targetFrame = NSRect(origin: origin, size: size)
        // Never force a synchronous display here: audio level updates arrive 20 times a second
        // and LLM deltas many times a second. `needsDisplay` coalesces them into one draw per
        // display cycle, keeping the main thread (and the IME event stream) responsive.
        if !NSEqualRects(frame, targetFrame) {
            setFrame(targetFrame, display: false)
        }
        if canvas.frame.size != size {
            canvas.frame = NSRect(origin: .zero, size: size)
        }
        canvas.mode = newMode
        if !isVisible || force {
            orderFrontOnActiveSpace()
        }
        if oldMode == .hidden {
            canvas.window?.invalidateCursorRects(for: canvas)
            onVisibilityChange?(true)
        }
    }

    /// Orders the panel front on the currently active Space.
    ///
    /// On macOS 26 a panel that was last ordered in while another desktop or full-screen Space
    /// was active can stay bound to that Space even with `.canJoinAllSpaces`:
    /// `orderFrontRegardless()` marks it visible, yet it never appears on the active Space.
    /// `.moveToActiveSpace` pulls it into the current Space when ordered front, and cannot be
    /// combined with `.canJoinAllSpaces`, so swap it in briefly and restore the overlay behavior.
    private func orderFrontOnActiveSpace() {
        let needsSpaceMove = !isOnActiveSpace
        if needsSpaceMove {
            collectionBehavior = Self.activeSpaceBehavior
        }
        orderFrontRegardless()
        if needsSpaceMove {
            collectionBehavior = Self.overlayBehavior
            Log.shared.event(.info, .ime, "panel_space_rebound")
        }
    }

    private func showInputDeviceMenu() {
        guard let provider = inputDeviceMenuProvider else { return }
        let (choices, selectedUID) = provider()
        let menu = NSMenu(title: "音频输入源")
        for choice in choices {
            let item = NSMenuItem(title: choice.title, action: #selector(chooseInputDevice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.uid
            item.state = choice.uid == selectedUID ? .on : .off
            menu.addItem(item)
        }
        let anchor = NSPoint(
            x: PanelLayout.shadowInset + PanelControls.micIconRect.minX,
            y: PanelLayout.shadowInset + PanelControls.micIconRect.maxY + 2
        )
        menu.popUp(positioning: nil, at: anchor, in: canvas)
    }

    @objc private func chooseInputDevice(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        onInputDeviceSelected?(uid)
    }
}

/// AppKit drawing for the rounded box:
/// - Header row in every state: mic icon + 8-segment volume meter + settings gear.
/// - Recording / transcribing / ready: text below with the always-visible header above it; the
///   LLM-polished prefix gets the #7BF1A8 wide bottom underline band, unoptimized text stays
///   plain (recording appends "_" to the in-progress raw suffix).
/// - Error: red message + hint below the header.
@MainActor
final class PreviewCanvasView: NSView {
    weak var panel: PreviewPanel?
    var mode: PreviewMode = .hidden {
        didSet {
            if oldValue != mode { needsDisplay = true }
        }
    }
    var onMicClick: (() -> Void)?
    var onGearClick: (() -> Void)?

    /// Shared green for both the volume meter and the polished-text underline band (#7BF1A8).
    static let accentColor = NSColor(srgbRed: 123.0 / 255.0, green: 241.0 / 255.0, blue: 168.0 / 255.0, alpha: 1.0)

    override var isFlipped: Bool { true }

    private var boxRect: NSRect {
        bounds.insetBy(dx: PanelLayout.shadowInset, dy: PanelLayout.shadowInset)
    }

    private var boxSize: NSSize {
        boxRect.size
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard mode.showsHeader else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let boxPoint = NSPoint(
            x: point.x - PanelLayout.shadowInset,
            y: point.y - PanelLayout.shadowInset
        )
        switch PanelControls.control(at: boxPoint, boxSize: boxSize) {
        case .mic:
            onMicClick?()
        case .settings:
            onGearClick?()
        case nil:
            break
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard mode.showsHeader else { return }
        let inset = PanelLayout.shadowInset
        addCursorRect(PanelControls.micHitRect.offsetBy(dx: inset, dy: inset), cursor: .pointingHand)
        addCursorRect(PanelControls.settingsHitRect(boxWidth: PanelLayout.panelWidth).offsetBy(dx: inset, dy: inset), cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard mode != .hidden else { return }
        drawBoxBackground(ctx: ctx)
        ctx.saveGState()
        ctx.translateBy(x: PanelLayout.shadowInset, y: PanelLayout.shadowInset)
        switch mode {
        case .hidden:
            break
        case .recording(let level, _, let prefix, let optimized, let pending):
            drawHeader(level: level)
            drawText(
                prefix: prefix,
                optimized: optimized,
                pending: pending,
                showCursor: true,
                highlightOptimized: !optimized.isEmpty,
                color: .labelColor,
                textRect: contentTextRect
            )
        case .transcribing(let asr, _):
            drawHeader(level: 0)
            drawText(
                optimized: "",
                pending: asr,
                showCursor: false,
                highlightOptimized: false,
                color: asr.isEmpty ? .secondaryLabelColor : .labelColor,
                textRect: contentTextRect
            )
        case .ready(let asr, let polished, let polishFailed, _):
            drawHeader(level: 0)
            let hasPolished = (polished?.isEmpty == false)
            let text = hasPolished ? (polished ?? asr) : asr
            let highlighted = hasPolished && !polishFailed && polished != asr
            drawText(
                optimized: highlighted ? text : "",
                pending: highlighted ? "" : text,
                showCursor: false,
                highlightOptimized: highlighted,
                color: .labelColor,
                textRect: contentTextRect
            )
        case .error(let message, let canRetry, _):
            drawHeader(level: 0)
            drawError(message: message, canRetry: canRetry)
        }
        ctx.restoreGState()
    }

    // MARK: Background

    private func drawBoxBackground(ctx: CGContext) {
        let rect = boxRect.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: PanelLayout.cornerRadius, cornerHeight: PanelLayout.cornerRadius, transform: nil)

        // Soft, shallow shadow.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 9, color: NSColor.black.withAlphaComponent(0.14).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Thin border.
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()
    }

    // MARK: Header (always visible)

    private func drawHeader(level: Float) {
        // Mic icon (click opens the audio input source menu).
        drawSymbol("mic.fill", in: PanelControls.micIconRect, color: .secondaryLabelColor, pointSize: 12, weight: .medium)

        // 8-segment volume meter.
        let clamped = max(0, min(1, level))
        for index in 0..<PanelControls.segmentCount {
            let fraction = CGFloat(index + 1) / CGFloat(PanelControls.segmentCount)
            let lit = fraction <= CGFloat(clamped) + 0.001
            let rect = NSRect(
                x: PanelControls.meterStartX + CGFloat(index) * (PanelControls.segmentWidth + PanelControls.segmentGap),
                y: PanelControls.meterY,
                width: PanelControls.segmentWidth,
                height: PanelControls.segmentHeight
            )
            let color: NSColor = lit ? Self.accentColor : .quaternaryLabelColor
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        }

        // Settings gear at top-right.
        drawSymbol(
            "gearshape",
            in: PanelControls.settingsIconRect(boxWidth: boxSize.width),
            color: .secondaryLabelColor,
            pointSize: 12,
            weight: .regular
        )
    }

    // MARK: Text rendering

    private var contentTextRect: NSRect {
        NSRect(
            x: PanelLayout.textInset,
            y: PanelLayout.textTopInset,
            width: boxSize.width - PanelLayout.textInset * 2,
            height: max(20, boxSize.height - PanelLayout.textTopInset - 8)
        )
    }

    /// Joins `prefix` + `optimized` + `pending` with the same ASCII-word spacing rule used by
    /// the layout estimator and returns the character range of `optimized` for highlighting.
    static func joinedText(
        prefix: String,
        optimized: String,
        pending: String,
        cursor: Bool
    ) -> (text: String, optimizedRange: NSRange) {
        var text = ""
        var range = NSRange(location: NSNotFound, length: 0)
        func appendPart(_ part: String, highlight: Bool) {
            guard !part.isEmpty else { return }
            if !text.isEmpty, TextJoiner.needsSpace(between: text, and: part) {
                text += " "
            }
            let start = (text as NSString).length
            text += part
            if highlight {
                range = NSRange(location: start, length: (part as NSString).length)
            }
        }
        appendPart(prefix, highlight: false)
        appendPart(optimized, highlight: true)
        appendPart(pending, highlight: false)
        if cursor { text += "_" }
        return (text, range)
    }

    /// Draws `prefix` plain, `optimized` (with the #7BF1A8 bottom-2/5 band) and `pending` plain,
    /// optionally appending the "_" typing cursor.
    private func drawText(
        prefix: String = "",
        optimized: String,
        pending: String,
        showCursor: Bool,
        highlightOptimized: Bool,
        color: NSColor,
        textRect rect: NSRect
    ) {
        let rendered = Self.joinedText(prefix: prefix, optimized: optimized, pending: pending, cursor: showCursor)
        guard !rendered.text.isEmpty else { return }

        let font = NSFont.systemFont(ofSize: PanelLayout.textFontSize, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 3
        let attributed = NSAttributedString(string: rendered.text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ])

        let storage = NSTextStorage(attributedString: attributed)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: rect.width, height: rect.height))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = PanelLayout.maxTextLines
        container.lineBreakMode = .byWordWrapping
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let glyphRange = layout.glyphRange(for: container)
        guard glyphRange.length > 0 else { return }

        if highlightOptimized, rendered.optimizedRange.location != NSNotFound, rendered.optimizedRange.length > 0 {
            let highlightGlyphs = layout.glyphRange(forCharacterRange: rendered.optimizedRange, actualCharacterRange: nil)
            Self.accentColor.setFill()
            layout.enumerateLineFragments(forGlyphRange: highlightGlyphs) { _, _, _, lineGlyphRange, _ in
                let intersection = NSIntersectionRange(lineGlyphRange, highlightGlyphs)
                guard intersection.length > 0 else { return }
                let glyphBox = layout.boundingRect(forGlyphRange: intersection, in: container)
                let bandHeight = glyphBox.height * 0.4
                let band = NSRect(
                    x: rect.minX + glyphBox.minX,
                    y: rect.minY + glyphBox.minY + glyphBox.height - bandHeight,
                    width: glyphBox.width,
                    height: bandHeight
                )
                NSBezierPath(roundedRect: band, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        layout.drawGlyphs(forGlyphRange: glyphRange, at: NSPoint(x: rect.minX, y: rect.minY))
    }

    private static var symbolCache: [String: NSImage] = [:]

    private func drawSymbol(_ name: String, in rect: NSRect, color: NSColor, pointSize: CGFloat, weight: NSFont.Weight) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "\(name)|\(pointSize)|\(weight.rawValue)|\(rect.size.width)x\(rect.size.height)|\(isDark ? "dark" : "light")"
        if let cached = Self.symbolCache[key] {
            cached.draw(in: rect)
            return
        }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let image = symbol.withSymbolConfiguration(configuration) ?? symbol
        let tinted = NSImage(size: rect.size, flipped: false) { drawRect in
            image.draw(in: drawRect)
            color.set()
            drawRect.fill(using: .sourceAtop)
            return true
        }
        Self.symbolCache[key] = tinted
        tinted.draw(in: rect)
    }

    private func drawError(message: String, canRetry: Bool) {
        drawString(
            message,
            at: NSPoint(x: PanelLayout.textInset, y: PanelLayout.textTopInset),
            width: boxSize.width - PanelLayout.textInset * 2,
            font: .systemFont(ofSize: 13, weight: .medium),
            color: .systemRed
        )
        drawString(
            canRetry ? "R 重试 · Esc 取消" : "Esc 取消",
            at: NSPoint(x: PanelLayout.textInset, y: PanelLayout.textTopInset + 22),
            width: boxSize.width - PanelLayout.textInset * 2,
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
