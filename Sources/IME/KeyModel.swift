import Foundation

struct KeyModifiers: OptionSet, Sendable, Hashable {
    let rawValue: UInt

    static let shift = KeyModifiers(rawValue: 1 << 0)
    static let control = KeyModifiers(rawValue: 1 << 1)
    static let option = KeyModifiers(rawValue: 1 << 2)
    static let command = KeyModifiers(rawValue: 1 << 3)
    static let function = KeyModifiers(rawValue: 1 << 4)
    static let capsLock = KeyModifiers(rawValue: 1 << 5)

    /// ⌘ / ⌃ / ⌥: always pass through to the focused application.
    var hasCommandControlOption: Bool {
        !intersection([.command, .control, .option]).isEmpty
    }
}

enum KeyCode {
    static let a: UInt16 = 0
    static let s: UInt16 = 1
    static let d: UInt16 = 2
    static let f: UInt16 = 3
    static let h: UInt16 = 4
    static let g: UInt16 = 5
    static let z: UInt16 = 6
    static let x: UInt16 = 7
    static let c: UInt16 = 8
    static let v: UInt16 = 9
    static let b: UInt16 = 11
    static let q: UInt16 = 12
    static let w: UInt16 = 13
    static let e: UInt16 = 14
    static let r: UInt16 = 15
    static let y: UInt16 = 16
    static let t: UInt16 = 17
    static let one: UInt16 = 18
    static let two: UInt16 = 19
    static let three: UInt16 = 20
    static let four: UInt16 = 21
    static let six: UInt16 = 22
    static let five: UInt16 = 23
    static let equal: UInt16 = 24
    static let nine: UInt16 = 25
    static let seven: UInt16 = 26
    static let minus: UInt16 = 27
    static let eight: UInt16 = 28
    static let zero: UInt16 = 29
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let space: UInt16 = 49
    static let delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let leftCommand: UInt16 = 55
    static let leftShift: UInt16 = 56
    static let capsLock: UInt16 = 57
    static let leftOption: UInt16 = 58
    static let leftControl: UInt16 = 59
    static let rightShift: UInt16 = 60
    static let rightOption: UInt16 = 61
    static let rightControl: UInt16 = 62
    static let fn: UInt16 = 63
    static let f17: UInt16 = 64
    static let keypadEnter: UInt16 = 76
    static let f18: UInt16 = 79
    static let f19: UInt16 = 80
    static let f20: UInt16 = 90
    static let f5: UInt16 = 96
    static let f6: UInt16 = 97
    static let f7: UInt16 = 98
    static let f3: UInt16 = 99
    static let f8: UInt16 = 100
    static let f9: UInt16 = 101
    static let f11: UInt16 = 103
    static let f13: UInt16 = 105
    static let f16: UInt16 = 106
    static let f14: UInt16 = 107
    static let f10: UInt16 = 109
    static let f12: UInt16 = 111
    static let f15: UInt16 = 113
    static let home: UInt16 = 115
    static let pageUp: UInt16 = 116
    static let forwardDelete: UInt16 = 117
    static let f4: UInt16 = 118
    static let end: UInt16 = 119
    static let f2: UInt16 = 120
    static let pageDown: UInt16 = 121
    static let f1: UInt16 = 122
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
    static let downArrow: UInt16 = 125
    static let upArrow: UInt16 = 126

    static let arrows: Set<UInt16> = [leftArrow, rightArrow, downArrow, upArrow]
    static let navigation: Set<UInt16> = arrows.union([home, end, pageUp, pageDown, forwardDelete])
    static let functionKeys: Set<UInt16> = [
        f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12,
        f13, f14, f15, f16, f17, f18, f19, f20,
    ]
    static let modifierKeyCodes: Set<UInt16> = [
        leftShift, rightShift, leftOption, rightOption, leftControl, rightControl,
        leftCommand, rightControl, fn, capsLock,
    ]
}

struct KeyEvent: Sendable, Equatable {
    enum Kind: Sendable { case keyDown, keyUp }

    var kind: Kind
    var keyCode: UInt16
    var characters: String?
    var modifiers: KeyModifiers
    var isRepeat: Bool

    init(kind: Kind = .keyDown, keyCode: UInt16, characters: String? = nil, modifiers: KeyModifiers = [], isRepeat: Bool = false) {
        self.kind = kind
        self.keyCode = keyCode
        self.characters = characters
        self.modifiers = modifiers
        self.isRepeat = isRepeat
    }

    var lowerCharacters: String? {
        characters?.lowercased()
    }

    var isEscape: Bool {
        keyCode == KeyCode.escape || lowerCharacters == "escape" || characters == "\u{1b}"
    }

    var isSpace: Bool {
        keyCode == KeyCode.space || characters == " "
    }

    var isReturn: Bool {
        keyCode == KeyCode.returnKey || keyCode == KeyCode.keypadEnter || characters == "\r" || characters == "\n"
    }

    /// A printable character key (letter, digit, punctuation) that types text.
    /// Space, Escape, Return, Tab, Delete, arrow and function keys are excluded.
    var isTypingCharacter: Bool {
        guard !isEscape, !isSpace, !isReturn, let characters, !characters.isEmpty else { return false }
        return characters.unicodeScalars.allSatisfy { scalar in
            if CharacterSet.controlCharacters.contains(scalar) { return false }
            if (0xE000...0xF8FF).contains(scalar.value) { return false } // NSEvent function-key range
            return true
        }
    }
}

enum ModifierTrigger: String, Sendable, Equatable {
    case shift
    case rightOption = "right_option"
    case fn
}

enum TriggerSpec: Equatable, Sendable {
    case modifier(ModifierTrigger)
    case regular(keyCode: UInt16, name: String)

    static let functionKeyCodes: [String: UInt16] = [
        "f1": KeyCode.f1, "f2": KeyCode.f2, "f3": KeyCode.f3, "f4": KeyCode.f4,
        "f5": KeyCode.f5, "f6": KeyCode.f6, "f7": KeyCode.f7, "f8": KeyCode.f8,
        "f9": KeyCode.f9, "f10": KeyCode.f10, "f11": KeyCode.f11, "f12": KeyCode.f12,
    ]

    static func parse(_ raw: String) -> TriggerSpec? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "shift": return .modifier(.shift)
        case "right_option", "rightoption": return .modifier(.rightOption)
        case "fn": return .modifier(.fn)
        default:
            if let code = functionKeyCodes[key] {
                return .regular(keyCode: code, name: key)
            }
            return nil
        }
    }

    var isModifier: Bool {
        if case .modifier = self { return true }
        return false
    }

    var displayName: String {
        switch self {
        case .modifier(.shift): return "Shift"
        case .modifier(.rightOption): return "右 Option"
        case .modifier(.fn): return "Fn"
        case .regular(_, let name): return name.uppercased()
        }
    }
}

/// Key bindings consumed by HandlePolicy; mapped from general.toml by ConfigManager.
struct KeyBindings: Equatable, Sendable {
    var trigger: TriggerSpec = .modifier(.shift)
    var commitKey: String = "space"
    var cancelKey: String = "escape"
    var retryKey: String = "r"
}
