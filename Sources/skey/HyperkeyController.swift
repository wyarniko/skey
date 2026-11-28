import AppKit
import Combine
import Foundation
import SkeyCore
import SkeyPlatform

/// Keeps the Caps Lock → Hyperkey remap (`HyperkeyRemapper`) and the interceptor's hyperkey settings in sync with
/// `config.hyperkey`. Behavior in docs/ARCHITECTURE.md ("Hyperkey"). The General tab shows `isActive` and
/// `lastError`; its Retry button calls `refresh()`.
///
/// - The remap is wanted while `hyperkey.capsLockToHyper` is on, the keyboard tap runs, this login session is the
///   active one and no logout or shutdown is under way. Without the tap nothing would turn F18 into Hyper and Caps
///   Lock would be a dead key (an ad-hoc rebuild loses Accessibility access, for example), and the HID mapping is
///   global, so a user who switches in (fast user switching) would get a dead Caps Lock too.
/// - It is removed when the option is turned off, when skey quits (`stop()`), when the session resigns and on
///   `willPowerOffNotification` (restored if skey still runs `powerOffRestoreDelay` later: the logout was
///   cancelled). At launch with the option off a leftover entry from a crash is removed.
/// - skey's entry is written again (which pushes it to every keyboard) after wake, when a keyboard is connected
///   (`KeyboardConnectionObserver`) and on Retry; and by the self-heal when Caps Lock reaches the tap while the
///   Hyperkey is on (at most every `repairInterval`).
/// - skey only removes an entry it installed itself in this boot session (`RemapOwnership`; a write that could not
///   be read back counts as skey's). A Caps Lock → F18 mapping that was already there (a common Hammerspoon recipe)
///   is used as the Hyperkey while the option is on and left in place otherwise.
/// - While skey's own entry is installed a crash guardian runs (`HyperkeyGuardian`): it removes the entry if skey
///   ends without doing so. It is dismissed after a clean removal.
/// - Every remapper call (hidutil) runs on a private serial queue, never on the main thread; `isActive` and
///   `lastError` are published on main. A read of the mapping that fails changes nothing (no ownership change, no
///   remove or leave decision) and is retried after `retryDelays`, like a failed write. `stop()` is the one call that
///   waits for the queue: at quit the entry must be gone before the process ends.
/// - The interceptor's `hyperkey` is set while the remap is in place; its alone action and tap threshold follow
///   `hyperkey.capsLockAlone` and `general.tapThreshold`, and a change of only those two updates the interceptor
///   without reading the mapping.
@MainActor
final class HyperkeyController: ObservableObject {
    /// True while Caps Lock is remapped and the interceptor treats F18 as Hyper (what the settings show as the
    /// Hyperkey working; the option alone does not say that).
    @Published private(set) var isActive = false
    /// Why the remap could not be installed (or a self-heal re-write failed), or that it waits for the keyboard
    /// tap; nil when fine or off. A preflight refusal is shown as `HyperkeyRemapper` wrote it.
    @Published private(set) var lastError: String?

    nonisolated static let installFailedMessage =
        "Could not remap Caps Lock: macOS did not accept the keyboard mapping. Details are in Console (subsystem dev.skey.app, category input)."
    nonisolated static let waitingForTapMessage =
        "Caps Lock is left unchanged until skey can read keys (Accessibility access)."
    nonisolated static let unreadableMessage =
        "Could not remap Caps Lock: the keyboard mapping could not be read. skey tries again shortly; details are in Console (subsystem dev.skey.app, category input)."

    /// Waits before the automatic retries after a failed read or write; after the last one skey waits for the next
    /// change, wake, keyboard connection or Retry.
    static let retryDelays: [TimeInterval] = [2, 5, 15, 30, 60]
    /// Minimum time between two self-heal re-writes.
    static let repairInterval: TimeInterval = 30
    /// A logout or shutdown that has not ended skey by then was cancelled: the remap comes back.
    static let powerOffRestoreDelay: TimeInterval = 60

    // MARK: - Environment

    /// The HID mapping calls, replaceable in tests. Called on the work queue only.
    struct Remapper {
        var install: () -> HyperkeyRemapper.InstallResult
        /// True when skey's entry is gone (or was never there).
        var uninstall: () -> Bool
        /// Whether Caps Lock → F18 is in the mapping; nil when the mapping could not be read.
        var installedState: () -> Bool?

        static let system = Remapper(
            install: { HyperkeyRemapper.install() },
            uninstall: { HyperkeyRemapper.uninstall() },
            installedState: { HyperkeyRemapper.installedState() }
        )
    }

    /// Where the remapper runs and how its results come back.
    struct Executor {
        /// Runs `work` on the work queue (serial, off the main thread).
        var async: (@escaping () -> Void) -> Void
        /// Runs `work` on the work queue and waits for it (on the queue's thread, not the caller's).
        var sync: (@escaping () -> Void) -> Void
        /// Runs `body` on the main thread later.
        var main: (@escaping @MainActor () -> Void) -> Void
        /// Runs `body` on the main thread after a delay (retries, the power-off restore).
        var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void

        /// A private serial queue; results on the main queue.
        static func serialQueue(label: String = "dev.skey.hyperkey") -> Executor {
            let queue = DispatchQueue(label: label, qos: .userInitiated)
            return Executor(
                async: { work in queue.async { work() } },
                sync: { work in
                    // `queue.sync` would run `work` on the calling (main) thread when the queue is idle.
                    let done = DispatchSemaphore(value: 0)
                    queue.async(qos: .userInteractive, flags: .enforceQoS) {
                        work()
                        done.signal()
                    }
                    done.wait()
                },
                main: { body in
                    DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
                },
                after: { delay, body in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { body() } }
                }
            )
        }
    }

    /// Starts and dismisses the crash guardian (`GuardianProcess`).
    struct Guardian {
        /// Starts it unless it runs.
        var start: @MainActor () -> Void
        /// Ends it without touching the mapping; no-op when none runs.
        var dismiss: @MainActor () -> Void
    }

    /// Keyboard connections (`KeyboardConnectionObserver`).
    struct Keyboards {
        /// Calls back on main for each (debounced) connection.
        var start: @MainActor (@escaping @MainActor () -> Void) -> Void
        var stop: @MainActor () -> Void
    }

    /// Everything outside the controller, replaceable in tests.
    struct Environment {
        var remapper: Remapper
        var ownership: RemapOwnership
        var executor: Executor
        var guardian: Guardian
        var keyboards: Keyboards

        /// hidutil on a private queue, the `UserDefaults` ownership record, the guardian process, IOKit keyboard
        /// notifications.
        @MainActor
        static func system() -> Environment {
            let guardian = GuardianProcess()
            let keyboards = KeyboardConnectionObserver()
            return Environment(
                remapper: .system,
                ownership: .standard,
                executor: .serialQueue(),
                guardian: Guardian(start: { guardian.start() }, dismiss: { guardian.dismiss() }),
                keyboards: Keyboards(
                    start: { onConnect in
                        keyboards.start { MainActor.assumeIsolated { onConnect() } }
                    },
                    stop: { keyboards.stop() }
                )
            )
        }
    }

    /// The config fields this controller follows.
    struct Inputs: Equatable {
        var capsLockToHyper: Bool
        var capsLockAlone: CapsLockAloneAction
        var tapThreshold: TimeInterval

        init(_ config: SkeyConfig) {
            capsLockToHyper = config.hyperkey.capsLockToHyper
            capsLockAlone = config.hyperkey.capsLockAlone
            tapThreshold = config.general.tapThreshold
        }
    }

    // MARK: - State

    private let store: ConfigStore
    private let interceptor: KeyboardInterceptor
    private let environment: Environment

    private var inputs: Inputs
    private var tapRunning = true
    private var sessionActive = true
    /// Between `willPowerOffNotification` and a cancelled logout.
    private var poweringOff = false
    private var tapState: AnyPublisher<Bool, Never>?
    private var started = false
    private var isSubscribing = false
    private var cancellables = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []
    /// Bumped by `start()` and `stop()`: results of work started before are dropped.
    private var generation = 0
    /// A reconcile runs on the work queue; `pendingPush` asks for one more after it (the strongest push asked for
    /// meanwhile).
    private var isReconciling = false
    private var pendingPush: Push?
    /// Bumped when a reconcile starts, so an older scheduled retry does not run.
    private var retryToken = 0
    private var retryAttempt = 0
    private var powerOffToken = 0
    private var loggedForeignEntry = false
    /// Last self-heal re-write (rate limit, see `repairRemap()`).
    private var lastRepair: Date?

    init(store: ConfigStore, interceptor: KeyboardInterceptor) {
        self.store = store
        self.interceptor = interceptor
        self.environment = .system()
        self.inputs = Inputs(store.config)
    }

    /// For tests: fake remapper, ownership storage, executor, guardian and keyboard notifications.
    init(store: ConfigStore, interceptor: KeyboardInterceptor, environment: Environment) {
        self.store = store
        self.interceptor = interceptor
        self.environment = environment
        self.inputs = Inputs(store.config)
    }

    /// Follow whether the keyboard tap runs (`AccessibilityController.$isTapRunning`). Call before `start()`.
    /// Without it the tap is assumed to run.
    func observeTapState(_ publisher: AnyPublisher<Bool, Never>) {
        tapState = publisher
    }

    /// Starts following the config (call once after `ConfigStore.load()`). Removes a leftover remap from a crash
    /// when the option is off.
    func start() {
        guard !started else { return }
        started = true
        generation += 1
        inputs = Inputs(store.config)
        // The publishers deliver their current values while subscribing: record them, then reconcile once.
        isSubscribing = true

        // `$config` publishes in willSet: use the emitted value, not `store.config`.
        store.$config
            .map(Inputs.init)
            .removeDuplicates()
            .sink { [weak self] inputs in
                self?.inputsChanged(inputs)
            }
            .store(in: &cancellables)

        tapState?
            .removeDuplicates()
            .sink { [weak self] running in
                guard let self else { return }
                self.tapRunning = running
                self.reconcile()
            }
            .store(in: &cancellables)

        let center = NSWorkspace.shared.notificationCenter
        let observe: (Notification.Name, @escaping @MainActor (HyperkeyController) -> Void) -> NSObjectProtocol = { name, action in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self)
                }
            }
        }
        workspaceObservers = [
            observe(NSWorkspace.sessionDidResignActiveNotification) { $0.setSessionActive(false) },
            observe(NSWorkspace.sessionDidBecomeActiveNotification) { $0.setSessionActive(true) },
            // The mapping normally survives sleep, but a keyboard may not have it any more: write it again.
            observe(NSWorkspace.didWakeNotification) { $0.refresh() },
            observe(NSWorkspace.willPowerOffNotification) { $0.prepareForPowerOff() },
        ]
        environment.keyboards.start { [weak self] in
            self?.keyboardConnected()
        }

        // A Caps Lock event reaching the tap while the Hyperkey is on means the mapping is not in effect (a set the
        // system ignored, a keyboard that lost it): write it again.
        interceptor.onCapsLockWhileHyperkey = { [weak self] in
            MainActor.assumeIsolated { self?.repairRemap() }
        }

        isSubscribing = false
        reconcile()
    }

    /// Removes the remap (app quit). Waits for the work queue: the entry is gone when this returns, or it could not
    /// be removed and a crash guardian runs that tries again after skey exits.
    func stop() {
        guard started else { return }
        started = false
        generation += 1
        isReconciling = false
        pendingPush = nil
        retryToken += 1
        powerOffToken += 1
        cancellables.removeAll()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
        environment.keyboards.stop()
        interceptor.onCapsLockWhileHyperkey = nil
        setInterceptorHyperkey(nil)

        let remapper = environment.remapper
        let ownership = environment.ownership
        let result = RemovalResult()
        // Behind a reconcile that may still run on the queue.
        environment.executor.sync {
            result.removed = Self.removeOwnRemap(remapper: remapper, ownership: ownership)
        }
        if result.removed {
            environment.guardian.dismiss()
        } else {
            // Make sure a guardian runs: it tries again once skey has exited.
            environment.guardian.start()
            Log.input.error("Could not remove the Caps Lock → F18 remap; the crash guardian tries again after skey exits (a restart also clears it)")
        }
        lastError = nil
    }

    /// Re-checks the mapping now and writes skey's entry again, which pushes it to every keyboard (wake, the Retry
    /// button): installs it when it should be there and is missing. Restarts the automatic retries.
    func refresh() {
        retryAttempt = 0
        reconcile(push: .ownEntry)
    }

    func setSessionActive(_ active: Bool) {
        var changed = sessionActive != active
        sessionActive = active
        if active, poweringOff {
            // Back in an active session after a logout began: it was cancelled.
            poweringOff = false
            powerOffToken += 1
            changed = true
        }
        guard changed else { return }
        Log.input.info("Login session \(active ? "became active" : "resigned"); updating the Caps Lock remap")
        reconcile()
    }

    /// `willPowerOffNotification` (logout, restart, shutdown): removes the remap now, before the system may kill a
    /// slow skey. It comes back if skey still runs `powerOffRestoreDelay` later (or the session becomes active).
    func prepareForPowerOff() {
        guard started, !poweringOff else { return }
        poweringOff = true
        Log.input.info("Logout, restart or shutdown: removing the Caps Lock remap")
        reconcile()
        powerOffToken += 1
        let token = powerOffToken
        environment.executor.after(Self.powerOffRestoreDelay) { [weak self] in
            guard let self, self.started, self.poweringOff, self.powerOffToken == token else { return }
            Log.input.info("skey still runs after a logout or shutdown began (cancelled); restoring the Caps Lock remap")
            self.poweringOff = false
            self.reconcile()
        }
    }

    /// A keyboard was connected: it may not have the mapping yet, so skey's entry is written again.
    func keyboardConnected() {
        guard started else { return }
        Log.input.debug("Keyboard connected; re-checking the Caps Lock remap")
        reconcile(push: .ownEntry)
    }

    // MARK: - Reconciling

    /// What the work queue is asked to do.
    struct Request: Equatable {
        /// The option is on, the tap runs, the session is active and no logout is under way.
        var wanted: Bool
        var push: Push
    }

    /// Whether an entry that is already there is written again.
    enum Push: Int, Comparable {
        /// No: it is used as it is.
        case none
        /// When it is skey's own (wake, keyboard connected, Retry).
        case ownEntry
        /// Whoever installed it (self-heal: Caps Lock reached the tap, so the mapping is not in effect).
        case anyEntry

        static func < (lhs: Push, rhs: Push) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// What one reconcile did.
    enum Outcome: Equatable {
        /// skey wrote its entry and recorded it as its own; `verified` false: written, presence not confirmed.
        case installed(verified: Bool)
        /// An entry is there and used; `owned`: it is skey's. `error`: a self-heal re-write that failed.
        case kept(owned: Bool, error: String?)
        /// Nothing was written; the text is for `lastError`. `retry`: a read or write failure, not a refusal.
        case installFailed(String, retry: Bool)
        /// skey's entry was removed.
        case removed
        /// skey's entry could not be removed; the record stays.
        case removalFailed
        /// Not wanted and nothing of skey's installed: the mapping was left alone.
        case left
        /// The mapping could not be read: nothing was changed.
        case unknown
    }

    /// One reconcile, on the work queue.
    nonisolated static func perform(_ request: Request, remapper: Remapper, ownership: RemapOwnership) -> Outcome {
        let owned = ownership.isOwned
        if !request.wanted && !owned {
            // Nothing of skey's can be installed in this boot, so the mapping is left alone whatever it holds: no
            // read needed. A record from an earlier boot is dropped.
            ownership.clear()
            return .left
        }
        guard let installed = remapper.installedState() else {
            Log.input.error("Could not read the keyboard mapping; the Caps Lock remap is left as it is for now")
            return .unknown
        }
        switch HyperkeyPlan.remap(wanted: request.wanted, isInstalled: installed, ownedBySkey: owned) {
        case .install:
            // Recorded before the write: if skey ends while install runs (a crash after hidutil wrote the entry),
            // the entry is still known as skey's, so the guardian and the next launch remove it. A record without
            // an entry is harmless; it is dropped again when nothing was written.
            ownership.markOwned()
            switch remapper.install() {
            case .installed:
                return .installed(verified: true)
            case .writtenUnverified:
                return .installed(verified: false)
            case .refused(let sentence):
                ownership.clear()
                return .installFailed(sentence, retry: false)
            case .failed(let cause):
                ownership.clear()
                return .installFailed(failureMessage(cause), retry: true)
            }
        case .keep:
            guard request.push == .anyEntry || (request.push == .ownEntry && owned) else {
                return .kept(owned: owned, error: nil)
            }
            let message: String
            switch remapper.install() {
            case .installed, .writtenUnverified:
                return .kept(owned: owned, error: nil)
            case .refused(let sentence):
                message = sentence
            case .failed(let cause):
                message = failureMessage(cause)
            }
            Log.input.error("Writing the Caps Lock remap again failed: \(message, privacy: .public)")
            // The entry is still there. Only the self-heal, which saw that it is not in effect, reports it.
            return .kept(owned: owned, error: request.push == .anyEntry ? message : nil)
        case .remove:
            guard remapper.uninstall() else { return .removalFailed }
            ownership.clear()
            return .removed
        case .leave:
            // Not wanted, and skey's entry is gone (removed by hand): drop the record.
            ownership.clear()
            return .left
        }
    }

    /// Removes skey's own entry; an entry someone else installed stays. True when nothing of skey's is left
    /// installed. Blocking (hidutil): work queue, or a signal handler's queue.
    nonisolated static func removeOwnRemap(remapper: Remapper, ownership: RemapOwnership) -> Bool {
        guard ownership.isOwned else {
            ownership.clear() // a record from an earlier boot, if any
            return true
        }
        guard remapper.uninstall() else { return false }
        ownership.clear()
        Log.input.info("Caps Lock remap removed")
        return true
    }

    /// `removeOwnRemap` with the real remapper and ownership record, for an emergency exit (`TerminationSignals`)
    /// while the main thread hangs. Blocking; any thread.
    @discardableResult
    nonisolated static func removeOwnRemapNow() -> Bool {
        removeOwnRemap(remapper: .system, ownership: .standard)
    }

    nonisolated static func failureMessage(_ reason: String?) -> String {
        guard let reason, !reason.isEmpty else { return installFailedMessage }
        return "Could not remap Caps Lock: \(reason)"
    }

    private var wanted: Bool {
        inputs.capsLockToHyper && tapRunning && sessionActive && !poweringOff
    }

    private func inputsChanged(_ new: Inputs) {
        let old = inputs
        inputs = new
        guard started, !isSubscribing else { return }
        if new.capsLockToHyper == old.capsLockToHyper {
            // Only the alone action or the tap threshold changed: the mapping stays as it is (no read).
            if isActive { enableInterceptor(new) }
            return
        }
        reconcile()
    }

    private func reconcile(push: Push = .none) {
        guard started, !isSubscribing else { return }
        if isReconciling {
            pendingPush = max(pendingPush ?? .none, push)
            return
        }
        run(push)
    }

    private func run(_ push: Push) {
        isReconciling = true
        retryToken += 1
        let request = Request(wanted: wanted, push: push)
        let generation = self.generation
        let remapper = environment.remapper
        let ownership = environment.ownership
        let executor = environment.executor
        executor.async {
            let outcome = Self.perform(request, remapper: remapper, ownership: ownership)
            executor.main { [weak self] in
                guard let self, self.generation == generation else { return }
                self.isReconciling = false
                self.finish(outcome, request: request)
                if let next = self.pendingPush {
                    self.pendingPush = nil
                    self.run(next)
                }
            }
        }
    }

    /// Applies a reconcile's outcome on main: the interceptor, `isActive`, `lastError`, the guardian, retries.
    private func finish(_ outcome: Outcome, request: Request) {
        let settings = inputs
        var retry = false
        switch outcome {
        case .installed(let verified):
            if verified {
                Log.input.info("Caps Lock remapped to F18 (Hyperkey)")
            } else {
                Log.input.notice("Caps Lock → F18 was written but could not be read back; counting it as skey's")
            }
            enableInterceptor(settings)
            lastError = nil
            environment.guardian.start()
        case .kept(let owned, let error):
            if !owned, !loggedForeignEntry {
                loggedForeignEntry = true
                Log.input.info("Caps Lock was already mapped to F18 by someone else; using it and leaving it in place")
            }
            enableInterceptor(settings)
            lastError = error
            if owned {
                environment.guardian.start()
            } else {
                environment.guardian.dismiss()
            }
        case .installFailed(let message, let retryable):
            Log.input.error("Could not remap Caps Lock to F18; the Hyperkey stays off")
            setInterceptorHyperkey(nil)
            lastError = message
            environment.guardian.dismiss()
            retry = retryable
        case .removed, .left:
            setInterceptorHyperkey(nil)
            environment.guardian.dismiss()
            lastError = idleError(settings)
        case .removalFailed:
            // The entry is still there: the interceptor stays as it is (Hyper beats a dead F18), and so does the
            // guardian.
            Log.input.error("Could not remove the Caps Lock → F18 remap; trying again later")
            lastError = idleError(settings)
            retry = true
        case .unknown:
            // Nothing is known: keep the interceptor, the record and the guardian as they are.
            if !request.wanted {
                lastError = idleError(settings)
            } else if !isActive {
                lastError = Self.unreadableMessage
            }
            retry = true
        }
        if retry {
            scheduleRetry(push: request.push)
        } else {
            retryAttempt = 0
        }
    }

    /// Carries `stop()`'s result out of the work queue (written there before the wait ends).
    private final class RemovalResult: @unchecked Sendable {
        var removed = false
    }

    /// `lastError` while the remap is not wanted.
    private func idleError(_ settings: Inputs) -> String? {
        settings.capsLockToHyper && !tapRunning ? Self.waitingForTapMessage : nil
    }

    private func scheduleRetry(push: Push) {
        guard retryAttempt < Self.retryDelays.count else {
            Log.input.error("Caps Lock remap: no more automatic retries until the next change, wake or Retry")
            return
        }
        let delay = Self.retryDelays[retryAttempt]
        retryAttempt += 1
        let token = retryToken
        environment.executor.after(delay) { [weak self] in
            guard let self, self.started, self.retryToken == token else { return }
            self.reconcile(push: push)
        }
    }

    /// Self-heal (docs/ARCHITECTURE.md, "Hyperkey"): writes the mapping again, at most every `repairInterval`. An
    /// entry skey adds this way is recorded as its own.
    private func repairRemap() {
        guard started, isActive else { return }
        if let last = lastRepair, Date().timeIntervalSince(last) < Self.repairInterval { return }
        lastRepair = Date()
        Log.input.notice("Caps Lock reached the keyboard tap while the Hyperkey is on; re-applying the remap")
        reconcile(push: .anyEntry)
    }

    private func enableInterceptor(_ settings: Inputs) {
        setInterceptorHyperkey(.init(aloneAction: settings.capsLockAlone, tapThreshold: settings.tapThreshold))
    }

    /// Assigns only real changes: every assignment resets the interceptor's hyperkey state.
    private func setInterceptorHyperkey(_ value: KeyboardInterceptor.HyperkeySettings?) {
        if interceptor.hyperkey != value {
            interceptor.hyperkey = value
        }
        let active = value != nil
        if isActive != active { isActive = active }
    }
}

/// What `HyperkeyController` does with the HID mapping. Pure.
enum HyperkeyPlan {
    enum Remap: Equatable {
        /// Wanted and missing: install skey's entry.
        case install
        /// Wanted and present (skey's or someone else's): use it.
        case keep
        /// Not wanted, present and skey's: remove it.
        case remove
        /// Not wanted, and missing or someone else's: leave the mapping alone.
        case leave
    }

    /// `wanted`: the option is on, the keyboard tap runs and the session is active.
    static func remap(wanted: Bool, isInstalled: Bool, ownedBySkey: Bool) -> Remap {
        switch (wanted, isInstalled) {
        case (true, false): return .install
        case (true, true): return .keep
        case (false, true): return ownedBySkey ? .remove : .leave
        case (false, false): return .leave
        }
    }
}

/// Remembers that skey installed the Caps Lock → F18 entry in this boot session (the mapping lasts until logout or
/// reboot), so skey only ever removes its own entry: after a crash it is skey's leftover, while one that was there
/// before skey added anything belongs to the user. The crash guardian (`HyperkeyGuardian`, same executable and so
/// the same defaults domain) reads it too. Thread-safe with the `standard` storage.
struct RemapOwnership {
    /// Reads and writes the stored boot session ID (nil = none).
    var load: () -> String?
    var save: (String?) -> Void
    /// This boot's ID; nil when unknown (then any stored record counts).
    var currentBootSession: String?

    /// `UserDefaults.standard` key `hyperkeyRemapBootSession`, boot ID from `kern.bootsessionuuid`.
    static var standard: RemapOwnership {
        let key = "hyperkeyRemapBootSession"
        return RemapOwnership(
            load: { UserDefaults.standard.string(forKey: key) },
            save: { value in
                if let value {
                    UserDefaults.standard.set(value, forKey: key)
                } else {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            },
            currentBootSession: bootSessionID()
        )
    }

    var isOwned: Bool {
        guard let stored = load() else { return false }
        guard let currentBootSession else { return true }
        return stored == currentBootSession
    }

    func markOwned() {
        save(currentBootSession ?? "unknown")
    }

    func clear() {
        if load() != nil { save(nil) }
    }

    /// `kern.bootsessionuuid`, which changes on every boot; nil when it cannot be read.
    static func bootSessionID() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let id = buffer.withUnsafeBufferPointer { pointer in
            pointer.baseAddress.map { String(cString: $0) } ?? ""
        }
        return id.isEmpty ? nil : id
    }
}
