import SkeyCore

/// The text form of a free-mode key binding: key names separated by commas ("i, arrowUp").
///
/// The comma key itself is a key name too (`FreeKeys.scrollDown` is `[","]`). Rule: a comma right after a key
/// name separates; any other comma (at the start, or after a separator) is the comma key. So
/// `format([",", "m"])` is ",, m" and `format(["m", ","])` is "m, ,", and `parse(format(names)) == names` for
/// every list of names without whitespace (names with a comma inside are not key names anyway).
/// Whitespace also separates names.
enum FreeKeyNames {
    /// Key names in typing order, duplicates kept (validation reports them).
    static func parse(_ text: String) -> [String] {
        var names: [String] = []
        var current = ""
        /// True right after a name ended (a comma then separates).
        var afterName = false

        func finishName() {
            if !current.isEmpty {
                names.append(current)
                current = ""
                afterName = true
            }
        }

        for ch in text {
            if ch == "," {
                if !current.isEmpty {
                    finishName()
                    afterName = false   // this comma is the separator
                } else if afterName {
                    afterName = false   // separator after a name that ended with whitespace or a comma key
                } else {
                    names.append(",")   // the comma key
                    afterName = true
                }
            } else if ch.isWhitespace {
                finishName()
            } else {
                current.append(ch)
            }
        }
        finishName()
        return names
    }

    static func format(_ names: [String]) -> String {
        names.joined(separator: ", ")
    }

    /// Key cap text for the key reference: arrows and named keys as symbols, characters as they are.
    static func symbol(for name: String) -> String {
        switch name.lowercased() {
        case "space": return "space"
        case "return": return "↩"
        case "tab": return "⇥"
        case "arrowup": return "↑"
        case "arrowdown": return "↓"
        case "arrowleft": return "←"
        case "arrowright": return "→"
        default: return name
        }
    }

    /// Named keys a binding may use besides single characters (`FreeKeys`).
    static let namedKeys = ["space", "return", "tab", "arrowUp", "arrowDown", "arrowLeft", "arrowRight"]
}

/// One editable binding of `FreeKeys`.
struct FreeKeyBinding: Identifiable {
    let id: String
    let title: String
    let keyPath: WritableKeyPath<FreeKeys, [String]>
    /// What its keys do in free mode.
    let action: FreeKeyAction

    /// Every binding in settings order (movement, buttons, scrolling, speed). This is also `FreeKeymap`'s precedence
    /// order: a key listed in several bindings does what the first of them does.
    static let all: [FreeKeyBinding] = [
        FreeKeyBinding(id: "up", title: "Move up", keyPath: \.up, action: .move(.up)),
        FreeKeyBinding(id: "down", title: "Move down", keyPath: \.down, action: .move(.down)),
        FreeKeyBinding(id: "left", title: "Move left", keyPath: \.left, action: .move(.left)),
        FreeKeyBinding(id: "right", title: "Move right", keyPath: \.right, action: .move(.right)),
        FreeKeyBinding(id: "leftButton", title: "Left button", keyPath: \.leftButton, action: .button(.left)),
        FreeKeyBinding(id: "rightButton", title: "Right button", keyPath: \.rightButton, action: .button(.right)),
        FreeKeyBinding(id: "middleButton", title: "Middle button", keyPath: \.middleButton, action: .button(.middle)),
        FreeKeyBinding(id: "backButton", title: "Back button", keyPath: \.backButton, action: .button(.back)),
        FreeKeyBinding(id: "forwardButton", title: "Forward button", keyPath: \.forwardButton,
                       action: .button(.forward)),
        FreeKeyBinding(id: "scrollUp", title: "Scroll up", keyPath: \.scrollUp, action: .scroll(.up)),
        FreeKeyBinding(id: "scrollDown", title: "Scroll down", keyPath: \.scrollDown, action: .scroll(.down)),
        FreeKeyBinding(id: "scrollLeft", title: "Scroll left", keyPath: \.scrollLeft, action: .scroll(.left)),
        FreeKeyBinding(id: "scrollRight", title: "Scroll right", keyPath: \.scrollRight, action: .scroll(.right)),
        FreeKeyBinding(id: "fast", title: "Faster", keyPath: \.fast, action: .fast),
        FreeKeyBinding(id: "slow", title: "Slower", keyPath: \.slow, action: .slow),
    ]

    /// The binding that edits `keyPath`.
    static func binding(for keyPath: WritableKeyPath<FreeKeys, [String]>) -> FreeKeyBinding? {
        all.first { $0.keyPath == keyPath }
    }

    /// The binding whose keys do `action`.
    static func binding(for action: FreeKeyAction) -> FreeKeyBinding? {
        all.first { $0.action == action }
    }
}

/// What free mode does with the key names of the bindings, asked of `FreeKeymap` itself so the settings never
/// disagree with the mode.
enum FreeKeyResolution {
    /// The key a name stands for, as `FreeKeymap` compares names: trimmed and lowercased.
    static func key(of name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The action `keymap` gives the key called `name`; nil for an empty, invalid or unbound name.
    static func action(ofName name: String, in keymap: FreeKeymap) -> FreeKeyAction? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FreeKeymap.isValidKeyName(trimmed) else { return nil }
        if let code = FreeKeymap.namedKeys[trimmed.lowercased()]?.first {
            return keymap.action(for: KeyEvent(keyCode: code, phase: .down))
        }
        // A character name: an event whose key code is no named key, so its character decides.
        return keymap.action(for: KeyEvent(keyCode: KeyCode.a, phase: .down, character: trimmed))
    }

    /// The names of `binding` that work in free mode, in its order and each key once: valid names whose key
    /// `keymap` (built from the same keys) gives to this binding, not to an earlier one, and that are not in
    /// `unreachable` (`FreeKeymap.unreachableNames`, compared like keys).
    static func workingNames(of binding: FreeKeyBinding, in keys: FreeKeys, keymap: FreeKeymap,
                             unreachable: [String] = []) -> [String] {
        let dead = Set(unreachable.map(key(of:)))
        var seen = Set<String>()
        return keys[keyPath: binding.keyPath].filter { name in
            let k = key(of: name)
            return !dead.contains(k) && action(ofName: name, in: keymap) == binding.action && seen.insert(k).inserted
        }
    }
}

enum FreeKeyValidation {
    /// Messages for one binding, one per key it lists (empty names are skipped like `FreeKeymap` does):
    /// - an error for a name that is not a key name;
    /// - an error for a key that other bindings list too (`FreeKeymap.problems` of `keymap`), saying which binding
    ///   gets it (the first in `FreeKeyBinding.all` order);
    /// - a warning for a character no key of the layout types (`unreachable`, from `FreeKeymap.unreachableNames`;
    ///   `layoutName` is `KeyTranslator.layoutName`, empty when unknown).
    /// - Parameter keymap: `FreeKeymap(keys)`.
    static func messages(for binding: FreeKeyBinding, keys: FreeKeys, keymap: FreeKeymap,
                         unreachable: [String] = [], layoutName: String = "") -> [SettingsMessage] {
        let names = keys[keyPath: binding.keyPath]
        let key = FreeKeyResolution.key(of:)
        if names.allSatisfy({ key($0).isEmpty }) {
            return [SettingsMessage(.info, "No key: this action is off.")]
        }
        let problemKeys = Set(keymap.problems.map(key))
        let unreachableKeys = Set(unreachable.map(key))
        let layout = layoutName.isEmpty ? "your keyboard layout" : "the \(layoutName) layout"
        var seen = Set<String>()
        var result: [SettingsMessage] = []
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let k = key(name)
            guard !k.isEmpty, seen.insert(k).inserted else { continue }
            guard FreeKeymap.isValidKeyName(name) else {
                result.append(SettingsMessage(.error, "\"\(name)\" is not a key name."))
                continue
            }
            if problemKeys.contains(k) {
                let others = FreeKeyBinding.all.filter { other in
                    other.id != binding.id && keys[keyPath: other.keyPath].contains { key($0) == k }
                }
                let owner = FreeKeyResolution.action(ofName: name, in: keymap).flatMap(FreeKeyBinding.binding(for:))
                if !others.isEmpty {
                    let titles = others.map(\.title).joined(separator: " and ")
                    if owner == nil || owner?.id == binding.id {
                        result.append(SettingsMessage(.error, "\"\(name)\" is also bound to \(titles)."))
                    } else if let owner, others.count == 1 {
                        result.append(SettingsMessage(.error, "\"\(name)\" is also bound to \(owner.title), which takes it."))
                    } else if let owner {
                        result.append(SettingsMessage(.error, "\"\(name)\" is also bound to \(titles); \(owner.title) takes it."))
                    }
                }
            }
            if unreachableKeys.contains(k) {
                result.append(SettingsMessage(.warning, "\"\(name)\" is not on \(layout): free mode matches the character a key types there without Shift, so it never fires."))
            }
        }
        return result
    }

    /// Problems that no binding lists as typed (the keymap normalized the name), for one summary message.
    static func unmatchedProblems(keys: FreeKeys, problems: [String]) -> [String] {
        let listed = Set(FreeKeyBinding.all.flatMap { keys[keyPath: $0.keyPath] }.map { $0.lowercased() })
        var seen = Set<String>()
        return problems.filter { !listed.contains($0.lowercased()) && seen.insert($0.lowercased()).inserted }
    }
}

enum FreeModeValidation {
    /// The hard cap of free-mode speed (docs/ARCHITECTURE.md, "Free mode").
    static let speedCap: Double = 6000

    /// Notes on the numbers of free mode: values that work against each other.
    static func messages(for free: FreeConfig) -> [SettingsMessage] {
        var result: [SettingsMessage] = []
        if free.speed < free.startSpeed {
            result.append(SettingsMessage(.warning, "The top speed is below the start speed, so holding a key slows the pointer down."))
        }
        if free.fastMultiplier < 1 {
            result.append(SettingsMessage(.warning, "The fast multiplier is below ×1, so the fast keys slow the pointer down."))
        }
        if free.slowMultiplier > 1 {
            result.append(SettingsMessage(.warning, "The slow multiplier is above ×1, so the slow key speeds the pointer up."))
        }
        if free.fastMultiplier > 1 && workingFastKeys(free.keys) > 1 && free.speed * free.fastMultiplier >= speedCap {
            result.append(SettingsMessage(.info, "One fast key already reaches the \(Int(speedCap)) pt/s cap, so holding more of them adds nothing."))
        }
        return result
    }

    /// Fast keys that work: valid names that no earlier binding takes.
    private static func workingFastKeys(_ keys: FreeKeys) -> Int {
        guard let fast = FreeKeyBinding.binding(for: \.fast) else { return keys.fast.count }
        return FreeKeyResolution.workingNames(of: fast, in: keys, keymap: FreeKeymap(keys)).count
    }
}
