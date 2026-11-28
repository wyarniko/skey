import Foundation
import Testing
import SkeyCore
import SkeyModes
@testable import skey
@testable import skeyctl

// Nothing here starts a process, sends a signal or touches the real HID mapping: the guardian's decision and the
// signal handling are tested as pure logic, the locks on files in a temporary folder.

// MARK: - Crash guardian

@Suite("Hyperkey guardian")
struct AppCoreGuardianTests {
    @Test func launchArguments() {
        typealias G = HyperkeyGuardian
        #expect(G.launch(arguments: ["/x/skey"]) == .app)
        #expect(G.launch(arguments: ["/x/skey", "-NSDocumentRevisionsDebugMode", "YES"]) == .app)
        #expect(G.launch(arguments: ["/x/skey", "--hyperkey-guardian", "4242"]) == .guardian(parent: 4242))
        #expect(G.launch(arguments: ["/x/skey"] + G.arguments(parent: 917)) == .guardian(parent: 917))
        for bad in [["--hyperkey-guardian"], ["--hyperkey-guardian", "x"], ["--hyperkey-guardian", "1"],
                    ["--hyperkey-guardian", "-5"], ["--hyperkey-guardian", "12", "13"]] {
            #expect(G.launch(arguments: ["/x/skey"] + bad) == .invalid("usage: skey --hyperkey-guardian <parent pid>"))
        }
        // Only the first argument makes a guardian.
        #expect(G.launch(arguments: ["/x/skey", "x", "--hyperkey-guardian", "12"]) == .app)
    }

    @Test func removesSkeysEntryWhenNoInstanceRuns() {
        let storage = MemoryStorage()
        storage.value = "boot-1"
        var uninstalls = 0
        let result = HyperkeyGuardian.cleanUp(isMainInstanceRunning: { false },
                                              ownership: storage.ownership(boot: "boot-1"),
                                              uninstall: { uninstalls += 1; return true })
        #expect(result == .removed)
        #expect(uninstalls == 1)
        #expect(storage.value == nil)
    }

    @Test func leavesTheMappingToARunningInstance() {
        let storage = MemoryStorage()
        storage.value = "boot-1"
        var uninstalls = 0
        let result = HyperkeyGuardian.cleanUp(isMainInstanceRunning: { true },
                                              ownership: storage.ownership(boot: "boot-1"),
                                              uninstall: { uninstalls += 1; return true })
        #expect(result == .otherInstanceRunning)
        #expect(uninstalls == 0)
        #expect(storage.value == "boot-1")
    }

    @Test func leavesAnEntrySkeyDidNotInstall() {
        let storage = MemoryStorage()
        for record in [nil, "boot-0"] as [String?] {
            storage.value = record
            var uninstalls = 0
            let result = HyperkeyGuardian.cleanUp(isMainInstanceRunning: { false },
                                                  ownership: storage.ownership(boot: "boot-1"),
                                                  uninstall: { uninstalls += 1; return true })
            #expect(result == .notOwned)
            #expect(uninstalls == 0)
        }
    }

    @Test func retriesAFailedRemoval() {
        let storage = MemoryStorage()
        storage.value = "boot-1"
        var uninstalls = 0
        var pauses = 0
        let failing = HyperkeyGuardian.cleanUp(isMainInstanceRunning: { false },
                                               ownership: storage.ownership(boot: "boot-1"),
                                               uninstall: { uninstalls += 1; return false },
                                               attempts: 3, pause: { pauses += 1 })
        #expect(failing == .removalFailed)
        #expect(uninstalls == 3)
        #expect(pauses == 2)
        #expect(storage.value == "boot-1")

        // An instance that starts between attempts takes over.
        var checks = 0
        uninstalls = 0
        let handedOver = HyperkeyGuardian.cleanUp(isMainInstanceRunning: { checks += 1; return checks > 1 },
                                                  ownership: storage.ownership(boot: "boot-1"),
                                                  uninstall: { uninstalls += 1; return false })
        #expect(handedOver == .otherInstanceRunning)
        #expect(uninstalls == 1)
    }

    /// A guardian that was killed is always started again: at once the first time, and no sooner than
    /// `restartInterval` after the last restart when it is killed again (never given up).
    @Test func killedGuardianRestartDelay() {
        typealias P = GuardianProcess
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(P.restartDelay(lastRestart: nil, now: now) == 0)
        #expect(P.restartDelay(lastRestart: now.addingTimeInterval(-3), now: now) == P.restartInterval - 3)
        #expect(P.restartDelay(lastRestart: now.addingTimeInterval(-P.restartInterval - 1), now: now) == 0)
        // A clock set back never makes it wait longer than the interval.
        #expect(P.restartDelay(lastRestart: now.addingTimeInterval(60), now: now) == P.restartInterval)
    }
}

// MARK: - Instance locks

@Suite("Instance lock")
struct AppCoreInstanceLockTests {
    private func temporaryLockURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("skey-lock-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("skey.lock")
    }

    @Test func heldWhileAcquired() throws {
        let url = temporaryLockURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(!InstanceLock.isHeld(at: url)) // no file yet
        #expect(!AppLock.isHeld(at: url))

        let lock = try #require(InstanceLock.acquireShared(at: url))
        #expect(InstanceLock.isHeld(at: url))
        #expect(AppLock.isHeld(at: url)) // skeyctl's probe sees it too

        // A second instance can hold it at the same time.
        let second = try #require(InstanceLock.acquireShared(at: url))
        lock.release()
        #expect(InstanceLock.isHeld(at: url))
        second.release()
        #expect(!InstanceLock.isHeld(at: url))
        #expect(!AppLock.isHeld(at: url))
        lock.release() // idempotent
    }

    @Test func releasedOnDeinit() throws {
        let url = temporaryLockURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var lock = InstanceLock.acquireShared(at: url)
        #expect(lock != nil)
        #expect(InstanceLock.isHeld(at: url))
        lock = nil
        #expect(!InstanceLock.isHeld(at: url))
    }

    @Test func appAndSkeyctlAgreeOnThePaths() {
        #expect(InstanceLock.instanceURL == AppLock.instanceURL)
        #expect(InstanceLock.commandsURL == AppLock.commandsURL)
        #expect(InstanceLock.instanceURL != InstanceLock.commandsURL)
        #expect(InstanceLock.directory == ConfigStore.defaultURL.deletingLastPathComponent())
    }
}

// MARK: - Termination signals

@Suite("Termination signals")
struct AppCoreTerminationSignalsTests {
    typealias State = TerminationSignals.State

    @Test func firstSignalQuitsSecondExits() {
        var state = State()
        #expect(state.signalReceived() == .quit)
        state.quitDidStart()
        #expect(state.signalReceived() == .emergencyExit)
        // Already exiting: further signals and the watchdog do nothing.
        #expect(state.signalReceived() == .nothing)
        #expect(state.watchdogFired() == .nothing)
    }

    @Test func watchdogExitsWhenMainNeverStartsQuitting() {
        // threading-safety#6: a hung main thread must not make skey ignore SIGTERM.
        var state = State()
        #expect(state.signalReceived() == .quit)
        #expect(state.watchdogFired() == .emergencyExit)
        #expect(state.signalReceived() == .nothing)
    }

    @Test func watchdogLeavesASlowQuitAlone() {
        var state = State()
        #expect(state.watchdogFired() == .nothing) // no signal yet
        #expect(state.signalReceived() == .quit)
        state.quitDidStart()
        #expect(state.watchdogFired() == .nothing)
    }
}

// MARK: - Layout defaults

@Suite("Layout defaults cache")
struct AppCoreLayoutDefaultsTests {
    /// What a layout types per key code: ANSI letters, with `swaps` applied.
    private func layout(_ swaps: [Character: Character] = [:]) -> [String?] {
        var table = [String?](repeating: nil, count: LayoutDefaults.keyCodeCount)
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            guard let code = KeyCode.ansiKeyCode(for: letter) else { continue }
            table[Int(code)] = String(swaps[letter] ?? letter)
        }
        return table
    }

    private var azerty: [String?] { layout(["q": "a", "a": "q", "w": "z", "z": "w"]) }

    @Test func translatesOncePerLayoutAndLogsOnlyOnChange() {
        var translations = 0
        let cache = LayoutDefaults { config, character in
            translations += 1
            return LayoutTranslation.translatingDefaults(config, using: character)
        }
        var logs: [String] = []
        let us = cache.defaults(characters: layout(), layoutName: { "U.S." }) { logs.append($0) }
        #expect(us == SkeyConfig())
        #expect(logs.isEmpty) // nothing to say on a layout that changes nothing

        let french = cache.defaults(characters: azerty, layoutName: { "French" }) { logs.append($0) }
        #expect(french != SkeyConfig())
        #expect(logs == ["Default keys follow the French layout"])
        #expect(translations == 2)

        // Settings redraws: same layout, no new translation, no new log line.
        for _ in 0..<10 {
            #expect(cache.defaults(characters: azerty, layoutName: { "French" }) { logs.append($0) } == french)
        }
        #expect(translations == 2)
        #expect(logs.count == 1)

        // The input source changes: translated again.
        #expect(cache.defaults(characters: layout(), layoutName: { "U.S." }) { logs.append($0) } == us)
        #expect(translations == 3)
        #expect(logs.count == 1)
    }
}

// MARK: - Mission Control auto-activation

@Suite("Mission Control auto-activation")
struct AppCoreMissionControlAutoActivatorTests {
    @Test func secureInputKeepsItQuiet() {
        // app-commands#3: no "Secure input is on" HUD over every Mission Control opening.
        typealias M = MissionControlAutoActivator
        #expect(M.shouldActivate(enabled: true, optionOn: true, tapRunning: true, secureInput: false, activeKind: nil))
        #expect(M.shouldActivate(enabled: true, optionOn: true, tapRunning: true, secureInput: false, activeKind: .grid))
        #expect(!M.shouldActivate(enabled: true, optionOn: true, tapRunning: true, secureInput: true, activeKind: nil))
        #expect(!M.shouldActivate(enabled: true, optionOn: true, tapRunning: true, secureInput: false, activeKind: .windows))
        #expect(!M.shouldActivate(enabled: false, optionOn: true, tapRunning: true, secureInput: false, activeKind: nil))
        #expect(!M.shouldActivate(enabled: true, optionOn: false, tapRunning: true, secureInput: false, activeKind: nil))
        #expect(!M.shouldActivate(enabled: true, optionOn: true, tapRunning: false, secureInput: false, activeKind: nil))
    }
}
