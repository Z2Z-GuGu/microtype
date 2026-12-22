import AppKit

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var raw: UInt = 0
        if flags.contains(.shift) { raw |= KeyModifiers.shift.rawValue }
        if flags.contains(.control) { raw |= KeyModifiers.control.rawValue }
        if flags.contains(.option) { raw |= KeyModifiers.option.rawValue }
        if flags.contains(.command) { raw |= KeyModifiers.command.rawValue }
        if flags.contains(.function) { raw |= KeyModifiers.function.rawValue }
        if flags.contains(.capsLock) { raw |= KeyModifiers.capsLock.rawValue }
        self.init(rawValue: raw)
    }
}

extension KeyEvent {
    init(nsEvent: NSEvent) {
        let kind: Kind = nsEvent.type == .keyUp ? .keyUp : .keyDown
        self.init(
            kind: kind,
            keyCode: nsEvent.keyCode,
            characters: nsEvent.characters,
            modifiers: KeyModifiers(nsEvent.modifierFlags),
            isRepeat: nsEvent.isARepeat
        )
    }
}
