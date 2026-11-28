import Foundation
import Testing
@testable import SkeyCore

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: try JSONEncoder().encode(value))
}

@Suite("Config v0.2")
struct ConfigV02Tests {
    // MARK: Cursor after a click

    @Test func restoreCursorMigratesToAfterClick() throws {
        #expect(try decode(SkeyConfig.self, #"{"hints": {"restoreCursor": true}}"#).general.afterClick == .restore)
        #expect(try decode(SkeyConfig.self, #"{"hints": {"restoreCursor": false}}"#).general.afterClick == .stay)
        #expect(try decode(SkeyConfig.self, #"{"hints": {"alphabet": "asdf"}}"#).general.afterClick == .stay)
        // A file that already has afterClick keeps it.
        let both = try decode(SkeyConfig.self, #"{"general": {"afterClick": "hide"}, "hints": {"restoreCursor": true}}"#)
        #expect(both.general.afterClick == .hide)
        let stay = try decode(SkeyConfig.self, #"{"general": {"afterClick": "stay"}, "hints": {"restoreCursor": true}}"#)
        #expect(stay.general.afterClick == .stay)
        // An invalid afterClick is present, so no migration: it falls back to the default like any invalid field.
        let bogus = try decode(SkeyConfig.self, #"{"general": {"afterClick": 3}, "hints": {"restoreCursor": true}}"#)
        #expect(bogus.general.afterClick == .stay)
        // A broken `general` object still lets the old setting migrate; a broken old setting does nothing.
        #expect(try decode(SkeyConfig.self, #"{"general": "x", "hints": {"restoreCursor": true}}"#).general.afterClick
                == .restore)
        #expect(try decode(SkeyConfig.self, #"{"hints": {"restoreCursor": "yes"}}"#).general.afterClick == .stay)
        // Other general fields survive the migration.
        let mixed = try decode(SkeyConfig.self,
                               #"{"general": {"playSounds": true}, "hints": {"restoreCursor": true, "fontSize": 14}}"#)
        #expect(mixed.general.afterClick == .restore && mixed.general.playSounds && mixed.hints.fontSize == 14)
    }

    @Test func migratedConfigSavesWithoutTheOldKey() throws {
        let migrated = try decode(SkeyConfig.self, #"{"hints": {"restoreCursor": true}}"#)
        let json = String(decoding: try JSONEncoder().encode(migrated), as: UTF8.self)
        #expect(!json.contains(#""restoreCursor""#))
        #expect(json.contains(#""afterClick":"restore""#))
        #expect(try roundTrip(migrated) == migrated)
    }

    // MARK: Defaults

    @Test func v02Defaults() {
        let c = SkeyConfig()
        #expect(c.hotkeys.free == KeyCombo(keyCode: KeyCode.m, modifiers: [.option, .shift]))
        #expect(c.hotkeys.search == KeyCombo(keyCode: KeyCode.slash, modifiers: [.option, .shift]))
        #expect(c.hotkeys.windows == KeyCombo(keyCode: KeyCode.w, modifiers: [.option, .shift]))
        #expect(c.hotkeys.bindings.count == HotkeyAction.allCases.count)
        #expect(c.general.afterClick == .stay)
        #expect(c.hints.displays == .all)
        #expect(c.grid.actionLevel == .subgrid && c.grid.startAction == .leftClick && !c.grid.freeModeAfterMove)
        #expect(c.grid.nudgesPerCell == 4 && c.grid.portraitSpec == nil && c.grid.displaySpecs.isEmpty)
        #expect(c.free.startSpeed == 250 && c.free.speed == 1500 && c.free.accelerationTime == 0.6)
        #expect(c.free.fastMultiplier == 2 && c.free.slowMultiplier == 0.25 && c.free.easing == 0.3)
        #expect(c.free.indicator == .dot && c.free.exitOnTextInput && c.free.idleTimeout == 15)
        #expect(FreeKeymap(c.free.keys).problems.isEmpty)
        #expect(c.search.maxResults == 40 && !c.search.autoClickSingleMatch)
        #expect(!c.windows.moveCursorToWindow && !c.windows.autoActivateInMissionControl && c.windows.showTitles)
        #expect(!c.hyperkey.capsLockToHyper && c.hyperkey.capsLockAlone == .nothing)
    }

    // MARK: Round trips and tolerant decoding

    @Test func everyV02FieldRoundTrips() throws {
        var c = SkeyConfig()
        c.general.afterClick = .hide
        c.hints.displays = .withFocusedWindow
        c.grid.actionLevel = .level1
        c.grid.startAction = .drag
        c.grid.freeModeAfterMove = true
        c.grid.nudgesPerCell = 7
        c.grid.portraitSpec = { var s = GridSpec(); s.level1 = GridLevelSpec(columns: 3, rows: 5, keys: "qweasdzxcrtyfgh"); return s }()
        c.grid.displaySpecs = [GridDisplaySpec(displayName: "DELL U2720Q", spec: GridSpec())]
        c.free.startSpeed = 100
        c.free.indicator = .both
        c.free.keys.up = ["w"]
        c.free.keys.fast = []
        c.search.maxResults = 9
        c.search.autoClickSingleMatch = true
        c.windows.alphabet = "jkl"
        c.windows.moveCursorToWindow = true
        c.windows.autoActivateInMissionControl = true
        c.hyperkey.capsLockToHyper = true
        c.hyperkey.capsLockAlone = .escape
        c.hotkeys.search = nil
        #expect(try roundTrip(c) == c)
    }

    @Test func invalidV02FieldsFallBack() throws {
        let c = try decode(SkeyConfig.self, #"""
        {
          "general": {"afterClick": "teleport"},
          "hints": {"displays": "everywhere"},
          "grid": {"actionLevel": "level9", "startAction": "kick", "nudgesPerCell": 0, "freeModeAfterMove": "yes",
                   "portraitSpec": null},
          "free": {"speed": "fast", "indicator": "laser", "keys": {"up": ["w"], "down": "k", "slow": [1]}},
          "search": {"maxResults": "many"},
          "windows": {"showTitles": 0, "fontSize": 30},
          "hyperkey": {"capsLockToHyper": true, "capsLockAlone": "beep"}
        }
        """#)
        #expect(c.general.afterClick == .stay)
        #expect(c.hints.displays == .all)
        #expect(c.grid.actionLevel == .subgrid && c.grid.startAction == .leftClick)
        #expect(c.grid.nudgesPerCell == 4 && !c.grid.freeModeAfterMove && c.grid.portraitSpec == nil)
        #expect(c.free.speed == 1500 && c.free.indicator == .dot)
        #expect(c.free.keys.up == ["w"] && c.free.keys.down == FreeKeys().down && c.free.keys.slow == FreeKeys().slow)
        #expect(c.search.maxResults == 40)
        #expect(c.windows.showTitles && c.windows.fontSize == 30)
        #expect(c.hyperkey.capsLockToHyper && c.hyperkey.capsLockAlone == .nothing)
    }

    @Test func nudgesPerCellMustBePositive() throws {
        #expect(try decode(GridConfig.self, #"{"nudgesPerCell": -3}"#).nudgesPerCell == 4)
        #expect(try decode(GridConfig.self, #"{"nudgesPerCell": 1}"#).nudgesPerCell == 1)
        #expect(try decode(GridConfig.self, #"{"nudgesPerCell": 12}"#).nudgesPerCell == 12)
    }

    @Test func displaySpecsDecodeEntryByEntry() throws {
        let g = try decode(GridConfig.self, #"""
        {"displaySpecs": [
          {"displayName": "Studio Display", "spec": {"level1": {"columns": 2, "rows": 1, "keys": "ab"}}},
          {"spec": {}},
          {"displayName": "LG", "spec": "broken"},
          {"displayName": "Built-in Retina Display"},
          42
        ]}
        """#)
        #expect(g.displaySpecs.map(\.displayName) == ["Studio Display", "LG", "Built-in Retina Display"])
        #expect(g.displaySpecs[0].spec.level1 == GridLevelSpec(columns: 2, rows: 1, keys: "ab"))
        #expect(g.displaySpecs[0].spec.level2 == GridSpec().level2)
        #expect(g.displaySpecs[1].spec == GridSpec())
        #expect(try decode(GridConfig.self, #"{"displaySpecs": "none"}"#).displaySpecs.isEmpty)
    }

    // MARK: Grid layouts per display

    @Test func specForDisplay() {
        var g = GridConfig()
        var small = GridSpec()
        small.level1 = GridLevelSpec(columns: 2, rows: 2, keys: "qwas")
        var tall = GridSpec()
        tall.level1 = GridLevelSpec(columns: 3, rows: 5, keys: "qweasdzxcrtyfgh")
        var broken = GridSpec()
        broken.level2.keys = "y"
        g.displaySpecs = [GridDisplaySpec(displayName: "Broken", spec: broken),
                          GridDisplaySpec(displayName: "Studio Display", spec: small)]
        g.portraitSpec = tall

        #expect(g.spec(forDisplayName: "studio display", isPortrait: true) == small)    // name first
        #expect(g.spec(forDisplayName: "LG", isPortrait: true) == tall)
        #expect(g.spec(forDisplayName: "LG", isPortrait: false) == GridSpec())
        #expect(g.spec(forDisplayName: nil, isPortrait: true) == tall)
        #expect(g.spec(forDisplayName: "Broken", isPortrait: false) == g.spec)          // invalid entry skipped
        g.portraitSpec = broken
        #expect(g.spec(forDisplayName: "LG", isPortrait: true) == g.spec)
        g.spec = broken
        #expect(g.spec(forDisplayName: "LG", isPortrait: true) == GridSpec())
    }

    @Test func quickSelectPreset() {
        var g = GridConfig()
        g.applyQuickSelectPreset()
        #expect(g.actionLevel == .level2 && g.startAction == .move && g.freeModeAfterMove)
        #expect(g.startAction.pointerAction == .move)
        #expect(GridStartAction.allCases.map(\.pointerAction)
                == [.leftClick, .rightClick, .doubleClick, .middleClick, .move, .drag])
    }

    // MARK: Windows

    @Test func windowsAlphabetNormalization() {
        var w = WindowsConfig()
        #expect(w.normalizedAlphabet == "asdfjklqweruiopghzxcvnmtyb")
        w.alphabet = "JK J l"
        #expect(w.normalizedAlphabet == "jkl")
        w.alphabet = "x"
        #expect(w.normalizedAlphabet == WindowsConfig().alphabet)
        w.alphabet = ""
        #expect(w.normalizedAlphabet == WindowsConfig().alphabet)
    }

    @Test func unboundV02HotkeysSurvive() throws {
        var c = SkeyConfig()
        c.hotkeys.free = nil
        c.hotkeys.windows = nil
        let decoded = try roundTrip(c)
        #expect(decoded.hotkeys.free == nil && decoded.hotkeys.windows == nil)
        #expect(decoded.hotkeys.search == HotkeysConfig().search)
        // A v0.1 file without the new keys gets their defaults.
        let old = try decode(HotkeysConfig.self, #"{"hints": null, "scroll": {"keyCode": 38, "modifiers": ["option"]}}"#)
        #expect(old.hints == nil && old.free == HotkeysConfig().free && old.windows == HotkeysConfig().windows)
    }

    @Test func hotkeyActionSubscript() {
        var h = HotkeysConfig()
        for action in HotkeyAction.allCases {
            h[action] = KeyCombo(keyCode: KeyCode.k, modifiers: .hyper)
            #expect(h[action] == KeyCombo(keyCode: KeyCode.k, modifiers: .hyper))
            h[action] = nil
            #expect(h[action] == nil)
        }
    }
}
