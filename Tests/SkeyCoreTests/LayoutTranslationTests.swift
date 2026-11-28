import Foundation
import Testing
@testable import SkeyCore

/// A keyboard layout as `KeyTranslator.character(for:)` would report it: unshifted characters by key code.
private struct Layout {
    var overrides: [Character: String?] = [:]

    /// The ANSI character of `code`, unless the layout puts something else (or nothing) on that key.
    func character(_ code: UInt16) -> String? {
        guard code < 0x30, let name = KeyCode.names[code], name.count == 1, let ansi = name.lowercased().first else {
            return nil
        }
        if let override = overrides[ansi] { return override }
        return String(ansi)
    }

    static let us = Layout()

    /// French AZERTY (main block; digits type symbols).
    static let azerty = Layout(overrides: [
        "q": "a", "a": "q", "w": "z", "z": "w", "m": ",", ";": "m", ",": ";", ".": ":", "/": "=",
        "[": "^", "]": "$", "'": "ù", "-": ")", "=": "-",
        "1": "&", "2": "é", "3": "\"", "4": "'", "5": "(", "6": "§", "7": "è", "8": "!", "9": "ç", "0": "à",
    ])

    static let dvorak = Layout(overrides: [
        "q": "'", "w": ",", "e": ".", "r": "p", "t": "y", "y": "f", "u": "g", "i": "c", "o": "r", "p": "l",
        "[": "/", "]": "=", "a": "a", "s": "o", "d": "e", "f": "u", "g": "i", "h": "d", "j": "h", "k": "t",
        "l": "n", ";": "s", "'": "-", "z": ";", "x": "q", "c": "j", "v": "k", "b": "x", "n": "b", "m": "m",
        ",": "w", ".": "v", "/": "z", "-": "[", "=": "]",
    ])

    static let colemak = Layout(overrides: [
        "e": "f", "r": "p", "t": "g", "y": "j", "u": "l", "i": "u", "o": "y", "p": ";",
        "s": "r", "d": "s", "f": "t", "g": "d", "j": "n", "k": "e", "l": "i", ";": "o", "n": "k",
    ])

    /// German QWERTZ.
    static let qwertz = Layout(overrides: ["y": "z", "z": "y", ";": "ö", "'": "ä", "[": "ü", "-": "ß"])
}

@Suite("Layout translation")
struct LayoutTranslationTests {
    @Test func translateKeepsPositions() {
        #expect(LayoutTranslation.translate("qwert", using: Layout.us.character) == "qwert")
        #expect(LayoutTranslation.translate("qwert", using: Layout.azerty.character) == "azert")
        #expect(LayoutTranslation.translate("QWERT", using: Layout.azerty.character) == "azert")
        #expect(LayoutTranslation.translate("hjkl", using: Layout.dvorak.character) == "dhtn")
        #expect(LayoutTranslation.translate("hjkl", using: Layout.colemak.character) == "hnei")
        #expect(LayoutTranslation.translate("yuiop;", using: Layout.qwertz.character) == "zuiopö")
        #expect(LayoutTranslation.translate("", using: Layout.azerty.character) == "")
    }

    @Test func digitsAreNeverTranslated() {
        #expect(LayoutTranslation.translate("1234", using: Layout.azerty.character) == "1234")
        #expect(LayoutTranslation.translate("q1", using: Layout.azerty.character) == "a1")
    }

    @Test func incompleteTranslationsFail() {
        // No ANSI key (shifted or non-ANSI characters).
        #expect(LayoutTranslation.translate("q!", using: Layout.us.character) == nil)
        #expect(LayoutTranslation.translate("é", using: Layout.us.character) == nil)
        #expect(LayoutTranslation.translate("a b", using: Layout.us.character) == nil)
        // The layout types nothing, several characters, whitespace or a control character on the key.
        #expect(LayoutTranslation.translate("qa", using: Layout(overrides: ["a": nil]).character) == nil)
        #expect(LayoutTranslation.translate("qa", using: Layout(overrides: ["a": "ae"]).character) == nil)
        #expect(LayoutTranslation.translate("qa", using: Layout(overrides: ["a": " "]).character) == nil)
        #expect(LayoutTranslation.translate("qa", using: Layout(overrides: ["a": "\u{1}"]).character) == nil)
        #expect(LayoutTranslation.translate("qa", using: Layout(overrides: ["a": ""]).character) == nil)
    }

    @Test func duplicatesFail() {
        #expect(LayoutTranslation.translate("qa", using: Layout(overrides: ["q": "a"]).character) == nil)
        #expect(LayoutTranslation.translate("qq", using: Layout.us.character) == nil)
        #expect(LayoutTranslation.translate("qA", using: Layout(overrides: ["q": "A"]).character) == nil)
    }

    @Test func resultsAreLowercased() {
        #expect(LayoutTranslation.translate("q", using: Layout(overrides: ["q": "Ä"]).character) == "ä")
    }

    @Test func usLayoutChangesNothing() {
        let config = SkeyConfig()
        #expect(LayoutTranslation.translatingDefaults(config, using: Layout.us.character) == config)
        #expect(!LayoutTranslation.wouldChange(config, using: Layout.us.character))
    }

    @Test func azertyDefaults() {
        let translated = LayoutTranslation.translatingDefaults(SkeyConfig(), using: Layout.azerty.character)
        #expect(translated.grid.spec.level1.keys == "azertqsdfgwxcvb")
        #expect(translated.grid.spec.level2.keys == "yuiophjklmn,;:=")
        #expect(translated.grid.spec.subgrid.keys == "zersdfxcv")
        #expect(translated.grid.spec.isValid)
        // "m" is "," on AZERTY: label alphabets only take letters, so both keep their defaults.
        #expect(translated.hints.alphabet == HintsConfig().alphabet)
        #expect(translated.windows.alphabet == WindowsConfig().alphabet)
        let keys = translated.free.keys
        #expect(keys.up == ["i", "arrowUp"])
        #expect(keys.leftButton == ["space"])
        #expect(keys.backButton == ["a"])
        #expect(keys.forwardButton == ["z"])
        #expect(keys.slow == ["q"])
        #expect(keys.scrollUp == [","])
        #expect(keys.scrollDown == [";"])
        #expect(keys.scrollLeft == [":"])
        #expect(keys.scrollRight == ["="])
        #expect(FreeKeymap(keys).problems.isEmpty)
        #expect(LayoutTranslation.wouldChange(SkeyConfig(), using: Layout.azerty.character))
        // Nothing else changes.
        var expected = translated
        expected.grid = SkeyConfig().grid
        expected.free = SkeyConfig().free
        #expect(expected == SkeyConfig())
    }

    @Test func dvorakDefaults() {
        let translated = LayoutTranslation.translatingDefaults(SkeyConfig(), using: Layout.dvorak.character)
        #expect(translated.grid.spec.level1.keys == "',.pyaoeui;qjkx")
        #expect(translated.grid.spec.isValid)
        // "e" is "." on Dvorak.
        #expect(translated.hints.alphabet == HintsConfig().alphabet)
        let keys = translated.free.keys
        #expect(keys.up == ["c", "arrowUp"])
        #expect(keys.left == ["h", "arrowLeft"])
        #expect(keys.down == ["t", "arrowDown"])
        #expect(keys.right == ["n", "arrowRight"])
        #expect(keys.fast == ["o", "e", "u"])
        #expect(FreeKeymap(keys).problems.isEmpty)
    }

    @Test func letterOnlyAlphabetsTranslate() {
        // QWERTZ only swaps y and z: both alphabets stay letters.
        let translated = LayoutTranslation.translatingDefaults(SkeyConfig(), using: Layout.qwertz.character)
        #expect(translated.hints.alphabet == HintsConfig().alphabet)       // no y or z in it
        #expect(translated.windows.alphabet == "asdfjklqweruiopghyxcvnmtzb")
        #expect(translated.grid.spec.level1.keys == "qwertasdfgyxcvb")
        #expect(translated.grid.spec.level2.keys == "zuiophjklönm,./")
    }

    @Test func customizedSettingsAreKept() {
        var config = SkeyConfig()
        config.hints.alphabet = "qwerty"
        config.windows.alphabet = "qwerty"
        config.grid.spec.level1 = GridLevelSpec(columns: 2, rows: 1, keys: "qw")
        config.free.keys.backButton = ["x"]
        let translated = LayoutTranslation.translatingDefaults(config, using: Layout.azerty.character)
        #expect(translated.hints.alphabet == "qwerty")
        #expect(translated.windows.alphabet == "qwerty")
        #expect(translated.grid.spec.level1.keys == "qw")
        #expect(translated.grid.spec.level2.keys == "yuiophjklmn,;:=")   // still default → translated
        #expect(translated.free.keys.backButton == ["x"])
        #expect(translated.free.keys.forwardButton == ["z"])
        // A level whose size changed is customized even with the default keys.
        var resized = SkeyConfig()
        resized.grid.spec.subgrid.columns = 4
        #expect(LayoutTranslation.translatingDefaults(resized, using: Layout.azerty.character).grid.spec.subgrid
                == resized.grid.spec.subgrid)
    }

    @Test func freeKeysThatWouldConflictAreLeftAlone() {
        var config = SkeyConfig()
        config.free.keys.up = ["z"]          // customized: AZERTY's z
        let translated = LayoutTranslation.translatingDefaults(config, using: Layout.azerty.character)
        // forwardButton "w" would become "z" too: free.keys keeps its values, the grid still translates.
        #expect(translated.free.keys == config.free.keys)
        #expect(translated.grid.spec.level1.keys == "azertqsdfgwxcvb")
    }

    @Test func freeKeysWithAnUntranslatableEntryAreLeftAlone() {
        let layout = Layout(overrides: ["/": nil, "q": "a", "a": "q"])
        let translated = LayoutTranslation.translatingDefaults(SkeyConfig(), using: layout.character)
        #expect(translated.free.keys == FreeKeys())
        #expect(translated.grid.spec.level1.keys == "awertqsdfgzxcvb")
        #expect(translated.grid.spec.level2 == GridSpec().level2)     // contains "/"
    }

    @Test func translationIsStable() {
        for layout in [Layout.us, .azerty, .dvorak, .colemak, .qwertz] {
            let once = LayoutTranslation.translatingDefaults(SkeyConfig(), using: layout.character)
            let twice = LayoutTranslation.translatingDefaults(once, using: layout.character)
            #expect(once == twice)
            #expect(!LayoutTranslation.wouldChange(once, using: layout.character))
        }
    }

    @Test func layoutWithNothingUsableChangesNothing() {
        let config = SkeyConfig()
        #expect(LayoutTranslation.translatingDefaults(config, using: { _ in nil }) == config)
    }
}
