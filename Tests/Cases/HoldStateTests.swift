import Foundation

enum HoldStateTests {
    static let shift = TriggerSpec.modifier(.shift)

    static func shiftDown(_ t: Double, keyCode: UInt16 = KeyCode.leftShift) -> (KeyModifiers, UInt16, Double) {
        ([.shift], keyCode, t)
    }

    static var all: [TestCase] {
        [
            TestCase("HoldState.shortShiftTapNeverTriggers") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                expectEqual(d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0), [])
                expectEqual(d.advance(to: 200), [])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 200), [])
                expectEqual(d.advance(to: 500), [])
                expectEqual(d.holding, false)
            },
            TestCase("HoldState.shiftHold250msTriggersBeginAndReleaseEnds") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                expectEqual(d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0), [])
                expectEqual(d.advance(to: 249), [])
                expectEqual(d.advance(to: 250), [.holdBegan])
                expectEqual(d.holding, true)
                expectEqual(d.advance(to: 300), [], "no duplicate holdBegan")
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 400), [.holdEnded])
                expectEqual(d.holding, false)
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 450), [], "extra release ignored")
            },
            TestCase("HoldState.shiftPlusLetterBeforeThresholdNeverTriggers") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                expectEqual(d.handleKeyDown(keyCode: KeyCode.a, modifiers: [.shift], isRepeat: false, at: 100), [])
                expectEqual(d.advance(to: 400), [], "Shift+A must not start recording")
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 500), [])
                // A later real hold still works.
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 600)
                expectEqual(d.advance(to: 850), [.holdBegan])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 900), [.holdEnded])
            },
            TestCase("HoldState.keyAfterThresholdDoesNotCancelOrDuplicate") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                expectEqual(d.advance(to: 250), [.holdBegan])
                expectEqual(d.handleKeyDown(keyCode: KeyCode.a, modifiers: [.shift], isRepeat: false, at: 300), [])
                expectEqual(d.advance(to: 500), [])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 600), [.holdEnded])
            },
            TestCase("HoldState.shiftPlusScrollBeforeThresholdNeverTriggers") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                expectEqual(d.handleScroll(at: 100), [])
                expectEqual(d.advance(to: 400), [], "Shift+scroll must not start recording")
                expectEqual(d.handleScroll(at: 420), [])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 500), [])
                // A later real hold still works.
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 600)
                expectEqual(d.advance(to: 850), [.holdBegan])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 900), [.holdEnded])
            },
            TestCase("HoldState.scrollAfterThresholdCancelsHold") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                expectEqual(d.advance(to: 250), [.holdBegan])
                expectEqual(d.handleScroll(at: 300), [.holdCancelled])
                expectEqual(d.holding, false)
                expectEqual(d.handleScroll(at: 320), [], "continuous scrolling cancels only once")
                expectEqual(d.advance(to: 500), [])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 600), [], "release after scroll cancel is a plain Shift tap")
                // Next hold after releasing works normally.
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 700)
                expectEqual(d.advance(to: 950), [.holdBegan])
            },
            TestCase("HoldState.scrollIgnoredInToggleAndRegularModes") {
                var toggle = HoldKeyDetector(trigger: shift, holdMs: 250, mode: .toggle)
                _ = toggle.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                expectEqual(toggle.handleScroll(at: 100), [])
                var regular = HoldKeyDetector(trigger: .regular(keyCode: KeyCode.f5, name: "f5"), holdMs: 250)
                expectEqual(regular.handleScroll(at: 100), [])
            },
            TestCase("HoldState.otherModifierDuringPendingCancels") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                expectEqual(d.handleFlagsChanged(modifiers: [.shift, .command], keyCode: KeyCode.leftCommand, at: 100), [])
                expectEqual(d.advance(to: 400), [])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 500), [])
            },
            TestCase("HoldState.rightShiftAlsoTriggers") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                expectEqual(d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.rightShift, at: 0), [])
                expectEqual(d.advance(to: 250), [.holdBegan])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.rightShift, at: 300), [.holdEnded])
            },
            TestCase("HoldState.repeatedFlagsWhileDownDoesNotRestart") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                expectEqual(d.handleFlagsChanged(modifiers: [.shift, .capsLock], keyCode: KeyCode.leftShift, at: 240), [])
                expectEqual(d.advance(to: 250), [.holdBegan], "pending timestamp must not reset")
            },
            TestCase("HoldState.rightOptionOnlyRightKeyTriggers") {
                var d = HoldKeyDetector(trigger: .modifier(.rightOption), holdMs: 250)
                // Left option (keyCode 58) is unrelated.
                expectEqual(d.handleFlagsChanged(modifiers: [.option], keyCode: KeyCode.leftOption, at: 0), [])
                expectEqual(d.advance(to: 300), [])
                // Right option (keyCode 61) starts the hold.
                expectEqual(d.handleFlagsChanged(modifiers: [.option], keyCode: KeyCode.rightOption, at: 300), [])
                expectEqual(d.advance(to: 550), [.holdBegan])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.rightOption, at: 700), [.holdEnded])
            },
            TestCase("HoldState.fnTrigger") {
                var d = HoldKeyDetector(trigger: .modifier(.fn), holdMs: 250)
                expectEqual(d.handleFlagsChanged(modifiers: [.function], keyCode: KeyCode.fn, at: 0), [])
                expectEqual(d.advance(to: 250), [.holdBegan])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.fn, at: 300), [.holdEnded])
            },
            TestCase("HoldState.degradedToggleTwoStage") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250, mode: .toggle)
                expectEqual(d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0), [.togglePressed])
                expectEqual(d.advance(to: 400), [], "toggle mode never emits holdBegan")
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 500), [])
                expectEqual(d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 700), [.togglePressed])
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 750), [])
            },
            TestCase("HoldState.regularTriggerIgnoredByDetector") {
                var d = HoldKeyDetector(trigger: .regular(keyCode: KeyCode.f5, name: "f5"), holdMs: 250)
                expectEqual(d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0), [])
                expectEqual(d.advance(to: 500), [])
                expectEqual(d.handleKeyDown(keyCode: KeyCode.f5, modifiers: [], isRepeat: false, at: 100), [])
            },
            TestCase("HoldState.resetClearsPendingAndHolding") {
                var d = HoldKeyDetector(trigger: shift, holdMs: 250)
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 0)
                d.reset()
                expectEqual(d.advance(to: 300), [])
                _ = d.handleFlagsChanged(modifiers: [.shift], keyCode: KeyCode.leftShift, at: 400)
                expectEqual(d.advance(to: 650), [.holdBegan])
                d.reset()
                expectEqual(d.holding, false)
                expectEqual(d.handleFlagsChanged(modifiers: [], keyCode: KeyCode.leftShift, at: 700), [])
            },
            TestCase("HoldState.flagMappingFromCGEventFlags") {
                let mods = HoldTapEngine.keyModifiers(from: [.maskShift, .maskAlternate, .maskCommand])
                expect(mods.contains(.shift))
                expect(mods.contains(.option))
                expect(mods.contains(.command))
                expect(!mods.contains(.control))
                expect(!mods.contains(.function))
            },
        ]
    }
}
