import Foundation

enum HoldEvent: Equatable, Sendable {
    case holdBegan
    case holdEnded
    case togglePressed
    /// The user scrolled while holding the trigger after recording began; cancel it.
    case holdCancelled
}

/// Pure hold/toggle detector for modifier triggers.
/// - `.hold`: trigger held for `holdMs` with no other key pressed → `holdBegan`;
///   trigger release → `holdEnded`. Any other key/modifier/scroll during the pre-threshold
///   window cancels the pending hold (`Shift+A` types a capital A, never records). Scrolling
///   after `holdBegan` (e.g. Shift+wheel for horizontal scrolling) emits `holdCancelled`.
/// - `.toggle`: every trigger press emits `togglePressed` (degraded two-stage mode).
struct HoldKeyDetector: Sendable {
    enum Mode: Sendable, Equatable {
        case hold
        case toggle
    }

    let trigger: TriggerSpec
    let holdMs: Double
    var mode: Mode

    private(set) var triggerIsDown = false
    private(set) var pendingSince: Double?
    private(set) var holding = false

    var isPending: Bool { pendingSince != nil }

    init(trigger: TriggerSpec, holdMs: Double = 250, mode: Mode = .hold) {
        self.trigger = trigger
        self.holdMs = holdMs
        self.mode = mode
    }

    private var isModifierTrigger: Bool {
        if case .modifier = trigger { return true }
        return false
    }

    private func isTriggerKeyCode(_ code: UInt16) -> Bool {
        switch trigger {
        case .modifier(.shift):
            return code == KeyCode.leftShift || code == KeyCode.rightShift
        case .modifier(.rightOption):
            return code == KeyCode.rightOption
        case .modifier(.fn):
            return code == KeyCode.fn
        case .regular:
            return false
        }
    }

    private func isTriggerFlagSet(_ modifiers: KeyModifiers) -> Bool {
        switch trigger {
        case .modifier(.shift): return modifiers.contains(.shift)
        case .modifier(.rightOption): return modifiers.contains(.option)
        case .modifier(.fn): return modifiers.contains(.function)
        case .regular: return false
        }
    }

    mutating func handleFlagsChanged(modifiers: KeyModifiers, keyCode: UInt16, at nowMs: Double) -> [HoldEvent] {
        guard isModifierTrigger, isTriggerKeyCode(keyCode) else {
            // Another modifier changed while we were waiting for the hold threshold → combo, cancel.
            if isModifierTrigger, mode == .hold, pendingSince != nil {
                pendingSince = nil
            }
            return []
        }

        let down = isTriggerFlagSet(modifiers)
        if down {
            if triggerIsDown { return [] } // repeated flags change while still held
            triggerIsDown = true
            if mode == .toggle {
                return [.togglePressed]
            }
            pendingSince = nowMs
            holding = false
            return []
        } else {
            guard triggerIsDown else { return [] }
            triggerIsDown = false
            if mode == .toggle { return [] }
            if holding {
                holding = false
                pendingSince = nil
                return [.holdEnded]
            }
            // Released before threshold: an ordinary Shift tap, not a recording.
            pendingSince = nil
            return []
        }
    }

    mutating func handleKeyDown(keyCode: UInt16, modifiers: KeyModifiers, isRepeat: Bool, at nowMs: Double) -> [HoldEvent] {
        guard isModifierTrigger, mode == .hold else { return [] }
        if pendingSince != nil {
            // Key pressed before hold threshold: normal typing (e.g. Shift+A).
            pendingSince = nil
        }
        return []
    }

    mutating func handleKeyUp(keyCode: UInt16, at nowMs: Double) -> [HoldEvent] {
        return []
    }

    /// Shift+scroll is commonly used for horizontal scrolling in browsers and spreadsheets;
    /// it must not start or keep a dictation session.
    mutating func handleScroll(at nowMs: Double) -> [HoldEvent] {
        guard isModifierTrigger, mode == .hold else { return [] }
        if pendingSince != nil {
            pendingSince = nil
            return []
        }
        if holding {
            holding = false
            pendingSince = nil
            return [.holdCancelled]
        }
        return []
    }

    /// Called when the hold timer fires. Emits `holdBegan` when the threshold has elapsed
    /// and nothing cancelled the pending press.
    mutating func advance(to nowMs: Double) -> [HoldEvent] {
        guard mode == .hold, !holding, let since = pendingSince else { return [] }
        guard nowMs - since >= holdMs else { return [] }
        pendingSince = nil
        holding = true
        return [.holdBegan]
    }

    mutating func reset() {
        triggerIsDown = false
        pendingSince = nil
        holding = false
    }
}
