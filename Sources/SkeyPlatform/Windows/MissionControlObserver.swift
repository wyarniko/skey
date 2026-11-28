import AppKit
import ApplicationServices
import Foundation
import SkeyCore

/// `MissionControl.observeOpening`: an AXObserver on the Dock for its private Exposé notifications, plus an
/// exit watchdog. Lives on the main thread; the watchdog polls `MissionControl.snapshot()` on a private queue.
///
/// Host restarts (`killall Dock`, a crash): the Dock and WindowManager are LSUIElement apps, for which NSWorkspace
/// posts no launch or terminate notifications, so the observer watches `NSWorkspace.runningApplications` with KVO
/// (which covers every app) and `HostRestartTracker` decides when to drop the registration on the dead process and
/// when to register on the new one.
final class MissionControlObserver {
    private enum State {
        case closed
        /// A notification came; waiting for the overview's tree.
        case opening
        /// `onOpen` was called; waiting for Mission Control to close.
        case open
    }

    /// How long the tree may take to appear after the notification, and the polling intervals.
    static let openWait: TimeInterval = 2.0
    static let openPoll: TimeInterval = 0.05
    static let exitPoll: TimeInterval = 0.1
    /// Dock restart: wait before re-subscribing, retry this many times.
    static let resubscribeDelay: TimeInterval = 0.5
    static let resubscribeAttempts = 20

    private let onOpen: () -> Void
    private let id: Int
    private var observer: AXObserver?
    private var observedApp: AXUIElement?
    private var notifications: [String] = []
    private var observedHost: MissionControlHost?
    private var state = State.closed
    /// Bumped whenever the watchdog must stop (exit, teardown).
    private let watch = GenerationCounter()
    private var hostTracker = HostRestartTracker()
    /// KVO on `NSWorkspace.runningApplications`: host restarts.
    private var runningApplications: NSKeyValueObservation?
    /// Bumped when a re-subscribe series starts, so an older series stops.
    private var resubscribeSeries = 0
    private let pollQueue = DispatchQueue(label: "dev.skey.missioncontrol.watchdog", qos: .userInitiated)

    init?(onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        id = Self.registry.add()
        guard subscribe() else {
            Self.registry.remove(id)
            return nil
        }
        Self.registry.set(id, self)
        // The list changes while the main run loop runs in a common mode; hop to main if a change ever comes elsewhere.
        runningApplications = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            if Thread.isMainThread {
                self?.runningApplicationsChanged()
            } else {
                DispatchQueue.main.async { self?.runningApplicationsChanged() }
            }
        }
    }

    deinit {
        Self.registry.remove(id)
        _ = watch.next()
        runningApplications?.invalidate()
        unsubscribe()
    }

    // MARK: - Subscription

    /// Registers the Exposé notifications on the Dock (macOS 27: WindowManager when the Dock refuses them).
    private func subscribe() -> Bool {
        unsubscribe()
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let hosts: [MissionControlHost] = major >= 27 ? [.dock, .windowManager] : [.dock]
        for host in hosts {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: host.bundleIdentifier)
                .first(where: { !$0.isTerminated })?.processIdentifier else { continue }
            var created: AXObserver?
            guard AXObserverCreate(pid, missionControlCallback, &created) == .success, let created else { continue }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, MissionControl.messagingTimeout)
            let refcon = UnsafeMutableRawPointer(bitPattern: id)
            var added: [String] = []
            for name in MissionControl.openNotifications + [MissionControl.exitNotification] {
                if AXObserverAddNotification(created, app, name as CFString, refcon) == .success { added.append(name) }
            }
            guard added.contains(where: MissionControl.openNotifications.contains) else {
                for name in added { AXObserverRemoveNotification(created, app, name as CFString) }
                continue
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
            observer = created
            observedApp = app
            notifications = added
            observedHost = host
            hostTracker.subscribed(pid)
            let list = added.joined(separator: ", ")
            Log.ax.info("Mission Control observer on \(host.bundleIdentifier, privacy: .public) (pid \(pid)): \(list, privacy: .public)")
            return true
        }
        Log.ax.info("Mission Control observer: no host accepted the Exposé notifications")
        return false
    }

    private func unsubscribe() {
        guard let observer else { return }
        if let observedApp {
            for name in notifications { AXObserverRemoveNotification(observer, observedApp, name as CFString) }
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = nil
        observedApp = nil
        notifications = []
    }

    /// An app launched or quit: did the host the notifications are registered on go away, or come back?
    private func runningApplicationsChanged() {
        let host = observedHost ?? .dock
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: host.bundleIdentifier)
            .filter { !$0.isTerminated }
            .map(\.processIdentifier)
        switch hostTracker.update(running: pids) {
        case .none:
            return
        case .lost:
            Log.ax.info("Mission Control observer: \(host.bundleIdentifier, privacy: .public) quit, waiting for it to relaunch")
            dropRegistration(host)
        case .relaunched(let pid):
            Log.ax.info("Mission Control observer: \(host.bundleIdentifier, privacy: .public) relaunched (pid \(pid)), re-subscribing")
            dropRegistration(host)
            resubscribeSeries += 1
            resubscribe(attempt: 1, series: resubscribeSeries)
        }
    }

    /// The host quit: stop the watchdog and drop the notifications registered on the dead process.
    private func dropRegistration(_ host: MissionControlHost) {
        _ = watch.next()
        state = .closed
        unsubscribe()
        HostProcess.forget(host)
    }

    /// A relaunched Dock needs a moment before its AX element accepts notifications.
    private func resubscribe(attempt: Int, series: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resubscribeDelay) { [weak self] in
            guard let self, series == self.resubscribeSeries, self.observer == nil else { return }
            if self.subscribe() { return }
            if attempt < Self.resubscribeAttempts {
                self.resubscribe(attempt: attempt + 1, series: series)
            } else {
                Log.ax.info("Mission Control observer: the relaunched host refused the Exposé notifications")
            }
        }
    }

    // MARK: - Notifications and watchdog

    fileprivate func handle(_ notification: String) {
        if notification == MissionControl.exitNotification {
            _ = watch.next()
            state = .closed
            return
        }
        guard MissionControl.openNotifications.contains(notification), state == .closed else { return }
        state = .opening
        let gen = watch.next()
        let watch = self.watch
        pollQueue.async { [weak self] in
            // Wait for the tree (it exists only once the overview is fully shown).
            let end = ProcessInfo.processInfo.systemUptime + Self.openWait
            var opened = false
            while watch.current == gen, ProcessInfo.processInfo.systemUptime < end {
                if MissionControl.snapshot() != nil { opened = true; break }
                Thread.sleep(forTimeInterval: Self.openPoll)
            }
            guard watch.current == gen else { return }
            DispatchQueue.main.async {
                guard let self, watch.current == gen, self.state == .opening else { return }
                if opened {
                    self.state = .open
                    self.onOpen()
                    self.watchForExit(gen)
                } else {
                    self.state = .closed
                }
            }
        }
    }

    /// Polls until the tree is gone, then re-arms (AXExposeExit can be missed, e.g. on a Space switch).
    private func watchForExit(_ gen: Int) {
        let watch = self.watch
        pollQueue.async { [weak self] in
            while watch.current == gen, MissionControl.snapshot() != nil {
                Thread.sleep(forTimeInterval: Self.exitPoll)
            }
            DispatchQueue.main.async {
                guard let self, watch.current == gen else { return }
                self.state = .closed
            }
        }
    }

    // MARK: - Registry

    /// Maps the AXObserver refcon (an integer id, never a pointer to a possibly freed object) to live observers.
    fileprivate static let registry = Registry()

    fileprivate final class Registry: @unchecked Sendable {
        private struct Weak { weak var observer: MissionControlObserver? }
        private let lock = NSLock()
        private var next = 1
        private var live: [Int: Weak] = [:]

        func add() -> Int {
            lock.lock(); defer { lock.unlock() }
            next += 1
            live[next] = Weak(observer: nil)
            return next
        }

        func set(_ id: Int, _ observer: MissionControlObserver) {
            lock.lock(); defer { lock.unlock() }
            live[id] = Weak(observer: observer)
        }

        func remove(_ id: Int) {
            lock.lock(); defer { lock.unlock() }
            live[id] = nil
        }

        func observer(_ id: Int) -> MissionControlObserver? {
            lock.lock(); defer { lock.unlock() }
            return live[id]?.observer
        }
    }
}

/// When `MissionControlObserver` drops its registration and when it registers again, from the running instances of
/// the host it is registered on, seen at each change of `NSWorkspace.runningApplications`. Pure, for tests.
struct HostRestartTracker: Equatable {
    enum Action: Equatable {
        case none
        /// The host instance the notifications are registered on is gone: drop the registration and wait.
        case lost
        /// A new host instance (pid) is running: drop any registration and re-subscribe (one series per instance).
        case relaunched(pid_t)
    }

    /// pid the notifications are registered on; nil while waiting for the host to come back.
    private(set) var subscribedPid: pid_t?
    /// The instance the last re-subscribe series was for: an instance never gets a second series, so a host that
    /// refuses the notifications is not retried at every app launch or quit.
    private(set) var retriedPid: pid_t?

    mutating func subscribed(_ pid: pid_t) {
        subscribedPid = pid
    }

    /// `running`: pids of the host's running instances now.
    mutating func update(running: [pid_t]) -> Action {
        if let pid = subscribedPid, running.contains(pid) { return .none }
        let wasSubscribed = subscribedPid != nil
        subscribedPid = nil
        if let next = running.first, next != retriedPid {
            retriedPid = next
            return .relaunched(next)
        }
        return wasSubscribed ? .lost : .none
    }
}

/// AXObserver callback (main run loop): routes the notification to the observer registered under the refcon.
private func missionControlCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                    _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let id = Int(bitPattern: refcon)
    MissionControlObserver.registry.observer(id)?.handle(notification as String)
}
