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
                expectEqual(panel.level, .floating)
                expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
                expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
                expectEqual(panel.ignoresMouseEvents, true)
                panel.show(mode: .recording(level: 0.4, duration: 1.2, partial: ""), at: cursor(700, 500))
                expectEqual(panel.mode, .recording(level: 0.4, duration: 1.2, partial: ""))
                expect(panel.isVisible, "panel should be visible after show")
                panel.hidePanel()
                expectEqual(panel.mode, .hidden)
                expect(!panel.isVisible, "panel should be hidden")
            },
            TestCase("PanelMode.heightsAndEquality") {
                expectEqual(PreviewMode.recording(level: 0.1, duration: 2, partial: "").panelHeight, 84)
                expectEqual(PreviewMode.error(message: "x", canRetry: true, timings: PanelTimings()).panelHeight, 88)
                expect(PreviewMode.ready(asr: "你好", polished: nil, polishFailed: false, timings: PanelTimings()).panelHeight > 84)
            },
        ]
    }
}
