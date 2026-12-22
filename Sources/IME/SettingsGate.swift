import Foundation

@MainActor
protocol SettingsPresenting: AnyObject {
    func showSettings()
}

/// Decides whether a key event should open the settings window and calls the presenter.
@MainActor
enum SettingsGate {
    /// Returns true when the event was consumed to open the settings window.
    @discardableResult
    static func handle(event: KeyEvent, state: IMEState, bindings: KeyBindings, presenter: SettingsPresenting) -> Bool {
        let action = HandlePolicy.decide(event: event, state: state, bindings: bindings)
        guard action == .openSettings else { return false }
        presenter.showSettings()
        return true
    }
}
