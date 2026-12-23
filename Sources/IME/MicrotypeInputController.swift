import AppKit
import InputMethodKit

@objc(MicrotypeInputController)
final class MicrotypeInputController: IMKInputController {
    override func handle(_ event: NSEvent, client sender: Any!) -> Bool {
        nonisolated(unsafe) let unsafeEvent = event
        nonisolated(unsafe) let unsafeSender = sender
        nonisolated(unsafe) let unsafeSelf = self
        nonisolated(unsafe) let fallbackClient = self.client() as AnyObject?
        return MainActor.assumeIsolated {
            let runtime = AppRuntime.shared
            // Keep the bridge pointing at the focused text client for every event that reaches
            // the input method, including flagsChanged (modifier presses) so a global Shift
            // hold always queries the caret of the window that currently has focus.
            runtime.attachClient((unsafeSender as AnyObject?) ?? fallbackClient, controller: unsafeSelf)
            guard unsafeEvent.type == .keyDown || unsafeEvent.type == .keyUp else { return false }
            let keyEvent = KeyEvent(nsEvent: unsafeEvent)
            let action = HandlePolicy.decide(
                event: keyEvent,
                state: runtime.pipeline.state,
                bindings: runtime.bindings
            )
            switch action {
            case .passThrough:
                // Error panels are shown after the state machine returns to idle; Escape must
                // still dismiss any visible panel even though idle keys normally pass through.
                if keyEvent.isEscape, runtime.panel.mode != .hidden {
                    runtime.pipeline.cancel()
                    return true
                }
                return false
            case .openSettings:
                SettingsWindowController.shared.showSettings()
                return true
            case .triggerPressed:
                runtime.pipeline.triggerPressed()
                return true
            case .cancel:
                runtime.pipeline.cancel()
                return true
            case .commitPolished:
                runtime.pipeline.commitPolished()
                return true
            case .commitRaw:
                runtime.pipeline.commitRaw()
                return true
            case .commitEarlyRaw:
                runtime.pipeline.commitEarlyRaw()
                return true
            case .commitPartial:
                runtime.pipeline.commitPartialDuringRecording()
                return true
            case .retry:
                runtime.pipeline.retry()
                return true
            case .consume:
                return true
            }
        }
    }

    override func activateServer(_ sender: Any!) {
        nonisolated(unsafe) let unsafeSender = sender
        nonisolated(unsafe) let unsafeSelf = self
        nonisolated(unsafe) let fallbackClient = self.client() as AnyObject?
        MainActor.assumeIsolated {
            AppRuntime.shared.activate(controller: unsafeSelf, client: (unsafeSender as AnyObject?) ?? fallbackClient)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        nonisolated(unsafe) let unsafeSender = sender
        nonisolated(unsafe) let unsafeSelf = self
        MainActor.assumeIsolated {
            AppRuntime.shared.deactivate(controller: unsafeSelf, client: unsafeSender)
        }
    }

    /// Current IMK client for this controller instance (used to refresh the caret client
    /// right before a hold-key recording starts).
    func currentClientObject() -> AnyObject? {
        if let sender = client() { return sender as AnyObject }
        return nil
    }

    override func commitComposition(_ sender: Any!) {
        MainActor.assumeIsolated {
            AppRuntime.shared.pipeline.cancel()
        }
    }

    /// Menu items shown under the input method's section of the system Input menu
    /// (same place as other IMEs' settings/quit actions). No separate status bar item is needed.
    override func menu() -> NSMenu! {
        Self.makeInputMenu(target: self)
    }

    static func makeInputMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu(title: "Microtype")
        let settings = NSMenuItem(
            title: "Microtype 设置…",
            action: #selector(openSettingsFromMenu(_:)),
            keyEquivalent: ""
        )
        settings.target = target
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: "退出 Microtype",
            action: #selector(quitFromMenu(_:)),
            keyEquivalent: ""
        )
        quit.target = target
        menu.addItem(quit)
        return menu
    }

    @objc private func openSettingsFromMenu(_ sender: Any?) {
        MainActor.assumeIsolated {
            SettingsWindowController.shared.showSettings()
        }
    }

    @objc private func quitFromMenu(_ sender: Any?) {
        MainActor.assumeIsolated {
            NSApp.terminate(nil)
        }
    }

    override func inputControllerWillClose() {
        nonisolated(unsafe) let unsafeSelf = self
        MainActor.assumeIsolated {
            AppRuntime.shared.deactivate(controller: unsafeSelf, client: nil)
        }
        super.inputControllerWillClose()
    }
}
