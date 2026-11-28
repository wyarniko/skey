import Foundation
import Testing
@testable import SkeyCore

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

@Suite("Config")
struct ConfigTests {
    @Test func defaultRoundTrip() throws {
        let data = try JSONEncoder().encode(SkeyConfig.default)
        #expect(try JSONDecoder().decode(SkeyConfig.self, from: data) == SkeyConfig.default)
        #expect(SkeyConfig.default == SkeyConfig())
    }

    @Test func modifiedRoundTrip() throws {
        var c = SkeyConfig()
        c.general.ignoredApps = ["com.apple.Terminal"]
        c.general.tapThreshold = 0.2
        c.hotkeys.grid = KeyCombo(keyCode: KeyCode.rightOption, modifiers: [.control], trigger: .doubleTap)
        c.hints.alphabet = "asdfghjkl"
        c.hints.theme = .classic
        c.hints.position = .center
        c.scroll.invert = true
        c.grid.monitor = .main
        c.grid.spec.subgrid = GridLevelSpec(columns: 2, rows: 2, keys: "jkl;")
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(SkeyConfig.self, from: data) == c)
    }

    @Test func emptyObjectGivesDefaults() throws {
        #expect(try decode(SkeyConfig.self, "{}") == SkeyConfig())
        #expect(try decode(SkeyConfig.self, #"{"general": {}, "hotkeys": {}, "hints": {}, "scroll": {}, "grid": {"spec": {}}}"#) == SkeyConfig())
    }

    @Test func webAccessibilityIsOnByDefault() throws {
        // Without the Gecko attribute Firefox / Zen expose only their menu bar, so hints miss every page element.
        #expect(SkeyConfig().hints.enableChromiumAccessibility)
        #expect(SkeyConfig().hints.enableGeckoAccessibility)
        #expect(try decode(SkeyConfig.self, #"{"hints": {"maxElements": 900}}"#).hints.enableGeckoAccessibility)
        #expect(try !decode(SkeyConfig.self, #"{"hints": {"enableGeckoAccessibility": false}}"#)
            .hints.enableGeckoAccessibility)
    }

    @Test func unknownKeysAreIgnored() throws {
        let c = try decode(SkeyConfig.self, #"""
        {"futureSetting": 1, "general": {"bar": true, "playSounds": true}, "grid": {"spec": {"level4": {}}}}
        """#)
        var expected = SkeyConfig()
        expected.general.playSounds = true
        #expect(c == expected)
    }

    @Test func wrongTypedFieldFallsBackWithoutFailingTheRest() throws {
        let c = try decode(SkeyConfig.self, #"""
        {
          "version": "one",
          "general": "nope",
          "hints": {"alphabet": "abc", "fontSize": "big", "theme": "neon", "maxElements": 200},
          "scroll": {"speed": "fast", "invert": true},
          "grid": {"spec": {"level1": {"columns": "five"}, "subgrid": {"columns": 2, "rows": 1, "keys": "ab"}},
                   "opacity": 0.5}
        }
        """#)
        #expect(c.version == 1)
        #expect(c.general == GeneralConfig())
        #expect(c.hints.alphabet == "abc")
        #expect(c.hints.fontSize == 12)
        #expect(c.hints.theme == .dark)
        #expect(c.hints.maxElements == 200)
        #expect(c.scroll.speed == 1200)
        #expect(c.scroll.invert == true)
        #expect(c.grid.spec.level1 == GridSpec().level1)
        #expect(c.grid.spec.subgrid == GridLevelSpec(columns: 2, rows: 1, keys: "ab"))
        #expect(c.grid.opacity == 0.5)
    }

    @Test func topLevelNonObjectFails() {
        #expect(throws: (any Error).self) { try decode(SkeyConfig.self, "[]") }
        #expect(throws: (any Error).self) { try decode(SkeyConfig.self, "{ not json") }
    }

    @Test func unboundHotkeySurvivesRoundTrip() throws {
        var c = SkeyConfig()
        c.hotkeys.hints = nil
        let json = try encodeJSON(c.hotkeys)
        #expect(json.contains(#""hints":null"#))
        let decoded = try JSONDecoder().decode(SkeyConfig.self, from: try JSONEncoder().encode(c))
        #expect(decoded.hotkeys.hints == nil)
        #expect(decoded.hotkeys.scroll == HotkeysConfig().scroll)
        #expect(decoded.hotkeys.bindings.map(\.action) == [.scroll, .grid, .free, .search, .windows])
    }

    @Test func missingHotkeyKeyGivesDefault() throws {
        let h = try decode(HotkeysConfig.self, #"{"scroll": null}"#)
        #expect(h.hints == HotkeysConfig().hints)
        #expect(h.scroll == nil)
        #expect(h.grid == HotkeysConfig().grid)
    }

    @Test func invalidHotkeyGivesDefault() throws {
        let h = try decode(HotkeysConfig.self, #"""
        {"hints": {"keyCode": "x"}, "scroll": {"keyCode": 38, "modifiers": ["cmd", "super"]},
         "grid": {"keyCode": 61, "trigger": "hold"}}
        """#)
        #expect(h == HotkeysConfig())
    }

    @Test func keyComboDecodingIsTolerantOfMissingFields() throws {
        let combo = try decode(KeyCombo.self, #"{"keyCode": 38, "modifiers": ["option", "shift"]}"#)
        #expect(combo == KeyCombo(keyCode: KeyCode.j, modifiers: [.option, .shift], trigger: .press))
        let tap = try decode(KeyCombo.self, #"{"keyCode": 54, "trigger": "tap"}"#)
        #expect(tap == KeyCombo(keyCode: KeyCode.rightCommand, trigger: .tap))
        #expect(throws: (any Error).self) { try decode(KeyCombo.self, #"{"modifiers": []}"#) }
        // Full round trip keeps every field.
        let full = KeyCombo(keyCode: KeyCode.rightOption, modifiers: [.control, .shift], trigger: .doubleTap)
        #expect(try JSONDecoder().decode(KeyCombo.self, from: try JSONEncoder().encode(full)) == full)
        #expect(try encodeJSON(full) == #"{"keyCode":61,"modifiers":["control","shift"],"trigger":"doubleTap"}"#)
    }

    @Test func modifiersAreAnArrayOfNames() throws {
        #expect(try encodeJSON(Modifiers([.command, .shift])) == #"["shift","command"]"#)
        #expect(try encodeJSON(Modifiers([])) == "[]")
        #expect(try encodeJSON(Modifiers([.function, .control, .option, .shift, .command]))
                == #"["control","option","shift","command","function"]"#)
        #expect(try decode(Modifiers.self, #"["Command", "option"]"#) == [.command, .option])
        #expect(try decode(Modifiers.self, #"["cmd", "alt", "ctrl", "fn", "⇧"]"#) == [.command, .option, .control, .function, .shift])
        #expect(try decode(Modifiers.self, "[]") == [])
        #expect(throws: (any Error).self) { try decode(Modifiers.self, #"["super"]"#) }
        #expect(throws: (any Error).self) { try decode(Modifiers.self, #""command""#) }
    }

    @Test func gridSpecValidity() {
        #expect(GridSpec().isValid)
        #expect(SkeyConfig.default.grid.spec.isValid)
        #expect(GridLevelSpec(columns: 2, rows: 1, keys: "ABc").keyList == ["a", "b"])
        #expect(GridLevelSpec(columns: 2, rows: 1, keys: "ABc").isValid)
        #expect(!GridLevelSpec(columns: 2, rows: 2, keys: "abc").isValid) // too few keys
        #expect(!GridLevelSpec(columns: 2, rows: 2, keys: "abca").isValid) // duplicate
        #expect(!GridLevelSpec(columns: 2, rows: 2, keys: "abcA").isValid) // duplicate after lowercasing
        #expect(GridLevelSpec(columns: 2, rows: 2, keys: "abcdd").isValid) // extra keys beyond cellCount ignored
        #expect(!GridLevelSpec(columns: 0, rows: 3, keys: "abc").isValid)
        #expect(!GridLevelSpec(columns: -2, rows: -3, keys: "abcdef").isValid)
        #expect(GridLevelSpec(columns: -2, rows: -3, keys: "abcdef").keyList == [])
        #expect(!GridLevelSpec(columns: Int.max, rows: 2, keys: "ab").isValid) // overflow does not trap
        var spec = GridSpec()
        spec.level2.keys = "yuiop"
        #expect(!spec.isValid)
    }

    @Test func normalizedAlphabet() {
        var h = HintsConfig()
        #expect(h.normalizedAlphabet == "sadfjklewcmpgh")
        h.alphabet = "AsDf a"
        #expect(h.normalizedAlphabet == "asdf")
        h.alphabet = "aaaa"
        #expect(h.normalizedAlphabet == HintsConfig().alphabet)
        h.alphabet = ""
        #expect(h.normalizedAlphabet == HintsConfig().alphabet)
        h.alphabet = "jk"
        #expect(h.normalizedAlphabet == "jk")
    }

    @Test func keyComboDisplayString() {
        #expect(KeyCombo(keyCode: KeyCode.j, modifiers: [.option, .shift]).displayString == "⌥⇧J")
        #expect(KeyCombo(keyCode: KeyCode.space, modifiers: [.command, .shift]).displayString == "⇧⌘Space")
        #expect(KeyCombo(keyCode: KeyCode.rightCommand, trigger: .tap).displayString == "Right ⌘ tap")
        #expect(KeyCombo(keyCode: KeyCode.leftOption, trigger: .doubleTap).displayString == "Left ⌥ double tap")
        #expect(KeyCombo(keyCode: KeyCode.rightOption, modifiers: [.control], trigger: .doubleTap).displayString
                == "⌃ Right ⌥ double tap")
        #expect(KeyCombo(keyCode: KeyCode.arrowUp, modifiers: [.function, .control]).displayString == "fn ⌃↑")
        #expect(KeyCombo(keyCode: 0x7A).displayString == "F1")
        #expect(KeyCombo(keyCode: 0x5F).displayString == "Key 0x5F")
        #expect(KeyCombo(keyCode: KeyCode.k, modifiers: [.command, .option, .control, .shift]).displayString == "Hyper K")
        #expect((try? decode(Modifiers.self, #"["hyper"]"#)) == .hyper)
        #expect(KeyCombo(keyCode: KeyCode.k, modifiers: [.command, .option, .shift]).displayString == "⌥⇧⌘K")
    }
}

@Suite("ConfigStore") @MainActor
struct ConfigStoreTests {
    /// A fresh `<tmp>/skey-tests-<uuid>/nested/config.json` (the directory does not exist yet).
    private func tempFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("skey-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    private func cleanUp(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func readConfig(_ url: URL) throws -> SkeyConfig {
        try JSONDecoder().decode(SkeyConfig.self, from: Data(contentsOf: url))
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    /// Polls `condition` (letting main-queue work such as the file watch run) until it holds or `timeout` passes.
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    /// Long enough for the file watch to have reloaded if it was going to (`reloadDelay` is 0.25 s).
    private func settle() async throws {
        try await Task.sleep(nanoseconds: 800_000_000)
    }

    @Test func missingFileWritesDefaults() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.load()
        #expect(store.config == SkeyConfig())
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try readConfig(url) == SkeyConfig())
        #expect(!store.hasPendingSave)
        // Pretty-printed, sorted keys, unescaped slashes, trailing newline.
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix("{\n"))
        #expect(text.hasSuffix("}\n"))
        #expect(text.contains("yuiophjkl;nm,./"))
        #expect(text.range(of: "\"general\"")!.lowerBound < text.range(of: "\"grid\"")!.lowerBound)
        #expect(text.contains("\"hints\" : {"))
    }

    @Test func invalidJSONIsMovedAsideAndDefaultsUsed() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
        let store = ConfigStore(fileURL: url)
        let bak = url.deletingLastPathComponent().appendingPathComponent("config.json.invalid.bak")
        #expect(store.invalidBackupURL == bak)
        try Data("older backup".utf8).write(to: bak) // an existing backup gets replaced

        store.config.scroll.speed = 1 // in-memory state is replaced by load
        store.load()
        #expect(store.config == SkeyConfig())
        #expect(try String(contentsOf: bak, encoding: .utf8) == "{ not json")
        #expect(try readConfig(url) == SkeyConfig())
        let error = try #require(store.lastLoadError)
        #expect(error.contains("line 1, column"))
        #expect(error.contains("config.json.invalid.bak"))
        #expect(error.contains("defaults"))

        // The next successful load clears the error.
        store.load()
        #expect(store.lastLoadError == nil)
    }

    @Test func nonObjectJSONIsInvalidToo() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[1, 2]".utf8).write(to: url)
        let store = ConfigStore(fileURL: url)
        store.load()
        #expect(store.config == SkeyConfig())
        #expect(FileManager.default.fileExists(atPath: store.invalidBackupURL.path))
    }

    @Test func saveLoadRoundTrip() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.config.scroll.speed = 777
        store.config.hotkeys.grid = nil
        store.config.hints.alphabet = "jkl;"
        store.save()
        #expect(!store.hasPendingSave)

        let other = ConfigStore(fileURL: url)
        other.load()
        #expect(other.config == store.config)
        #expect(other.config.scroll.speed == 777)
        #expect(other.config.hotkeys.grid == nil)
    }

    @Test func loadingAnUpToDateFileDoesNotRewriteIt() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let first = ConfigStore(fileURL: url)
        first.config.general.playSounds = true
        first.save()
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)

        let second = ConfigStore(fileURL: url)
        second.load()
        #expect(second.config.general.playSounds)
        #expect(!second.hasPendingSave)
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(modified == old)
    }

    @Test func incompleteFileIsCompletedOnLoad() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"scroll": {"speed": 500}}"#.utf8).write(to: url)
        let store = ConfigStore(fileURL: url)
        store.load()
        #expect(store.config.scroll.speed == 500)
        #expect(!store.hasPendingSave)
        var expected = SkeyConfig()
        expected.scroll.speed = 500
        #expect(try readConfig(url) == expected)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("\"general\""))
    }

    @Test func changesAreSavedAfterDebounce() async throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.load()
        store.config.scroll.speed = 900
        store.config.scroll.speed = 901
        #expect(store.hasPendingSave)
        #expect(try readConfig(url).scroll.speed == 1200) // not written yet

        try await Task.sleep(nanoseconds: 800_000_000)
        #expect(!store.hasPendingSave)
        #expect(try readConfig(url).scroll.speed == 901)

        // Assigning an equal value schedules nothing.
        store.config = store.config
        #expect(!store.hasPendingSave)
    }

    @Test func flushPendingSaveWritesImmediately() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.load()
        store.config.grid.nudgeStep = 10
        #expect(store.hasPendingSave)
        store.flushPendingSave()
        #expect(!store.hasPendingSave)
        #expect(try readConfig(url).grid.nudgeStep == 10)
    }

    @Test func reloadOfInvalidFileKeepsLiveConfig() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.load()
        store.config.scroll.speed = 500
        store.config.general.ignoredApps = ["com.example.editor"]
        store.config.general.launchAtLogin = true
        store.save()
        let live = store.config

        // Hand edit with a missing comma, then "Reload from Disk".
        let broken = "{\n  \"scroll\" : { \"speed\" : 650 }\n  \"grid\" : {}\n}\n"
        try write(broken, to: url)
        try Data("older backup".utf8).write(to: store.invalidBackupURL)
        store.load()
        #expect(store.config == live)
        #expect(!store.hasPendingSave)
        #expect(try text(url) == broken) // not replaced by defaults
        #expect(try text(store.invalidBackupURL) == broken)
        let error = try #require(store.lastLoadError)
        #expect(error.contains("line 3"))
        #expect(error.contains("kept"))

        // Fixed by hand and reloaded: applied, error cleared.
        try write(broken.replacingOccurrences(of: "}\n  \"grid\"", with: "},\n  \"grid\""), to: url)
        store.load()
        #expect(store.config.scroll.speed == 650)
        #expect(store.config.general.ignoredApps.isEmpty)
        #expect(store.lastLoadError == nil)
    }

    @Test func reloadOfMissingFileKeepsLiveConfigAndWritesItBack() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let fm = FileManager.default
        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.load()
        store.config.general.ignoredApps = ["com.example.editor"]
        store.config.hotkeys.hints = nil
        store.save()
        store.config.scroll.speed = 500   // its debounced save has not run yet
        let live = store.config

        // Moved away (to symlink it from dotfiles), then `skeyctl reload`.
        try fm.removeItem(at: url)
        store.load()
        #expect(store.config == live)
        #expect(try readConfig(url) == live)
        #expect(!store.hasPendingSave)
        let error = try #require(store.lastLoadError)
        #expect(error.contains("missing") && error.contains("kept"))

        // The file is back: the next reload uses it and clears the note.
        store.load()
        #expect(store.config == live)
        #expect(store.lastLoadError == nil)

        // Missing and the directory cannot be created: still kept, and the note says nothing was written.
        let directory = url.deletingLastPathComponent()
        try fm.removeItem(at: directory)
        try Data("not a directory".utf8).write(to: directory)
        store.load()
        #expect(store.config == live)
        #expect(try #require(store.lastLoadError).contains("could not be written"))
    }

    @Test func unreadableFileUsesDefaultsFirstAndKeepsLiveConfigLater() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let fm = FileManager.default
        // A directory where the file should be: exists but cannot be read.
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let first = ConfigStore(fileURL: url)
        first.reloadsOnExternalChange = false
        first.config.scroll.speed = 1
        first.load()
        #expect(first.config == SkeyConfig())
        #expect(try #require(first.lastLoadError).contains("Defaults are used"))
        var isDirectory: ObjCBool = false
        #expect(fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue)

        try fm.removeItem(at: url)
        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.load()
        store.config.scroll.speed = 500
        store.save()
        try fm.removeItem(at: url)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        store.load()
        #expect(store.config.scroll.speed == 500)
        #expect(try #require(store.lastLoadError).contains("kept"))
        #expect(fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    @Test func terminationFlushesOnlyAPendingSave() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let terminate = Notification.Name("NSApplicationWillTerminateNotification")
        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.load()

        // Edited by hand while running, then the app quits: the edit survives.
        let handEdited = #"{"scroll": {"speed": 650}}"#
        try write(handEdited, to: url)
        NotificationCenter.default.post(name: terminate, object: nil)
        #expect(try text(url) == handEdited)

        // A pending change is written.
        store.config.grid.nudgeStep = 10
        NotificationCenter.default.post(name: terminate, object: nil)
        #expect(!store.hasPendingSave)
        #expect(try readConfig(url).grid.nudgeStep == 10)
    }

    @Test func saveWritesThroughSymlink() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let fm = FileManager.default
        let target = url.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("dotfiles", isDirectory: true).appendingPathComponent("skey.json")
        try write(#"{"scroll": {"speed": 500}}"#, to: target)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: url.path, withDestinationPath: "../dotfiles/skey.json")

        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.load() // not canonical: rewritten through the link
        #expect(store.config.scroll.speed == 500)
        #expect(try fm.destinationOfSymbolicLink(atPath: url.path) == "../dotfiles/skey.json")
        #expect(try text(target).contains("\"general\""))

        store.config.scroll.speed = 600
        store.save()
        #expect(try fm.destinationOfSymbolicLink(atPath: url.path) == "../dotfiles/skey.json")
        #expect(try readConfig(target).scroll.speed == 600)
    }

    @Test func invalidFileBehindSymlinkKeepsTheLink() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let fm = FileManager.default
        let target = url.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("dotfiles", isDirectory: true).appendingPathComponent("skey.json")
        try write("{ not json", to: target)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: url.path, withDestinationPath: target.path)

        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.load()
        #expect(store.config == SkeyConfig())
        #expect(try text(store.invalidBackupURL) == "{ not json")
        #expect(try fm.destinationOfSymbolicLink(atPath: url.path) == target.path)
        #expect(try readConfig(target) == SkeyConfig())
    }

    @Test func danglingSymlinkTargetIsCreated() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let fm = FileManager.default
        let target = url.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("dotfiles", isDirectory: true).appendingPathComponent("skey.json")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: url.path, withDestinationPath: "../dotfiles/skey.json")

        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.load()
        #expect(try fm.destinationOfSymbolicLink(atPath: url.path) == "../dotfiles/skey.json")
        #expect(try readConfig(target) == SkeyConfig())
    }

    @Test func externalChangesAreReloaded() async throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.load()

        // The store's own saves do not reload.
        store.config.scroll.speed = 700
        store.flushPendingSave()
        try await settle()
        #expect(store.externalReloadCount == 0)
        #expect(store.config.scroll.speed == 700)

        // Replaced atomically, as most editors save.
        var edited = store.config
        edited.scroll.speed = 800
        try store.encode(edited).write(to: url, options: .atomic)
        #expect(try await waitUntil { store.config.scroll.speed == 800 })
        #expect(store.externalReloadCount == 1)

        // Written in place (truncate and write), hand-formatted.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(#"{"scroll": {"speed": 900}}"#.utf8))
        try handle.close()
        #expect(try await waitUntil { store.config.scroll.speed == 900 })
        // The reload rewrote the file in canonical form; that write did not reload again.
        try await settle()
        #expect(store.externalReloadCount == 2)
        #expect(try text(url).contains("\"general\""))
        #expect(store.lastLoadError == nil)
    }

    @Test func externalInvalidChangeKeepsLiveConfig() async throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.load()
        store.config.scroll.speed = 700
        store.save()

        let broken = #"{"scroll": {"speed": 800} "grid": {}}"#
        try Data(broken.utf8).write(to: url, options: .atomic)
        #expect(try await waitUntil { store.lastLoadError != nil })
        #expect(store.config.scroll.speed == 700)
        #expect(try text(url) == broken)
        #expect(try text(store.invalidBackupURL) == broken)
        // Writing the backup did not start another reload.
        try await settle()
        #expect(store.externalReloadCount == 1)

        // Deleted: the live config stays and the file is not recreated until the next save.
        try FileManager.default.removeItem(at: url)
        try await settle()
        #expect(store.config.scroll.speed == 700)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.externalReloadCount == 1)
    }

    @Test func externalChangesAreIgnoredWhenWatchIsOff() async throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.load()
        store.reloadsOnExternalChange = false
        try write(#"{"scroll": {"speed": 650}}"#, to: url)
        try await settle()
        #expect(store.config.scroll.speed == SkeyConfig().scroll.speed)
        #expect(store.externalReloadCount == 0)

        // Turned back on: later changes are picked up.
        store.reloadsOnExternalChange = true
        try write(#"{"scroll": {"speed": 660}}"#, to: url)
        #expect(try await waitUntil { store.config.scroll.speed == 660 })
    }

    @Test func resetToDefaults() throws {
        let url = tempFileURL()
        defer { cleanUp(url) }
        let store = ConfigStore(fileURL: url)
        store.config.hints.fontSize = 20
        store.resetToDefaults()
        #expect(store.config == SkeyConfig())
    }
}
