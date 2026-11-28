import AppKit
import Combine
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Routes keyboard events: global hotkeys → mode activation, then the active mode.
///
/// Pipeline for each event from `KeyboardInterceptor` (main thread):
/// 1. If a hotkey recording is pending, deliver the combo to the recorder and consume (see `recordNextCombo`).
/// 2. Feed `HotkeyMatcher`. For each fired action:
///    - disabled (`config.general.enabled == false`) → ignore;
///    - frontmost app is in `ignoredApps` and no mode is active → ignore (event passes through);
///    - the active mode claims the fired combo (`Mode.claimsHotkey`) → ignore; the event goes to the mode;
///    - the fired mode is active → deactivate (toggle off);
///    - activation is blocked (see below) → ignore like a suppressed hotkey, close the active mode, flash a HUD;
///    - another mode is active → deactivate it, activate the new one;
///    - else activate.
///    The matcher's disposition is honored (press-combos are consumed).
/// 3. If a mode is active and the matcher did not consume the event, return `mode.handle(event)`.
/// 4. Else pass.
///
/// Activation (hotkey, menu, URL scheme) is blocked while the keyboard tap is not running (no key would reach
/// the mode) or Secure Event Input is on (keys bypass the tap and would go to the secure field); a HUD says why.
/// While a mode is active the same two conditions are polled every 0.25 s and end the mode with that HUD.
///
/// Rebinds the matcher (bindings, tap threshold, double-tap interval) whenever `ConfigStore.config` changes, and
/// preloads the feedback sounds (`ModeSounds.preload`, outside the tap's callback) once `general.playSounds` is on.
/// Deactivates the active mode when the frontmost application changes
/// (NSWorkspace.didActivateApplicationNotification), unless the new frontmost app is skey itself or the mode
/// tolerates the switch (`AppSwitchTolerant`: continuous or dragging grid, free mode, a hint chain on another app).
/// A pending hotkey recording is cancelled when another app becomes frontmost.
///
/// Handovers (`Mode.switchMode`, docs/ARCHITECTURE.md "Mode handover") go through the same rules as a hotkey
/// switch (`ModeTransition`): no intermediate idle notification, the same activation blockers.
public final class ModeCoordinator {
    public private(set) var activeMode: Mode?
    /// Called on the main thread whenever the active mode changes (nil = idle). Used by the status item.
    public var onActiveModeChange: ((ModeKind?) -> Void)?

    private let configStore: ConfigStore
    private let interceptor: KeyboardInterceptor
    private let matcher = HotkeyMatcher()
    private let recorder = HotkeyRecorder()
    /// Shared by every HintMode / ScrollMode instance (one background queue each, reused).
    private let scanner = AccessibilityScanner()
    private let scrollFinder = ScrollAreaFinder()
    /// HUD for refused / ended activations (the modes draw through the same shared manager).
    private var overlay: OverlayManager { .shared }

    private var configCancellable: AnyCancellable?
    private var workspaceObserver: NSObjectProtocol?
    private var isStarted = false
    /// Key codes of press-combo key downs that fired a hotkey we ignored (disabled / ignored app) and let
    /// through to the app. The matcher still reports their repeats and key up as consumed; they pass too, so
    /// the app never sees a key down without its key up.
    private var passthroughKeys: Set<UInt16> = []
    /// Runs while a mode is active: ends it when the tap stops or Secure Event Input turns on.
    private var inputWatch: Timer?
    private static let inputWatchInterval: TimeInterval = 0.25
    /// The feedback sounds were preloaded (the first time `general.playSounds` was on).
    private var soundsPreloaded = false

    /// Test seams; nil members use the real behavior.
    struct Hooks {
        /// Creates the mode for an activation (default: a fresh HintMode, GridMode, ...).
        var makeMode: ((ModeKind) -> Mode)?
        /// Replaces `activationBlocker()` (tap running, Secure Event Input).
        var activationBlocker: (() -> String?)?
        /// Replaces the HUD flash of refused / ended activations.
        var flashHUD: ((String) -> Void)?
        /// Replaces preloading the feedback sounds (`ModeSounds.preload`, scheduled on the main queue).
        var preloadSounds: (() -> Void)?

        init(makeMode: ((ModeKind) -> Mode)? = nil, activationBlocker: (() -> String?)? = nil,
             flashHUD: ((String) -> Void)? = nil, preloadSounds: (() -> Void)? = nil) {
            self.makeMode = makeMode
            self.activationBlocker = activationBlocker
            self.flashHUD = flashHUD
            self.preloadSounds = preloadSounds
        }
    }

    private let hooks: Hooks
    /// Handovers in progress on the stack (`switchActiveMode` nested inside a mode's `activate()`).
    private var handoverDepth = 0
    private static let maxHandoverDepth = 4

    public convenience init(configStore: ConfigStore, interceptor: KeyboardInterceptor) {
        self.init(configStore: configStore, interceptor: interceptor, hooks: Hooks())
    }

    init(configStore: ConfigStore, interceptor: KeyboardInterceptor, hooks: Hooks) {
        self.configStore = configStore
        self.interceptor = interceptor
        self.hooks = hooks
        recorder.onEnd = { [weak self] in self?.matcher.reset() }
    }

    deinit {
        inputWatch?.invalidate()
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    /// Installs the interceptor handler and starts observing config / app changes. Does not start the tap.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        // @Published emits the current value on subscription (configures the matcher now) and then the new
        // value on every change (in willSet, so the value passed in is the one to use).
        configCancellable = configStore.$config.sink { [weak self] config in
            self?.applyConfig(config)
        }

        interceptor.handler = { [weak self] event in
            self?.handle(event) ?? .pass
        }

        if let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            prewarmHints(app)
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontmostAppChanged(to: app)
        }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        recorder.cancel()
        deactivate()
        interceptor.handler = nil
        configCancellable?.cancel()
        configCancellable = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        workspaceObserver = nil
        matcher.reset()
        passthroughKeys.removeAll()
    }

    /// Activates a mode programmatically (menu items, URL scheme). Same toggle semantics as a hotkey.
    /// Cancels a pending hotkey recording first (the recorder would take every key from the mode).
    /// Refused with a HUD while the keyboard tap is not running or Secure Event Input is on.
    public func toggle(_ kind: ModeKind) {
        recorder.cancel()
        performToggle(kind)
    }

    /// The active mode's kind, nil when idle.
    public var activeKind: ModeKind? { activeMode?.kind }

    /// Command-line / URL `on` and `off`: `active == true` activates `kind` unless it already is the active mode
    /// (switching from another mode like a hotkey would); `false` closes it only when it is the active one.
    public func setMode(_ kind: ModeKind, active: Bool) {
        recorder.cancel()
        perform(.set(kind, on: active, active: activeKind, blocker: activationBlocker()))
    }

    public func deactivate() {
        guard let mode = activeMode else { return }
        activeMode = nil // first, so re-entrant calls (finish from inside deactivate/handle) are no-ops
        stopInputWatch()
        mode.deactivate()
        onActiveModeChange?(nil)
    }

    /// Captures the next hotkey for the settings UI. Consumes keys while recording.
    /// - Non-modifier key down with modifiers → `.press` combo.
    /// - A modifier key pressed and released alone (no other key, no mouse click) within the tap threshold →
    ///   `.tap` with that side-specific key code; a second such tap within the double-tap interval upgrades it
    ///   to `.doubleTap` (so the recorder waits `doubleTapInterval` after a tap before completing).
    /// - Esc with no modifiers → completion(nil) (cancel).
    /// Completion runs on main exactly once. Starting a new recording cancels the previous (completion(nil)).
    public func recordNextCombo(_ completion: @escaping (KeyCombo?) -> Void) {
        recorder.cancel()
        // A mode cannot receive keys while recording, so do not leave one open without input.
        deactivate()
        matcher.reset()
        let general = configStore.config.general
        recorder.begin(tapThreshold: general.tapThreshold, doubleTapInterval: general.doubleTapInterval,
                       completion: completion)
    }

    public func cancelRecording() {
        recorder.cancel()
    }

    // MARK: - Private

    private func applyConfig(_ config: SkeyConfig) {
        matcher.bindings = config.hotkeys.bindings
        matcher.tapThreshold = config.general.tapThreshold
        matcher.doubleTapInterval = config.general.doubleTapInterval
        if config.general.playSounds && !soundsPreloaded {
            soundsPreloaded = true
            preloadSounds()
        }
    }

    /// Loads the feedback sounds now, so the first click (played from inside the tap's callback) does no disk I/O.
    /// Scheduled on the main queue: the config change that turned the sounds on finishes first.
    private func preloadSounds() {
        if let preload = hooks.preloadSounds {
            preload()
        } else {
            DispatchQueue.main.async { ModeSounds.preload() }
        }
    }

    private func handle(_ event: KeyEvent) -> KeyDisposition {
        // 1. Recorder.
        if recorder.isRecording {
            return recorder.handle(event)
        }

        // 2. Hotkeys.
        var output = matcher.process(event)
        var acted = false
        for action in output.fired {
            if hotkeyIsSuppressed() { continue }
            // The active mode uses this combo itself (e.g. grid mode's left ⌥ tap): the event goes to the mode.
            if let mode = activeMode, let combo = configStore.config.hotkeys[action], mode.claimsHotkey(combo) {
                continue
            }
            // A refused activation is ignored like a suppressed hotkey (the HUD explains it).
            if performToggle(ModeKind(action)) { acted = true }
        }
        if !acted && !event.isModifierKey {
            if !output.fired.isEmpty {
                // Every fired hotkey was ignored: the key behaves like a normal key.
                if output.disposition == .consume && event.isDown { passthroughKeys.insert(event.keyCode) }
                output.disposition = .pass
            } else if passthroughKeys.contains(event.keyCode) {
                output.disposition = .pass
                if !event.isDown { passthroughKeys.remove(event.keyCode) }
            }
        }
        if acted {
            // The event that fired the hotkey is not delivered to the (new) mode.
            return output.disposition
        }
        if output.disposition == .consume {
            return .consume
        }

        // 3. Active mode. `mode` keeps the instance alive even if it finishes inside handle().
        if let mode = activeMode {
            return mode.handle(event)
        }
        // 4.
        return .pass
    }

    /// Disabled → every hotkey is ignored. Ignored frontmost app → ignored only while idle
    /// (ignored apps block activation, never deactivation or switching).
    private func hotkeyIsSuppressed() -> Bool {
        let general = configStore.config.general
        if !general.enabled { return true }
        if activeMode == nil && FrontmostApp.isIgnored(general.ignoredApps) { return true }
        return false
    }

    /// Toggle semantics shared by hotkeys and `toggle(_:)`. Closing the active mode is always allowed; activating
    /// or switching is refused while `activationBlocker()` reports a reason (the active mode, which gets no keys
    /// either, is closed and the reason is flashed). Returns false when refused.
    @discardableResult
    private func performToggle(_ kind: ModeKind) -> Bool {
        perform(.toggle(kind, active: activeKind, blocker: activationBlocker()))
    }

    /// Carries out a transition. Returns `transition.acted`.
    @discardableResult
    private func perform(_ transition: ModeTransition) -> Bool {
        switch transition {
        case .none:
            break
        case .close:
            deactivate()
        case .refuse(let reason):
            deactivate() // hides the HUD too, so flash afterwards
            flashHUD(reason)
        case .activate(let kind):
            activate(kind)
        case .replace(let kind):
            if let current = activeMode {
                // Switch: tear the old mode down without an intermediate "idle" notification.
                activeMode = nil
                current.deactivate()
            }
            activate(kind)
        }
        return transition.acted
    }

    private func flashHUD(_ text: String) {
        if let flash = hooks.flashHUD {
            flash(text)
        } else {
            overlay.flashHUD(text)
        }
    }

    /// Why a mode cannot work right now, as HUD text; nil when it can. Cheap enough to poll.
    /// - The keyboard tap is not running: no key would reach the mode (Esc included).
    /// - Secure Event Input is on: keyDown/keyUp bypass the tap and go to the secure field.
    private func activationBlocker() -> String? {
        if let blocker = hooks.activationBlocker { return blocker() }
        if !interceptor.isRunning { return "skey needs Accessibility access" }
        if Permissions.isSecureInputEnabled { return "Secure input is on" }
        return nil
    }

    private func activate(_ kind: ModeKind) {
        let mode = hooks.makeMode?(kind) ?? makeMode(kind)
        mode.finish = { [weak self, weak mode] in
            // Only the mode that is still active may end the session; safe to call from inside handle().
            guard let self, let mode, self.activeMode === mode else { return }
            self.deactivate()
        }
        mode.switchMode = { [weak self, weak mode] next in
            guard let self, let mode, self.activeMode === mode else { return }
            self.switchActiveMode(to: next)
        }
        activeMode = mode
        onActiveModeChange?(kind)
        startInputWatch()
        // May call finish() synchronously (e.g. "No active app"); that notifies nil after `kind`.
        mode.activate()
    }

    /// Secure input can turn on while a mode is active (e.g. a click focuses a password field, or the page
    /// focuses one after a chained click); from then on every key the user types "into the mode" would reach
    /// that field. The tap can also stop (Accessibility revoked). Either way the mode ends with a HUD.
    private func startInputWatch() {
        inputWatch?.invalidate()
        let t = Timer(timeInterval: Self.inputWatchInterval, repeats: true) { [weak self] _ in
            self?.checkInputWatch()
        }
        t.tolerance = Self.inputWatchInterval * 0.2
        RunLoop.main.add(t, forMode: .common)
        inputWatch = t
    }

    private func stopInputWatch() {
        inputWatch?.invalidate()
        inputWatch = nil
    }

    private func checkInputWatch() {
        guard activeMode != nil else {
            stopInputWatch()
            return
        }
        guard let reason = activationBlocker() else { return }
        deactivate() // hides the HUD too, so flash afterwards
        flashHUD(reason)
    }

    /// `Mode.switchMode`: the active mode hands over to `next` (same kind → restart it). Like a hotkey switch: no
    /// intermediate "idle" notification, refused with a HUD while `activationBlocker()` reports a reason (the current
    /// mode ends either way).
    private func switchActiveMode(to next: ModeKind) {
        // A mode handing over from inside its own activate() nests the next activation in this call; modes that
        // kept handing over to each other would recurse without end.
        guard handoverDepth < Self.maxHandoverDepth else {
            Log.modes.error("Mode handover to \(next.rawValue, privacy: .public) refused: too many nested handovers")
            deactivate()
            return
        }
        handoverDepth += 1
        defer { handoverDepth -= 1 }
        perform(.handover(to: next, active: activeKind, blocker: activationBlocker()))
    }

    /// A fresh instance per activation guarantees clean state.
    private func makeMode(_ kind: ModeKind) -> Mode {
        switch kind {
        case .hints: return HintMode(configStore: configStore, scanner: scanner)
        case .scroll: return ScrollMode(configStore: configStore, finder: scrollFinder)
        case .grid: return GridMode(configStore: configStore)
        case .free: return FreeMode(configStore: configStore)
        case .search: return SearchMode(configStore: configStore, scanner: scanner)
        case .windows: return WindowMode(configStore: configStore)
        }
    }

    private func frontmostAppChanged(to app: NSRunningApplication?) {
        let isSelf = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        if let app, !isSelf { prewarmHints(app) }
        // Recordings start from a click in skey's own Settings window. Once another app is frontmost, keys
        // typed there belong to that app: without this, bare keys are swallowed and ⇧+letter is recorded.
        if recorder.isRecording && !isSelf { recorder.cancel() }
        guard let mode = activeMode else { return }
        if isSelf { return }
        // A mode that keeps working across its own clicks (continuous or dragging grid, free mode, a hint chain on
        // an app that was not frontmost) usually caused the switch itself; that must not abort it.
        if let tolerant = mode as? AppSwitchTolerant, tolerant.toleratesAppSwitch { return }
        deactivate()
    }
}

extension ModeCoordinator {
    /// Gets the app's Accessibility tree ready for the first hint or search scan there
    /// (`AccessibilityScanner.prewarm`): skipped for ignored apps and while skey is switched off.
    fileprivate func prewarmHints(_ app: NSRunningApplication) {
        let config = configStore.config
        guard config.general.enabled else { return }
        if let id = app.bundleIdentifier, config.general.ignoredApps.contains(id) { return }
        scanner.prewarm(pid: app.processIdentifier, bundleURL: app.bundleURL, options: ScanOptions(config.hints))
    }
}

/// Modes that must stay active when the frontmost application changes (typically because of their own clicks).
/// Checked when the change arrives, so the answer may depend on the mode's current state.
protocol AppSwitchTolerant: AnyObject {
    var toleratesAppSwitch: Bool { get }
}
