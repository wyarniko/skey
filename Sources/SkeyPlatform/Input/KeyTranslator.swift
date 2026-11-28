import Carbon.HIToolbox
import Foundation
import SkeyCore

/// Translates virtual key codes to base characters using the current **ASCII-capable** keyboard layout
/// (TISCopyCurrentASCIICapableKeyboardLayoutInputSource + UCKeyTranslate with no modifiers), so a
/// Russian/Cyrillic input source still yields Latin letters for label typing, while Dvorak/Colemak users
/// get the letters printed on their keys.
///
/// Results are cached per key code; the cache is rebuilt when the selected or the enabled input sources change
/// (kTISNotifySelectedKeyboardInputSourceChanged / kTISNotifyEnabledKeyboardInputSourcesChanged on
/// DistributedNotificationCenter).
/// Safe to call from the main thread only.
public final class KeyTranslator {
    public static let shared = KeyTranslator()

    /// Key codes covered by the table (Mac virtual key codes are 0x00...0x7F).
    private static let keyCodeCount = 128

    /// Character per key code, built in one pass on first use after a (re)load. nil = not built yet.
    private var table: [String?]?
    /// True when the table came from the US-ANSI fallback (no layout data available).
    private var usingFallback = false
    /// Localized name of the layout the table came from; built with the table.
    private var name = KeyTranslator.fallbackLayoutName
    private var observer: InputSourceObserver?

    /// Name reported while the built-in US-ANSI table is in use.
    static let fallbackLayoutName = "U.S."

    public init() {
        // The ASCII-capable layout is the most recently used one, which can also change when layouts are
        // enabled or removed.
        observer = InputSourceObserver(names: [InputSourceObserver.selectedChanged,
                                               InputSourceObserver.enabledChanged]) { [weak self] in
            self?.reload()
        }
    }

    /// Lowercased, unshifted character for `keyCode` ("j", ";", "1"); nil for non-printing keys
    /// (Space, Tab, Return, Esc, arrows, F-keys, modifiers, keypad Enter).
    public func character(for keyCode: UInt16) -> String? {
        guard Int(keyCode) < Self.keyCodeCount else { return nil }
        return loadedTable()[Int(keyCode)]
    }

    /// Reverse lookup over key codes 0...127.
    public func keyCode(for character: String) -> UInt16? {
        let needle = character.lowercased()
        guard !needle.isEmpty else { return nil }
        let table = loadedTable()
        // Ascending order prefers the main block over the keypad ("1" → 0x12, not keypad 0x53).
        for code in 0..<Self.keyCodeCount where table[code] == needle {
            return UInt16(code)
        }
        return nil
    }

    /// Localized name of the ASCII-capable layout used for `character(for:)` ("U.S.", "ABC", "French").
    /// "U.S." while the built-in US-ANSI fallback is in use. Follows input source changes like the key table.
    public var layoutName: String {
        _ = loadedTable()
        return name
    }

    /// Drops the cache (called automatically on input source change).
    public func reload() {
        table = nil
    }

    /// Builds the table now (so the first key event in the tap callback does not pay for it).
    public func preload() {
        _ = loadedTable()
    }

    /// True when the current table is the built-in US-ANSI fallback (layout data was unavailable).
    public var isUsingFallbackLayout: Bool {
        _ = loadedTable()
        return usingFallback
    }

    // MARK: - Table

    private func loadedTable() -> [String?] {
        if let table { return table }
        let built: [String?]
        if let (fromLayout, layoutName) = Self.buildTableFromCurrentLayout() {
            built = fromLayout
            name = layoutName ?? Self.fallbackLayoutName
            usingFallback = false
        } else {
            Log.input.error("KeyTranslator: no Unicode layout data for the ASCII-capable input source; using US-ANSI")
            built = Self.usANSITable()
            name = Self.fallbackLayoutName
            usingFallback = true
        }
        table = built
        return built
    }

    /// The table and the localized layout name of the current ASCII-capable layout.
    private static func buildTableFromCurrentLayout() -> ([String?], String?)? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else {
            return nil
        }
        guard let table = buildTable(from: source) else { return nil }
        return (table, KeyboardLayouts.stringProperty(source, kTISPropertyLocalizedName))
    }

    private static func buildTable(from source: TISInputSource) -> [String?]? {
        withExtendedLifetime(source) { () -> [String?]? in
            guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
                return nil
            }
            // The CFData is owned by `source` (Get rule), kept alive by withExtendedLifetime.
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
            guard CFDataGetLength(data) > 0, let bytes = CFDataGetBytePtr(data) else { return nil }
            let keyboardType = UInt32(LMGetKbdType())
            return UnsafeRawPointer(bytes).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
                var result = [String?](repeating: nil, count: keyCodeCount)
                var any = false
                for code in 0..<keyCodeCount {
                    let value = translate(UInt16(code), layout: layout, keyboardType: keyboardType)
                    result[code] = value
                    if value != nil { any = true }
                }
                return any ? result : nil
            }
        }
    }

    private static func translate(_ keyCode: UInt16, layout: UnsafePointer<UCKeyboardLayout>,
                                  keyboardType: UInt32) -> String? {
        if nonPrintingKeyCodes.contains(keyCode) { return nil }
        var deadKeyState: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        // With the "no dead keys" option a dead key yields its spacing character instead of nothing.
        let options = OptionBits(1 << kUCKeyTranslateNoDeadKeysBit)
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), 0, keyboardType, options,
                                    &deadKeyState, chars.count, &length, &chars)
        guard status == noErr, length > 0 else { return nil }
        return sanitize(String(utf16CodeUnits: chars, count: min(length, chars.count)))
    }

    /// Lowercases, and rejects control, whitespace and private-use (function key) characters.
    static func sanitize(_ string: String) -> String? {
        guard !string.isEmpty else { return nil }
        for scalar in string.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) { return nil }   // C0 / DEL / C1
            // Private use area; includes 0xF700...0xF8FF where AppKit maps function keys (NSF1FunctionKey…).
            if (0xE000...0xF8FF).contains(v) { return nil }
            if scalar.properties.isWhitespace { return nil }
        }
        let lowered = string.lowercased()
        return lowered.isEmpty ? nil : lowered
    }

    /// Keys that never produce a label character, whatever the layout says.
    static let nonPrintingKeyCodes: Set<UInt16> = {
        var codes: Set<UInt16> = [
            KeyCode.returnKey, KeyCode.tab, KeyCode.space, KeyCode.backspace, KeyCode.escape,
            KeyCode.forwardDelete, KeyCode.home, KeyCode.end, KeyCode.pageUp, KeyCode.pageDown,
            KeyCode.arrowLeft, KeyCode.arrowRight, KeyCode.arrowDown, KeyCode.arrowUp,
            KeyCode.keypadEnter,
            0x34,             // Enter on old PowerBooks
            0x47,             // keypad Clear
            0x72,             // Help / Insert
            0x48, 0x49, 0x4A, // volume up / down / mute
            0x66, 0x68,       // JIS Eisu / Kana
            0x6E,             // contextual menu (PC keyboards)
        ]
        // F1...F20
        codes.formUnion([0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
                         0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A])
        // Modifiers and caps lock (0x36...0x3F).
        codes.formUnion(UInt16(0x36)...UInt16(0x3F))
        return codes
    }()

    /// US ANSI/ISO layout, used only when the ASCII-capable input source has no 'uchr' data.
    static func usANSITable() -> [String?] {
        let map: [UInt16: String] = [
            0x00: "a", 0x01: "s", 0x02: "d", 0x03: "f", 0x04: "h", 0x05: "g", 0x06: "z", 0x07: "x",
            0x08: "c", 0x09: "v", 0x0A: "§", 0x0B: "b", 0x0C: "q", 0x0D: "w", 0x0E: "e", 0x0F: "r",
            0x10: "y", 0x11: "t", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5",
            0x18: "=", 0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]", 0x1F: "o",
            0x20: "u", 0x21: "[", 0x22: "i", 0x23: "p", 0x25: "l", 0x26: "j", 0x27: "'", 0x28: "k",
            0x29: ";", 0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "n", 0x2E: "m", 0x2F: ".", 0x32: "`",
            0x41: ".", 0x43: "*", 0x45: "+", 0x4B: "/", 0x4E: "-", 0x51: "=",
            0x52: "0", 0x53: "1", 0x54: "2", 0x55: "3", 0x56: "4", 0x57: "5", 0x58: "6", 0x59: "7",
            0x5B: "8", 0x5C: "9",
        ]
        var table = [String?](repeating: nil, count: keyCodeCount)
        for (code, char) in map { table[Int(code)] = char }
        return table
    }
}

/// Observes TIS input source notifications (`kTISNotifySelectedKeyboardInputSourceChanged`, …) with
/// `.deliverImmediately` and calls `onChange` on the main thread.
///
/// NSApplication suspends DistributedNotificationCenter delivery while the app is inactive, and the
/// block-based observer API uses the default (coalescing) suspension behavior. skey is an accessory app
/// that is almost never active, so the selector-based API with `.deliverImmediately` is required.
final class InputSourceObserver: NSObject {
    static let selectedChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    static let enabledChanged = Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)

    private let onChange: () -> Void

    init(names: [Notification.Name], onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init()
        for name in names {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(inputSourceChanged(_:)),
                name: name,
                object: nil,
                suspensionBehavior: .deliverImmediately
            )
        }
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func inputSourceChanged(_ note: Notification) {
        // Distributed notifications are normally delivered on the main thread; hop there if not, because the
        // caches they invalidate are only touched from main.
        if Thread.isMainThread {
            onChange()
        } else {
            DispatchQueue.main.async { [onChange] in onChange() }
        }
    }
}
