import AppKit
import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Window switcher: one label per visible window (all apps, current Space, all displays); typing it focuses that
/// window. Over the Mission Control overview it labels the thumbnails and desktop tiles instead.
/// Behavior in docs/ARCHITECTURE.md ("Window switcher", "Mission Control"). Main thread.
public final class WindowMode: Mode {
    public let kind: ModeKind = .windows
    public var finish: () -> Void = {}
    public var switchMode: (ModeKind) -> Void = { _ in }

    /// The system services the window switcher uses; tests pass fakes (no window list, no AX, no panels).
    struct Environment {
        var pointer: ModePointer
        var overlay: WindowOverlayDrawing
        /// `WindowCatalog.visibleWindows` (completion on main, exactly once unless cancelled).
        var listWindows: (_ completion: @escaping ([WindowInfo]) -> Void) -> Void
        /// `WindowCatalog.cancel`.
        var cancelListing: () -> Void
        /// `WindowCatalog.focus` (AX and window server calls; called on main after the event tap callback).
        var focusWindow: (WindowInfo) -> Bool
        /// Whether the Mission Control overview is showing (`MissionControl.snapshot() != nil`), read off the main
        /// thread; completion on main.
        var checkMissionControl: (_ completion: @escaping (Bool) -> Void) -> Void
        /// `MissionControl.settledSnapshot` (completion on main).
        var settledMissionControl: (_ completion: @escaping ([MissionControlTarget]?) -> Void) -> Void
        /// Selects a Mission Control item: `MissionControl.press` off the main thread, else a left click at its
        /// center.
        var pressMissionControl: (MissionControlTarget) -> Void
        /// Notices Mission Control opening over the window labels (normal path).
        var missionControlWatch: ModeMissionControlWatch
        /// Screen frames, CG global.
        var screens: () -> [CGRect]
        var playSound: (ModeSound) -> Void

        static func system(catalog: WindowCatalog, mouse: MouseController, overlay: OverlayManager) -> Environment {
            Environment(
                pointer: mouse,
                overlay: overlay,
                listWindows: { completion in catalog.visibleWindows(completion: completion) },
                cancelListing: { catalog.cancel() },
                focusWindow: { WindowCatalog.focus($0) },
                checkMissionControl: { completion in
                    WindowMode.missionControlQueue.async {
                        let showing = MissionControl.snapshot() != nil
                        DispatchQueue.main.async { completion(showing) }
                    }
                },
                settledMissionControl: { completion in MissionControl.settledSnapshot(completion: completion) },
                pressMissionControl: { target in
                    // AXPress on the Dock can take a while: off the event tap and off the main thread.
                    WindowMode.missionControlQueue.async {
                        guard !MissionControl.press(target) else { return }
                        DispatchQueue.main.async {
                            Log.modes.info("Mission Control press failed; clicking the item instead")
                            mouse.click(at: CGPoint(x: target.frame.midX, y: target.frame.midY))
                        }
                    }
                },
                missionControlWatch: .system(),
                screens: { NSScreen.screens.map { ScreenGeometry.cgFrame(of: $0) } },
                playSound: ModeSounds.play
            )
        }
    }

    private enum Phase {
        case idle
        /// Mission Control check (AX, off the event tap) in flight; letters and Backspace are buffered.
        case preparing
        /// `WindowCatalog` listing in flight; letters and Backspace are buffered.
        case loading
        case showing
        /// Waiting for the Mission Control overview to settle; letters and Backspace are buffered.
        case missionControlLoading
        case missionControl

        /// Labels over the Mission Control overview (or waiting for it to settle).
        var isMissionControl: Bool { self == .missionControlLoading || self == .missionControl }
    }

    private let configStore: ConfigStore
    private let env: Environment

    private var isActive = false
    private var phase: Phase = .idle
    /// Bumped on activation and deactivation; async results of an old session are dropped.
    private var token = 0

    private var config = WindowsConfig()
    private var playSounds = false
    private var session = WindowLabelSession(alphabet: WindowsConfig().normalizedAlphabet)
    private var items: [WindowLabelModel] = []
    private var windows: [WindowInfo] = []
    private var missionControlTargets: [MissionControlTarget] = []

    private var loadingHUDVisible = false
    private var loadingHUDWork: DispatchWorkItem?
    private var spaceObserver: NSObjectProtocol?
    /// Mission Control path: polls for the overview closing.
    private var missionControlWatch: Timer?
    private var missionControlPollInFlight = false

    private static let loadingHUDDelay: TimeInterval = 0.15
    private static let missionControlPollInterval: TimeInterval = 0.1
    /// Mission Control reads and presses (AX calls to the Dock) run here, never on the event tap callback.
    private static let missionControlQueue = DispatchQueue(label: "dev.skey.windows.mission-control",
                                                           qos: .userInteractive)

    public convenience init(configStore: ConfigStore, catalog: WindowCatalog = WindowCatalog(),
                            mouse: MouseController = .shared, overlay: OverlayManager = .shared) {
        self.init(configStore: configStore, environment: .system(catalog: catalog, mouse: mouse, overlay: overlay))
    }

    init(configStore: ConfigStore, environment: Environment) {
        self.configStore = configStore
        self.env = environment
    }

    deinit {
        missionControlWatch?.invalidate()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }

    public func activate() {
        if isActive { deactivate() }
        let snapshot = configStore.config
        config = snapshot.windows
        playSounds = snapshot.general.playSounds
        session = WindowLabelSession(alphabet: config.normalizedAlphabet)
        items = []
        windows = []
        missionControlTargets = []
        loadingHUDVisible = false
        isActive = true
        token &+= 1
        observeSpaceChanges()

        phase = .preparing
        scheduleLoadingHUD()
        let t = token
        env.checkMissionControl { [weak self] missionControl in
            guard let self, self.isActive, self.token == t, self.phase == .preparing else { return }
            if missionControl {
                self.startMissionControl()
            } else {
                self.startListing()
            }
        }
    }

    public func deactivate() {
        guard isActive else { return }
        isActive = false
        token &+= 1
        if phase == .loading { env.cancelListing() }
        phase = .idle
        loadingHUDWork?.cancel()
        loadingHUDWork = nil
        loadingHUDVisible = false
        missionControlWatch?.invalidate()
        missionControlWatch = nil
        missionControlPollInFlight = false
        env.missionControlWatch.stop()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        items = []
        windows = []
        missionControlTargets = []
        env.overlay.hideAll()
    }

    public func handle(_ event: KeyEvent) -> KeyDisposition {
        guard isActive else { return .pass }
        if event.isModifierKey || !event.isDown { return .pass }
        let overOverview = phase.isMissionControl
        let outcome = session.handle(event)
        apply(outcome)
        return Self.disposition(for: outcome, overMissionControl: overOverview)
    }

    /// Every key down is consumed, except Esc over the Mission Control overview: after the labels are gone it
    /// reaches the Dock, which closes the overview too (one Esc, as without skey).
    static func disposition(for outcome: WindowLabelSession.Outcome, overMissionControl: Bool) -> KeyDisposition {
        outcome == .exit && overMissionControl ? .pass : .consume
    }

    // MARK: - Window list

    private func startListing() {
        phase = .loading
        watchForMissionControl()
        let t = token
        env.listWindows { [weak self] found in
            guard let self, self.isActive, self.token == t, self.phase == .loading else { return }
            self.listingFinished(found)
        }
    }

    /// The window labels are drawn above Mission Control (the panels are `.stationary`): when the overview opens over
    /// them (trackpad swipe, F3, a hot corner), the switcher restarts, which takes the Mission Control path.
    private func watchForMissionControl() {
        let t = token
        env.missionControlWatch.start { [weak self] in
            guard let self, self.isActive, self.token == t, self.phase == .loading || self.phase == .showing else {
                return
            }
            Log.modes.info("Window switcher: Mission Control opened, labeling the overview instead")
            self.switchMode(.windows)
        }
    }

    private func listingFinished(_ found: [WindowInfo]) {
        hideLoadingHUD()
        guard !found.isEmpty else {
            end(flash: "No windows")
            return
        }
        windows = found
        items = WindowSwitcherLayout.items(windows: found, screens: env.screens(), alphabet: config.normalizedAlphabet)
        phase = .showing
        show()
    }

    // MARK: - Mission Control

    private func startMissionControl() {
        phase = .missionControlLoading
        hideLoadingHUD() // nothing is drawn over the overview but the labels
        startMissionControlWatch()
        let t = token
        env.settledMissionControl { [weak self] targets in
            guard let self, self.isActive, self.token == t, self.phase == .missionControlLoading else { return }
            self.missionControlSettled(targets)
        }
    }

    private func missionControlSettled(_ targets: [MissionControlTarget]?) {
        guard let targets else {
            end() // Mission Control closed meanwhile
            return
        }
        guard !targets.isEmpty else {
            end(flash: "No windows")
            return
        }
        let entries = targets.map { MissionControlEntry(kind: $0.kind, title: $0.title, frame: $0.frame) }
        let order = WindowSwitcherLayout.missionControlOrder(entries)
        missionControlTargets = order.map { targets[$0] }
        items = WindowSwitcherLayout.missionControlItems(order.map { entries[$0] },
                                                         alphabet: config.normalizedAlphabet)
        phase = .missionControl
        show()
    }

    /// While in the Mission Control path, ends the mode as soon as the overview is gone, so labels never stay
    /// behind. The AX read runs off the main thread (the Dock may be slow to answer).
    private func startMissionControlWatch() {
        missionControlWatch?.invalidate()
        let timer = Timer(timeInterval: Self.missionControlPollInterval, repeats: true) { [weak self] _ in
            self?.pollMissionControl()
        }
        timer.tolerance = Self.missionControlPollInterval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        missionControlWatch = timer
    }

    private func pollMissionControl() {
        guard isActive, phase == .missionControlLoading || phase == .missionControl else {
            missionControlWatch?.invalidate()
            missionControlWatch = nil
            return
        }
        guard !missionControlPollInFlight else { return }
        missionControlPollInFlight = true
        let t = token
        env.checkMissionControl { [weak self] showing in
            guard let self, self.token == t else { return }
            self.missionControlPollInFlight = false
            guard self.isActive, !showing else { return }
            self.end()
        }
    }

    // MARK: - Keys

    private func apply(_ outcome: WindowLabelSession.Outcome) {
        switch outcome {
        case .none:
            break
        case .redraw:
            redraw()
        case .noMatch:
            if playSounds { env.playSound(.noMatch) }
        case .exit:
            end()
        case .select(let index, let shift):
            select(index, shift: shift)
        }
    }

    private func select(_ index: Int, shift: Bool) {
        switch phase {
        case .missionControl:
            guard missionControlTargets.indices.contains(index) else { return }
            let target = missionControlTargets[index]
            let env = self.env
            end()
            env.pressMissionControl(target)
        case .showing:
            guard windows.indices.contains(index), items.indices.contains(index) else { return }
            let window = windows[index]
            let anchor = items[index].anchor
            let moveCursor = WindowSwitcherLayout.movesCursor(setting: config.moveCursorToWindow, shift: shift)
            let env = self.env
            end() // the overlay is gone before the window comes forward
            // Focusing makes AX and window server calls: after the event tap callback has returned.
            DispatchQueue.main.async {
                if env.focusWindow(window) {
                    if moveCursor { env.pointer.move(to: anchor) }
                } else {
                    Log.modes.info("Could not focus window \(window.windowID) of \(window.appName, privacy: .public)")
                    env.overlay.flashHUD("Could not focus \(window.appName)", duration: 1.0, screenPoint: nil)
                }
            }
        case .idle, .preparing, .loading, .missionControlLoading:
            break
        }
    }

    // MARK: - UI

    /// First draw after loading: replays the keys typed meanwhile, then shows the labels (unless a buffered label
    /// already chose a window).
    private func show() {
        let outcome = session.setLabels(items.map(\.label))
        if case .select = outcome {
            apply(outcome)
        } else {
            redraw()
        }
    }

    private func redraw() {
        guard isActive, phase == .showing || phase == .missionControl else { return }
        env.overlay.showWindows(WindowOverlayState(items: items, typed: session.typed,
                                                   fontSize: WindowSwitcherLayout.fontSize(config.fontSize),
                                                   showTitles: config.showTitles))
    }

    private func scheduleLoadingHUD() {
        let t = token
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.token == t,
                  self.phase == .preparing || self.phase == .loading else { return }
            self.loadingHUDVisible = true
            self.env.overlay.showHUD("Loading…", screenPoint: nil)
        }
        loadingHUDWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadingHUDDelay, execute: work)
    }

    private func hideLoadingHUD() {
        loadingHUDWork?.cancel()
        loadingHUDWork = nil
        if loadingHUDVisible {
            loadingHUDVisible = false
            env.overlay.hideHUD()
        }
    }

    /// A Space switch makes every label wrong (other windows, or the overview is gone): end the mode.
    private func observeSpaceChanges() {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isActive else { return }
            self.end()
        }
    }

    // MARK: - Ending

    private func end(flash text: String? = nil) {
        deactivate()
        finish()
        if let text { env.overlay.flashHUD(text, duration: 1.0, screenPoint: nil) }
    }
}

/// Overlay operations of the window switcher (`ModeOverlayDrawing` plus the window labels, same semantics as
/// `OverlayManager`).
protocol WindowOverlayDrawing: ModeOverlayDrawing {
    func showWindows(_ state: WindowOverlayState)
}

extension OverlayManager: WindowOverlayDrawing {}
