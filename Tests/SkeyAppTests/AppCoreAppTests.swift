import Combine
import Foundation
import Testing
import SkeyCore
import SkeyModes
import SkeyPlatform
@testable import skey

// MARK: - Commands

@Suite("App commands")
struct AppCoreCommandTests {
    @Test func modeEffects() {
        typealias R = CommandRunner
        #expect(R.effect(of: .toggle, on: .grid, activeKind: nil) == .open)
        #expect(R.effect(of: .toggle, on: .grid, activeKind: .grid) == .close)
        #expect(R.effect(of: .toggle, on: .grid, activeKind: .hints) == .open)
        #expect(R.effect(of: .on, on: .grid, activeKind: nil) == .open)
        #expect(R.effect(of: .on, on: .grid, activeKind: .grid) == .nothing)
        #expect(R.effect(of: .on, on: .free, activeKind: .grid) == .open)
        #expect(R.effect(of: .off, on: .grid, activeKind: .grid) == .close)
        #expect(R.effect(of: .off, on: .grid, activeKind: nil) == .nothing)
        #expect(R.effect(of: .off, on: .grid, activeKind: .windows) == .nothing)
    }

    @Test func enabledState() {
        #expect(CommandRunner.enabledState(after: nil, current: true) == false)
        #expect(CommandRunner.enabledState(after: nil, current: false) == true)
        #expect(CommandRunner.enabledState(after: true, current: true) == true)
        #expect(CommandRunner.enabledState(after: true, current: false) == true)
        #expect(CommandRunner.enabledState(after: false, current: true) == false)
    }
}

@Suite("Command server")
struct AppCoreCommandServerTests {
    typealias Request = CommandServer.Request

    @Test func parsesTheCommandText() throws {
        let gridOn = try #require(SkeyCommand.parse(arguments: ["grid", "on"]))
        let request = try #require(Request(userInfo: [SkeyCommand.commandKey: gridOn.argument]))
        #expect(request == Request(command: gridOn, requestID: nil))
        #expect(!request.wantsReply)

        // Split on any whitespace, like a command line.
        let spaced = try #require(Request(userInfo: [SkeyCommand.commandKey: "  grid \t on "]))
        #expect(spaced.command == gridOn)
    }

    @Test func statusAlwaysWantsAReply() throws {
        let status = try #require(Request(userInfo: [SkeyCommand.commandKey: SkeyCommand.status.argument]))
        #expect(status.command == .status)
        #expect(status.requestID == nil)
        #expect(status.wantsReply)
    }

    @Test func requestIDMakesAnyCommandReply() throws {
        let request = try #require(Request(userInfo: [
            SkeyCommand.commandKey: SkeyCommand.exitMode.argument,
            SkeyCommand.requestIDKey: "abc-123",
        ]))
        #expect(request.requestID == "abc-123")
        #expect(request.wantsReply)
    }

    @Test func rejectsMissingOrBadCommands() {
        #expect(Request(userInfo: nil) == nil)
        #expect(Request(userInfo: [:]) == nil)
        #expect(Request(userInfo: [SkeyCommand.commandKey: 42]) == nil)
        #expect(Request(userInfo: [SkeyCommand.commandKey: ""]) == nil)
        #expect(Request(userInfo: [SkeyCommand.commandKey: "   "]) == nil)
        #expect(Request(userInfo: [SkeyCommand.commandKey: "frobnicate"]) == nil)
        let long = "status" + String(repeating: " ", count: Request.maxCommandLength)
        #expect(Request(userInfo: [SkeyCommand.commandKey: long]) == nil)
    }

    @Test func dropsBadRequestIDs() throws {
        let tooLong = String(repeating: "x", count: Request.maxRequestIDLength + 1)
        for id in [tooLong, "", 7] as [Any] {
            let request = try #require(Request(userInfo: [
                SkeyCommand.commandKey: SkeyCommand.status.argument,
                SkeyCommand.requestIDKey: id,
            ]))
            #expect(request.requestID == nil)
        }
    }

    @Test func otherCommandsAreAcknowledgedBeforeTheyRun() throws {
        // app-commands#5: a slow command (the first settings window) must not exceed skeyctl's 1 s wait.
        let settings = Request(command: .settings, requestID: "r1")
        #expect(settings.steps == [.reply, .execute])
        #expect(Request(command: .settings, requestID: nil).steps == [.execute])
        #expect(Request(command: .status, requestID: "r2").steps == [.reply])
        #expect(Request(command: .status, requestID: nil).steps == [.reply])
    }

    @Test func replyCarriesTheStatusAndRequestID() {
        let status = SkeyStatus(enabled: true, activeMode: "grid", accessibilityTrusted: true, version: "0.2.0")
        let reply = CommandServer.replyUserInfo(status: status, requestID: "r1")
        #expect(reply[SkeyCommand.requestIDKey] as? String == "r1")
        #expect(SkeyStatus(userInfo: reply) == status)
        let anonymous = CommandServer.replyUserInfo(status: status, requestID: nil)
        #expect(anonymous[SkeyCommand.requestIDKey] == nil)
    }
}

// MARK: - App info

@Suite("App info")
struct AppCoreAppInfoTests {
    @Test func shellQuoting() {
        #expect(SkeyAppInfo.shellQuoted("/usr/local/bin/skeyctl") == "/usr/local/bin/skeyctl")
        #expect(SkeyAppInfo.shellQuoted("/Users/me/My Apps/skeyctl") == "'/Users/me/My Apps/skeyctl'")
        #expect(SkeyAppInfo.shellQuoted("it's") == #"'it'\''s'"#)
        #expect(SkeyAppInfo.shellQuoted("") == "''")
        #expect(SkeyAppInfo.shellQuoted("$HOME") == "'$HOME'")
    }

    @Test func installCommand() {
        #expect(SkeyAppInfo.installCommand(skeyctlPath: "/Applications/skey.app/Contents/MacOS/skeyctl")
            == "ln -sf /Applications/skey.app/Contents/MacOS/skeyctl /usr/local/bin/skeyctl")
        #expect(SkeyAppInfo.installCommand(skeyctlPath: "/a b/skeyctl", linkPath: "/opt/bin/skeyctl")
            == "ln -sf '/a b/skeyctl' /opt/bin/skeyctl")
        #expect(SkeyAppInfo.skeyctlURL.lastPathComponent == "skeyctl")
    }

    @Test func versionIsNeverEmpty() {
        #expect(!SkeyAppInfo.version.isEmpty)
        #expect(SkeyAppInfo.fallbackVersion == "0.2.0")
    }
}

// MARK: - Hyperkey

@Suite("Hyperkey plan")
struct AppCoreHyperkeyPlanTests {
    @Test func remapDecisions() {
        typealias P = HyperkeyPlan
        #expect(P.remap(wanted: true, isInstalled: false, ownedBySkey: false) == .install)
        #expect(P.remap(wanted: true, isInstalled: false, ownedBySkey: true) == .install)
        #expect(P.remap(wanted: true, isInstalled: true, ownedBySkey: true) == .keep)
        #expect(P.remap(wanted: true, isInstalled: true, ownedBySkey: false) == .keep)
        #expect(P.remap(wanted: false, isInstalled: true, ownedBySkey: true) == .remove)
        #expect(P.remap(wanted: false, isInstalled: true, ownedBySkey: false) == .leave)
        #expect(P.remap(wanted: false, isInstalled: false, ownedBySkey: true) == .leave)
        #expect(P.remap(wanted: false, isInstalled: false, ownedBySkey: false) == .leave)
    }

    @Test func ownershipIsPerBootSession() {
        let storage = MemoryStorage()
        var ownership = storage.ownership(boot: "boot-1")
        #expect(!ownership.isOwned)
        ownership.markOwned()
        #expect(ownership.isOwned)
        #expect(storage.value == "boot-1")

        // After a reboot the record is stale: the entry (if any) is not skey's.
        ownership = storage.ownership(boot: "boot-2")
        #expect(!ownership.isOwned)

        ownership.clear()
        #expect(storage.value == nil)
    }

    @Test func ownershipWithoutABootID() {
        let storage = MemoryStorage()
        let ownership = storage.ownership(boot: nil)
        #expect(!ownership.isOwned)
        ownership.markOwned()
        #expect(ownership.isOwned)
        #expect(storage.value == "unknown")
    }

    @Test func bootSessionIDIsReadable() {
        // Read-only sysctl.
        let id = RemapOwnership.bootSessionID()
        #expect(id != nil)
        #expect(id == RemapOwnership.bootSessionID())
    }
}

/// In-memory `RemapOwnership` storage.
final class MemoryStorage {
    var value: String?

    func ownership(boot: String?) -> RemapOwnership {
        RemapOwnership(load: { self.value }, save: { self.value = $0 }, currentBootSession: boot)
    }
}


/// Records what the controller does to the HID mapping. Thread-safe: the real-queue test calls it off main.
final class FakeRemapper: @unchecked Sendable {
    private let lock = NSLock()
    private var _installed: Bool
    private var _installResult: HyperkeyRemapper.InstallResult = .installed
    private var _uninstallSucceeds = true
    private var _readable = true
    private var _installCalls = 0
    private var _uninstallCalls = 0
    private var _readCalls = 0
    private var _callsOnMain = 0

    init(installed: Bool = false) {
        _installed = installed
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Whether Caps Lock → F18 is in the fake mapping.
    var installed: Bool {
        get { locked { _installed } }
        set { locked { _installed = newValue } }
    }
    /// What `install()` returns; an entry is added when it says so (`wroteEntry`).
    var installResult: HyperkeyRemapper.InstallResult {
        get { locked { _installResult } }
        set { locked { _installResult = newValue } }
    }
    var uninstallSucceeds: Bool {
        get { locked { _uninstallSucceeds } }
        set { locked { _uninstallSucceeds = newValue } }
    }
    /// false: every read fails (`installedState()` is nil).
    var readable: Bool {
        get { locked { _readable } }
        set { locked { _readable = newValue } }
    }
    var installCalls: Int { locked { _installCalls } }
    var uninstallCalls: Int { locked { _uninstallCalls } }
    var readCalls: Int { locked { _readCalls } }
    /// Remapper calls made on the main thread.
    var callsOnMain: Int { locked { _callsOnMain } }

    private func record() {
        if Thread.isMainThread { _callsOnMain += 1 }
    }

    var remapper: HyperkeyController.Remapper {
        HyperkeyController.Remapper(
            install: {
                self.locked {
                    self.record()
                    self._installCalls += 1
                    if self._installResult.wroteEntry { self._installed = true }
                    return self._installResult
                }
            },
            uninstall: {
                self.locked {
                    self.record()
                    self._uninstallCalls += 1
                    if self._uninstallSucceeds { self._installed = false }
                    return self._uninstallSucceeds
                }
            },
            installedState: {
                self.locked {
                    self.record()
                    self._readCalls += 1
                    return self._readable ? self._installed : nil
                }
            }
        )
    }
}

/// The controller's guardian and keyboard hooks, plus delayed work (retries, the power-off restore) that a test
/// runs by hand.
@MainActor
final class FakeHyperkeyHooks {
    private(set) var guardianStarts = 0
    private(set) var guardianDismissals = 0
    private(set) var guardianRunning = false
    private var onConnect: (@MainActor () -> Void)?
    private(set) var keyboardsStopped = false
    /// Delayed work, in the order it was scheduled.
    private(set) var scheduled: [(delay: TimeInterval, body: @MainActor () -> Void)] = []

    var guardian: HyperkeyController.Guardian {
        HyperkeyController.Guardian(
            start: {
                self.guardianStarts += 1
                self.guardianRunning = true
            },
            dismiss: {
                self.guardianDismissals += 1
                self.guardianRunning = false
            }
        )
    }

    var keyboards: HyperkeyController.Keyboards {
        HyperkeyController.Keyboards(
            start: { self.onConnect = $0 },
            stop: {
                self.onConnect = nil
                self.keyboardsStopped = true
            }
        )
    }

    /// Everything runs at once on the main thread; delayed work waits for `runScheduled()`.
    var inlineExecutor: HyperkeyController.Executor {
        HyperkeyController.Executor(
            async: { $0() },
            sync: { $0() },
            main: { body in MainActor.assumeIsolated { body() } },
            after: { delay, body in
                MainActor.assumeIsolated { self.scheduled.append((delay, body)) }
            }
        )
    }

    /// A keyboard was plugged in.
    func connectKeyboard() {
        onConnect?()
    }

    /// Runs the delayed work scheduled so far (and returns how much there was).
    @discardableResult
    func runScheduled() -> Int {
        let work = scheduled
        scheduled = []
        work.forEach { $0.body() }
        return work.count
    }
}

@Suite("Hyperkey controller")
@MainActor
struct AppCoreHyperkeyControllerTests {
    let storage = MemoryStorage()
    let fake = FakeRemapper()
    let hooks = FakeHyperkeyHooks()
    let store: ConfigStore
    let interceptor = KeyboardInterceptor()
    let tap = CurrentValueSubject<Bool, Never>(true)

    init() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("skey-app-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("config.json")
        store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
    }

    private func makeController(boot: String? = "boot-1") -> HyperkeyController {
        let environment = HyperkeyController.Environment(
            remapper: fake.remapper,
            ownership: storage.ownership(boot: boot),
            executor: hooks.inlineExecutor,
            guardian: hooks.guardian,
            keyboards: hooks.keyboards
        )
        let controller = HyperkeyController(store: store, interceptor: interceptor, environment: environment)
        controller.observeTapState(tap.eraseToAnyPublisher())
        return controller
    }

    private func setOption(_ on: Bool, alone: CapsLockAloneAction = .nothing) {
        var config = store.config
        config.hyperkey.capsLockToHyper = on
        config.hyperkey.capsLockAlone = alone
        store.config = config
    }

    private func setTapThreshold(_ value: TimeInterval) {
        var config = store.config
        config.general.tapThreshold = value
        store.config = config
    }

    // MARK: Launch

    @Test func offAtLaunchRemovesOwnLeftover() {
        fake.installed = true
        storage.value = "boot-1"
        let controller = makeController()
        controller.start()
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
        #expect(storage.value == nil)
        #expect(!controller.isActive)
        #expect(controller.lastError == nil)
        #expect(interceptor.hyperkey == nil)
        #expect(!hooks.guardianRunning)
        controller.stop()
    }

    @Test func offAtLaunchLeavesSomeoneElsesEntryWithoutReadingIt() {
        fake.installed = true
        storage.value = "boot-0" // previous boot: not ours
        let controller = makeController()
        controller.start()
        #expect(fake.uninstallCalls == 0)
        #expect(fake.installed)
        // Nothing of skey's can be installed: no hidutil run at all, and the stale record is dropped.
        #expect(fake.readCalls == 0)
        #expect(storage.value == nil)
        controller.stop()
        #expect(fake.uninstallCalls == 0)
    }

    // MARK: Turning it on and off

    @Test func turningOnInstallsAndConfiguresTheInterceptor() {
        let controller = makeController()
        controller.start()
        #expect(fake.installCalls == 0)

        setOption(true, alone: .escape)
        #expect(fake.installCalls == 1)
        #expect(controller.isActive)
        #expect(controller.lastError == nil)
        #expect(storage.value == "boot-1")
        #expect(interceptor.hyperkey == .init(aloneAction: .escape, tapThreshold: store.config.general.tapThreshold))
        #expect(hooks.guardianRunning)

        // Changing only the alone action updates the interceptor without reading or writing the mapping.
        let reads = fake.readCalls
        setOption(true, alone: .nothing)
        #expect(fake.installCalls == 1)
        #expect(fake.readCalls == reads)
        #expect(interceptor.hyperkey?.aloneAction == .nothing)

        setOption(false)
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
        #expect(!controller.isActive)
        #expect(interceptor.hyperkey == nil)
        #expect(storage.value == nil)
        #expect(!hooks.guardianRunning) // dismissed after the clean removal
        controller.stop()
    }

    @Test func tapThresholdStepsDoNotReadTheMapping() {
        // settings#1: dragging the slider must not start a hidutil run per step.
        let controller = makeController()
        controller.start()
        for step in 0..<20 {
            setTapThreshold(0.10 + Double(step) * 0.01)
        }
        #expect(fake.readCalls == 0)

        setOption(true)
        let reads = fake.readCalls
        for step in 0..<20 {
            setTapThreshold(0.30 + Double(step) * 0.01)
        }
        #expect(fake.readCalls == reads)
        #expect(fake.installCalls == 1)
        #expect(interceptor.hyperkey?.tapThreshold == store.config.general.tapThreshold)
        controller.stop()
    }

    // MARK: Install results

    @Test func installFailureSetsLastErrorAndRetries() {
        fake.installResult = .failed("hidutil exited with status 1")
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(fake.installCalls == 1)
        #expect(!controller.isActive)
        #expect(controller.lastError == "Could not remap Caps Lock: hidutil exited with status 1")
        #expect(interceptor.hyperkey == nil)
        #expect(storage.value == nil)
        #expect(!hooks.guardianRunning)
        #expect(hooks.scheduled.first?.delay == HyperkeyController.retryDelays[0])

        // The retry succeeds.
        fake.installResult = .installed
        #expect(hooks.runScheduled() == 1)
        #expect(fake.installCalls == 2)
        #expect(controller.isActive)
        #expect(controller.lastError == nil)
        #expect(hooks.scheduled.isEmpty)

        setOption(false)
        #expect(controller.lastError == nil)
        controller.stop()
    }

    @Test func emptyFailureReasonUsesTheGenericMessage() {
        fake.installResult = .failed("")
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(controller.lastError == HyperkeyController.installFailedMessage)
        controller.stop()
    }

    @Test func refusalShowsTheSentenceAsIs() {
        let sentence = "Caps Lock is already remapped in System Settings → Keyboard → Modifier Keys."
        fake.installResult = .refused(sentence)
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(controller.lastError == sentence)
        #expect(!controller.isActive)
        #expect(interceptor.hyperkey == nil)
        #expect(storage.value == nil)
        // A refusal needs the user: no automatic retry.
        #expect(hooks.scheduled.isEmpty)
        controller.stop()
    }

    @Test func writtenUnverifiedCountsAsOwned() {
        fake.installResult = .writtenUnverified
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(controller.isActive)
        #expect(controller.lastError == nil)
        #expect(storage.value == "boot-1")
        #expect(hooks.guardianRunning)

        controller.stop()
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
        #expect(storage.value == nil)
    }

    // MARK: Unreadable mapping

    @Test func failedReadKeepsOwnershipAndRetries() {
        // input-hyperkey#2: one failed `hidutil --get` must not make skey forget its own entry.
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(controller.isActive)
        #expect(storage.value == "boot-1")

        fake.readable = false
        setOption(false)
        #expect(fake.uninstallCalls == 0)
        #expect(storage.value == "boot-1")
        #expect(fake.installed)
        // The entry is (probably) still there: Hyper keeps working rather than a dead F18, the guardian keeps
        // running.
        #expect(controller.isActive)
        #expect(hooks.guardianRunning)
        #expect(controller.lastError == nil)
        #expect(hooks.scheduled.count == 1)

        fake.readable = true
        hooks.runScheduled()
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
        #expect(storage.value == nil)
        #expect(!controller.isActive)
        #expect(!hooks.guardianRunning)
        controller.stop()
    }

    @Test func failedReadWhileTurningOnShowsAnError() {
        fake.readable = false
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(fake.installCalls == 0)
        #expect(!controller.isActive)
        #expect(controller.lastError == HyperkeyController.unreadableMessage)

        fake.readable = true
        hooks.runScheduled()
        #expect(fake.installCalls == 1)
        #expect(controller.isActive)
        #expect(controller.lastError == nil)
        controller.stop()
    }

    @Test func retriesStopAfterTheLastDelay() {
        fake.readable = false
        setOption(true)
        let controller = makeController()
        controller.start()
        var delays: [TimeInterval] = []
        while let next = hooks.scheduled.first {
            delays.append(next.delay)
            hooks.runScheduled()
        }
        #expect(delays == HyperkeyController.retryDelays)

        // Retry starts over.
        controller.refresh()
        #expect(hooks.scheduled.first?.delay == HyperkeyController.retryDelays[0])
        controller.stop()
    }

    // MARK: Tap and session

    @Test func waitsForTheKeyboardTap() {
        tap.send(false)
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(fake.installCalls == 0)
        #expect(controller.lastError == HyperkeyController.waitingForTapMessage)
        #expect(interceptor.hyperkey == nil)

        tap.send(true)
        #expect(fake.installCalls == 1)
        #expect(controller.isActive)
        #expect(controller.lastError == nil)

        // The tap stops (Accessibility revoked): Caps Lock must not stay a dead F18.
        tap.send(false)
        #expect(fake.uninstallCalls == 1)
        #expect(!controller.isActive)
        #expect(controller.lastError == HyperkeyController.waitingForTapMessage)
        controller.stop()
    }

    @Test func sessionSwitchRemovesAndRestores() {
        setOption(true)
        let controller = makeController()
        controller.start()
        controller.setSessionActive(false)
        #expect(!fake.installed)
        #expect(controller.lastError == nil)
        #expect(!hooks.guardianRunning)
        controller.setSessionActive(true)
        #expect(fake.installed)
        #expect(fake.installCalls == 2)
        #expect(hooks.guardianRunning)
        controller.stop()
    }

    // MARK: Someone else's entry

    @Test func usesSomeoneElsesEntryAndLeavesIt() {
        fake.installed = true // e.g. a hidutil line in a Hammerspoon setup
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(fake.installCalls == 0)
        #expect(controller.isActive)
        #expect(interceptor.hyperkey != nil)
        #expect(!hooks.guardianRunning) // not skey's entry: nothing to guard

        // Wake and keyboard connections do not rewrite someone else's entry.
        controller.refresh()
        hooks.connectKeyboard()
        #expect(fake.installCalls == 0)

        setOption(false)
        #expect(fake.uninstallCalls == 0)
        #expect(fake.installed)
        #expect(interceptor.hyperkey == nil)
        controller.stop()
        #expect(fake.uninstallCalls == 0)
    }

    // MARK: Re-applying

    @Test func refreshReinstallsAMissingRemap() {
        setOption(true)
        let controller = makeController()
        controller.start()
        fake.installed = false // reset behind skey's back
        controller.refresh()
        #expect(fake.installCalls == 2)
        #expect(controller.isActive)
        #expect(storage.value == "boot-1")
        controller.stop()
    }

    @Test func wakeAndKeyboardConnectionRewriteOwnEntry() {
        // input-hyperkey#4: a present entry may not reach every keyboard; writing it again pushes it to all.
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(fake.installCalls == 1)

        controller.refresh() // wake, Retry
        #expect(fake.installCalls == 2)

        hooks.connectKeyboard()
        #expect(fake.installCalls == 3)
        #expect(controller.isActive)

        // A failed re-write of a present entry is only logged: the entry is still in place.
        fake.installResult = .failed("hidutil did not finish within 3 s")
        hooks.connectKeyboard()
        #expect(controller.isActive)
        #expect(controller.lastError == nil)

        // With the option off nothing is read or written.
        fake.installResult = .installed
        setOption(false)
        let reads = fake.readCalls
        hooks.connectKeyboard()
        #expect(fake.readCalls == reads)
        #expect(fake.installCalls == 4)

        controller.stop()
        #expect(hooks.keyboardsStopped)
    }

    @Test func selfHealRecordsTheEntryItAdds() {
        // input-hyperkey#6 / app-commands#2: someone else's entry was used, then removed by its owner; the
        // self-heal adds skey's own, which must be removed at quit.
        fake.installed = true
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(storage.value == nil)

        fake.installed = false
        interceptor.onCapsLockWhileHyperkey?()
        #expect(fake.installCalls == 1)
        #expect(storage.value == "boot-1")
        #expect(hooks.guardianRunning)

        controller.stop()
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
    }

    @Test func selfHealRewritesSomeoneElsesEntryWithoutTakingIt() {
        fake.installed = true
        setOption(true)
        let controller = makeController()
        controller.start()
        interceptor.onCapsLockWhileHyperkey?()
        #expect(fake.installCalls == 1) // pushed again: it was not in effect
        #expect(storage.value == nil)

        // Rate limit: a second Caps Lock right after does nothing.
        interceptor.onCapsLockWhileHyperkey?()
        #expect(fake.installCalls == 1)

        controller.stop()
        #expect(fake.uninstallCalls == 0)
        #expect(fake.installed)
    }

    @Test func failedSelfHealIsReported() {
        setOption(true)
        let controller = makeController()
        controller.start()
        fake.installResult = .refused("Caps Lock is already remapped by another key mapping.")
        interceptor.onCapsLockWhileHyperkey?()
        #expect(controller.lastError == "Caps Lock is already remapped by another key mapping.")
        #expect(controller.isActive) // skey's entry is still there
        controller.stop()
    }

    // MARK: Power off

    @Test func powerOffRemovesTheRemapAndACancelledLogoutRestoresIt() {
        // input-hyperkey#7.
        setOption(true)
        let controller = makeController()
        controller.start()
        controller.prepareForPowerOff()
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
        #expect(!controller.isActive)
        #expect(!hooks.guardianRunning)
        #expect(storage.value == nil)

        // Still running a minute later: the logout was cancelled.
        #expect(hooks.scheduled.first?.delay == HyperkeyController.powerOffRestoreDelay)
        hooks.runScheduled()
        #expect(fake.installed)
        #expect(controller.isActive)
        #expect(hooks.guardianRunning)
        controller.stop()
    }

    @Test func sessionBecomingActiveEndsPowerOff() {
        setOption(true)
        let controller = makeController()
        controller.start()
        controller.prepareForPowerOff()
        #expect(!fake.installed)
        controller.setSessionActive(true)
        #expect(fake.installed)
        #expect(controller.isActive)
        // The restore timer is void now.
        let installs = fake.installCalls
        hooks.runScheduled()
        #expect(fake.installCalls == installs)
        controller.stop()
    }

    // MARK: Removal

    @Test func stopRemovesOwnRemap() {
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(fake.installed)
        controller.stop()
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
        #expect(!controller.isActive)
        #expect(interceptor.hyperkey == nil)
        #expect(hooks.guardianDismissals >= 1)
        #expect(!hooks.guardianRunning)

        // Stopped: config changes no longer reinstall, delayed work does nothing.
        setOption(false)
        setOption(true)
        hooks.runScheduled()
        #expect(fake.installCalls == 1)
    }

    @Test func failedRemovalAtQuitKeepsTheRecordAndTheGuardian() {
        setOption(true)
        let controller = makeController()
        controller.start()
        fake.uninstallSucceeds = false
        controller.stop()
        #expect(fake.installed)
        #expect(storage.value == "boot-1") // the guardian and the next launch remove it
        #expect(hooks.guardianRunning)
    }

    @Test func failedRemovalAtQuitStartsAGuardian() {
        // skey's leftover is found while the mapping cannot be read: no guardian yet.
        storage.value = "boot-1"
        fake.installed = true
        fake.readable = false
        setOption(true)
        let controller = makeController()
        controller.start()
        #expect(!hooks.guardianRunning)
        fake.uninstallSucceeds = false
        controller.stop()
        #expect(hooks.guardianRunning) // it removes the entry once skey has exited
        #expect(storage.value == "boot-1")
    }

    @Test func failedRemovalKeepsHyperWorkingAndRetries() {
        setOption(true)
        let controller = makeController()
        controller.start()
        fake.uninstallSucceeds = false
        setOption(false)
        #expect(fake.installed)
        #expect(controller.isActive) // not a dead F18 while the entry stays
        #expect(storage.value == "boot-1")
        #expect(hooks.guardianRunning)

        fake.uninstallSucceeds = true
        hooks.runScheduled()
        #expect(!fake.installed)
        #expect(!controller.isActive)
        #expect(storage.value == nil)
        #expect(!hooks.guardianRunning)
        controller.stop()
    }

    // MARK: Pure reconcile

    @Test func performChangesNothingWhenTheMappingIsUnreadable() {
        storage.value = "boot-1"
        fake.installed = true
        fake.readable = false
        let ownership = storage.ownership(boot: "boot-1")
        for wanted in [true, false] {
            let outcome = HyperkeyController.perform(.init(wanted: wanted, push: .ownEntry),
                                                     remapper: fake.remapper, ownership: ownership)
            #expect(outcome == .unknown)
        }
        #expect(storage.value == "boot-1")
        #expect(fake.installCalls == 0)
        #expect(fake.uninstallCalls == 0)
    }

    @Test func removeOwnRemapNeedsTheRecord() {
        fake.installed = true
        #expect(HyperkeyController.removeOwnRemap(remapper: fake.remapper, ownership: storage.ownership(boot: "boot-1")))
        #expect(fake.uninstallCalls == 0) // not skey's

        storage.value = "boot-1"
        #expect(HyperkeyController.removeOwnRemap(remapper: fake.remapper, ownership: storage.ownership(boot: "boot-1")))
        #expect(fake.uninstallCalls == 1)
        #expect(storage.value == nil)
    }
}

@Suite("Hyperkey controller threading")
@MainActor
struct AppCoreHyperkeyThreadingTests {
    @Test func remapperRunsOffTheMainThread() async throws {
        // threading-safety#5: no hidutil on the main thread; results are published on main.
        let fake = FakeRemapper()
        let hooks = FakeHyperkeyHooks()
        let storage = LockedStorage()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("skey-app-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("config.json")
        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        var config = store.config
        config.hyperkey.capsLockToHyper = true
        store.config = config

        let environment = HyperkeyController.Environment(
            remapper: fake.remapper,
            ownership: storage.ownership(boot: "boot-1"),
            executor: .serialQueue(label: "dev.skey.tests.hyperkey"),
            guardian: hooks.guardian,
            keyboards: hooks.keyboards
        )
        let interceptor = KeyboardInterceptor()
        let controller = HyperkeyController(store: store, interceptor: interceptor, environment: environment)
        controller.start()
        #expect(!controller.isActive) // the work is still on the queue

        for _ in 0..<200 where !controller.isActive {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(controller.isActive)
        #expect(fake.installCalls == 1)
        #expect(hooks.guardianRunning)

        controller.stop() // waits for the queue
        #expect(fake.uninstallCalls == 1)
        #expect(!fake.installed)
        #expect(storage.value == nil)
        #expect(fake.callsOnMain == 0)
    }
}

/// `MemoryStorage` that can be used from the work queue.
final class LockedStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    var value: String? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func ownership(boot: String?) -> RemapOwnership {
        RemapOwnership(
            load: { self.value },
            save: { newValue in
                self.lock.lock()
                self.stored = newValue
                self.lock.unlock()
            },
            currentBootSession: boot
        )
    }
}
