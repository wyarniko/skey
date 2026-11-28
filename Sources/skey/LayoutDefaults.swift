import Foundation
import SkeyCore

/// The built-in defaults translated to a keyboard layout (docs/ARCHITECTURE.md, "Layout-aware default keys"),
/// cached per layout: `ConfigStore.makeDefaults` runs on every redraw of a settings tab that offers "Restore" or
/// "Use Default". The cache key is what the layout types on every key code, so a change of the input source (which
/// makes `KeyTranslator` reload its table) or of the layout's keys gives a new translation, and the same layout
/// reuses the last one. The "Default keys follow the … layout" line is logged only when the translation is computed
/// for a new layout, never on a cache hit. Thread-safe.
final class LayoutDefaults: @unchecked Sendable {
    static let shared = LayoutDefaults()
    /// Key codes in the key (Mac virtual key codes are 0x00...0x7F).
    static let keyCodeCount = 128

    private let lock = NSLock()
    private let translate: (SkeyConfig, (UInt16) -> String?) -> SkeyConfig
    private var cachedKey: [String?]?
    private var cachedConfig = SkeyConfig()

    /// `translate`: `LayoutTranslation.translatingDefaults` (tests count calls).
    init(translate: @escaping (SkeyConfig, (UInt16) -> String?) -> SkeyConfig = { config, character in
        LayoutTranslation.translatingDefaults(config, using: character)
    }) {
        self.translate = translate
    }

    /// The defaults for the layout that types `characters[code]` on each key code (`keyCodeCount` entries, as
    /// `KeyTranslator.character(for:)` reports them). `layoutName` and `log` are used only when a new layout's
    /// translation differs from the built-in defaults.
    func defaults(characters: [String?], layoutName: () -> String, log: (String) -> Void) -> SkeyConfig {
        lock.lock()
        defer { lock.unlock() }
        if let cachedKey, cachedKey == characters { return cachedConfig }
        let base = SkeyConfig()
        let translated = translate(base) { code in
            Int(code) < characters.count ? characters[Int(code)] : nil
        }
        cachedKey = characters
        cachedConfig = translated
        if translated != base {
            log("Default keys follow the \(layoutName()) layout")
        }
        return translated
    }
}
