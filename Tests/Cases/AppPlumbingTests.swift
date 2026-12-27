import AppKit
import AVFoundation
import Foundation

@MainActor
private final class TapProbe {
    var levels: [Float] = []
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

/// Guards against regressions in app-level plumbing that only shows up in a real app run:
/// the Edit menu needed for paste in settings, the input-method menu entries, and running the
/// audio tap block off the main thread.
enum AppPlumbingTests {
    static var all: [TestCase] {
        [
            TestCase("AppMenu.editMenuProvidesTextFieldPasteShortcut") {
                let menu = AppMenu.makeMainMenu()
                let edit = menu.items.compactMap(\.submenu).first { $0.title == "编辑" }
                expect(edit != nil, "main menu needs an Edit submenu for responder actions")
                let items = edit?.items ?? []
                let paste = items.first { $0.action == #selector(NSText.paste(_:)) }
                expectEqual(paste?.keyEquivalent, "v")
                expect(paste?.keyEquivalentModifierMask.contains(.command) == true)
                expect(paste?.target == nil, "paste: must dispatch through the responder chain")
                let copy = items.first { $0.action == #selector(NSText.copy(_:)) }
                expectEqual(copy?.keyEquivalent, "c")
                let cut = items.first { $0.action == #selector(NSText.cut(_:)) }
                expectEqual(cut?.keyEquivalent, "x")
                let selectAll = items.first { $0.action == #selector(NSText.selectAll(_:)) }
                expectEqual(selectAll?.keyEquivalent, "a")
                let undo = items.first { $0.action == Selector(("undo:")) }
                expectEqual(undo?.keyEquivalent, "z")
                let redo = items.first { $0.action == Selector(("redo:")) }
                expectEqual(redo?.keyEquivalent, "z")
                expect(redo?.keyEquivalentModifierMask.contains(.shift) == true)
            },

            TestCase("InputMenu.exposesSettingsAndQuitInSystemInputMenu") {
                let target = NSObject()
                let menu = MicrotypeInputController.makeInputMenu(target: target)
                let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                expectEqual(titles, ["Microtype 设置…", "退出 Microtype"])
                for item in menu.items where !item.isSeparatorItem {
                    expect(item.target === target)
                    expect(item.action != nil)
                }
                expectEqual(NSStringFromSelector(menu.items[0].action!), "openSettingsFromMenu:")
                expectEqual(NSStringFromSelector(menu.items[2].action!), "quitFromMenu:")
            },

            TestCase("SettingsWindow.fiveTabsConfigured") {
                expectEqual(SettingsWindowController.tabTitles, ["通用", "ASR", "LLM", "替换", "调试"])
                expectEqual(SettingsWindowController.windowSize, NSSize(width: 560, height: 420))
            },

            TestCase("SystemSettingsLinks.pointToExactPrivacyPanes") {
                expectEqual(
                    SystemSettingsLinks.inputMonitoring,
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
                )
                expectEqual(
                    SystemSettingsLinks.microphone,
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
                )
                expect(URL(string: SystemSettingsLinks.inputMonitoring) != nil)
                expect(URL(string: SystemSettingsLinks.microphone) != nil)
            },

            TestCase("AudioTap.callbackFromRenderThreadDoesNotAssertMainActor") {
                let probe = TapProbe()
                let state = AudioTapState(
                    inputRate: 48_000,
                    maxBytes: 1_000_000,
                    onLevel: { probe.levels.append($0) },
                    onLimitReached: {}
                )
                let box = TapBlockBox(AudioCaptureEngine.makeTapBlock(state: state, channelCount: 2))
                let finished = FlagBox()
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let format = AVAudioFormat(
                        commonFormat: .pcmFormatFloat32,
                        sampleRate: 48_000,
                        channels: 2,
                        interleaved: false
                    ), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else {
                        finished.set()
                        return
                    }
                    buffer.frameLength = 1024
                    if let data = buffer.floatChannelData {
                        for channel in 0..<2 {
                            for frame in 0..<1024 {
                                data[channel][frame] = 0.2
                            }
                        }
                    }
                    let now = AVAudioTime(sampleTime: 0, atRate: 48_000)
                    for _ in 0..<4 {
                        box.block(buffer, now)
                    }
                    finished.set()
                }
                await waitUntil(timeoutMs: 3_000) { finished.isSet && probe.levels.count >= 4 }
                expect(probe.levels.count >= 4, "tap block must deliver level callbacks to the main actor")
                expect(state.buffer.count > 0, "tap block must append resampled PCM")
            },
        ]
    }
}

private final class TapBlockBox: @unchecked Sendable {
    let block: (AVAudioPCMBuffer, AVAudioTime) -> Void

    init(_ block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        self.block = block
    }
}
