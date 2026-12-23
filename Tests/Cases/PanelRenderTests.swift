import AppKit

/// Pixel-level checks for the simplified panel: raw text has no background; only the polished
/// text gets the #d8f999 bottom-2/5 highlight band.
enum PanelRenderTests {
    static var all: [TestCase] {
        [
            TestCase("PanelRender.polishedTextDrawsGreenUnderlineBand") {
                let mode = PreviewMode.ready(
                    asr: "呃那个我们明天上午十点开会吧",
                    polished: "我们明天上午十点开会吧。",
                    polishFailed: false,
                    timings: PanelTimings()
                )
                expect(greenPixelCount(mode) > 500, "polished text must render the #d8f999 band")
            },

            TestCase("PanelRender.rawAndPolishingTextHaveNoGreenOrBlueBackground") {
                let timings = PanelTimings()
                let raw = PreviewMode.ready(asr: "我们明天上午十点开会吧。", polished: nil, polishFailed: false, timings: timings)
                expectEqual(greenPixelCount(raw), 0, "unoptimized ASR text must not be highlighted")
                let same = PreviewMode.ready(asr: "我们明天上午十点开会吧。", polished: "我们明天上午十点开会吧。", polishFailed: false, timings: timings)
                expectEqual(greenPixelCount(same), 0)
                let failed = PreviewMode.ready(asr: "我们明天上午十点开会吧。", polished: "我们明天上午十点开会吧。", polishFailed: true, timings: timings)
                expectEqual(greenPixelCount(failed), 0)
                let transcribing = PreviewMode.transcribing(asr: "我们明天上午十点开会吧。", timings: timings)
                expectEqual(greenPixelCount(transcribing), 0)
                let recording = PreviewMode.recording(level: 0.5, duration: 1.0, optimized: "", pending: "我们明天上午十点开会吧。")
                expectEqual(greenPixelCount(recording), 0)
                expectEqual(bluePixelCount(recording), 0, "partial text no longer uses the old blue background")
            },

            TestCase("PanelRender.longPolishedTextWrapsToTwoLinesWithBand") {
                let long = String(repeating: "我们明天上午十点开会吧。", count: 6)
                let mode = PreviewMode.ready(asr: long, polished: long + "。", polishFailed: false, timings: PanelTimings())
                expect(mode.panelHeight > 70, "long text expands the panel")
                expect(greenPixelCount(mode) > 1_000, "both lines should carry the highlight band")
            },

            TestCase("PanelRender.recordingShowsOnlyPolishedPrefixHighlighted") {
                let mode = PreviewMode.recording(
                    level: 0.5,
                    duration: 1.0,
                    optimized: "语音正在输入的文本",
                    pending: "，呃，在 APP 聊天窗口"
                )
                let green = greenPixelCount(mode)
                let fullGreen = greenPixelCount(PreviewMode.ready(
                    asr: "语音正在输入的文本，呃，在 APP 聊天窗口",
                    polished: "语音正在输入的文本，呃，在 APP 聊天窗口。",
                    polishFailed: false,
                    timings: PanelTimings()
                ))
                expect(green > 300, "polished prefix gets the #d8f999 band (green=\(green) full=\(fullGreen))")
                let pendingOnly = PreviewMode.recording(
                    level: 0.5,
                    duration: 1.0,
                    optimized: "",
                    pending: "语音正在输入的文本，呃，在 APP 聊天窗口"
                )
                expectEqual(greenPixelCount(pendingOnly), 0, "unoptimized tail is plain")
                expect(green < fullGreen, "only the optimized part is highlighted, not the tail (green=\(green) full=\(fullGreen))")
            },
        ]
    }

    @MainActor
    private static func render(_ mode: PreviewMode) -> NSBitmapImageRep? {
        let size = PanelLayout.windowSize(contentHeight: mode.panelHeight)
        let view = PreviewCanvasView(frame: NSRect(origin: .zero, size: size))
        view.mode = mode
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    @MainActor
    private static func greenPixelCount(_ mode: PreviewMode) -> Int {
        guard let rep = render(mode) else { return 0 }
        var count = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(c.redComponent - 216.0 / 255.0) < 0.03
                    && abs(c.greenComponent - 249.0 / 255.0) < 0.03
                    && abs(c.blueComponent - 153.0 / 255.0) < 0.03 {
                    count += 1
                }
            }
        }
        return count
    }

    @MainActor
    private static func bluePixelCount(_ mode: PreviewMode) -> Int {
        guard let rep = render(mode) else { return 0 }
        var count = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.blueComponent > c.redComponent + 0.06 && c.blueComponent > c.greenComponent + 0.02 {
                    count += 1
                }
            }
        }
        return count
    }
}
