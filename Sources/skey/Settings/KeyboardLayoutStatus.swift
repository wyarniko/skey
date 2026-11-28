import Carbon.HIToolbox
import Foundation
import SkeyCore
import SkeyPlatform

/// The ASCII-capable keyboard layout that key characters come from (`KeyTranslator`) and what the Settings tabs
/// derive from it: the characters a mode can match (`typable`) and the built-in defaults translated to the layout
/// (`defaults`). One instance per Settings window, shared by its tabs (`SettingsView`).
///
/// Everything is read at init and read again on `refresh()` (a tab appears) and when the selected or enabled input
/// sources change. `defaults` (`ConfigStore.makeDefaults`) is recomputed only when the layout reading changed, never
/// on a redraw: translating every default key is not free and `makeDefaults` logs on layouts other than U.S.
/// Main thread.
@MainActor
final class KeyboardLayoutStatus: NSObject, ObservableObject {
    /// What is read of the current layout. A change of any part means another layout.
    struct Reading: Equatable {
        /// `KeyTranslator.layoutName`.
        var name: String
        /// `KeyTranslator.isUsingFallbackLayout`.
        var isFallback: Bool
        /// `KeyValidation.currentTypable()`.
        var typable: Set<Character>

        /// The live layout.
        @MainActor
        static func current() -> Reading {
            Reading(name: KeyTranslator.shared.layoutName,
                    isFallback: KeyTranslator.shared.isUsingFallbackLayout,
                    typable: KeyValidation.currentTypable())
        }
    }

    @Published private(set) var layoutName: String
    /// True when the layout data could not be read and U.S. ANSI characters are used.
    @Published private(set) var isFallback: Bool
    /// Characters a mode can match on this layout (unshifted base characters of its keys).
    @Published private(set) var typable: Set<Character>
    /// Built-in defaults with their keys translated to this layout (`ConfigStore.makeDefaults`): what the
    /// "Use Default Alphabet", "Restore Default Layout" and "Restore Default Keys" buttons compare with and restore.
    @Published private(set) var defaults: SkeyConfig

    private let read: () -> Reading
    private let makeDefaults: () -> SkeyConfig
    private var reading: Reading

    /// - Parameters:
    ///   - makeDefaults: `ConfigStore.makeDefaults`, read at each call; untranslated defaults when omitted.
    ///   - read: the layout reading (tests pass a fake); the live `KeyTranslator` when omitted.
    ///   - observesInputSources: re-read on input source notifications (off in tests).
    init(makeDefaults: @escaping () -> SkeyConfig = { SkeyConfig() },
         read: (() -> Reading)? = nil,
         observesInputSources: Bool = true) {
        let read = read ?? { Reading.current() }
        let reading = read()
        self.read = read
        self.makeDefaults = makeDefaults
        self.reading = reading
        layoutName = reading.name
        isFallback = reading.isFallback
        typable = reading.typable
        defaults = makeDefaults()
        super.init()
        guard observesInputSources else { return }
        // Selector-based with `.deliverImmediately`, like KeyTranslator's own observer: distributed notifications
        // are otherwise held back while skey is not the active app. Enabling or removing input sources can change
        // the ASCII-capable layout too.
        let names = [kTISNotifySelectedKeyboardInputSourceChanged as String,
                     kTISNotifyEnabledKeyboardInputSourcesChanged as String]
        for name in names {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(inputSourceChanged(_:)),
                name: Notification.Name(name),
                object: nil,
                suspensionBehavior: .deliverImmediately
            )
        }
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    /// Re-reads the layout; publishes and recomputes `defaults` only when the reading changed.
    func refresh() {
        let new = read()
        guard new != reading else { return }
        reading = new
        if new.name != layoutName { layoutName = new.name }
        if new.isFallback != isFallback { isFallback = new.isFallback }
        if new.typable != typable { typable = new.typable }
        let translated = makeDefaults()
        if translated != defaults { defaults = translated }
    }

    @objc private nonisolated func inputSourceChanged(_ note: Notification) {
        // After every observer of this notification ran, so KeyTranslator has dropped its table.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                KeyTranslator.shared.reload()
                self?.refresh()
            }
        }
    }
}
