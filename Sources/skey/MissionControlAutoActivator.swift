import Combine
import Foundation
import SkeyCore
import SkeyModes
import SkeyPlatform

/// `windows.autoActivateInMissionControl` (default off): opens the window switcher whenever Mission Control opens
/// (docs/ARCHITECTURE.md, "Mission Control").
///
/// - Observes `MissionControl.observeOpening` only while the option is on. The observation needs Accessibility
///   access and the Dock; when it cannot be set up it is retried every `retryInterval`, and it is set up again after
///   Accessibility access comes back (`accessibilityChanged`), since AX observers do not survive a revocation.
/// - On opening: nothing while skey is disabled, the keyboard tap is not running (no key would reach the mode) or
///   Secure Input is on (the mode would be refused with a "Secure input is on" HUD over Mission Control and close
///   the active mode; the user asked skey for nothing), or when the window switcher is already open. Otherwise it waits (off the main thread, at most
///   `overviewWaitLimit`) until `MissionControl.snapshot()` sees the overview, so `WindowMode` takes its Mission
///   Control path, then calls `setMode(.windows, active: true)`.
@MainActor
final class MissionControlAutoActivator {
    static let retryInterval: TimeInterval = 5
    static let overviewPollInterval: TimeInterval = 0.05
    static let overviewWaitLimit: TimeInterval = 0.5

    private let store: ConfigStore
    private let coordinator: ModeCoordinator
    private let interceptor: KeyboardInterceptor
    private var isOn = false
    private var observation: AnyObject?
    private var retryTimer: Timer?
    private var cancellable: AnyCancellable?
    /// Bumped on every opening and when the option turns off, so a stale wait does not activate.
    private var openingGeneration = 0
    /// AX calls to the Dock (0.5 s messaging timeout) stay off the main thread.
    private let pollQueue = DispatchQueue(label: "dev.skey.mission-control-auto", qos: .userInteractive)

    init(store: ConfigStore, coordinator: ModeCoordinator, interceptor: KeyboardInterceptor) {
        self.store = store
        self.coordinator = coordinator
        self.interceptor = interceptor
    }

    func start() {
        guard cancellable == nil else { return }
        // `$config` publishes in willSet: use the emitted value.
        cancellable = store.$config
            .map(\.windows.autoActivateInMissionControl)
            .removeDuplicates()
            .sink { [weak self] on in self?.setOn(on) }
    }

    func stop() {
        cancellable = nil
        setOn(false)
    }

    /// Accessibility access was gained or lost: drop the observation and set it up again when possible.
    func accessibilityChanged() {
        guard isOn else { return }
        observation = nil
        subscribe()
    }

    // MARK: - Observation

    private func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        openingGeneration += 1
        if on {
            Log.modes.info("Window switcher opens with Mission Control")
            subscribe()
        } else {
            observation = nil
            retryTimer?.invalidate()
            retryTimer = nil
        }
    }

    private func subscribe() {
        guard isOn, observation == nil else { return }
        if Permissions.isAccessibilityTrusted {
            observation = MissionControl.observeOpening { [weak self] in
                // Documented to run on main; hop there if it ever does not.
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.missionControlOpened() }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated { self?.missionControlOpened() }
                    }
                }
            }
        }
        if observation == nil {
            scheduleRetry()
        } else {
            retryTimer?.invalidate()
            retryTimer = nil
        }
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        let timer = Timer(timeInterval: Self.retryInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.isOn, self.observation == nil else {
                    self.retryTimer?.invalidate()
                    self.retryTimer = nil
                    return
                }
                self.subscribe()
            }
        }
        timer.tolerance = Self.retryInterval * 0.3
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    // MARK: - Opening

    private func missionControlOpened() {
        guard isOn, shouldActivate() else { return }
        openingGeneration += 1
        let generation = openingGeneration
        let polls = Int((Self.overviewWaitLimit / Self.overviewPollInterval).rounded())
        let interval = Self.overviewPollInterval
        pollQueue.async { [weak self] in
            var showing = MissionControl.snapshot() != nil
            var attempt = 0
            while !showing, attempt < polls {
                attempt += 1
                Thread.sleep(forTimeInterval: interval)
                showing = MissionControl.snapshot() != nil
            }
            guard showing else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.openingGeneration == generation, self.isOn, self.shouldActivate() else { return }
                    Log.modes.info("Mission Control opened: starting the window switcher")
                    self.coordinator.setMode(.windows, active: true)
                }
            }
        }
    }

    private func shouldActivate() -> Bool {
        let config = store.config
        return Self.shouldActivate(
            enabled: config.general.enabled,
            optionOn: config.windows.autoActivateInMissionControl,
            tapRunning: interceptor.isRunning,
            secureInput: Permissions.isSecureInputEnabled,
            activeKind: coordinator.activeKind
        )
    }

    /// Whether an opening of Mission Control starts the window switcher. Pure.
    nonisolated static func shouldActivate(enabled: Bool, optionOn: Bool, tapRunning: Bool, secureInput: Bool,
                                           activeKind: ModeKind?) -> Bool {
        enabled && optionOn && tapRunning && !secureInput && activeKind != .windows
    }
}
