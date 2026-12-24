import AppKit

enum PanelLayoutTests {
    static let screen1 = NSRect(x: 0, y: 0, width: 1440, height: 900)
    static let screen2 = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
    static let size = NSSize(width: 380, height: 120)

    static func cursor(_ x: CGFloat, _ y: CGFloat) -> NSRect {
        NSRect(x: x, y: y, width: 2, height: 20)
    }

    static var all: [TestCase] {
        [
            TestCase("PanelLayout.topLeftFlipsAndClamps") {
                let p = PanelLayout.origin(cursorRect: cursor(20, 840), panelSize: size, screenFrames: [screen1])
                expectEqual(p.x, 8)             // clamped to left margin
                expectEqual(p.y, 712)           // 840 - 8 - 120
            },
            TestCase("PanelLayout.topRightClampsRight") {
                let p = PanelLayout.origin(cursorRect: cursor(1400, 840), panelSize: size, screenFrames: [screen1])
                expectEqual(p.x, 1440 - 380 - 8)
                expectEqual(p.y, 712)
            },
            TestCase("PanelLayout.bottomLeftFlipsAbove") {
                let p = PanelLayout.origin(cursorRect: cursor(20, 10), panelSize: size, screenFrames: [screen1])
                expectEqual(p.x, 8)
                expectEqual(p.y, 38)            // 10 + 20 + 8
            },
            TestCase("PanelLayout.bottomRightFlipsAndClamps") {
                let p = PanelLayout.origin(cursorRect: cursor(1400, 10), panelSize: size, screenFrames: [screen1])
                expectEqual(p.x, 1440 - 380 - 8)
                expectEqual(p.y, 38)
            },
            TestCase("PanelLayout.centerSitsBelowCursor") {
                let p = PanelLayout.origin(cursorRect: cursor(700, 500), panelSize: size, screenFrames: [screen1])
                expectEqual(p.x, 701 - 190)
                expectEqual(p.y, 500 - 8 - 120)
            },
            TestCase("PanelLayout.dualScreenRightEdgeStaysOnSecondScreen") {
                let p = PanelLayout.origin(cursorRect: cursor(3300, 500), panelSize: size, screenFrames: [screen1, screen2])
                expectEqual(p.x, 1440 + 1920 - 380 - 8)
                expectEqual(p.y, 372)
                expect(p.x >= screen2.minX && p.x + size.width <= screen2.maxX, "panel must stay inside second screen")
            },
            TestCase("PanelLayout.dualScreenLeftEdgeDoesNotJumpScreens") {
                let p = PanelLayout.origin(cursorRect: cursor(1450, 500), panelSize: size, screenFrames: [screen1, screen2])
                expectEqual(p.x, 1440 + 8, "clamped to second screen's left margin")
            },
            TestCase("PanelLayout.dualScreenBottomOnTallSecondScreenUsesItsBounds") {
                // y=600 is below the first screen's height(900)? no: on second screen it fits below.
                let p = PanelLayout.origin(cursorRect: cursor(2000, 30), panelSize: size, screenFrames: [screen1, screen2])
                expectEqual(p.y, 58)
                expectEqual(p.x, 2001 - 190)
            },
            TestCase("PanelLayout.topEdgeNeverExceedsScreen") {
                let p = PanelLayout.origin(cursorRect: cursor(700, 892), panelSize: size, screenFrames: [screen1])
                expect(p.y + size.height <= screen1.maxY - 8, "panel stays inside top margin: \(p.y)")
            },
            TestCase("PanelPanel.nonActivatingProperties") {
                let panel = PreviewPanel()
                expectEqual(panel.canBecomeKey, false)
                expectEqual(panel.canBecomeMain, false)
                expect(panel.styleMask.contains(.nonactivatingPanel), "must be non-activating")
                expectEqual(panel.level, .screenSaver, "must sit above full-screen app content on macOS 26")
                expectEqual(panel.collectionBehavior, PreviewPanel.overlayBehavior, "all-Spaces overlay behavior restored after showing")
                expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
                expect(panel.collectionBehavior.contains(.canJoinAllApplications), "visible over other apps' full-screen Spaces")
                expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
                expect(panel.collectionBehavior.contains(.ignoresCycle))
                expectEqual(panel.ignoresMouseEvents, true, "initial hidden panel is click-through")
                panel.show(mode: .recording(level: 0.4, duration: 1.2, prefix: "", optimized: "", pending: "你好"), at: cursor(700, 500))
                expectEqual(panel.mode, .recording(level: 0.4, duration: 1.2, prefix: "", optimized: "", pending: "你好"))
                let expectedSize = PanelLayout.windowSize(contentHeight: PreviewMode.recording(level: 0.4, duration: 1.2, prefix: "", optimized: "", pending: "你好").panelHeight)
                let expectedOrigin = PanelLayout.origin(cursorRect: cursor(700, 500), panelSize: expectedSize, screenFrames: panel.screenFramesProvider())
                expectEqual(panel.frame.size, expectedSize, "panel size must match layout")
                expectEqual(panel.frame.origin, expectedOrigin, "panel must follow the caret rect")
                expectEqual(panel.ignoresMouseEvents, false, "recording panel accepts mic/gear clicks")
                panel.show(mode: .ready(asr: "你好", polished: nil, polishFailed: false, timings: PanelTimings()), at: cursor(700, 500))
                expectEqual(panel.ignoresMouseEvents, false, "ready panel keeps the header controls clickable")
                expectEqual(PreviewMode.ready(asr: "", polished: nil, polishFailed: false, timings: PanelTimings()).showsHeader, true)
                expectEqual(PreviewMode.transcribing(asr: "", timings: PanelTimings()).showsHeader, true)
                expectEqual(PreviewMode.error(message: "x", canRetry: false, timings: PanelTimings()).showsHeader, true)
                expectEqual(PreviewMode.hidden.showsHeader, false)
                expect(panel.isVisible, "panel should be visible after show")
                panel.hidePanel()
                expectEqual(panel.mode, .hidden)
                expect(!panel.isVisible, "panel should be hidden")
            },
            TestCase("CaretGeometry.normalizesReversedRectsAndRejectsGarbage") {
                let reversed = NSRect(x: 100, y: 200, width: -4, height: -20)
                expectEqual(CaretGeometry.normalized(reversed, screenFrames: [screen1]), NSRect(x: 96, y: 180, width: 4, height: 20))
                let insertion = NSRect(x: 300, y: 400, width: 0, height: 18)
                expectEqual(CaretGeometry.normalized(insertion, screenFrames: [screen1]), insertion)
                expectNil(CaretGeometry.normalized(.zero, screenFrames: [screen1]))
                expectNil(CaretGeometry.normalized(NSRect(x: 5000, y: 5000, width: 1, height: 18), screenFrames: [screen1]))
                expectNil(CaretGeometry.normalized(NSRect(x: CGFloat.nan, y: 10, width: 1, height: 18), screenFrames: [screen1]))
            },
            TestCase("PanelLayout.offscreenCursorFallsBackToPrimaryScreen") {
                let offscreen = NSRect(x: 5000, y: 5000, width: 1, height: 18)
                let p = PanelLayout.origin(cursorRect: offscreen, panelSize: size, screenFrames: [screen1, screen2])
                expect(p.x >= screen1.minX + 8 && p.x + size.width <= screen1.maxX - 8, "must clamp on primary screen: \(p)")
                expect(p.y >= screen1.minY + 8 && p.y + size.height <= screen1.maxY - 8, "must clamp on primary screen: \(p)")
            },
            TestCase("PanelMode.heightsAndEquality") {
                expectEqual(PreviewMode.recording(level: 0.1, duration: 2, prefix: "", optimized: "", pending: "").panelHeight, 48)
                expectEqual(PreviewMode.recording(level: 0.1, duration: 1, prefix: "", optimized: "", pending: "你好").panelHeight, 70)
                expectEqual(PreviewMode.error(message: "x", canRetry: true, timings: PanelTimings()).panelHeight, 84)
                expectEqual(PreviewMode.transcribing(asr: "", timings: PanelTimings()).panelHeight, 48)
                expectEqual(PreviewMode.transcribing(asr: "你好", timings: PanelTimings()).panelHeight, 70)
                expectEqual(PreviewMode.ready(asr: "你好", polished: nil, polishFailed: false, timings: PanelTimings()).panelHeight, 70)
                let long = String(repeating: "好", count: 40)
                expectEqual(PreviewMode.ready(asr: long, polished: nil, polishFailed: false, timings: PanelTimings()).panelHeight, 92)
                let veryLong = String(repeating: "好", count: 80)
                expect(PreviewMode.ready(asr: veryLong, polished: nil, polishFailed: false, timings: PanelTimings()).panelHeight > 92, "long text grows beyond two lines")
                expectEqual(PreviewMode.ready(asr: "你好", polished: "你好", polishFailed: false, timings: PanelTimings()).panelHeight, 70)
                expectEqual(PreviewMode.recording(level: 0.5, duration: 1, prefix: "", optimized: "你好", pending: "世界").panelHeight, 70)
            },
            TestCase("PanelMode.displayTextPrefersPolished") {
                let timings = PanelTimings()
                expectEqual(PreviewMode.ready(asr: "原文", polished: nil, polishFailed: false, timings: timings).displayText, "原文")
                expectEqual(PreviewMode.ready(asr: "原文", polished: "润色", polishFailed: false, timings: timings).displayText, "润色")
                expectEqual(PreviewMode.ready(asr: "原文", polished: "", polishFailed: false, timings: timings).displayText, "原文")
                expectEqual(PreviewMode.transcribing(asr: "识别中文本", timings: timings).displayText, "识别中文本")
            },
        ]
    }
}
