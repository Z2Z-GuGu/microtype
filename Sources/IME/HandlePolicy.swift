import Foundation

enum IMEState: String, Equatable, Sendable {
    case idle
    case recording
    case transcribing
    case polishing
    case ready
    case failed
}

enum HandleAction: Equatable, Sendable {
    case passThrough
    case consume
    case openSettings
    case triggerPressed
    case cancel
    case commitPolished
    case commitRaw
    case commitEarlyRaw
    case commitPartial
    case retry
}

/// Pure decision table for `MicrotypeInputController.handle(_:client:)`.
/// Returning anything other than `.passThrough` means the key is swallowed by the IME.
enum HandlePolicy {
    static func decide(event: KeyEvent, state: IMEState, bindings: KeyBindings) -> HandleAction {
        // Only key-down is policy-relevant; key-up events always go to the client.
        guard event.kind == .keyDown else { return .passThrough }

        // 1. Command/control/option combinations always pass through, in every state.
        if event.modifiers.hasCommandControlOption { return .passThrough }

        // Regular trigger key (toggle mode) works in idle, recording, ready and failed states.
        if case .regular(let triggerCode, _) = bindings.trigger, event.keyCode == triggerCode {
            switch state {
            case .idle, .recording, .ready, .failed:
                return .triggerPressed
            case .transcribing, .polishing:
                return .consume
            }
        }

        // 2. Escape cancels everything except in idle (where it passes through).
        if event.isEscape || event.lowerCharacters == bindings.cancelKey.lowercased() {
            return state == .idle ? .passThrough : .cancel
        }

        switch state {
        case .idle:
            // Settings key requires a bare key press (no shift / command / control / option / fn / caps lock).
            if event.modifiers.isEmpty,
               let chars = event.lowerCharacters,
               chars == bindings.settingsKey.lowercased() {
                return .openSettings
            }
            return .passThrough

        case .recording:
            // Space commits the LLM-polished prefix (or all raw text when nothing is ready yet);
            // everything else is swallowed so typing does not interrupt dictation.
            if event.isSpace && !event.isRepeat { return .commitPartial }
            return .consume

        case .transcribing:
            // No result yet: swallow printable keys, ignore repeats.
            return .consume

        case .polishing:
            // ASR text is available; Space/Enter commits raw text immediately and cancels polishing.
            if event.isSpace || event.isReturn { return .commitEarlyRaw }
            return .consume

        case .ready:
            if event.isSpace { return .commitPolished }
            if event.isReturn { return .commitRaw }
            if event.modifiers.isEmpty,
               let chars = event.lowerCharacters,
               chars == bindings.retryKey.lowercased() {
                return .consume
            }
            // Safe net: unknown keys are delivered to the application normally.
            return .passThrough

        case .failed:
            if event.modifiers.isEmpty,
               let chars = event.lowerCharacters,
               chars == bindings.retryKey.lowercased() {
                return .retry
            }
            return .passThrough
        }
    }
}
