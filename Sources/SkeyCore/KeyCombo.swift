import Foundation

// MARK: - Modifiers

/// Side-agnostic modifier flags. Used in key combos (required modifiers) and in `KeyEvent`
/// (modifiers currently held). Encoded in JSON as an array of names, e.g. `["command", "shift"]`.
public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command  = Modifiers(rawValue: 1 << 0)
    public static let option   = Modifiers(rawValue: 1 << 1)
    public static let control  = Modifiers(rawValue: 1 << 2)
    public static let shift    = Modifiers(rawValue: 1 << 3)
    public static let function = Modifiers(rawValue: 1 << 4)
    /// Hyper: ⌃⌥⇧⌘ held together (a Caps Lock Hyperkey, see `HyperkeyConfig`, produces exactly this).
    public static let hyper: Modifiers = [.control, .option, .shift, .command]

    static let names: [(Modifiers, String)] = [
        (.control, "control"), (.option, "option"), (.shift, "shift"),
        (.command, "command"), (.function, "function"),
    ]

    /// "Hyper " when all of ⌃⌥⇧⌘ are held (fn is still shown in front), else `symbols`.
    /// Used by `KeyCombo.displayString`.
    public var displayPrefix: String {
        guard isSuperset(of: .hyper) else { return symbols }
        return (contains(.function) ? "fn " : "") + "Hyper "
    }

    /// Canonical macOS order: fn ⌃ ⌥ ⇧ ⌘.
    public var symbols: String {
        var s = ""
        if contains(.function) { s += "fn " }
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
}

/// Decoding accepts the canonical names plus common aliases (case-insensitive): "cmd", "⌘", "opt", "alt",
/// "⌥", "ctrl", "⌃", "⇧", "fn". An unknown name is an error rather than being dropped, so a typo in a
/// hand-edited file cannot silently turn "⌘J" into a bare "J" (the enclosing hotkey falls back to its default).
extension Modifiers: Codable {
    static let aliases: [String: Modifiers] = [
        "command": .command, "cmd": .command, "⌘": .command,
        "option": .option, "opt": .option, "alt": .option, "⌥": .option,
        "control": .control, "ctrl": .control, "⌃": .control,
        "shift": .shift, "⇧": .shift,
        "function": .function, "fn": .function,
        "hyper": .hyper,
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let list = try c.decode([String].self)
        var m: Modifiers = []
        for name in list {
            let key = name.trimmingCharacters(in: .whitespaces).lowercased()
            guard let modifier = Modifiers.aliases[key] else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown modifier \"\(name)\"")
            }
            m.insert(modifier)
        }
        self = m
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Modifiers.names.filter { contains($0.0) }.map { $0.1 })
    }
}

// MARK: - Key codes

/// macOS virtual key codes (kVK_* from Carbon HIToolbox), ANSI positions.
/// Kept here so SkeyCore stays free of Carbon/AppKit and is unit-testable.
public enum KeyCode {
    public static let a: UInt16 = 0x00, s: UInt16 = 0x01, d: UInt16 = 0x02, f: UInt16 = 0x03
    public static let h: UInt16 = 0x04, g: UInt16 = 0x05, z: UInt16 = 0x06, x: UInt16 = 0x07
    public static let c: UInt16 = 0x08, v: UInt16 = 0x09, b: UInt16 = 0x0B, q: UInt16 = 0x0C
    public static let w: UInt16 = 0x0D, e: UInt16 = 0x0E, r: UInt16 = 0x0F, y: UInt16 = 0x10
    public static let t: UInt16 = 0x11, o: UInt16 = 0x1F, u: UInt16 = 0x20, i: UInt16 = 0x22
    public static let p: UInt16 = 0x23, l: UInt16 = 0x25, j: UInt16 = 0x26, k: UInt16 = 0x28
    public static let n: UInt16 = 0x2D, m: UInt16 = 0x2E

    public static let returnKey: UInt16 = 0x24, tab: UInt16 = 0x30, space: UInt16 = 0x31
    public static let backspace: UInt16 = 0x33, escape: UInt16 = 0x35, forwardDelete: UInt16 = 0x75
    public static let home: UInt16 = 0x73, end: UInt16 = 0x77, pageUp: UInt16 = 0x74, pageDown: UInt16 = 0x79
    public static let arrowLeft: UInt16 = 0x7B, arrowRight: UInt16 = 0x7C
    public static let arrowDown: UInt16 = 0x7D, arrowUp: UInt16 = 0x7E
    public static let keypadEnter: UInt16 = 0x4C
    public static let semicolon: UInt16 = 0x29, comma: UInt16 = 0x2B, slash: UInt16 = 0x2C, period: UInt16 = 0x2F
    /// Caps Lock is remapped to F18 for the Hyperkey (`HyperkeyRemapper`).
    public static let f18: UInt16 = 0x4F

    public static let rightCommand: UInt16 = 0x36, leftCommand: UInt16 = 0x37
    public static let leftShift: UInt16 = 0x38, capsLock: UInt16 = 0x39
    public static let leftOption: UInt16 = 0x3A, leftControl: UInt16 = 0x3B
    public static let rightShift: UInt16 = 0x3C, rightOption: UInt16 = 0x3D
    public static let rightControl: UInt16 = 0x3E, function: UInt16 = 0x3F

    /// Modifier key codes mapped to the generic modifier they produce.
    public static let modifierKeys: [UInt16: Modifiers] = [
        rightCommand: .command, leftCommand: .command,
        leftShift: .shift, rightShift: .shift,
        leftOption: .option, rightOption: .option,
        leftControl: .control, rightControl: .control,
        function: .function,
    ]

    public static func isModifier(_ code: UInt16) -> Bool { modifierKeys[code] != nil || code == capsLock }

    /// The US ANSI key that types `character` without Shift ("q" → 0x0C, ";" → 0x29, "1" → 0x12).
    /// Letters are matched case-insensitively. nil for characters that need Shift or are not on the
    /// ANSI main block. Used to translate default keys to another layout (`LayoutTranslation`).
    public static func ansiKeyCode(for character: Character) -> UInt16? {
        ansiKeyCodes[Character(character.lowercased())]
    }

    /// Unshifted character → ANSI key code, derived from `names` (single-character names only).
    static let ansiKeyCodes: [Character: UInt16] = {
        var map: [Character: UInt16] = [:]
        for (code, name) in names where name.count == 1 && code < 0x30 {
            map[Character(name.lowercased())] = code
        }
        return map
    }()

    /// Human-readable name on a US ANSI layout. Used for display only.
    public static func name(for code: UInt16) -> String {
        if let n = names[code] { return n }
        return String(format: "Key 0x%02X", code)
    }

    static let names: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G", 0x06: "Z", 0x07: "X",
        0x08: "C", 0x09: "V", 0x0A: "§", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R",
        0x10: "Y", 0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5",
        0x18: "=", 0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]", 0x1F: "O",
        0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P", 0x24: "Return", 0x25: "L", 0x26: "J", 0x27: "'",
        0x28: "K", 0x29: ";", 0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".",
        0x30: "Tab", 0x31: "Space", 0x32: "`", 0x33: "Delete", 0x35: "Esc",
        0x36: "Right ⌘", 0x37: "Left ⌘", 0x38: "Left ⇧", 0x39: "Caps Lock", 0x3A: "Left ⌥",
        0x3B: "Left ⌃", 0x3C: "Right ⇧", 0x3D: "Right ⌥", 0x3E: "Right ⌃", 0x3F: "fn",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7",
        0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14",
        0x71: "F15", 0x6A: "F16", 0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
        0x73: "Home", 0x74: "Page Up", 0x75: "Forward Delete", 0x77: "End", 0x79: "Page Down",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x4C: "Enter",
    ]
}

// MARK: - Key combo

/// How a hotkey fires.
public enum HotkeyTrigger: String, Codable, Sendable, CaseIterable {
    /// Key down of `keyCode` while exactly `modifiers` are held. The key down, its repeats and key up are consumed.
    case press
    /// Modifier key (`keyCode` is a modifier key code, side-specific) pressed and released within the tap
    /// threshold with no other key in between. Only valid for modifier keys. Never consumed.
    case tap
    /// Two taps of the same modifier key within the double-tap interval.
    case doubleTap
}

/// A global hotkey binding.
public struct KeyCombo: Codable, Hashable, Sendable {
    public var keyCode: UInt16
    /// For `.press`: modifiers that must be held (exact match, side-agnostic).
    /// For `.tap` / `.doubleTap`: other modifiers that must be held while tapping (usually empty).
    public var modifiers: Modifiers
    public var trigger: HotkeyTrigger

    public init(keyCode: UInt16, modifiers: Modifiers = [], trigger: HotkeyTrigger = .press) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.trigger = trigger
    }

    public var isModifierOnly: Bool { KeyCode.isModifier(keyCode) }

    /// Tolerant decoding for hand-edited files: `keyCode` is required, a missing `modifiers` means none and a
    /// missing `trigger` means `.press`. Present but invalid values are errors.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try c.decode(UInt16.self, forKey: .keyCode)
        modifiers = try c.decodeIfPresent(Modifiers.self, forKey: .modifiers) ?? []
        trigger = try c.decodeIfPresent(HotkeyTrigger.self, forKey: .trigger) ?? .press
    }

    enum CodingKeys: String, CodingKey { case keyCode, modifiers, trigger }

    /// "⌥⇧J", "Right ⌘ tap", "⌃ Right ⌥ double tap", "Hyper J" (all of ⌃⌥⇧⌘).
    public var displayString: String {
        let key = KeyCode.name(for: keyCode)
        switch trigger {
        case .press: return modifiers.displayPrefix + key
        case .tap: return (modifiers.isEmpty ? "" : modifiers.displayPrefix.trimmingCharacters(in: .whitespaces) + " ") + key + " tap"
        case .doubleTap: return (modifiers.isEmpty ? "" : modifiers.displayPrefix.trimmingCharacters(in: .whitespaces) + " ") + key + " double tap"
        }
    }
}
