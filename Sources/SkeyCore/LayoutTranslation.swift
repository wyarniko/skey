import Foundation

/// Translates default keys (defined by their US-ANSI positions) to the user's keyboard layout, keeping the
/// physical positions (e.g. WASD → ZQSD on AZERTY). Behavior in docs/ARCHITECTURE.md ("Layout").
/// `characterForKeyCode` returns what the user's ASCII-capable layout types on a key (`KeyTranslator`).
///
/// Details of this implementation:
/// - Translated settings (each only while it still equals its built-in default): `hints.alphabet`,
///   `windows.alphabet` (all letters or nothing), each of the three levels of `grid.spec`, and the
///   single-character entries of the `free.keys` bindings that still equal their defaults. Named free keys
///   ("space", "arrowUp") stay as they are.
/// - Free keys are translated together: when one entry cannot be translated, or the result binds a key to two
///   actions (a `FreeKeymap` problem the defaults did not have), `free.keys` is left unchanged.
/// - Digits are kept as they are; results are lowercased.
public enum LayoutTranslation {
    /// Each character of `keys` mapped through its ANSI key code; nil when a character has no ANSI key,
    /// the layout gives nothing usable for it, or the result has duplicates.
    public static func translate(_ keys: String, using characterForKeyCode: (UInt16) -> String?) -> String? {
        var seen = Set<String>()
        var result = ""
        for character in keys {
            guard let translated = translate(character, using: characterForKeyCode),
                  seen.insert(translated).inserted else { return nil }
            result += translated
        }
        return result
    }

    /// `config` with every key setting that still equals its built-in default translated (settings that
    /// cannot be translated stay as they are).
    public static func translatingDefaults(_ config: SkeyConfig,
                                           using characterForKeyCode: (UInt16) -> String?) -> SkeyConfig {
        var result = config
        let defaults = SkeyConfig()

        if config.hints.alphabet == defaults.hints.alphabet,
           let alphabet = translateAlphabet(config.hints.alphabet, using: characterForKeyCode) {
            result.hints.alphabet = alphabet
        }
        if config.windows.alphabet == defaults.windows.alphabet,
           let alphabet = translateAlphabet(config.windows.alphabet, using: characterForKeyCode) {
            result.windows.alphabet = alphabet
        }

        let levels: [WritableKeyPath<GridSpec, GridLevelSpec>] = [\.level1, \.level2, \.subgrid]
        for level in levels where config.grid.spec[keyPath: level] == defaults.grid.spec[keyPath: level] {
            if let keys = translate(config.grid.spec[keyPath: level].keys, using: characterForKeyCode) {
                result.grid.spec[keyPath: level].keys = keys
            }
        }

        if let keys = translateFreeKeys(config.free.keys, using: characterForKeyCode) {
            result.free.keys = keys
        }
        return result
    }

    /// Whether `translatingDefaults` would change `config`.
    public static func wouldChange(_ config: SkeyConfig, using characterForKeyCode: (UInt16) -> String?) -> Bool {
        translatingDefaults(config, using: characterForKeyCode) != config
    }

    // MARK: Parts

    /// One default character on the user's layout: digits unchanged; otherwise exactly one printable,
    /// non-whitespace character on the same ANSI key, lowercased. nil when there is none.
    static func translate(_ character: Character, using characterForKeyCode: (UInt16) -> String?) -> String? {
        if character.isASCII, character.isNumber { return String(character) }
        guard let code = KeyCode.ansiKeyCode(for: character),
              let output = characterForKeyCode(code)?.lowercased(),
              output.count == 1, let produced = output.first, !produced.isWhitespace,
              !produced.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return nil
        }
        return output
    }

    /// A label alphabet: translated and made of letters only, else nil.
    private static func translateAlphabet(_ alphabet: String, using characterForKeyCode: (UInt16) -> String?) -> String? {
        guard let translated = translate(alphabet, using: characterForKeyCode),
              translated.allSatisfy(\.isLetter) else { return nil }
        return translated
    }

    /// Free keys with the single-character entries of default bindings translated; nil when nothing can be done
    /// (an entry has no translation, or the translation creates a conflict).
    private static func translateFreeKeys(_ keys: FreeKeys, using characterForKeyCode: (UInt16) -> String?) -> FreeKeys? {
        let defaults = FreeKeys()
        var result = keys
        for binding in FreeKeys.bindingKeyPaths where keys[keyPath: binding] == defaults[keyPath: binding] {
            var names: [String] = []
            for name in keys[keyPath: binding] {
                if name.count == 1, let character = name.first {
                    guard let translated = translate(character, using: characterForKeyCode) else { return nil }
                    names.append(translated)
                } else {
                    names.append(name)
                }
            }
            result[keyPath: binding] = names
        }
        let before = Set(FreeKeymap(keys).problems)
        guard FreeKeymap(result).problems.allSatisfy(before.contains) else { return nil }
        return result
    }
}

extension FreeKeys {
    /// Every binding of free mode, in `FreeKeymap` precedence order.
    static var bindingKeyPaths: [WritableKeyPath<FreeKeys, [String]>] {
        [\.up, \.down, \.left, \.right, \.leftButton, \.rightButton, \.middleButton, \.backButton, \.forwardButton,
         \.scrollUp, \.scrollDown, \.scrollLeft, \.scrollRight, \.fast, \.slow]
    }
}
