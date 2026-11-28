import AppKit
import ApplicationServices
import Foundation
import SkeyCore

public struct ScanOptions: Sendable {
    public var includeMenuBar: Bool
    public var maxElements: Int
    /// Time budget in seconds; the scan returns what it has when the budget is spent.
    public var timeout: TimeInterval
    public var enableChromiumAccessibility: Bool
    /// Also switch on Gecko's (Firefox, Zen) accessibility tree by setting `AXEnhancedUserInterface` on
    /// the app — Gecko ignores AXManualAccessibility and exposes no web content otherwise. Off here; skey
    /// takes it from `HintsConfig.enableGeckoAccessibility` (on by default). Only used together with
    /// `enableChromiumAccessibility`.
    public var enableGeckoAccessibility = false
    /// Fill `UIElementTarget.title` from AXValue, AXPlaceholderValue or AXHelp for targets that have no
    /// AXTitle or AXDescription. Costs one extra round trip per such target and hint mode never shows
    /// titles, so it is off by default (skey-probe turns it on).
    public var resolveTitles = false
    /// Fill `UIElementTarget.searchText` (search mode). Costs extra attribute reads per target after the walk:
    /// one batch per target (at most 250), the child-text fallback for at most 200, within a soft budget of
    /// 60 ms (`ScanStats.searchTextDuration`); past it the remaining targets keep only AXTitle / AXDescription.
    public var collectSearchText = false
    /// Keep only targets whose visible frame intersects this rect (CG global); windows that do not intersect it
    /// are skipped entirely. nil = no filter. Used for `HintsConfig.displays`.
    public var displayFilter: CGRect?
    /// Diagnostics only (skey-probe `--ignore-occlusion`): walk the app's windows even where other apps'
    /// windows cover them. Hint mode never sets it: covered elements cannot be clicked.
    public var ignoreOtherAppWindows = false

    public init(includeMenuBar: Bool = true, maxElements: Int = 1500, timeout: TimeInterval = 1.0,
                enableChromiumAccessibility: Bool = true) {
        self.includeMenuBar = includeMenuBar
        self.maxElements = maxElements
        self.timeout = timeout
        self.enableChromiumAccessibility = enableChromiumAccessibility
    }

    public init(_ hints: HintsConfig) {
        self.init(includeMenuBar: hints.includeMenuBar, maxElements: hints.maxElements,
                  timeout: hints.scanTimeout, enableChromiumAccessibility: hints.enableChromiumAccessibility)
        enableGeckoAccessibility = hints.enableGeckoAccessibility
    }
}

public struct ScanStats: Sendable, Equatable {
    public var visitedNodes = 0
    public var targets = 0
    public var duration: TimeInterval = 0
    public var timedOut = false
    public var hitElementCap = false
    /// Targets dropped by `ScanOptions.displayFilter`.
    public var filteredOut = 0
    /// Time spent reading search text after the walk (`ScanOptions.collectSearchText`), seconds.
    public var searchTextDuration: TimeInterval = 0
    /// Attribute round trips spent on search text (extra batches, title elements, child text).
    public var searchTextReads = 0
    /// The search-text budget ran out: the remaining targets kept only their names.
    public var searchTextIncomplete = false
    public init() {}
}

/// Finds clickable elements of the frontmost application through the Accessibility API.
///
/// Scope: on-screen windows of the frontmost app on the current Space (focused window first; only the
/// focused window while it is an app-modal panel or alert), open menus / context menus (AXMenu children
/// of the app element, and the open menu of a pop-up or menu button), sheets and popovers inside
/// windows, and — when `includeMenuBar` — the app's AXMenuBar items (descend into a menu bar item's menu
/// only when that item is AXSelected, i.e. its menu is open). Elements hidden behind a window in front
/// (the app's own or another app's) are left out.
///
/// Work runs on a private serial background queue; `completion` is called on the main queue exactly once
/// per scan (with whatever was found if the time budget ran out). A new scan cancels the previous one.
public final class AccessibilityScanner {
    private let queue = DispatchQueue(label: "dev.skey.ax.scanner", qos: .userInteractive)
    private let generation = GenerationCounter()

    public init() {}

    public func scanFrontmostApp(options: ScanOptions, completion: @escaping ([UIElementTarget]) -> Void) {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            let gen = generation.next()
            DispatchQueue.main.async { [self] in
                guard generation.current == gen else { return }
                lastScanStats = ScanStats()
                completion([])
            }
            return
        }
        start(pid: app.processIdentifier, bundleURL: app.bundleURL, options: options, completion: completion)
    }

    /// Same as `scanFrontmostApp` for an explicit process (used by skey-probe and tests).
    public func scanApplication(pid: pid_t, options: ScanOptions,
                                completion: @escaping ([UIElementTarget]) -> Void) {
        let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL
        start(pid: pid, bundleURL: bundleURL, options: options, completion: completion)
    }

    /// Statistics of the last completed scan (for skey-probe / logging).
    public private(set) var lastScanStats = ScanStats()

    /// Cancels the scan in flight; its completion is not called.
    public func cancel() {
        _ = generation.next()
    }

    /// AXUIElementPerformAction(kAXPressAction). Fallback for elements that ignore synthetic clicks.
    @discardableResult
    public func press(_ target: UIElementTarget) -> Bool {
        AXUIElementSetMessagingTimeout(target.element, 0.5)
        let err = AXUIElementPerformAction(target.element, AXName.press as CFString)
        if err != .success { Log.ax.debug("AXPress failed: \(err.rawValue)") }
        return err == .success
    }

    /// Call when an app becomes frontmost, so the first hint scan there finds a ready tree:
    /// - pays the first Accessibility call to the app (20–60 ms connection setup);
    /// - with `enableChromiumAccessibility`, switches the web accessibility tree on as a scan would
    ///   (`AXManualAccessibility`; `AXEnhancedUserInterface` for Gecko with `enableGeckoAccessibility`) and,
    ///   in Chromium apps, reads the focused window's tree down to its web area: Electron builds the web
    ///   tree within about a second of the switch, Chrome only after the first queries, within a few.
    /// Asynchronous, never calls back. Short (at most `WebTreeWarmer.maxNodes` reads): a scan requested
    /// meanwhile runs after it.
    public func prewarm(pid: pid_t, bundleURL: URL?, options: ScanOptions) {
        queue.async {
            guard AXIsProcessTrusted() else { return }  // failed sets would use up the retry attempts
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, AXRead.messagingTimeout)
            WebAccessibility.disableIfNotAllowed(app: app, pid: pid, allowManual: options.enableChromiumAccessibility,
                                                 allowGecko: options.enableGeckoAccessibility)
            var web = false
            if options.enableChromiumAccessibility {
                let justEnabled = WebAccessibility.enableIfNeeded(app: app, pid: pid, bundleURL: bundleURL,
                                                                  allowGecko: options.enableGeckoAccessibility)
                web = justEnabled || WebAccessibility.isChromium(bundleURL)
            }
            let focused = AXRead.element(AXRead.attribute(app, AXName.focusedWindow))
            _ = WindowServer.onScreenWindows()
            if web, let focused {
                let r = WebTreeWarmer.touch(window: focused)
                Log.ax.debug("prewarm pid \(pid): \(r.reads) reads, \(r.webAreas) web areas")
            }
        }
    }

    /// The web-tree part of `prewarm` for one app, synchronously on the calling thread: reads the focused
    /// window's tree down to its web areas (skey-probe `prewarm`). Switches nothing on.
    public static func touchWebTree(pid: pid_t) -> WebTreeWarmer.Result? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXRead.messagingTimeout)
        guard let focused = AXRead.element(AXRead.attribute(app, AXName.focusedWindow)) else { return nil }
        return WebTreeWarmer.touch(window: focused)
    }

    /// Whether the app at `bundleURL` is Chromium-based (`WebAccessibility.isChromium`).
    public static func isChromiumApp(_ bundleURL: URL?) -> Bool {
        WebAccessibility.isChromium(bundleURL)
    }

    /// Switches `AXManualAccessibility` (and `AXEnhancedUserInterface`, when the Gecko option set it) back
    /// off in every app a scan switched it on in. Call when skey quits: Chromium apps left in
    /// accessibility mode stay slower. (A scan with the option now off also switches it back off in the
    /// app it scans.)
    public static func resetWebAccessibility() {
        WebAccessibility.resetAll()
    }

    // MARK: - Private

    private func start(pid: pid_t, bundleURL: URL?, options: ScanOptions,
                       completion: @escaping ([UIElementTarget]) -> Void) {
        let gen = generation.next()  // cancels the scan in flight
        let screens = ScreenSpace.current()
        let generation = self.generation
        queue.async { [self] in
            if generation.current != gen { return }
            let walker = ScanWalker(pid: pid, options: options, screens: screens, bundleURL: bundleURL,
                                    allowGecko: options.enableGeckoAccessibility,
                                    isCancelled: { generation.current != gen })
            let targets = walker.run()
            let stats = walker.stats
            if walker.cancelled { return }
            Log.ax.debug("scan pid \(pid): \(stats.targets) targets, \(stats.visitedNodes) nodes, \(Int(stats.duration * 1000)) ms\(stats.timedOut ? " (timed out)" : "")\(stats.hitElementCap ? " (cap)" : "")")
            DispatchQueue.main.async { [self] in
                guard generation.current == gen else { return }
                lastScanStats = stats
                completion(targets)
            }
        }
    }
}
