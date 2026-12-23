import AppKit
import Foundation

@MainActor
private final class TextQueue {
    private var items: [String]
    init(_ items: [String]) { self.items = items }
    func next() -> String { items.isEmpty ? "" : items.removeFirst() }
}

/// Re-recording while the previous result panel is still visible must keep the old text and
/// append the new dictation instead of wiping it; plus caret lookup fixes and async audio
/// start failures.
enum RetainAndCaretTests {
    static var all: [TestCase] {
        [
            TestCase("RetainText.shiftAgainAppendsAfterPreviousReadyText") {
                let queue = TextQueue(["第一句话", "第二句话"])
                let asr = FakeAsr { _, _, _ in queue.next() }
                let h = PipelineHarness(
                    asr: asr,
                    config: {
                        $0.general.partialIntervalMs = 0
                        $0.llm.enabled = false
                    }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.finalText, "第一句话")

                // Press Shift again while the ready panel (uncommitted text) is still visible.
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                expectEqual(h.panel.lastPrefix, "第一句话", "old panel text stays as a plain prefix")
                expectEqual(h.panel.lastPartial, "第一句话")

                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "第一句话第二句话", "new dictation appends after the old text")
                expectEqual(h.pipeline.finalText, "第一句话第二句话")
                expectEqual(h.panel.lastReady?.asr, "第一句话第二句话")
                expectEqual(h.panel.lastReady?.polished, "第一句话第二句话")

                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["第一句话第二句话"])
            },

            TestCase("RetainText.llmPolishesOnlyNewPartAndKeepsOldOptimizedPrefix") {
                let queue = TextQueue(["旧原文", "新原文"])
                let asr = FakeAsr { _, _, _ in queue.next() }
                let llm = FakeLlm { text, _, _, _ in
                    if text == "旧原文" { return "旧优化" }
                    if text == "新原文" { return "新优化" }
                    return text
                }
                let h = PipelineHarness(
                    asr: asr,
                    llm: llm,
                    config: { $0.general.partialIntervalMs = 0 }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.finalText, "旧优化")
                expectEqual(llm.calls.map(\.text), ["旧原文"])

                h.pipeline.triggerPressed()
                expectEqual(h.panel.lastPrefix, "旧优化")
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.rawAsr, "旧原文新原文")
                expectEqual(h.pipeline.finalText, "旧优化新优化", "old optimized text kept, only new part polished")
                expectEqual(llm.calls.map(\.text), ["旧原文", "新原文"], "LLM only receives the new dictation")
                expectEqual(h.panel.lastReady?.asr, "旧原文新原文")
                expectEqual(h.panel.lastReady?.polished, "旧优化新优化")

                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["旧优化新优化"])
            },

            TestCase("RetainText.spaceDuringRecordingCommitsPrefixPlusNewRaw") {
                let queue = TextQueue(["第一句话", "第二句话"])
                let asr = FakeAsr { _, _, _ in queue.next() }
                let h = PipelineHarness(
                    asr: asr,
                    config: {
                        $0.general.partialIntervalMs = 20
                        $0.llm.enabled = false
                    }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)

                h.pipeline.triggerPressed()
                await waitUntil { h.panel.lastPending == "第二句话" }
                expectEqual(h.panel.lastPrefix, "第一句话")
                h.pipeline.commitPartialDuringRecording()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["第一句话第二句话"])
                expectEqual(h.pipeline.state, .idle)
                expectEqual(h.panel.last, .hide)
            },

            TestCase("RetainText.escapeDiscardsCarriedText") {
                let queue = TextQueue(["第一句话", "第三句话"])
                let asr = FakeAsr { _, _, _ in queue.next() }
                let h = PipelineHarness(
                    asr: asr,
                    config: {
                        $0.general.partialIntervalMs = 0
                        $0.llm.enabled = false
                    }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)

                h.pipeline.triggerPressed()
                expectEqual(h.panel.lastPrefix, "第一句话")
                h.pipeline.cancel()
                expectEqual(h.pipeline.state, .idle)

                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.panel.lastPrefix, "", "cancelled text is not carried over")
                expectEqual(h.pipeline.finalText, "第三句话")
                expectEqual(h.pipeline.rawAsr, "第三句话")
            },

            TestCase("RetainText.shiftAfterFailedAsrKeepsPreviousText") {
                let counter = LockedCounter()
                let asr = FakeAsr { _, _, _ in
                    switch counter.next() {
                    case 0: return "第一句话"
                    case 1, 2: throw AsrError.timeout
                    default: return "第二句话"
                    }
                }
                let h = PipelineHarness(
                    asr: asr,
                    config: {
                        $0.general.partialIntervalMs = 0
                        $0.llm.enabled = false
                    }
                )
                h.recordAndRelease()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.finalText, "第一句话")

                // The next recording fails (initial + automatic retry); the failed panel keeps
                // the carried text as its prefix.
                h.pipeline.triggerPressed()
                expectEqual(h.panel.lastPrefix, "第一句话")
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .failed)

                // Pressing Shift again after the failure still carries the old text.
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                expectEqual(h.panel.lastPrefix, "第一句话", "failed recording must not drop uncommitted text")
                h.pipeline.triggerReleased()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.pipeline.state, .ready)
                expectEqual(h.pipeline.finalText, "第一句话第二句话")

                h.pipeline.commitPolished()
                await h.pipeline.waitForCurrentWork()
                expectEqual(h.client.inserted, ["第一句话第二句话"])
            },

            TestCase("RetainText.asyncAudioStartFailureShowsErrorAndCleansUp") {
                let h = PipelineHarness(asr: FakeAsr.returning("不应到达"))
                h.pipeline.triggerPressed()
                expectEqual(h.pipeline.state, .recording)
                h.audio.emitStartFailed(.permissionDenied)
                expectEqual(h.pipeline.state, .idle)
                expect(h.panel.lastError?.message.contains("没有麦克风权限") == true, "shows the audio error")
                expect(!h.ducker.active, "no volume duck remains")
                expectEqual(h.audio.cancelCount, 1)
            },

            TestCase("Caret.usableRepairsZeroHeightInsertionRects") {
                let screens = [NSRect(x: 0, y: 0, width: 1512, height: 982)]
                let zeroHeight = ClientBridge.usable(NSRect(x: 300, y: 400, width: 0, height: 0), screenFrames: screens)
                expectEqual(zeroHeight, NSRect(x: 300, y: 400, width: 1, height: 18))
                expectNil(ClientBridge.usable(.zero, screenFrames: screens), "a zero rect is not a caret")
                let normal = ClientBridge.usable(NSRect(x: 300, y: 400, width: 0, height: 18), screenFrames: screens)
                expectEqual(normal, NSRect(x: 300, y: 400, width: 0, height: 18))
                // Some IMK clients return denormal garbage from firstRect while answering the
                // line-height query correctly; it must not be mistaken for a caret at x≈0.
                let garbage = NSRect(x: 1.6080749353408704e-314, y: 300.5,
                                     width: 1.6080749353408704e-314, height: -1)
                expectNil(ClientBridge.usable(garbage, screenFrames: screens), "denormal firstRect reply is garbage")
                let lineHeight = NSRect(x: 466, y: 413, width: 1, height: 21)
                expectEqual(ClientBridge.usable(lineHeight, screenFrames: screens), lineHeight)
                // View/field-sized rects are not caret lines.
                expectNil(ClientBridge.usable(NSRect(x: 100, y: 200, width: 400, height: 21), screenFrames: screens))
                expectNil(ClientBridge.usable(NSRect(x: 100, y: 200, width: 1, height: 300), screenFrames: screens))
            },

            TestCase("Caret.accessibilityRejectsWholeElementFrames") {
                let fieldFrame = NSRect(x: 460, y: 1400, width: 300, height: 22)
                // Empty field: AXBoundsForRange(0, 1) can return the entire field frame.
                expect(!AccessibilityCaret.isCaretLike(fieldFrame, probe: CFRange(location: 0, length: 1), elementFrame: fieldFrame))
                expect(!AccessibilityCaret.isCaretLike(NSRect(x: 460, y: 1400, width: 300, height: 400), probe: CFRange(location: 0, length: 1), elementFrame: fieldFrame))
                // Real caret line and single-character probe.
                expect(AccessibilityCaret.isCaretLike(NSRect(x: 470, y: 1403, width: 2, height: 18), probe: CFRange(location: 4, length: 0), elementFrame: fieldFrame))
                expect(AccessibilityCaret.isCaretLike(NSRect(x: 470, y: 1403, width: 14, height: 18), probe: CFRange(location: 3, length: 1), elementFrame: fieldFrame))
                // Zero-height or absurdly tall rects are not carets.
                expect(!AccessibilityCaret.isCaretLike(NSRect(x: 470, y: 1403, width: 2, height: 0), probe: CFRange(location: 4, length: 0), elementFrame: fieldFrame))
                expect(!AccessibilityCaret.isCaretLike(NSRect(x: 470, y: 1403, width: 2, height: 200), probe: CFRange(location: 4, length: 0), elementFrame: fieldFrame))
            },

            TestCase("Caret.candidateIndicesAndAXConversion") {
                expectEqual(ClientBridge.candidateIndices(selected: NSRange(location: 42, length: 0)), [42])
                expectEqual(ClientBridge.candidateIndices(selected: NSRange(location: 10, length: 4)), [14, 10])
                expectEqual(ClientBridge.candidateIndices(selected: NSRange(location: NSNotFound, length: 0)), [0])

                let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
                    ?? NSScreen.screens.first?.frame.height ?? 900
                let cocoa = AccessibilityCaret.cocoaRect(fromAX: CGRect(x: 100, y: 20, width: 2, height: 18))
                expectEqual(cocoa.origin.x, 100)
                expectEqual(cocoa.origin.y, primary - 20 - 18)
                expectEqual(cocoa.width, 2)
                expectEqual(cocoa.height, 18)
            },

            TestCase("PanelText.carriedPrefixPrecedesNewOptimizedRange") {
                let mode = PreviewMode.recording(
                    level: 0,
                    duration: 1,
                    prefix: "旧文本",
                    optimized: "新优化",
                    pending: "，尾部"
                )
                expectEqual(mode.displayText, "旧文本新优化，尾部")
                expectEqual(mode.panelHeight, 70, "one header row plus one text line")

                let rendered = PreviewCanvasView.joinedText(
                    prefix: "旧文本",
                    optimized: "新优化",
                    pending: "，尾部",
                    cursor: true
                )
                expectEqual(rendered.text, "旧文本新优化，尾部_")
                expectEqual(rendered.optimizedRange, NSRange(location: 3, length: 3))

                let ascii = PreviewCanvasView.joinedText(
                    prefix: "old",
                    optimized: "new",
                    pending: "tail",
                    cursor: false
                )
                expectEqual(ascii.text, "old new tail")
                expectEqual(ascii.optimizedRange, NSRange(location: 4, length: 3))
            },
        ]
    }
}
