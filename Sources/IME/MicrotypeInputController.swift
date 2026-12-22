import AppKit
import InputMethodKit

final class MicrotypeInputController: IMKInputController {
    private var stateMachine = StateMachine()

    override func handle(_ event: NSEvent, client sender: Any!) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp else { return false }
        let keyEvent = KeyEvent(nsEvent: event)
        let action = HandlePolicy.decide(event: keyEvent, state: stateMachine.state, bindings: KeyBindings())
        switch action {
        case .passThrough:
            return false
        case .openSettings:
            // IMK delivers handle() on the main thread; hop to the main actor for AppKit work.
            MainActor.assumeIsolated {
                SettingsWindowController.shared.showSettings()
            }
            return true
        default:
            // Other actions are wired to the voice pipeline in later tasks (T3.5+).
            return true
        }
    }
}
