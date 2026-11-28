import Foundation
import Testing
@testable import SkeyCore

@Suite struct HIDKeyMappingTests {
    /// What `hidutil property --get UserKeyMapping` prints (the NSArray description) with skey's entry and a user's
    /// own Right Option → Right Command entry.
    static let twoEntries = """
    (
            {
            HIDKeyboardModifierMappingDst = 30064771181;
            HIDKeyboardModifierMappingSrc = 30064771129;
        },
            {
            HIDKeyboardModifierMappingDst = 30064771303;
            HIDKeyboardModifierMappingSrc = 30064771302;
        }
    )

    """
    static let rightOptionToCommand = HIDKeyMappingEntry(source: 0x7_0000_00E6, destination: 0x7_0000_00E7)

    // MARK: parse

    @Test func parsesRealOutput() {
        let entries = HIDKeyMapping.parse(hidutilOutput: Self.twoEntries)
        #expect(entries == [HIDKeyMapping.skeyEntry, Self.rightOptionToCommand])
    }

    @Test func parsesTheDescriptionFoundationPrints() {
        // hidutil prints the property with %@; build the same text from a CF array of CF numbers.
        let array: NSArray = [
            [HIDKeyMapping.sourceKey: NSNumber(value: UInt64(0x7_0000_0039)),
             HIDKeyMapping.destinationKey: NSNumber(value: UInt64(0x7_0000_006D))],
            [HIDKeyMapping.sourceKey: NSNumber(value: UInt64(0x7_0000_0004)),
             HIDKeyMapping.destinationKey: NSNumber(value: UInt64(0x7_0000_0005))],
        ]
        let entries = HIDKeyMapping.parse(hidutilOutput: "\(array)\n")
        #expect(entries == [HIDKeyMapping.skeyEntry,
                            HIDKeyMappingEntry(source: 0x7_0000_0004, destination: 0x7_0000_0005)])
    }

    @Test func nullAndEmptyMeanNoEntries() {
        #expect(HIDKeyMapping.parse(hidutilOutput: "(null)\n") == [])
        #expect(HIDKeyMapping.parse(hidutilOutput: "(null)") == [])
        #expect(HIDKeyMapping.parse(hidutilOutput: "") == [])
        #expect(HIDKeyMapping.parse(hidutilOutput: "  \n") == [])
        #expect(HIDKeyMapping.parse(hidutilOutput: "(\n)\n") == [])
        #expect(HIDKeyMapping.parse(hidutilOutput: "()") == [])
    }

    @Test func acceptsTheSetEchoPrefix() {
        #expect(HIDKeyMapping.parse(hidutilOutput: "UserKeyMapping:" + Self.twoEntries)
                == [HIDKeyMapping.skeyEntry, Self.rightOptionToCommand])
        #expect(HIDKeyMapping.parse(hidutilOutput: "UserKeyMapping:(null)") == [])
    }

    @Test func acceptsHexAndNegativeNumbers() {
        let text = """
        ( { HIDKeyboardModifierMappingSrc = 0x700000039; HIDKeyboardModifierMappingDst = 0x70000006D; },
          { HIDKeyboardModifierMappingSrc = -1; HIDKeyboardModifierMappingDst = 30064771129; } )
        """
        #expect(HIDKeyMapping.parse(hidutilOutput: text) == [
            HIDKeyMapping.skeyEntry,
            HIDKeyMappingEntry(source: UInt64.max, destination: HIDKeyMapping.capsLockUsage),
        ])
    }

    @Test func garbageIsNotUnderstood() {
        let garbage = [
            "garbage",
            "Error: could not connect to the HID event system",
            "45056",                                       // a number property, not a list
            "{ HIDKeyboardModifierMappingSrc = 1; HIDKeyboardModifierMappingDst = 2; }", // a dictionary
            "( 1, 2 )",                                    // not dictionaries
            "( { HIDKeyboardModifierMappingSrc = 30064771129; } )",           // no destination
            "( { HIDKeyboardModifierMappingSrc = abc; HIDKeyboardModifierMappingDst = 2; } )",
            "( { HIDKeyboardModifierMappingSrc = 99999999999999999999999; HIDKeyboardModifierMappingDst = 2; } )",
            "( { HIDKeyboardModifierMappingSrc = 1; HIDKeyboardModifierMappingDst = 2; Extra = 3; } )",
            "( { HIDKeyboardModifierMappingSrc = 1; HIDKeyboardModifierMappingDst = 2; }",  // truncated
            "(null) trailing",
        ]
        for text in garbage {
            #expect(HIDKeyMapping.parse(hidutilOutput: text) == nil, "\(text)")
        }
    }

    // MARK: installing / removing

    static let capsToEscape = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: 0x7_0000_0029)
    static let capsToControl = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: 0x7_0000_00E0)

    @Test func installingAppendsOnce() {
        let installed = HIDKeyMapping.installing(into: [Self.rightOptionToCommand])
        #expect(installed == [Self.rightOptionToCommand, HIDKeyMapping.skeyEntry])
        #expect(HIDKeyMapping.installing(into: installed ?? []) == installed)
        #expect(HIDKeyMapping.installing(into: []) == [HIDKeyMapping.skeyEntry])
    }

    @Test func installingKeepsSkeysEntryInPlaceAndDropsCopies() {
        let entries = [HIDKeyMapping.skeyEntry, Self.rightOptionToCommand, HIDKeyMapping.skeyEntry]
        #expect(HIDKeyMapping.installing(into: entries) == [HIDKeyMapping.skeyEntry, Self.rightOptionToCommand])
    }

    /// The user's own Caps Lock mapping is never replaced or dropped: install refuses instead (preflight).
    @Test func installingRefusesAnotherCapsLockMapping() {
        #expect(HIDKeyMapping.installing(into: [Self.capsToEscape]) == nil)
        #expect(HIDKeyMapping.installing(into: [Self.rightOptionToCommand, Self.capsToControl]) == nil)
        // Also next to skey's own entry, and for a Caps Lock → Caps Lock no-op.
        #expect(HIDKeyMapping.installing(into: [HIDKeyMapping.skeyEntry, Self.capsToEscape]) == nil)
        let capsToCaps = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: HIDKeyMapping.capsLockUsage)
        #expect(HIDKeyMapping.installing(into: [capsToCaps]) == nil)
    }

    @Test func foreignCapsLockEntry() {
        #expect(HIDKeyMapping.foreignCapsLockEntry(in: []) == nil)
        #expect(HIDKeyMapping.foreignCapsLockEntry(in: [HIDKeyMapping.skeyEntry, Self.rightOptionToCommand]) == nil)
        #expect(HIDKeyMapping.foreignCapsLockEntry(in: [Self.rightOptionToCommand, Self.capsToEscape, Self.capsToControl])
                == Self.capsToEscape)
        // Mapping another key to Caps Lock (or to F18) is not a Caps Lock mapping.
        let escapeToCaps = HIDKeyMappingEntry(source: 0x7_0000_0029, destination: HIDKeyMapping.capsLockUsage)
        let f13ToF18 = HIDKeyMappingEntry(source: 0x7_0000_0068, destination: HIDKeyMapping.f18Usage)
        #expect(HIDKeyMapping.foreignCapsLockEntry(in: [escapeToCaps, f13ToF18]) == nil)
    }

    @Test func removingKeepsEverythingElse() {
        let f18ToCaps = HIDKeyMappingEntry(source: HIDKeyMapping.f18Usage, destination: HIDKeyMapping.capsLockUsage)
        let entries = [Self.rightOptionToCommand, HIDKeyMapping.skeyEntry, f18ToCaps, Self.capsToEscape]
        #expect(HIDKeyMapping.removingSkeyEntry(from: entries) == [Self.rightOptionToCommand, f18ToCaps, Self.capsToEscape])
        #expect(HIDKeyMapping.removingSkeyEntry(from: []) == [])
    }

    @Test func installThenRemoveRestoresTheUserList() throws {
        let user = [Self.rightOptionToCommand, HIDKeyMappingEntry(source: 0x7_0000_0029, destination: HIDKeyMapping.capsLockUsage)]
        let installed = try #require(HIDKeyMapping.installing(into: user))
        #expect(HIDKeyMapping.removingSkeyEntry(from: installed) == user)
    }

    // MARK: IOKit values and Modifier Keys pairs

    static func dictionary(_ entry: HIDKeyMappingEntry) -> [String: Any] {
        [HIDKeyMapping.sourceKey: NSNumber(value: entry.source), HIDKeyMapping.destinationKey: NSNumber(value: entry.destination)]
    }

    @Test func entriesFromTheIOKitValue() {
        let value = NSArray(array: [Self.dictionary(HIDKeyMapping.skeyEntry), Self.dictionary(Self.rightOptionToCommand)])
        #expect(HIDKeyMapping.entries(fromProperty: value) == [HIDKeyMapping.skeyEntry, Self.rightOptionToCommand])
        #expect(HIDKeyMapping.entries(fromProperty: NSArray()) == [])
        // Same strictness as the hidutil text: not an array, a missing key or an unknown key gives nil.
        #expect(HIDKeyMapping.entries(fromProperty: "UserKeyMapping") == nil)
        #expect(HIDKeyMapping.entries(fromProperty: [[HIDKeyMapping.sourceKey: NSNumber(value: 1)]]) == nil)
        var extra = Self.dictionary(HIDKeyMapping.skeyEntry)
        extra["HIDKeyboardModifierMappingFlags"] = NSNumber(value: 1)
        #expect(HIDKeyMapping.entries(fromProperty: [extra]) == nil)
    }

    @Test func modifierPairsAreReadLeniently() {
        var extra = Self.dictionary(Self.capsToControl)
        extra["Other"] = "x"
        let value: [Any] = [Self.dictionary(Self.rightOptionToCommand), extra, "junk",
                            [HIDKeyMapping.sourceKey: NSNumber(value: 1)]]
        #expect(HIDKeyMapping.pairs(fromProperty: value) == [Self.rightOptionToCommand, Self.capsToControl])
        #expect(HIDKeyMapping.pairs(fromProperty: NSNull()) == [])
    }

    /// What `defaults -currentHost read -g com.apple.keyboard.modifiermapping.<vendor>-<product>-0` holds for a
    /// keyboard with ⌘ and ⌥ swapped on both sides.
    @Test func modifierPairsFromThePreferenceText() throws {
        let text = """
        (
                {
                HIDKeyboardModifierMappingDst = 30064771298;
                HIDKeyboardModifierMappingSrc = 30064771299;
            },
                {
                HIDKeyboardModifierMappingDst = 30064771299;
                HIDKeyboardModifierMappingSrc = 30064771298;
            }
        )
        """
        let plist = try PropertyListSerialization.propertyList(from: Data(text.utf8), options: [], format: nil)
        let pairs = HIDKeyMapping.pairs(fromProperty: plist)
        #expect(pairs == [HIDKeyMappingEntry(source: 0x7_0000_00E3, destination: 0x7_0000_00E2),
                          HIDKeyMappingEntry(source: 0x7_0000_00E2, destination: 0x7_0000_00E3)])
        #expect(HIDKeyMapping.capsLockModifierRemap(in: pairs) == nil)
    }

    @Test func capsLockModifierRemap() {
        #expect(HIDKeyMapping.capsLockModifierRemap(in: []) == nil)
        #expect(HIDKeyMapping.capsLockModifierRemap(in: [Self.rightOptionToCommand, Self.capsToControl]) == Self.capsToControl)
        let noAction = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: 0x7_0000_0000)
        #expect(HIDKeyMapping.capsLockModifierRemap(in: [noAction]) == noAction)
        // Caps Lock → Caps Lock is System Settings' default, not a remap.
        let identity = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: HIDKeyMapping.capsLockUsage)
        #expect(HIDKeyMapping.capsLockModifierRemap(in: [identity]) == nil)
    }

    @Test func modifierMappingPreferencePrefix() {
        #expect(HIDKeyMapping.modifierMappingPreferencePrefix(vendorID: 1452, productID: 835)
                == "com.apple.keyboard.modifiermapping.1452-835-")
        #expect("com.apple.keyboard.modifiermapping.1452-835-0"
            .hasPrefix(HIDKeyMapping.modifierMappingPreferencePrefix(vendorID: 1452, productID: 835)))
        #expect(!"com.apple.keyboard.modifiermapping.1452-8350-0"
            .hasPrefix(HIDKeyMapping.modifierMappingPreferencePrefix(vendorID: 1452, productID: 835)))
    }

    @Test func usageNames() {
        #expect(HIDKeyMapping.usageName(0x7_0000_0029) == "Escape")
        #expect(HIDKeyMapping.usageName(0x7_0000_00E0) == "Left Control")
        #expect(HIDKeyMapping.usageName(0x7_0000_00E7) == "Right Command")
        #expect(HIDKeyMapping.usageName(0x7_0000_0004) == "A")
        #expect(HIDKeyMapping.usageName(0x7_0000_001D) == "Z")
        #expect(HIDKeyMapping.usageName(0x7_0000_001E) == "1")
        #expect(HIDKeyMapping.usageName(0x7_0000_0027) == "0")
        #expect(HIDKeyMapping.usageName(0x7_0000_003A) == "F1")
        #expect(HIDKeyMapping.usageName(0x7_0000_0045) == "F12")
        #expect(HIDKeyMapping.usageName(0x7_0000_0068) == "F13")
        #expect(HIDKeyMapping.usageName(HIDKeyMapping.f18Usage) == "F18")
        #expect(HIDKeyMapping.usageName(HIDKeyMapping.capsLockUsage) == "Caps Lock")
        #expect(HIDKeyMapping.usageName(0x7_0000_0000) == "No Action")
        #expect(HIDKeyMapping.usageName(0xFF_0000_0003) == "fn")
        #expect(HIDKeyMapping.usageName(0x7_0000_0064) == "usage 0x700000064")
        #expect(HIDKeyMapping.usageName(0xC_0000_00E2) == "usage 0xC000000E2")
    }

    // MARK: setArgument

    @Test func setArgumentIsDecimalJSON() {
        #expect(HIDKeyMapping.setArgument([HIDKeyMapping.skeyEntry])
                == #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":30064771129,"HIDKeyboardModifierMappingDst":30064771181}]}"#)
        #expect(HIDKeyMapping.setArgument([]) == #"{"UserKeyMapping":[]}"#)
    }

    @Test func setArgumentRoundTripsThroughJSON() throws {
        let entries = [Self.rightOptionToCommand, HIDKeyMapping.skeyEntry,
                       HIDKeyMappingEntry(source: UInt64(Int64.max), destination: 0)]
        let json = HIDKeyMapping.setArgument(entries)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let list = try #require(object?[HIDKeyMapping.propertyKey] as? [[String: NSNumber]])
        let decoded = list.map {
            HIDKeyMappingEntry(source: $0[HIDKeyMapping.sourceKey]?.uint64Value ?? 0,
                               destination: $0[HIDKeyMapping.destinationKey]?.uint64Value ?? 0)
        }
        #expect(decoded == entries)
        #expect(!json.contains("0x"))
    }

    @Test func setArgumentRoundTripsThroughTheGetFormat() {
        // What --get prints after a --set of these entries parses back to the same list.
        let entries = HIDKeyMapping.installing(into: [Self.rightOptionToCommand]) ?? []
        let printed = NSArray(array: entries.map {
            [HIDKeyMapping.sourceKey: NSNumber(value: $0.source), HIDKeyMapping.destinationKey: NSNumber(value: $0.destination)]
        })
        #expect(HIDKeyMapping.parse(hidutilOutput: "\(printed)") == entries)
    }
}
