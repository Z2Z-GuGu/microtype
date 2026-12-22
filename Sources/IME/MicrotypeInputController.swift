import AppKit
import InputMethodKit

/// Minimal controller shell (policy arrives in T1.2, state machine in T1.3).
final class MicrotypeInputController: IMKInputController {
    override func handle(_ event: NSEvent, client sender: Any!) -> Bool {
        return false
    }
}
