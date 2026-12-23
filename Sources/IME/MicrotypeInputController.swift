import AppKit
import InputMethodKit

@objc(MicrotypeInputController)
final class MicrotypeInputController: IMKInputController {
    override func handle(_ event: NSEvent, client sender: Any!) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp else { return false }
        nonisolated(unsafe) let unsafeEvent = event
        nonisolated(unsafe) let unsafeSender = sender
        return MainActor.assumeIsolated {
            let runtime = AppRuntime.shared
            runtime.attachClient(unsafeSender as AnyObject?)
            let keyEvent = KeyEvent(nsEvent: unsafeEvent)
            let action = HandlePolicy.decide(
                event: keyEvent,
                state: runtime.pipeline.state,
                bindings: runtime.bindings
            )
            switch action {
            case .passThrough:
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
        MainActor.assumeIsolated {
            AppRuntime.shared.activate(client: unsafeSender)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        nonisolated(unsafe) let unsafeSender = sender
        MainActor.assumeIsolated {
            AppRuntime.shared.deactivate(client: unsafeSender)
        }
    }

    override func commitComposition(_ sender: Any!) {
        MainActor.assumeIsolated {
            AppRuntime.shared.pipeline.cancel()
        }
    }

    override func inputControllerWillClose() {
        MainActor.assumeIsolated {
            AppRuntime.shared.deactivate(client: nil)
        }
        super.inputControllerWillClose()
    }
}
