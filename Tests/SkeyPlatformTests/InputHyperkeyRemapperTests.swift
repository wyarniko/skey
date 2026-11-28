import Foundation
import Testing
import SkeyCore
@testable import SkeyPlatform

/// The install / uninstall logic driven with a fake `HyperkeyRemapper.System`: nothing here writes the real mapping,
/// runs `hidutil property --set` or touches the Caps Lock state.
@Suite struct InputHyperkeyRemapperTests {
    typealias Remapper = HyperkeyRemapper
    typealias Failure = HyperkeyRemapper.Failure
    typealias Keyboard = HyperkeyRemapper.Keyboard

    static let rightOptionToCommand = HIDKeyMappingEntry(source: 0x7_0000_00E6, destination: 0x7_0000_00E7)
    static let capsToEscape = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: 0x7_0000_0029)
    static let capsToControl = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: 0x7_0000_00E0)
    static let internalKeyboard = "Apple Internal Keyboard / Trackpad"

    /// An in-memory UserKeyMapping and keyboard list.
    final class FakeHID {
        var mapping: [HIDKeyMappingEntry]
        /// One element per read, consumed in order: a failure, or nil for a normal read. Empty: every read works.
        var readResults: [Failure?] = []
        var writeFailure: Failure?
        /// With `writeFailure`: the property changes anyway (a `--set` stopped after the event system took it).
        var appliesFailedWrites = false
        /// The write "succeeds" but the property does not change.
        var ignoresWrites = false
        var keyboards: [Keyboard]? = []
        private(set) var reads = 0
        private(set) var writes: [[HIDKeyMappingEntry]] = []
        private(set) var capsLockResets = 0

        init(_ mapping: [HIDKeyMappingEntry] = []) {
            self.mapping = mapping
        }

        var system: Remapper.System {
            Remapper.System(
                readMapping: { [self] in
                    reads += 1
                    if !readResults.isEmpty, let failure = readResults.removeFirst() { return .failure(failure) }
                    return .success(mapping)
                },
                writeMapping: { [self] entries in
                    if let writeFailure {
                        if appliesFailedWrites { mapping = entries }
                        return writeFailure
                    }
                    writes.append(entries)
                    if !ignoresWrites { mapping = entries }
                    return nil
                },
                keyboards: { [self] in keyboards },
                turnCapsLockOff: { [self] in capsLockResets += 1 })
        }
    }

    // MARK: install

    @Test func installAddsTheEntryAndKeepsTheUsersOwn() {
        let hid = FakeHID([Self.rightOptionToCommand])
        let outcome = Remapper.install(using: hid.system)
        #expect(outcome.result == .installed)
        #expect(outcome.failure == nil)
        #expect(hid.mapping == [Self.rightOptionToCommand, HIDKeyMapping.skeyEntry])
        #expect(hid.reads == 2) // the list, then the read-back
        #expect(hid.capsLockResets == 1)
    }

    /// Installing again writes the same list again (so the system pushes it to every keyboard).
    @Test func installAgainRewritesTheSameList() {
        let hid = FakeHID([HIDKeyMapping.skeyEntry, Self.rightOptionToCommand])
        #expect(Remapper.install(using: hid.system).result == .installed)
        #expect(hid.writes == [[HIDKeyMapping.skeyEntry, Self.rightOptionToCommand]])
    }

    @Test func installThenUninstallRestoresTheUsersList() {
        let user = [Self.rightOptionToCommand]
        let hid = FakeHID(user)
        #expect(Remapper.install(using: hid.system).result.wroteEntry)
        #expect(Remapper.uninstall(using: hid.system).removed)
        #expect(hid.mapping == user)
    }

    /// The user's own Caps Lock mapping is never replaced: refusal, nothing written, Caps Lock state untouched.
    @Test func installRefusesAnotherCapsLockMapping() throws {
        let hid = FakeHID([Self.rightOptionToCommand, Self.capsToEscape])
        let outcome = Remapper.install(using: hid.system)
        guard case .refused(let reason) = outcome.result else {
            Issue.record("expected a refusal, got \(outcome.result)")
            return
        }
        #expect(reason.contains("Caps Lock is already mapped to Escape"))
        #expect(outcome.failure == reason)
        #expect(hid.writes.isEmpty)
        #expect(hid.capsLockResets == 0)
        #expect(hid.mapping == [Self.rightOptionToCommand, Self.capsToEscape])
        #expect(!outcome.result.wroteEntry)
    }

    @Test func installRefusesAModifierKeysRemapOfCapsLock() {
        let hid = FakeHID()
        hid.keyboards = [Keyboard(name: "Other Keyboard"),
                         Keyboard(name: Self.internalKeyboard, modifierPairs: [Self.rightOptionToCommand, Self.capsToControl])]
        let outcome = Remapper.install(using: hid.system)
        #expect(outcome.result == .refused(
            "Caps Lock is set to Left Control in System Settings → Keyboard → Keyboard Shortcuts → Modifier Keys for "
            + "\(Self.internalKeyboard). Set it back to Caps Lock to use it as the Hyperkey."))
        #expect(hid.writes.isEmpty)
    }

    @Test func modifierKeysRemapOfAnotherKeyIsFine() {
        let hid = FakeHID()
        let identity = HIDKeyMappingEntry(source: HIDKeyMapping.capsLockUsage, destination: HIDKeyMapping.capsLockUsage)
        hid.keyboards = [Keyboard(name: nil, modifierPairs: [Self.rightOptionToCommand, identity])]
        #expect(Remapper.install(using: hid.system).result == .installed)
    }

    @Test func installRefusesAKeyboardsOwnCapsLockMapping() {
        let hid = FakeHID()
        hid.keyboards = [Keyboard(name: Self.internalKeyboard, userKeyMapping: [Self.capsToEscape])]
        guard case .refused(let reason) = Remapper.install(using: hid.system).result else {
            Issue.record("expected a refusal")
            return
        }
        #expect(reason.hasPrefix("Caps Lock on \(Self.internalKeyboard) is already mapped to Escape"))
        #expect(hid.writes.isEmpty)
        // A keyboard whose own list is skey's entry (the system-wide list pushed to it) is fine.
        hid.keyboards = [Keyboard(name: Self.internalKeyboard, userKeyMapping: [HIDKeyMapping.skeyEntry])]
        #expect(Remapper.install(using: hid.system).result == .installed)
    }

    /// A Karabiner virtual keyboard only gets a log line; unlisted keyboards skip the keyboard checks.
    @Test func karabinerAndUnlistedKeyboardsDoNotStopTheInstall() {
        let hid = FakeHID()
        let karabiner = Keyboard(name: "Karabiner DriverKit VirtualHIDKeyboard 1.8.0")
        #expect(karabiner.isKarabiner)
        #expect(!Keyboard(name: Self.internalKeyboard).isKarabiner)
        hid.keyboards = [karabiner]
        #expect(Remapper.install(using: hid.system).result == .installed)
        #expect(Remapper.notes(mapping: [], keyboards: [karabiner]).count == 1)
        hid.keyboards = nil
        #expect(Remapper.install(using: hid.system).result == .installed)
    }

    @Test func notesAboutAKeyboardsOwnList() {
        let own = Keyboard(name: "K", userKeyMapping: [Self.rightOptionToCommand])
        #expect(Remapper.notes(mapping: [], keyboards: [own]).count == 1)
        // The system-wide list pushed to the keyboard (with or without skey's entry) is no note.
        #expect(Remapper.notes(mapping: [Self.rightOptionToCommand, HIDKeyMapping.skeyEntry], keyboards: [own]).isEmpty)
        #expect(Remapper.notes(mapping: [], keyboards: [Keyboard(name: "K", userKeyMapping: [])]).isEmpty)
    }

    @Test func readFailureWritesNothing() {
        let hid = FakeHID([Self.rightOptionToCommand])
        hid.readResults = [.toolFailed(status: 1, message: "denied")]
        let outcome = Remapper.install(using: hid.system)
        #expect(outcome.result == .failed("hidutil exited with status 1: denied"))
        #expect(outcome.failure == "hidutil exited with status 1: denied")
        #expect(hid.writes.isEmpty)
        #expect(hid.capsLockResets == 0)
    }

    @Test func writeFailureIsReported() {
        let hid = FakeHID()
        hid.writeFailure = .toolUnavailable("could not run hidutil: denied")
        #expect(Remapper.install(using: hid.system).result == .failed("could not run hidutil: denied"))
        hid.writeFailure = .toolFailed(status: 1, message: "bad value")
        #expect(Remapper.install(using: hid.system).result == .failed("hidutil exited with status 1: bad value"))
        #expect(hid.capsLockResets == 0)
        #expect(hid.mapping.isEmpty)
    }

    /// A `--set` stopped at the time limit may still have reached the event system. When skey's entry is there now
    /// it was installed; when it is not seen it may still arrive: either way it counts as skey's (else an entry
    /// that shows up later would be taken for someone else's and left behind at quit, a dead Caps Lock).
    @Test func timedOutWriteCountsAsSkeys() {
        let applied = FakeHID([Self.rightOptionToCommand])
        applied.writeFailure = .timedOut
        applied.appliesFailedWrites = true
        let installed = Remapper.install(using: applied.system)
        #expect(installed.result == .installed)
        #expect(installed.failure == nil)
        #expect(applied.mapping == [Self.rightOptionToCommand, HIDKeyMapping.skeyEntry])
        #expect(applied.capsLockResets == 1)

        let unseen = FakeHID()
        unseen.writeFailure = .timedOut
        let unverified = Remapper.install(using: unseen.system)
        #expect(unverified.result == .writtenUnverified)
        #expect(unverified.result.wroteEntry)
        #expect(unverified.failure == "hidutil did not finish within 3 s")
        #expect(unseen.reads == 2) // the list, then a look after the stopped write
        #expect(unseen.capsLockResets == 1)

        // A tool ended by a signal could not report either.
        let signalled = FakeHID()
        signalled.writeFailure = .toolFailed(status: -1, message: "")
        #expect(Remapper.install(using: signalled.system).result == .writtenUnverified)
    }

    /// Removal is unaffected: a stopped write is a failed removal (the record stays, it is tried again).
    @Test func timedOutRemovalIsAFailure() {
        let hid = FakeHID([HIDKeyMapping.skeyEntry])
        hid.writeFailure = .timedOut
        hid.appliesFailedWrites = true
        #expect(Remapper.uninstall(using: hid.system) == (false, "hidutil did not finish within 3 s"))
    }

    /// The write went through but the read-back failed: count the entry as written (so it is removed later).
    @Test func failedReadBackIsWrittenUnverified() {
        let hid = FakeHID()
        hid.readResults = [nil, .unreadable("garbage")]
        let outcome = Remapper.install(using: hid.system)
        #expect(outcome.result == .writtenUnverified)
        #expect(outcome.result.wroteEntry)
        #expect(outcome.failure == "unexpected hidutil output: garbage")
        #expect(hid.writes == [[HIDKeyMapping.skeyEntry]])
        #expect(hid.capsLockResets == 1)
    }

    @Test func ignoredWriteIsNotApplied() {
        let hid = FakeHID()
        hid.ignoresWrites = true
        let outcome = Remapper.install(using: hid.system)
        #expect(outcome.result == .failed("the system did not accept the key mapping"))
        #expect(!outcome.result.wroteEntry)
        #expect(hid.capsLockResets == 0)
    }

    // MARK: uninstall and installedState

    @Test func uninstallRemovesOnlySkeysEntry() {
        let hid = FakeHID([Self.rightOptionToCommand, HIDKeyMapping.skeyEntry, Self.capsToEscape])
        let outcome = Remapper.uninstall(using: hid.system)
        #expect(outcome.removed)
        #expect(outcome.failure == nil)
        #expect(hid.mapping == [Self.rightOptionToCommand, Self.capsToEscape])
    }

    @Test func uninstallWithoutTheEntryWritesNothing() {
        let hid = FakeHID([Self.rightOptionToCommand])
        #expect(Remapper.uninstall(using: hid.system).removed)
        #expect(hid.writes.isEmpty)
    }

    @Test func uninstallFailures() {
        let unreadable = FakeHID([HIDKeyMapping.skeyEntry])
        unreadable.readResults = [.unreadable("x")]
        #expect(Remapper.uninstall(using: unreadable.system) == (false, "unexpected hidutil output: x"))
        #expect(unreadable.writes.isEmpty)

        let unwritable = FakeHID([HIDKeyMapping.skeyEntry])
        unwritable.writeFailure = .toolFailed(status: 2, message: "")
        #expect(Remapper.uninstall(using: unwritable.system) == (false, "hidutil exited with status 2"))
    }

    @Test func installedStateIsUnknownWhenUnreadable() {
        let hid = FakeHID([HIDKeyMapping.skeyEntry])
        #expect(Remapper.installedState(using: hid.system) == true)
        hid.mapping = [Self.rightOptionToCommand]
        #expect(Remapper.installedState(using: hid.system) == false)
        hid.readResults = [.toolUnavailable("x")]
        #expect(Remapper.installedState(using: hid.system) == nil)
    }

    @Test func failureMessages() {
        #expect(Failure.toolFailed(status: 1, message: "").message == "hidutil exited with status 1")
        #expect(Failure.toolFailed(status: 2, message: "denied").message == "hidutil exited with status 2: denied")
        #expect(Failure.unreadable("garbage").message == "unexpected hidutil output: garbage")
        #expect(Failure.notApplied.message == "the system did not accept the key mapping")
        #expect(Failure.toolUnavailable("x").message == "x")
        #expect(Failure.timedOut.message == "hidutil did not finish within 3 s")
        #expect(Failure.timedOut.mayHaveWritten)
        #expect(Failure.toolFailed(status: -1, message: "").mayHaveWritten)
        #expect(!Failure.toolFailed(status: 1, message: "").mayHaveWritten)
        #expect(!Failure.toolUnavailable("x").mayHaveWritten)
        #expect(!Failure.notApplied.mayHaveWritten)
    }
}

/// Read-only queries of the real system (`hidutil property --get`, IOKit property reads); install and uninstall
/// are never called here.
@Suite struct InputHyperkeyRemapperSystemTests {
    @Test func readsTheCurrentMapping() throws {
        guard FileManager.default.isExecutableFile(atPath: HyperkeyRemapper.toolPath) else { return }
        let entries = try HyperkeyRemapper.readMapping().get()
        // The event system client and hidutil see the same list.
        #expect(try HyperkeyRemapper.readMappingWithTool().get() == entries)
        #expect(HyperkeyRemapper.installedState() == entries.contains(HIDKeyMapping.skeyEntry))
        #expect(HyperkeyRemapper.isInstalled == entries.contains(HIDKeyMapping.skeyEntry))
    }

    /// The tool's exit is noticed without a run loop (the app calls the remapper on a background queue, tests may
    /// call it on the main thread).
    @Test @MainActor func readsOnTheMainThreadWithoutTimingOut() throws {
        guard FileManager.default.isExecutableFile(atPath: HyperkeyRemapper.toolPath) else { return }
        let start = Date()
        _ = try HyperkeyRemapper.readMappingWithTool().get()
        #expect(Date().timeIntervalSince(start) < 1)
    }

    @Test func listsTheKeyboardsReadOnly() throws {
        let keyboards = try #require(HyperkeyRemapper.KeyboardServices.current())
        for keyboard in keyboards {
            #expect(keyboard.modifierPairs.allSatisfy { $0.source != 0 })
        }
        let preferences = HyperkeyRemapper.KeyboardServices.modifierMappingPreferences()
        #expect(preferences.keys.allSatisfy { $0.hasPrefix(HIDKeyMapping.modifierMappingPreferenceKeyPrefix) })
    }

    /// Concurrent reads from several threads are serialized and all finish.
    @Test func concurrentReadsAreSerialized() async {
        guard FileManager.default.isExecutableFile(atPath: HyperkeyRemapper.toolPath) else { return }
        let results = await withTaskGroup(of: Bool?.self) { group in
            for _ in 0..<4 {
                group.addTask { HyperkeyRemapper.installedState() }
            }
            var all: [Bool?] = []
            for await result in group { all.append(result) }
            return all
        }
        #expect(results.count == 4)
        // Nothing writes the mapping here, so every read that worked saw the same state.
        #expect(Set(results.compactMap { $0 }).count <= 1)
    }
}

/// `KeyboardConnectionObserver` with the real IOKit notification (read-only; nothing is connected here) and with
/// arrivals reported by hand.
@Suite @MainActor struct InputKeyboardConnectionObserverTests {
    @Test func keyboardsPresentAtStartDoNotCallBack() async throws {
        let observer = KeyboardConnectionObserver(debounce: 0.05)
        var calls = 0
        observer.start { calls += 1 }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(calls == 0)
        observer.stop()
    }

    @Test func severalArrivalsCallBackOnce() async throws {
        let observer = KeyboardConnectionObserver(debounce: 0.05)
        var calls = 0
        observer.start { calls += 1 }
        // Arrivals in one main-queue turn: well within the debounce, however slow the machine is.
        observer.keyboardsConnected(1)
        observer.keyboardsConnected(2)
        observer.keyboardsConnected(1)
        #expect(calls == 0)
        for _ in 0..<200 where calls == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(calls == 1)
        // A later arrival calls back again.
        observer.keyboardsConnected(1)
        for _ in 0..<200 where calls == 1 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(calls == 2)
        observer.stop()
    }

    @Test func noCallbackAfterStopOrForNothing() async throws {
        let observer = KeyboardConnectionObserver(debounce: 0.05)
        var calls = 0
        observer.start { calls += 1 }
        observer.keyboardsConnected(0)
        observer.keyboardsConnected(1)
        observer.stop()
        observer.keyboardsConnected(1)
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(calls == 0)
    }

    @Test func startReplacesTheCallback() async throws {
        let observer = KeyboardConnectionObserver(debounce: 0.05)
        var first = 0
        var second = 0
        observer.start { first += 1 }
        observer.start { second += 1 }
        observer.keyboardsConnected(1)
        for _ in 0..<200 where second == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(first == 0)
        #expect(second == 1)
        observer.stop()
    }
}
