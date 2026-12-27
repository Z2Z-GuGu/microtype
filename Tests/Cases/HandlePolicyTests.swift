import Foundation

enum HandlePolicyTests {
    static let bindings = KeyBindings()

    static func charEvent(_ char: String, keyCode: UInt16, modifiers: KeyModifiers = []) -> KeyEvent {
        KeyEvent(kind: .keyDown, keyCode: keyCode, characters: char, modifiers: modifiers)
    }

    static var all: [TestCase] {
        [
            TestCase("HandlePolicy.cmdComboPassesThrough") {
                let e = KeyEvent(keyCode: KeyCode.c, characters: "c", modifiers: .command)
                expectEqual(HandlePolicy.decide(event: e, state: .idle, bindings: bindings), .passThrough)
                expectEqual(HandlePolicy.decide(event: e, state: .ready, bindings: bindings), .passThrough)
                expectEqual(HandlePolicy.decide(event: e, state: .recording, bindings: bindings), .passThrough)
            },
            TestCase("HandlePolicy.ctrlAndOptionPassThrough") {
                let ctrl = KeyEvent(keyCode: KeyCode.a, characters: "a", modifiers: .control)
                let opt = KeyEvent(keyCode: KeyCode.v, characters: "v", modifiers: .option)
                let cmdOpt = KeyEvent(keyCode: KeyCode.space, characters: " ", modifiers: [.command, .option])
                for state in [IMEState.idle, .recording, .ready, .failed, .transcribing, .polishing] {
                    expectEqual(HandlePolicy.decide(event: ctrl, state: state, bindings: bindings), .passThrough, "ctrl in \(state)")
                    expectEqual(HandlePolicy.decide(event: opt, state: state, bindings: bindings), .passThrough, "opt in \(state)")
                    expectEqual(HandlePolicy.decide(event: cmdOpt, state: state, bindings: bindings), .passThrough, "cmd+opt in \(state)")
                }
            },
            TestCase("HandlePolicy.arrowsAndFunctionKeysPassThroughInIdle") {
                let codes: [UInt16] = [KeyCode.leftArrow, KeyCode.rightArrow, KeyCode.downArrow, KeyCode.upArrow, KeyCode.home, KeyCode.end, KeyCode.pageUp, KeyCode.pageDown, KeyCode.forwardDelete, KeyCode.f1, KeyCode.f2, KeyCode.f3, KeyCode.f4, KeyCode.f6, KeyCode.f12]
                for code in codes {
                    let e = KeyEvent(keyCode: code, characters: nil)
                    expectEqual(HandlePolicy.decide(event: e, state: .idle, bindings: bindings), .passThrough, "code \(code) in idle")
                }
            },
            TestCase("HandlePolicy.normalCharactersPassThroughInIdle") {
                let e = charEvent("a", keyCode: KeyCode.a)
                expectEqual(HandlePolicy.decide(event: e, state: .idle, bindings: bindings), .passThrough)
                let upper = charEvent("A", keyCode: KeyCode.a, modifiers: [.shift])
                expectEqual(HandlePolicy.decide(event: upper, state: .idle, bindings: bindings), .passThrough)
                let keyUp = KeyEvent(kind: .keyUp, keyCode: KeyCode.a, characters: "a")
                expectEqual(HandlePolicy.decide(event: keyUp, state: .recording, bindings: bindings), .passThrough)
            },
            TestCase("HandlePolicy.bareVPassesThroughInIdle") {
                let v = charEvent("v", keyCode: KeyCode.v)
                expectEqual(HandlePolicy.decide(event: v, state: .idle, bindings: bindings), .passThrough)
                let shifted = charEvent("V", keyCode: KeyCode.v, modifiers: [.shift])
                expectEqual(HandlePolicy.decide(event: shifted, state: .idle, bindings: bindings), .passThrough)
                let cmdV = charEvent("v", keyCode: KeyCode.v, modifiers: .command)
                expectEqual(HandlePolicy.decide(event: cmdV, state: .idle, bindings: bindings), .passThrough)
                expectEqual(HandlePolicy.decide(event: v, state: .recording, bindings: bindings), .cancelAndPassThrough, "v during recording cancels and types")
                expectEqual(HandlePolicy.decide(event: v, state: .ready, bindings: bindings), .passThrough, "v in ready passes through")
            },
            TestCase("HandlePolicy.recordingTypingCharacterCancelsAndPassesThrough") {
                let a = charEvent("a", keyCode: KeyCode.a)
                let shiftedA = charEvent("A", keyCode: KeyCode.a, modifiers: [.shift])
                let bang = charEvent("!", keyCode: KeyCode.one, modifiers: [.shift])
                let space = charEvent(" ", keyCode: KeyCode.space)
                let ret = charEvent("\r", keyCode: KeyCode.returnKey)
                let esc = charEvent("\u{1b}", keyCode: KeyCode.escape)
                let arrow = KeyEvent(keyCode: KeyCode.leftArrow, characters: "\u{F702}")
                let del = KeyEvent(keyCode: KeyCode.delete, characters: "\u{7F}")
                expectEqual(HandlePolicy.decide(event: a, state: .recording, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: shiftedA, state: .recording, bindings: bindings), .cancelAndPassThrough, "slow Shift+A types A")
                expectEqual(HandlePolicy.decide(event: bang, state: .recording, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: space, state: .recording, bindings: bindings), .commitPartial)
                expectEqual(HandlePolicy.decide(event: ret, state: .recording, bindings: bindings), .consume)
                expectEqual(HandlePolicy.decide(event: esc, state: .recording, bindings: bindings), .cancel)
                expectEqual(HandlePolicy.decide(event: arrow, state: .recording, bindings: bindings), .consume)
                expectEqual(HandlePolicy.decide(event: del, state: .recording, bindings: bindings), .consume)
            },
            TestCase("HandlePolicy.typingCharacterCancelsTranscribingAndPolishing") {
                let a = charEvent("a", keyCode: KeyCode.a)
                let shiftedA = charEvent("A", keyCode: KeyCode.a, modifiers: [.shift])
                let arrow = KeyEvent(keyCode: KeyCode.leftArrow, characters: "\u{F702}")
                expectEqual(HandlePolicy.decide(event: a, state: .transcribing, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: shiftedA, state: .transcribing, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: arrow, state: .transcribing, bindings: bindings), .consume)
                expectEqual(HandlePolicy.decide(event: a, state: .polishing, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: shiftedA, state: .polishing, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: arrow, state: .polishing, bindings: bindings), .consume)
            },
            TestCase("HandlePolicy.repeatSpaceDuringRecordingIsSwallowed") {
                let repeatSpace = KeyEvent(kind: .keyDown, keyCode: KeyCode.space, characters: " ", modifiers: [.shift], isRepeat: true)
                expectEqual(HandlePolicy.decide(event: repeatSpace, state: .recording, bindings: bindings), .consume)
                let shiftedSpace = KeyEvent(kind: .keyDown, keyCode: KeyCode.space, characters: " ", modifiers: [.shift])
                expectEqual(HandlePolicy.decide(event: shiftedSpace, state: .recording, bindings: bindings), .commitPartial)
            },
            TestCase("HandlePolicy.readySpaceEnterEsc") {
                let space = charEvent(" ", keyCode: KeyCode.space)
                let ret = charEvent("\r", keyCode: KeyCode.returnKey)
                let esc = charEvent("\u{1b}", keyCode: KeyCode.escape)
                let r = charEvent("r", keyCode: KeyCode.r)
                expectEqual(HandlePolicy.decide(event: space, state: .ready, bindings: bindings), .commitPolished)
                expectEqual(HandlePolicy.decide(event: ret, state: .ready, bindings: bindings), .commitRaw)
                expectEqual(HandlePolicy.decide(event: esc, state: .ready, bindings: bindings), .cancel)
                expectEqual(HandlePolicy.decide(event: r, state: .ready, bindings: bindings), .consume)
                expectEqual(HandlePolicy.decide(event: charEvent("x", keyCode: KeyCode.x), state: .ready, bindings: bindings), .passThrough)
            },
            TestCase("HandlePolicy.failedRetryAndEsc") {
                let r = charEvent("r", keyCode: KeyCode.r)
                let esc = charEvent("\u{1b}", keyCode: KeyCode.escape)
                expectEqual(HandlePolicy.decide(event: r, state: .failed, bindings: bindings), .retry)
                expectEqual(HandlePolicy.decide(event: r, state: .recording, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: esc, state: .failed, bindings: bindings), .cancel)
            },
            TestCase("HandlePolicy.polishingSpaceCommitsEarlyRaw") {
                let space = charEvent(" ", keyCode: KeyCode.space)
                let ret = charEvent("\r", keyCode: KeyCode.returnKey)
                expectEqual(HandlePolicy.decide(event: space, state: .polishing, bindings: bindings), .commitEarlyRaw)
                expectEqual(HandlePolicy.decide(event: ret, state: .polishing, bindings: bindings), .commitEarlyRaw)
                expectEqual(HandlePolicy.decide(event: charEvent("a", keyCode: KeyCode.a), state: .polishing, bindings: bindings), .cancelAndPassThrough)
                expectEqual(HandlePolicy.decide(event: space, state: .transcribing, bindings: bindings), .consume)
            },
            TestCase("HandlePolicy.regularTriggerToggle") {
                let bindings = KeyBindings(trigger: .regular(keyCode: KeyCode.f5, name: "f5"))
                let f5 = KeyEvent(keyCode: KeyCode.f5)
                expectEqual(HandlePolicy.decide(event: f5, state: .idle, bindings: bindings), .triggerPressed)
                expectEqual(HandlePolicy.decide(event: f5, state: .recording, bindings: bindings), .triggerPressed)
                expectEqual(HandlePolicy.decide(event: f5, state: .ready, bindings: bindings), .triggerPressed)
                expectEqual(HandlePolicy.decide(event: f5, state: .transcribing, bindings: bindings), .triggerPressed)
                expectEqual(HandlePolicy.decide(event: f5, state: .polishing, bindings: bindings), .triggerPressed)
                // Unrelated function key still passes.
                expectEqual(HandlePolicy.decide(event: KeyEvent(keyCode: KeyCode.f6), state: .idle, bindings: bindings), .passThrough)
            },
            TestCase("HandlePolicy.escapeInIdlePassesThrough") {
                let esc = charEvent("\u{1b}", keyCode: KeyCode.escape)
                expectEqual(HandlePolicy.decide(event: esc, state: .idle, bindings: bindings), .passThrough)
            },
            TestCase("HandlePolicy.repeatKeyDownFollowsStateRules") {
                let repeatSpace = KeyEvent(kind: .keyDown, keyCode: KeyCode.space, characters: " ", modifiers: [], isRepeat: true)
                expectEqual(HandlePolicy.decide(event: repeatSpace, state: .ready, bindings: bindings), .commitPolished)
            },
        ]
    }
}
