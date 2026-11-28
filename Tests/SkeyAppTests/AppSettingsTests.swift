import CoreGraphics
import Foundation
import SkeyCore
@testable import SkeyModes
import Testing
@testable import skey

// Pure logic of the settings tabs. Nothing here opens a window or touches the live config.

// MARK: - Free-mode key names

@Suite struct AppSettingsFreeKeyNamesTests {
    @Test func parsesCommaSeparatedNames() {
        #expect(FreeKeyNames.parse("i, arrowUp") == ["i", "arrowUp"])
        #expect(FreeKeyNames.parse("i,arrowUp") == ["i", "arrowUp"])
        #expect(FreeKeyNames.parse("  i ,  arrowUp  ") == ["i", "arrowUp"])
        #expect(FreeKeyNames.parse("i arrowUp") == ["i", "arrowUp"])
        #expect(FreeKeyNames.parse("") == [])
        #expect(FreeKeyNames.parse("   ") == [])
    }

    @Test func commaIsAKeyWhenItDoesNotFollowAName() {
        #expect(FreeKeyNames.parse(",") == [","])
        #expect(FreeKeyNames.parse("m, ,") == ["m", ","])
        #expect(FreeKeyNames.parse(",, m") == [",", "m"])
        #expect(FreeKeyNames.parse("m, ,, l") == ["m", ",", "l"])
        #expect(FreeKeyNames.parse("., ,") == [".", ","])
        #expect(FreeKeyNames.parse(",, ,") == [",", ","])
    }

    @Test func trailingSeparatorIsIgnoredWhileTyping() {
        #expect(FreeKeyNames.parse("m,") == ["m"])
        #expect(FreeKeyNames.parse("m, ") == ["m"])
        #expect(FreeKeyNames.parse("m,,") == ["m", ","])
    }

    @Test func formatRoundTrips() {
        let lists: [[String]] = [
            [], ["i"], ["i", "arrowUp"], [","], ["m", ","], [",", "m"], [".", ",", "/"], [",", ","],
            ["space"], ["s", "d", "f"],
        ]
        for names in lists {
            #expect(FreeKeyNames.parse(FreeKeyNames.format(names)) == names, "\(names)")
        }
        let d = FreeKeys()
        for binding in FreeKeyBinding.all {
            let names = d[keyPath: binding.keyPath]
            #expect(FreeKeyNames.parse(FreeKeyNames.format(names)) == names, "\(binding.id)")
        }
    }

    @Test func formatsWithCommaAndSpace() {
        #expect(FreeKeyNames.format(["i", "arrowUp"]) == "i, arrowUp")
        #expect(FreeKeyNames.format(["m", ","]) == "m, ,")
    }

    @Test func symbols() {
        #expect(FreeKeyNames.symbol(for: "arrowUp") == "↑")
        #expect(FreeKeyNames.symbol(for: "arrowdown") == "↓")
        #expect(FreeKeyNames.symbol(for: "arrowLeft") == "←")
        #expect(FreeKeyNames.symbol(for: "arrowRight") == "→")
        #expect(FreeKeyNames.symbol(for: "return") == "↩")
        #expect(FreeKeyNames.symbol(for: "tab") == "⇥")
        #expect(FreeKeyNames.symbol(for: "space") == "space")
        #expect(FreeKeyNames.symbol(for: ",") == ",")
    }

    @Test func bindingsCoverEveryFreeKeysField() {
        #expect(FreeKeyBinding.all.count == 15)
        #expect(Set(FreeKeyBinding.all.map(\.id)).count == 15)
        // Every binding writes its own field.
        var keys = FreeKeys()
        for (i, binding) in FreeKeyBinding.all.enumerated() {
            keys[keyPath: binding.keyPath] = ["k\(i)"]
        }
        for (i, binding) in FreeKeyBinding.all.enumerated() {
            #expect(keys[keyPath: binding.keyPath] == ["k\(i)"])
        }
    }
}

// MARK: - Free-mode validation

@Suite struct AppSettingsFreeValidationTests {
    private func binding(_ id: String) -> FreeKeyBinding {
        FreeKeyBinding.all.first { $0.id == id }!
    }

    private func messages(_ id: String, _ keys: FreeKeys, unreachable: [String] = [],
                          layoutName: String = "") -> [SettingsMessage] {
        FreeKeyValidation.messages(for: binding(id), keys: keys, keymap: FreeKeymap(keys),
                                   unreachable: unreachable, layoutName: layoutName)
    }

    @Test func noProblemsNoMessages() {
        let keys = FreeKeys()
        for b in FreeKeyBinding.all {
            #expect(messages(b.id, keys).isEmpty)
        }
    }

    @Test func duplicateNamesTheOtherActionsAndWhichGetsIt() {
        var keys = FreeKeys()
        keys.up = ["i", "s"]    // "s" is also a fast key; up comes first, so it gets "s"
        #expect(messages("up", keys) == [SettingsMessage(.error, "\"s\" is also bound to Faster.")])
        #expect(messages("fast", keys) == [SettingsMessage(.error, "\"s\" is also bound to Move up, which takes it.")])
        #expect(messages("down", keys).isEmpty)

        keys.slow = ["S"]       // a third listing, other spelling
        #expect(messages("up", keys) == [SettingsMessage(.error, "\"s\" is also bound to Faster and Slower.")])
        #expect(messages("slow", keys)
                == [SettingsMessage(.error, "\"S\" is also bound to Move up and Faster; Move up takes it.")])
    }

    @Test func invalidName() {
        var keys = FreeKeys()
        keys.slow = ["shift"]
        #expect(messages("slow", keys) == [SettingsMessage(.error, "\"shift\" is not a key name.")])
    }

    @Test func invalidNameInTwoBindingsIsNotADuplicate() {
        var keys = FreeKeys()
        keys.up = ["xx", "i"]
        keys.down = ["xx", "k"]
        #expect(messages("up", keys) == [SettingsMessage(.error, "\"xx\" is not a key name.")])
        #expect(messages("down", keys) == [SettingsMessage(.error, "\"xx\" is not a key name.")])
    }

    @Test func problemNamesCompareCaseInsensitivelyAndReportOnce() {
        var keys = FreeKeys()
        keys.up = ["ArrowUp", "arrowup"]
        keys.down = ["arrowUP"]
        #expect(messages("up", keys).count == 1)
    }

    @Test func emptyBindingIsOff() {
        var keys = FreeKeys()
        keys.backButton = []
        #expect(messages("backButton", keys) == [SettingsMessage(.info, "No key: this action is off.")])
        keys.backButton = ["", " "]     // empty names are skipped, like FreeKeymap does
        #expect(messages("backButton", keys) == [SettingsMessage(.info, "No key: this action is off.")])
        keys.backButton = ["", "q"]
        #expect(messages("backButton", keys).isEmpty)
    }

    @Test func nameNotOnTheLayoutIsAWarning() {
        var keys = FreeKeys()
        keys.up = ["ш", "arrowUp"]
        keys.rightButton = ["?"]
        // A layout typing the unshifted U.S. characters, one per key code.
        let typed = Array("abcdefghijklmnopqrstuvwxyz0123456789-=[];',./`\\").map(String.init)
        let abc: (UInt16) -> String? = { Int($0) < typed.count ? typed[Int($0)] : nil }
        let unreachable = FreeKeymap.unreachableNames(keys, characterForKeyCode: abc)
        #expect(unreachable == ["ш", "?"])
        #expect(messages("up", keys, unreachable: unreachable, layoutName: "ABC") == [
            SettingsMessage(.warning, "\"ш\" is not on the ABC layout: free mode matches the character a key types there without Shift, so it never fires."),
        ])
        #expect(messages("rightButton", keys, unreachable: unreachable).first?.text
                .hasPrefix("\"?\" is not on your keyboard layout:") == true)
        #expect(messages("down", keys, unreachable: unreachable).isEmpty)
    }

    @Test func unmatchedProblems() {
        let keys = FreeKeys()
        #expect(FreeKeyValidation.unmatchedProblems(keys: keys, problems: ["i", "zz", "ZZ"]) == ["zz"])
        #expect(FreeKeyValidation.unmatchedProblems(keys: keys, problems: []).isEmpty)
    }

    @Test func numbers() {
        #expect(FreeModeValidation.messages(for: FreeConfig()).isEmpty)

        var slowTop = FreeConfig()
        slowTop.speed = 100
        #expect(FreeModeValidation.messages(for: slowTop).map(\.kind) == [.warning])

        var odd = FreeConfig()
        odd.fastMultiplier = 0.5
        odd.slowMultiplier = 2
        #expect(FreeModeValidation.messages(for: odd).count == 2)

        var capped = FreeConfig()
        capped.speed = 3000      // × 2 = 6000 with one fast key
        #expect(FreeModeValidation.messages(for: capped) == [
            SettingsMessage(.info, "One fast key already reaches the 6000 pt/s cap, so holding more of them adds nothing."),
        ])
        capped.keys.fast = ["s"]
        #expect(FreeModeValidation.messages(for: capped).isEmpty)
        capped.keys.fast = ["s", "i", "xx"]     // "i" moves up, "xx" is no key: one fast key works
        #expect(FreeModeValidation.messages(for: capped).isEmpty)
    }

    @Test func resolutionAgreesWithTheKeymap() {
        // Every binding's action is what FreeKeymap gives its keys.
        var keys = FreeKeys()
        for (i, b) in FreeKeyBinding.all.enumerated() {
            keys[keyPath: b.keyPath] = [String(Array("abcdefghijklmnopqrstuvwxyz")[i])]
        }
        let keymap = FreeKeymap(keys)
        #expect(keymap.problems.isEmpty)
        for b in FreeKeyBinding.all {
            let name = keys[keyPath: b.keyPath][0]
            #expect(FreeKeyResolution.action(ofName: name, in: keymap) == b.action, "\(b.id)")
            #expect(FreeKeyResolution.action(ofName: name.uppercased(), in: keymap) == b.action, "\(b.id)")
            #expect(FreeKeyBinding.binding(for: b.action)?.id == b.id)
            #expect(FreeKeyBinding.binding(for: b.keyPath)?.id == b.id)
        }
        let defaults = FreeKeymap(FreeKeys())
        #expect(FreeKeyResolution.action(ofName: "ArrowUp", in: defaults) == .move(.up))
        #expect(FreeKeyResolution.action(ofName: "space", in: defaults) == .button(.left))
        #expect(FreeKeyResolution.action(ofName: "xx", in: defaults) == nil)
        #expect(FreeKeyResolution.action(ofName: "", in: defaults) == nil)
        #expect(FreeKeyResolution.action(ofName: "z", in: defaults) == nil)
    }

    @Test func workingNamesSkipInvalidShadowedAndUnreachable() {
        var keys = FreeKeys()
        keys.up = ["xx", "I", "i", "ш", "arrowUp"]
        keys.fast = ["s", "i", "d"]     // "i" belongs to up
        let keymap = FreeKeymap(keys)
        #expect(FreeKeyResolution.workingNames(of: binding("up"), in: keys, keymap: keymap,
                                               unreachable: ["ш"]) == ["I", "arrowUp"])
        #expect(FreeKeyResolution.workingNames(of: binding("fast"), in: keys, keymap: keymap) == ["s", "d"])
    }

    @Test func keyReferenceShowsOnlyKeysThatWork() {
        var config = FreeConfig()
        config.keys.up = ["xx", "i"]        // typo first
        config.keys.fast = ["s", "i", "d"]  // "i" is a move key
        config.keys.slow = ["ш", "a"]       // "ш" is not on the layout
        let items = FreeKeyReference.items(for: config, unreachable: ["ш"])
        #expect(items.first?.keys == ["i", "j", "k", "l"])
        #expect(items[1].keys == ["⇧", "i", "j", "k", "l"])
        #expect(!items.contains { $0.keys.contains("xx") || $0.keys.contains("ш") })
        #expect(items.first { $0.text.hasPrefix("Faster") }?.keys == ["s", "d"])
        #expect(items.first { $0.text.hasPrefix("Slower") }?.keys == ["a"])

        // A binding none of whose keys works is left out.
        config.keys.slow = ["ш"]
        #expect(!FreeKeyReference.items(for: config, unreachable: ["ш"]).contains { $0.text.hasPrefix("Slower") })
    }

    @Test func keyReferenceFollowsConfig() {
        let items = FreeKeyReference.items(for: FreeConfig())
        #expect(items.first?.keys == ["i", "j", "k", "l"])
        #expect(items.contains { $0.keys == ["space"] })
        #expect(items.contains { $0.keys == ["r", "e", "q", "w"] })
        #expect(items.contains { $0.keys == ["m", ",", ".", "/"] })
        #expect(items.last?.keys == ["esc"])

        var config = FreeConfig()
        config.keys.up = ["arrowUp"]
        config.keys.leftButton = []
        config.keys.fast = []
        config.keys.backButton = []
        config.keys.rightButton = []
        let custom = FreeKeyReference.items(for: config)
        #expect(custom.first?.keys == ["↑", "j", "k", "l"])
        #expect(!custom.contains { $0.keys == ["space"] })
        #expect(!custom.contains { $0.text.hasPrefix("Faster") })
        // Labels follow the buttons that have a key.
        #expect(custom.contains { $0.keys == ["e", "w"] && $0.text == "Middle / forward button, held like the left one." })

        var single = FreeConfig()
        single.keys.up = []
        single.keys.down = []
        single.keys.left = []
        let one = FreeKeyReference.items(for: single)
        #expect(one.first?.text == "Move right while held.")
    }

    @Test func easingText() {
        #expect(FreeModeSettingsView.easingText(0.3) == "0.30")
        #expect(FreeModeSettingsView.easingText(1) == "Instant")
    }
}

// MARK: - Grid layouts

@Suite struct AppSettingsGridLayoutTests {
    private var custom: GridSpec {
        var spec = GridSpec()
        spec.level1 = GridLevelSpec(columns: 3, rows: 3, keys: "qweasdzxc")
        return spec
    }

    @Test func customLayoutStartsFromTheCurrentLayout() {
        var grid = GridConfig()
        grid.spec = custom
        grid.setCustomLayout(true, forDisplay: "DELL U2720Q", isPortrait: false)
        #expect(grid.displaySpecs == [GridDisplaySpec(displayName: "DELL U2720Q", spec: custom)])
        // Already has one: nothing changes.
        grid.setCustomLayout(true, forDisplay: "dell u2720q", isPortrait: false)
        #expect(grid.displaySpecs.count == 1)
        #expect(grid.hasCustomLayout(forDisplay: "Dell U2720Q"))
    }

    @Test func portraitDisplayStartsFromThePortraitLayout() {
        var grid = GridConfig()
        grid.portraitSpec = custom
        grid.setCustomLayout(true, forDisplay: "Side", isPortrait: true)
        #expect(grid.displaySpecs.first?.spec == custom)
    }

    @Test func removingDropsEverySpelling() {
        var grid = GridConfig()
        grid.displaySpecs = [
            GridDisplaySpec(displayName: "A", spec: custom),
            GridDisplaySpec(displayName: "B", spec: custom),
            GridDisplaySpec(displayName: "a", spec: GridSpec()),
        ]
        grid.setCustomLayout(false, forDisplay: "A", isPortrait: false)
        #expect(grid.displaySpecs.map(\.displayName) == ["B"])
    }

    @Test func portraitToggle() {
        var grid = GridConfig()
        grid.spec = custom
        grid.setPortraitLayout(true)
        #expect(grid.portraitSpec == custom)
        grid.portraitSpec?.level1.columns = 2
        grid.setPortraitLayout(true)          // keeps the edited one
        #expect(grid.portraitSpec?.level1.columns == 2)
        grid.setPortraitLayout(false)
        #expect(grid.portraitSpec == nil)

        var invalidMain = GridConfig()
        invalidMain.spec.level1.keys = "q"
        invalidMain.setPortraitLayout(true)
        #expect(invalidMain.portraitSpec == GridSpec())
    }

    @Test func layoutSourceMirrorsSpecForDisplay() {
        var invalid = GridSpec()
        invalid.level2.keys = "yy"
        var grid = GridConfig()
        #expect(grid.layoutSource(forDisplayName: "X", isPortrait: false) == .standard)
        #expect(grid.layoutSource(forDisplayName: "X", isPortrait: true) == .standard)
        grid.portraitSpec = custom
        #expect(grid.layoutSource(forDisplayName: "X", isPortrait: true) == .portrait)
        #expect(grid.layoutSource(forDisplayName: nil, isPortrait: true) == .portrait)
        grid.displaySpecs = [GridDisplaySpec(displayName: "X", spec: custom)]
        #expect(grid.layoutSource(forDisplayName: "x", isPortrait: true) == .display)
        grid.displaySpecs = [GridDisplaySpec(displayName: "X", spec: invalid)]
        #expect(grid.layoutSource(forDisplayName: "X", isPortrait: true) == .portrait)
        grid.portraitSpec = invalid
        #expect(grid.layoutSource(forDisplayName: "X", isPortrait: true) == .standard)
        grid.spec = invalid
        #expect(grid.layoutSource(forDisplayName: "X", isPortrait: false) == .builtInDefault)

        // Same answer as the spec grid mode picks.
        grid = GridConfig()
        grid.portraitSpec = custom
        for portrait in [false, true] {
            let source = grid.layoutSource(forDisplayName: "Y", isPortrait: portrait)
            let used = grid.spec(forDisplayName: "Y", isPortrait: portrait)
            #expect((source == .portrait) == (used == custom))
        }
    }

    @Test func editingTargets() {
        var grid = GridConfig()
        #expect(grid.layout(for: .standard) == GridSpec())
        #expect(grid.layout(for: .portrait) == nil)
        #expect(grid.layout(for: .display("X")) == nil)
        #expect(grid.resolvedTarget(.portrait) == .standard)
        #expect(grid.resolvedTarget(.display("X")) == .standard)

        // Setting a missing layout does nothing.
        grid.setLayout(custom, for: .portrait)
        grid.setLayout(custom, for: .display("X"))
        #expect(grid.portraitSpec == nil && grid.displaySpecs.isEmpty)

        grid.setPortraitLayout(true)
        grid.setCustomLayout(true, forDisplay: "X", isPortrait: false)
        grid.setLayout(custom, for: .display("x"))
        #expect(grid.displaySpecs.first?.spec == custom)
        grid.setLayout(custom, for: .portrait)
        #expect(grid.portraitSpec == custom)
        grid.setLayout(custom, for: .standard)
        #expect(grid.spec == custom)
        #expect(grid.resolvedTarget(.display("X")) == .display("X"))
    }

    @Test func editableLayoutsAndDisconnectedDisplays() {
        var grid = GridConfig()
        #expect(grid.editableLayouts == [.standard])
        grid.portraitSpec = GridSpec()
        grid.displaySpecs = [
            GridDisplaySpec(displayName: "Built-in Retina Display", spec: GridSpec()),
            GridDisplaySpec(displayName: "Old TV", spec: GridSpec()),
            GridDisplaySpec(displayName: "old tv", spec: GridSpec()),
        ]
        #expect(grid.editableLayouts == [.standard, .portrait, .display("Built-in Retina Display"), .display("Old TV")])
        #expect(grid.disconnectedDisplayNames(connected: ["built-in retina display"]) == ["Old TV"])
        #expect(grid.disconnectedDisplayNames(connected: ["Built-in Retina Display", "Old TV"]).isEmpty)
    }

    @Test func displayInfo() {
        let landscape = GridDisplayInfo(name: "A", size: CGSize(width: 1728, height: 1117))
        let portrait = GridDisplayInfo(name: "B", size: CGSize(width: 1080, height: 1920))
        let square = GridDisplayInfo(name: "C", size: CGSize(width: 1000, height: 1000))
        #expect(!landscape.isPortrait && portrait.isPortrait && !square.isPortrait)
        #expect(landscape.sizeText == "1728 × 1117 pt")
    }

    @Test func quickSelectPreset() {
        var grid = GridConfig()
        #expect(!GridPresets.isQuickSelect(grid))
        grid.applyQuickSelectPreset()
        #expect(GridPresets.isQuickSelect(grid))
        grid.startAction = .leftClick
        #expect(!GridPresets.isQuickSelect(grid))
    }

    @Test func keyReferenceFollowsActionLevel() {
        let spec = GridSpec()
        func items(_ level: GridActionLevel, nudges: Int = 4) -> [KeyReferenceItem] {
            GridKeyReference.items(level: level, spec: spec, nudgeStep: 6, nudgesPerCell: nudges)
        }
        #expect(items(.level1).first?.keys == ["q w e …"])
        #expect(items(.level2).first?.keys.count == 2)
        #expect(items(.subgrid).first?.keys.count == 3)
        let arrows = items(.subgrid).first { $0.keys == ["←", "→", "↑", "↓"] }
        #expect(arrows?.text.contains("by 6 pt") == true)
        #expect(arrows?.text.contains("1/4 of a cell") == true)
        let whole = items(.subgrid, nudges: 0).first { $0.keys == ["←", "→", "↑", "↓"] }
        #expect(whole?.text.contains("a whole cell") == true)
        #expect(items(.subgrid).contains { $0.keys == ["[", "]"] })
    }

    @Test func keyReferenceDropsBracketsThatAreGridKeys() {
        var spec = GridSpec()
        spec.level2 = GridLevelSpec(columns: 2, rows: 1, keys: "a[")
        func displaySwitch(_ level: GridActionLevel) -> [KeyReferenceItem] {
            GridKeyReference.items(level: level, spec: spec, nudgeStep: 6, nudgesPerCell: 4)
                .filter { $0.text.hasPrefix("Move the grid to") }
        }
        // Level 2 is not used with "1 key": both brackets still switch displays.
        #expect(displaySwitch(.level1).map(\.keys) == [["[", "]"]])
        #expect(displaySwitch(.level2).map(\.keys) == [["]"]])
        #expect(displaySwitch(.level2).first?.text == "Move the grid to the next display.")
        spec.subgrid = GridLevelSpec(columns: 1, rows: 1, keys: "]")
        #expect(displaySwitch(.level2).map(\.keys) == [["]"]])
        #expect(displaySwitch(.subgrid).isEmpty)
    }

    @Test func activeKeysMatchGridMode() {
        var spec = GridSpec()
        spec.level2 = GridLevelSpec(columns: 2, rows: 1, keys: "a[x")
        spec.subgrid = GridLevelSpec(columns: 1, rows: 1, keys: "]")
        for level in GridActionLevel.allCases {
            #expect(GridKeyReference.activeKeys(level: level, spec: spec)
                    == GridMath.activeKeys(spec: spec, actionLevel: level), "\(level)")
        }
    }

    @Test func levelValidationUsesTheLayoutsCharacters() {
        // AZERTY types ":" and "!" without Shift.
        let level = GridLevelSpec(columns: 3, rows: 1, keys: ":!m")
        let us = GridLevelValidation.messages(for: level)
        #expect(us.contains { $0.kind == .warning && $0.text.hasPrefix("\":\" \"!\"") })
        let azerty = GridLevelValidation.messages(for: level, typable: Set("azertyuiopqsdfghjklmwxcvbn,;:!"))
        #expect(azerty.isEmpty)
    }

    @Test func levelValidationErrors() {
        #expect(GridLevelValidation.messages(for: GridSpec().level1).isEmpty)
        let short = GridLevelValidation.messages(for: GridLevelSpec(columns: 2, rows: 2, keys: "abc"))
        #expect(short.first == SettingsMessage(.error, "2 × 2 needs 4 keys, there are 3."))
        let repeated = GridLevelValidation.messages(for: GridLevelSpec(columns: 2, rows: 1, keys: "aa"))
        #expect(repeated.first == SettingsMessage(.error, "Each key may be used once. Repeated: \"a\"."))
        let extra = GridLevelValidation.messages(for: GridLevelSpec(columns: 2, rows: 1, keys: "abc"))
        #expect(extra == [SettingsMessage(.info, "Only the first 2 keys are used.")])
    }

    @Test func bracketGridKeysLoseTheDisplaySwitch() {
        // Grid mode accepts [ and ] as grid keys (GridMode switches displays only when they are not one).
        let both = GridLevelValidation.messages(for: GridLevelSpec(columns: 3, rows: 1, keys: "a[]"))
        #expect(both == [SettingsMessage(.warning, "[ and ] are grid keys in this layout, so they no longer move the grid to another display.")])
        let open = GridLevelValidation.messages(for: GridLevelSpec(columns: 2, rows: 1, keys: "a["))
        #expect(open == [SettingsMessage(.warning, "[ is a grid key in this layout, so it no longer moves the grid to the previous display.")])
        let close = GridLevelValidation.messages(for: GridLevelSpec(columns: 2, rows: 1, keys: "]a"))
        #expect(close.first?.text.hasPrefix("] is a grid key") == true)
        #expect(!both.contains { $0.text.contains("cannot be grid keys") })
        // A level the action level does not use keeps the display switch.
        #expect(GridLevelValidation.messages(for: GridLevelSpec(columns: 3, rows: 1, keys: "a[]"), inUse: false).isEmpty)
        // Extra keys beyond the cells are not grid keys.
        #expect(GridLevelValidation.messages(for: GridLevelSpec(columns: 1, rows: 1, keys: "a[]"))
                == [SettingsMessage(.info, "Only the first 1 keys are used.")])
    }
}

// MARK: - Alphabets, numbers, hotkeys, About

@Suite struct AppSettingsMiscTests {
    @Test func alphabetMessages() {
        let tooShort = AlphabetValidation.messages(raw: "aa", fallback: "xyz", mode: "hint mode")
        #expect(tooShort == [SettingsMessage(.error, "Use at least 2 different characters. Until then the default alphabet \"xyz\" is used.")])

        let fine = AlphabetValidation.messages(raw: "asdf", fallback: "xyz", mode: "hint mode")
        #expect(fine == [SettingsMessage(.info, "Labels use: a s d f  (4 characters)")])

        let messy = AlphabetValidation.messages(raw: "As d!a", fallback: "xyz", mode: "the window switcher")
        #expect(messy.count == 3)
        #expect(messy[0].text.hasPrefix("Labels use: a s d !"))
        #expect(messy[1].kind == .info)
        #expect(messy[2] == SettingsMessage(.warning, "\"!\" cannot be typed in the window switcher: keys are matched by the character a key types without Shift on your keyboard layout."))

        // A layout that types "!" unshifted (AZERTY) has no warning.
        let azerty = AlphabetValidation.messages(raw: "asd!", fallback: "xyz", mode: "hint mode",
                                                 typable: Set("asd!"))
        #expect(azerty.count == 1)
    }

    @Test func untypable() {
        #expect(KeyValidation.untypable(in: "aB?é?") == ["?", "é"])
        #expect(KeyValidation.untypable(in: "é", typable: Set("é")).isEmpty)
        #expect(KeyValidation.list(["a", ";"]) == "\"a\" \";\"")
    }

    @Test func sliderHelpers() {
        #expect(SliderRow.snap(0.31, step: 0.1, in: 0...1) == 0.3)
        #expect(SliderRow.snap(7, step: 5, in: 5...150) == 5)
        #expect(SliderRow.snap(200, step: 5, in: 5...150) == 150)
        #expect(SliderRow.outOfRangeNote(40, range: 5...150, format: Format.integer) == nil)
        #expect(SliderRow.outOfRangeNote(5, range: 5...150, format: Format.integer) == nil)
        #expect(SliderRow.outOfRangeNote(0, range: 5...150, format: Format.integer)
                == "The config file sets 0, outside 5…150. Moving the slider replaces it.")
        #expect(SliderRow.outOfRangeNote(.nan, range: 5...150, format: Format.integer) != nil)
    }

    @Test func formats() {
        #expect(Format.secondsOrNever(0) == "Never")
        #expect(Format.secondsOrNever(15) == "15 s")
        #expect(Format.cellFraction(4) == "1/4 cell")
        #expect(Format.cellFraction(0) == "0")
        #expect(Format.fineMultiplier(0.25) == "×0.25")
    }

    @Test func searchNumbers() {
        #expect(SearchValidation.messages(for: SearchConfig(), alphabet: String(repeating: "a", count: 0)).isEmpty)
        var search = SearchConfig()
        #expect(SearchValidation.messages(for: search, alphabet: "sadfjklewcmpgh").map(\.kind) == [.info])
        search.maxResults = 10
        #expect(SearchValidation.messages(for: search, alphabet: "sadfjklewcmpgh").isEmpty)
        search.maxResults = 0
        // SearchSession labels max(1, maxResults) matches: the best match still gets a label.
        #expect(SearchValidation.labeledResults(search) == 1)
        #expect(SearchValidation.messages(for: search, alphabet: "sadfjklewcmpgh")
                == [SettingsMessage(.warning, "0 labeled results is below 1, so search mode labels only the best match.")])
        search.maxResults = -3
        #expect(SearchValidation.labeledResults(search) == 1)
        #expect(SearchValidation.messages(for: search, alphabet: "s").first?.text.hasPrefix("-3 labeled results") == true)
        search.maxResults = 40
        #expect(SearchValidation.labeledResults(search) == 40)
    }

    @Test func hyperComboNeedsTheHyperkey() {
        var hotkeys = HotkeysConfig()
        hotkeys.free = KeyCombo(keyCode: KeyCode.j, modifiers: .hyper)
        let off = HotkeyWarnings.messages(for: .free, in: hotkeys, hyperkey: .off)
        #expect(off.contains { $0.kind == .info && $0.text.hasPrefix("Hyper needs") })
        let on = HotkeyWarnings.messages(for: .free, in: hotkeys, hyperkey: .active)
        #expect(on.isEmpty)
        #expect(HotkeyWarnings.messages(for: .scroll, in: hotkeys, hyperkey: .off).isEmpty)
    }

    @Test func hyperNoteFollowsWhetherTheHyperkeyIsActive() {
        var hotkeys = HotkeysConfig()
        hotkeys.free = KeyCombo(keyCode: KeyCode.j, modifiers: .hyper)
        // The option is on but the remap failed or was refused: Hyper still needs all four keys.
        #expect(HotkeyWarnings.Hyperkey(optionOn: true, isActive: false) == .inactive)
        #expect(HotkeyWarnings.Hyperkey(optionOn: true, isActive: true) == .active)
        #expect(HotkeyWarnings.Hyperkey(optionOn: false, isActive: false) == .off)
        let inactive = HotkeyWarnings.messages(for: .free, in: hotkeys,
                                               hyperkey: HotkeyWarnings.Hyperkey(optionOn: true, isActive: false))
        #expect(inactive == [SettingsMessage(.warning, "Caps Lock as Hyperkey is on but not active (see General), so for now Hyper needs ⌃⌥⇧⌘ held together.")])
        #expect(HotkeyWarnings.messages(for: .scroll, in: hotkeys, hyperkey: .inactive).isEmpty)
    }

    @Test func hyperkeyStatus() {
        let active = HyperkeyStatusDisplay(optionOn: true, isActive: true, lastError: nil, tapRunning: true)
        #expect(active.showsStatus && active.isActive && active.error == nil && !active.showsRetry)

        let refusal = "Caps Lock is already remapped in System Settings → Keyboard → Modifier Keys.\nSet it back to Caps Lock.\n"
        let refused = HyperkeyStatusDisplay(optionOn: true, isActive: false, lastError: refusal, tapRunning: true)
        #expect(refused.showsStatus && !refused.isActive && refused.showsRetry)
        // Shown in full, every line; only the trailing newline goes.
        #expect(refused.error == "Caps Lock is already remapped in System Settings → Keyboard → Modifier Keys.\nSet it back to Caps Lock.")

        // Waiting for the keyboard tap: Retry here cannot help (the Permissions section has its own).
        let waitingText = "Caps Lock is left unchanged until skey can read keys (Accessibility access)."
        let waiting = HyperkeyStatusDisplay(optionOn: true, isActive: false, lastError: waitingText, tapRunning: false)
        #expect(waiting.error == waitingText && !waiting.showsRetry)

        // A failed self-heal while still active: the error and Retry show.
        let repairFailed = HyperkeyStatusDisplay(optionOn: true, isActive: true, lastError: "Could not remap Caps Lock: x",
                                                 tapRunning: true)
        #expect(repairFailed.isActive && repairFailed.showsRetry && repairFailed.error != nil)

        // Not active, no error yet (being set up): Retry is offered.
        let pending = HyperkeyStatusDisplay(optionOn: true, isActive: false, lastError: nil, tapRunning: true)
        #expect(pending.showsRetry && pending.caption != active.caption)

        let off = HyperkeyStatusDisplay(optionOn: false, isActive: false, lastError: "", tapRunning: true)
        #expect(!off.showsStatus && !off.showsRetry && off.error == nil)
    }

    @Test func defaultHotkeysHaveNoWarnings() {
        let hotkeys = HotkeysConfig()
        for action in HotkeyAction.allCases {
            #expect(HotkeyWarnings.messages(for: action, in: hotkeys).isEmpty, "\(action)")
        }
        var same = HotkeysConfig()
        same.windows = same.scroll
        #expect(HotkeyWarnings.messages(for: .windows, in: same).first?.text.hasPrefix("Same shortcut as Scroll") == true)
    }

    @Test func skeyctlInstallCommand() {
        #expect(SkeyctlInstall.shellQuoted("/Applications/skey.app/Contents/MacOS/skeyctl")
                == "'/Applications/skey.app/Contents/MacOS/skeyctl'")
        #expect(SkeyctlInstall.shellQuoted("/a/it's") == "'/a/it'\\''s'")
        #expect(SkeyctlInstall.command(for: "/Users/me/My Apps/skey.app/Contents/MacOS/skeyctl")
                == "ln -sf '/Users/me/My Apps/skey.app/Contents/MacOS/skeyctl' /usr/local/bin/skeyctl")
    }

    @Test func skeyctlIsFoundInsideTheBundle() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AppSettingsTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("skey.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleExecutable": "skey", "CFBundleIdentifier": "dev.skey.tests",
                                    "CFBundlePackageType": "APPL"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
        for name in ["skey", "skeyctl"] {
            let url = macOS.appendingPathComponent(name)
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let bundle = try #require(Bundle(url: app))
        let found = try #require(SkeyctlInstall.toolURL(bundle: bundle))
        #expect(found.resolvingSymlinksInPath().path == macOS.appendingPathComponent("skeyctl").resolvingSymlinksInPath().path)

        try fm.removeItem(at: macOS.appendingPathComponent("skeyctl"))
        #expect(SkeyctlInstall.toolURL(bundle: bundle) == nil)
    }

    @Test func settingsTabsInOrder() {
        #expect(SettingsTab.allCases == [.general, .hotkeys, .hints, .search, .scroll, .grid, .free, .windows,
                                         .appearance, .ignoredApps, .about])
    }

    @Test func pickerTitlesAreDistinct() {
        #expect(Set(CursorAfterClick.allCases.map(\.title)).count == CursorAfterClick.allCases.count)
        #expect(Set(HintDisplays.allCases.map(\.title)).count == HintDisplays.allCases.count)
        #expect(Set(GridActionLevel.allCases.map(\.title)).count == GridActionLevel.allCases.count)
        #expect(Set(GridStartAction.allCases.map(\.title)).count == GridStartAction.allCases.count)
        #expect(Set(FreeIndicator.allCases.map(\.title)).count == FreeIndicator.allCases.count)
        #expect(Set(CapsLockAloneAction.allCases.map(\.title)).count == CapsLockAloneAction.allCases.count)
    }
}

// MARK: - Keyboard layout status

@MainActor
@Suite struct AppSettingsLayoutStatusTests {
    /// A fake layout reading and a counting `makeDefaults`.
    final class Fake {
        var reading = KeyboardLayoutStatus.Reading(name: "ABC", isFallback: false, typable: Set("abc"))
        var defaultsCalls = 0
        var alphabet = "sadf"

        func makeDefaults() -> SkeyConfig {
            defaultsCalls += 1
            var config = SkeyConfig()
            config.hints.alphabet = alphabet
            return config
        }
    }

    private func status(_ fake: Fake) -> KeyboardLayoutStatus {
        KeyboardLayoutStatus(makeDefaults: { fake.makeDefaults() }, read: { fake.reading },
                             observesInputSources: false)
    }

    @Test func defaultsAreComputedOncePerLayout() {
        let fake = Fake()
        let layout = status(fake)
        #expect(fake.defaultsCalls == 1)
        #expect(layout.layoutName == "ABC" && !layout.isFallback && layout.typable == Set("abc"))
        #expect(layout.defaults.hints.alphabet == "sadf")

        // Redraws read `defaults`; a refresh with the same layout does not translate again.
        _ = layout.defaults
        layout.refresh()
        layout.refresh()
        #expect(fake.defaultsCalls == 1)

        fake.reading.name = "French"
        fake.reading.typable = Set("azerty")
        fake.alphabet = "qsdf"
        layout.refresh()
        #expect(fake.defaultsCalls == 2)
        #expect(layout.layoutName == "French" && layout.typable == Set("azerty"))
        #expect(layout.defaults.hints.alphabet == "qsdf")
    }

    @Test func anyChangeOfTheReadingCounts() {
        let fake = Fake()
        let layout = status(fake)
        fake.reading.isFallback = true
        layout.refresh()
        #expect(layout.isFallback && fake.defaultsCalls == 2)
        fake.reading.typable = Set("xyz")       // same name, other keys
        layout.refresh()
        #expect(layout.typable == Set("xyz") && fake.defaultsCalls == 3)
    }
}
