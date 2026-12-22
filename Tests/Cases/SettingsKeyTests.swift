import Foundation

@MainActor
final class SpySettingsPresenter: SettingsPresenting {
    var openCount = 0
    func showSettings() { openCount += 1 }
}

enum SettingsKeyTests {
    static var all: [TestCase] {
        [
            TestCase("SettingsKey.bareVOpensWindow") {
                let presenter = SpySettingsPresenter()
                let bindings = KeyBindings()
                let v = KeyEvent(keyCode: KeyCode.v, characters: "v")
                let opened = SettingsGate.handle(event: v, state: .idle, bindings: bindings, presenter: presenter)
                expect(opened)
                expectEqual(presenter.openCount, 1)
            },
            TestCase("SettingsKey.shiftVDoesNotOpen") {
                let presenter = SpySettingsPresenter()
                let bindings = KeyBindings()
                let shiftV = KeyEvent(keyCode: KeyCode.v, characters: "V", modifiers: .shift)
                let opened = SettingsGate.handle(event: shiftV, state: .idle, bindings: bindings, presenter: presenter)
                expect(!opened)
                expectEqual(presenter.openCount, 0)
            },
            TestCase("SettingsKey.commandVDoesNotOpen") {
                let presenter = SpySettingsPresenter()
                let bindings = KeyBindings()
                let cmdV = KeyEvent(keyCode: KeyCode.v, characters: "v", modifiers: .command)
                let opened = SettingsGate.handle(event: cmdV, state: .idle, bindings: bindings, presenter: presenter)
                expect(!opened)
                expectEqual(presenter.openCount, 0)
            },
            TestCase("SettingsKey.vDuringRecordingDoesNotOpen") {
                let presenter = SpySettingsPresenter()
                let bindings = KeyBindings()
                let v = KeyEvent(keyCode: KeyCode.v, characters: "v")
                for state in [IMEState.recording, .transcribing, .polishing, .ready, .failed] {
                    let opened = SettingsGate.handle(event: v, state: state, bindings: bindings, presenter: presenter)
                    expect(!opened, "v in \(state.rawValue)")
                }
                expectEqual(presenter.openCount, 0)
            },
            TestCase("SettingsWindow.fiveTabsConfigured") {
                expectEqual(SettingsWindowController.tabTitles, ["通用", "ASR", "LLM", "替换", "调试"])
                expectEqual(SettingsWindowController.windowSize, NSSize(width: 560, height: 420))
            },
        ]
    }
}
