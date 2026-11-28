import AppKit
import CoreGraphics
import Foundation
import SkeyCore
import SkeyPlatform

/// Which app hint and search mode scan, and with which options, for `HintsConfig.displays`.
struct HintScanPlan: Sendable {
    /// Process to scan.
    var pid: pid_t
    var options: ScanOptions
    /// True when `pid` is not the frontmost app (`.withCursor` picked the owner of the topmost window on the
    /// cursor's display). A click on one of its targets activates it.
    var scansOtherApp = false

    /// nil when there is no frontmost app. Main thread (reads the mouse location, the screens and the frontmost
    /// app); the window queries it makes (AX focused window, CGWindowList) can take a few milliseconds, so modes
    /// prefer `prepare`, which runs them on a background queue.
    /// - `.all`: the frontmost app, no display filter.
    /// - `.withFocusedWindow`: the frontmost app, filtered to the display containing its focused window's center
    ///   (no filter when the focused window is unknown).
    /// - `.withCursor`: filtered to the display with the mouse. If the frontmost app owns no window on that display
    ///   and another app owns the topmost window there, that app is scanned instead, without its menu bar
    ///   (the menu bar belongs to the frontmost app).
    static func make(hints: HintsConfig, collectSearchText: Bool = false) -> HintScanPlan? {
        make(hints: hints, collectSearchText: collectSearchText, context: .current(), probe: SystemHintScanProbe())
    }

    /// The decision behind `make`, with the main-thread readings in `context` and the window queries behind
    /// `probe` (called on the caller's thread, only when the display mode needs them). Pure apart from `probe`.
    /// Without any screen there is nothing to filter by, so every display mode scans like `.all`.
    static func make(hints: HintsConfig, collectSearchText: Bool, context: HintScanContext,
                     probe: HintScanProbe) -> HintScanPlan? {
        guard let frontmost = context.frontmost else { return nil }
        var options = ScanOptions(hints)
        options.collectSearchText = collectSearchText
        var plan = HintScanPlan(pid: frontmost, options: options)
        switch hints.displays {
        case .all:
            break
        case .withFocusedWindow:
            if let window = probe.focusedWindowFrame(),
               let screen = HintScanContext.screen(for: window, in: context.screens) {
                plan.options.displayFilter = screen
            }
        case .withCursor:
            guard let screen = context.cursorScreen else { break }
            plan.options.displayFilter = screen
            if let owner = probe.topmostWindowOwner(in: screen), owner != frontmost,
               !probe.hasWindow(of: frontmost, in: screen) {
                plan.pid = owner
                plan.options.includeMenuBar = false
                plan.scansOtherApp = true
            }
        }
        return plan
    }

    /// Outcome of `prepare`.
    enum Preparation {
        /// Scan with this plan.
        case plan(HintScanPlan)
        /// No frontmost app (HUD "No active app").
        case noActiveApp
        /// Mission Control is showing: hand over to the window switcher (`switchMode(.windows)`).
        case missionControl
    }

    /// Serial queue for the window queries of `prepare` (AX and CGWindowList can block for a few ms, or up to
    /// their messaging timeouts when an app or the Dock hangs).
    private static let queue = DispatchQueue(label: "dev.skey.modes.scanplan", qos: .userInteractive)

    /// Asynchronous `make`, safe to start from the event tap callback: reads the main-thread state now, runs
    /// `MissionControl.snapshot()` (when `checkMissionControl`) and the window queries on a background queue and
    /// calls `completion` on the main queue exactly once. Main thread.
    static func prepare(hints: HintsConfig, collectSearchText: Bool = false, checkMissionControl: Bool = true,
                        completion: @escaping (Preparation) -> Void) {
        let context = HintScanContext.current()
        queue.async {
            let result: Preparation
            if checkMissionControl, MissionControl.snapshot() != nil {
                result = .missionControl
            } else if let plan = make(hints: hints, collectSearchText: collectSearchText, context: context,
                                      probe: SystemHintScanProbe()) {
                result = .plan(plan)
            } else {
                result = .noActiveApp
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

/// Main-thread readings `HintScanPlan` decides on.
struct HintScanContext: Equatable, Sendable {
    var frontmost: pid_t?
    /// Mouse location, CG global.
    var mouseLocation: CGPoint
    /// Full frames of the screens (CG global), primary first (NSScreen order).
    var screens: [CGRect]

    init(frontmost: pid_t?, mouseLocation: CGPoint, screens: [CGRect]) {
        self.frontmost = frontmost
        self.mouseLocation = mouseLocation
        self.screens = screens
    }

    /// Reads the frontmost app, the mouse and the screens. Main thread.
    static func current() -> HintScanContext {
        HintScanContext(frontmost: FrontmostApp.processIdentifier,
                        mouseLocation: ScreenGeometry.mouseLocation(),
                        screens: NSScreen.screens.map { ScreenGeometry.cgFrame(of: $0) })
    }

    /// The screen with the mouse (within 1 pt of its edge, like `ScreenGeometry.screen(containing:)`), else the
    /// primary screen; nil without screens.
    var cursorScreen: CGRect? {
        Self.screen(containing: mouseLocation, in: screens) ?? screens.first
    }

    /// The screen containing `point`, accepting points up to 1 pt outside a frame (the cursor can sit on the far
    /// edge, which `CGRect.contains` excludes). nil when no screen is that close.
    static func screen(containing point: CGPoint, in screens: [CGRect]) -> CGRect? {
        screens.first { $0.contains(point) } ?? screens.first { $0.insetBy(dx: -1, dy: -1).contains(point) }
    }

    /// The screen a window belongs to: the one containing its center, else the one it overlaps most; nil when it
    /// overlaps none.
    static func screen(for window: CGRect, in screens: [CGRect]) -> CGRect? {
        let center = CGPoint(x: window.midX, y: window.midY)
        if let screen = screen(containing: center, in: screens) { return screen }
        var best: (screen: CGRect, area: CGFloat)?
        for screen in screens {
            let overlap = screen.intersection(window)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (screen, area) }
        }
        return best?.screen
    }
}

/// The window queries `HintScanPlan` needs. Any thread.
protocol HintScanProbe {
    /// Frame (CG global) of the frontmost app's focused window, nil when unknown.
    func focusedWindowFrame() -> CGRect?
    /// pid of the app owning the frontmost normal window that intersects `rect`, excluding skey.
    func topmostWindowOwner(in rect: CGRect) -> pid_t?
    /// Whether `pid` owns an on-screen normal window that intersects `rect`.
    func hasWindow(of pid: pid_t, in rect: CGRect) -> Bool
}

/// `FocusedElement` and `WindowCatalog`.
struct SystemHintScanProbe: HintScanProbe, Sendable {
    func focusedWindowFrame() -> CGRect? { FocusedElement.focusedWindowFrame() }
    func topmostWindowOwner(in rect: CGRect) -> pid_t? { WindowCatalog.topmostWindowOwner(in: rect) }
    func hasWindow(of pid: pid_t, in rect: CGRect) -> Bool { WindowCatalog.hasWindow(of: pid, in: rect) }
}
