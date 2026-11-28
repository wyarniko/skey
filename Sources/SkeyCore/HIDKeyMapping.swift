import Foundation

/// One entry of the HID "UserKeyMapping" property (`hidutil property --get/--set UserKeyMapping`).
public struct HIDKeyMappingEntry: Equatable, Hashable, Sendable {
    /// HID usage: page << 32 | usage (keyboard page 7: 0x7_0000_0039 is Caps Lock).
    public var source: UInt64
    public var destination: UInt64

    public init(source: UInt64, destination: UInt64) {
        self.source = source
        self.destination = destination
    }
}

/// Pure model of the UserKeyMapping list and of the checks install runs first, so `HyperkeyRemapper` only talks to
/// the system. Behavior in docs/ARCHITECTURE.md ("Hyperkey").
public enum HIDKeyMapping {
    public static let capsLockUsage: UInt64 = 0x7_0000_0039
    public static let f18Usage: UInt64 = 0x7_0000_006D
    /// The entry skey installs: Caps Lock → F18.
    public static let skeyEntry = HIDKeyMappingEntry(source: capsLockUsage, destination: f18Usage)

    /// The property name, as `hidutil` and IOKit (`kIOHIDUserKeyUsageMapKey`) spell it.
    public static let propertyKey = "UserKeyMapping"
    /// Keys of one entry (`kIOHIDKeyboardModifierMappingSrcKey` / `…DstKey`).
    public static let sourceKey = "HIDKeyboardModifierMappingSrc"
    public static let destinationKey = "HIDKeyboardModifierMappingDst"

    /// Parses what `hidutil property --get UserKeyMapping` prints (an old-style plist array of dictionaries with
    /// HIDKeyboardModifierMappingSrc / HIDKeyboardModifierMappingDst, or "(null)" when unset → []). nil when the
    /// text cannot be understood (the caller must then not overwrite the property).
    ///
    /// The tool prints the property's description (`%@` of an NSArray), numbers in decimal:
    /// ```
    /// (
    ///         {
    ///         HIDKeyboardModifierMappingDst = 30064771181;
    ///         HIDKeyboardModifierMappingSrc = 30064771129;
    ///     }
    /// )
    /// ```
    /// Also accepted: an empty output or "( )" (no entries), a leading "UserKeyMapping:" (what `--set` echoes),
    /// numbers in hex ("0x700000039") or as negative 64-bit values. Anything else gives nil: a value that is not an
    /// array of dictionaries, an entry without both keys, a number that does not fit 64 bits, and an entry with
    /// keys skey does not know (writing the list back would drop them).
    public static func parse(hidutilOutput: String) -> [HIDKeyMappingEntry]? {
        var text = hidutilOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let echoPrefix = propertyKey + ":"
        if text.hasPrefix(echoPrefix) {
            text = String(text.dropFirst(echoPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.isEmpty || text == "(null)" { return [] }
        // Only an array can be a UserKeyMapping value; checking first also keeps a bare word (which the
        // old-style plist grammar reads as a string) or an error message from being parsed at all.
        guard text.hasPrefix("("), text.hasSuffix(")") else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(text.utf8), options: [], format: nil) else {
            return nil
        }
        return entries(fromProperty: plist)
    }

    /// The entries of a UserKeyMapping value as IOKit hands it over (`IOHIDEventSystemClientCopyProperty`: an array
    /// of dictionaries with HIDKeyboardModifierMappingSrc / HIDKeyboardModifierMappingDst numbers). nil when `value`
    /// is not such an array, under the same rules as `parse(hidutilOutput:)` (an entry with other keys gives nil).
    public static func entries(fromProperty value: Any) -> [HIDKeyMappingEntry]? {
        guard let array = value as? [Any] else { return nil }
        var entries: [HIDKeyMappingEntry] = []
        entries.reserveCapacity(array.count)
        for element in array {
            guard let dictionary = element as? [String: Any],
                  dictionary.count == 2,
                  let source = dictionary[sourceKey].flatMap(usage(from:)),
                  let destination = dictionary[destinationKey].flatMap(usage(from:)) else {
                return nil
            }
            entries.append(HIDKeyMappingEntry(source: source, destination: destination))
        }
        return entries
    }

    /// `entries` with skey's entry added once, or nil when another entry maps Caps Lock (`foreignCapsLockEntry`):
    /// skey never replaces or drops someone else's Caps Lock mapping, install refuses instead (docs/ARCHITECTURE.md,
    /// "Hyperkey", preflight).
    ///
    /// An entry of skey's that is already there keeps its place (installing twice changes nothing) and further copies
    /// of it are dropped; with none, skey's entry is appended. Every other entry keeps its place.
    public static func installing(into entries: [HIDKeyMappingEntry]) -> [HIDKeyMappingEntry]? {
        guard foreignCapsLockEntry(in: entries) == nil else { return nil }
        var result: [HIDKeyMappingEntry] = []
        result.reserveCapacity(entries.count + 1)
        var placed = false
        for entry in entries {
            if entry == skeyEntry {
                if placed { continue }
                placed = true
            }
            result.append(entry)
        }
        if !placed { result.append(skeyEntry) }
        return result
    }

    /// The first entry that maps Caps Lock to anything but F18 (a user's Caps Lock → Escape or → Control, even a
    /// Caps Lock → Caps Lock no-op); nil when there is none. Such an entry is not skey's, so install refuses: which
    /// of two entries for one key wins is undefined, and replacing it would lose the user's mapping.
    public static func foreignCapsLockEntry(in entries: [HIDKeyMappingEntry]) -> HIDKeyMappingEntry? {
        entries.first { $0.source == capsLockUsage && $0 != skeyEntry }
    }

    /// The source → destination pairs of a System Settings "Modifier Keys" value (`HIDKeyboardModifierMappingPairs`
    /// of a keyboard service, or the `com.apple.keyboard.modifiermapping.…` preference), for reading only: elements
    /// that are not a dictionary with both numbers are skipped and other keys are ignored. [] when `value` is not an
    /// array.
    public static func pairs(fromProperty value: Any) -> [HIDKeyMappingEntry] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { element in
            guard let dictionary = element as? [String: Any],
                  let source = dictionary[sourceKey].flatMap(usage(from:)),
                  let destination = dictionary[destinationKey].flatMap(usage(from:)) else {
                return nil
            }
            return HIDKeyMappingEntry(source: source, destination: destination)
        }
    }

    /// The first Modifier Keys pair that remaps Caps Lock (source Caps Lock, any other destination, "No Action"
    /// included); nil when Caps Lock is left as it is. Those pairs are applied before UserKeyMapping, so with one
    /// skey's Caps Lock → F18 entry never fires.
    public static func capsLockModifierRemap(in pairs: [HIDKeyMappingEntry]) -> HIDKeyMappingEntry? {
        pairs.first { $0.source == capsLockUsage && $0.destination != capsLockUsage }
    }

    /// What every preference key holding System Settings' Modifier Keys pairs starts with (global domain, current
    /// host).
    public static let modifierMappingPreferenceKeyPrefix = "com.apple.keyboard.modifiermapping."

    /// Prefix of the Modifier Keys preference keys of the keyboard with these IDs:
    /// "com.apple.keyboard.modifiermapping.<vendor>-<product>-" in decimal, followed by a number (usually 0).
    public static func modifierMappingPreferencePrefix(vendorID: Int, productID: Int) -> String {
        "\(modifierMappingPreferenceKeyPrefix)\(vendorID)-\(productID)-"
    }

    /// A short name of a keyboard usage for messages: "Escape", "Left Control", "F13", "A", "fn", "No Action" (usage
    /// 0, System Settings' choice); "usage 0x700000064" for anything else.
    public static func usageName(_ usage: UInt64) -> String {
        let page = usage >> 32
        let code = usage & 0xFFFF_FFFF
        if page == 0xFF || page == 0xFF01, code == 0x03 { return "fn" }
        guard page == 7 else { return "usage 0x" + String(usage, radix: 16, uppercase: true) }
        switch code {
        case 0x00: return "No Action"
        case 0x04...0x1D: return String(UnicodeScalar(UInt8(0x41 + code - 0x04)))
        case 0x1E...0x26: return String(code - 0x1E + 1)
        case 0x27: return "0"
        case 0x28: return "Return"
        case 0x29: return "Escape"
        case 0x2A: return "Delete"
        case 0x2B: return "Tab"
        case 0x2C: return "Space"
        case 0x39: return "Caps Lock"
        case 0x3A...0x45: return "F\(code - 0x3A + 1)"
        case 0x68...0x73: return "F\(code - 0x68 + 13)"
        case 0xE0: return "Left Control"
        case 0xE1: return "Left Shift"
        case 0xE2: return "Left Option"
        case 0xE3: return "Left Command"
        case 0xE4: return "Right Control"
        case 0xE5: return "Right Shift"
        case 0xE6: return "Right Option"
        case 0xE7: return "Right Command"
        default: return "usage 0x" + String(usage, radix: 16, uppercase: true)
        }
    }

    /// `entries` without skey's entry; every other entry untouched.
    public static func removingSkeyEntry(from entries: [HIDKeyMappingEntry]) -> [HIDKeyMappingEntry] {
        entries.filter { $0 != skeyEntry }
    }

    /// The JSON argument for `hidutil property --set` ({"UserKeyMapping":[{…}]}), numbers in decimal.
    /// An empty list gives {"UserKeyMapping":[]}, which clears the property (the event system ignores a null).
    public static func setArgument(_ entries: [HIDKeyMappingEntry]) -> String {
        let items = entries.map { entry in
            "{\"\(sourceKey)\":\(entry.source),\"\(destinationKey)\":\(entry.destination)}"
        }
        return "{\"\(propertyKey)\":[" + items.joined(separator: ",") + "]}"
    }

    // MARK: - Private

    /// A usage value as the old-style plist parser hands it over (a string of digits), or as a number.
    private static func usage(from value: Any) -> UInt64? {
        if let number = value as? NSNumber {
            // Not a CFBoolean that happens to bridge to NSNumber.
            guard CFGetTypeID(number) == CFNumberGetTypeID() else { return nil }
            return number.int64Value < 0 ? UInt64(bitPattern: number.int64Value) : number.uint64Value
        }
        guard let string = value as? String else { return nil }
        let text = string.trimmingCharacters(in: .whitespaces)
        let lower = text.lowercased()
        if lower.hasPrefix("0x") {
            return UInt64(lower.dropFirst(2), radix: 16)
        }
        if let unsigned = UInt64(text) { return unsigned }
        // CFNumber stores 64-bit values signed; a usage with the top bit set would print negative.
        if let signed = Int64(text) { return UInt64(bitPattern: signed) }
        return nil
    }
}
