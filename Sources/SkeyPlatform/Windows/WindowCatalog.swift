import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore

/// One application window on the current Space, as found by `WindowCatalog`.
public struct WindowInfo: @unchecked Sendable, Equatable {
    public let windowID: CGWindowID
    public let pid: pid_t
    public let appName: String
    public let bundleIdentifier: String?
    /// AX title (CGWindowList names are empty without Screen Recording permission). May be empty.
    public let title: String
    /// Window frame, CG global coordinates.
    public let frame: CGRect
    /// Stacking position: 0 = frontmost window (CGWindowList order).
    public let order: Int
    /// The matching AX window, used to focus it. nil when no AX window matched (then it is not listed).
    public let axWindow: AXUIElement?

    public init(windowID: CGWindowID, pid: pid_t, appName: String, bundleIdentifier: String?, title: String,
                frame: CGRect, order: Int, axWindow: AXUIElement?) {
        self.windowID = windowID
        self.pid = pid
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.frame = frame
        self.order = order
        self.axWindow = axWindow
    }

    public static func == (a: WindowInfo, b: WindowInfo) -> Bool {
        a.windowID == b.windowID && a.pid == b.pid && a.title == b.title && a.frame == b.frame && a.order == b.order
    }
}

/// Lists and focuses application windows (window switcher mode, `HintsConfig.displays`).
/// Behavior in docs/ARCHITECTURE.md ("Window switcher").
///
/// Listing: the window server's on-screen list (front to back) gives the candidates (layer 0, alpha > 0.01, at
/// least 100 × 50 pt, not skey, owner not hidden); each candidate app's `kAXWindows` is read concurrently
/// (messaging timeout 0.25 s, overall deadline 150 ms) and matched by window ID (`_AXUIElementGetWindow`,
/// resolved with `dlsym`), else by frame. Candidates without a listable AX window are dropped, so are all
/// windows of an app that did not answer in time.
public final class WindowCatalog {
    /// Messaging timeout for every AX call to an app.
    static let messagingTimeout: Float = 0.25
    /// Overall deadline for the AX part of a listing.
    static let axDeadline: TimeInterval = 0.150

    private let queue = DispatchQueue(label: "dev.skey.windows.catalog", qos: .userInteractive)
    private let generation = GenerationCounter()

    public init() {}

    /// On-screen application windows of the current Space on all displays, front to back. Work runs on a
    /// private background queue; `completion` runs on the main queue exactly once (unless cancelled).
    /// A new call cancels the previous one.
    public func visibleWindows(timeout: TimeInterval = 1.0, completion: @escaping ([WindowInfo]) -> Void) {
        let gen = generation.next()
        let generation = self.generation
        queue.async {
            let windows = generation.current == gen ? Self.listVisibleWindows(timeout: timeout) : []
            DispatchQueue.main.async {
                guard generation.current == gen else { return }
                completion(windows)
            }
        }
    }

    /// Cancels the listing in flight; its completion is not called.
    public func cancel() {
        _ = generation.next()
    }

    /// Synchronous listing (skey-probe, tests). Any thread. `timeout` caps the AX deadline (150 ms at most).
    public static func listVisibleWindows(timeout: TimeInterval = 1.0) -> [WindowInfo] {
        guard let entries = WindowList.onScreen() else { return [] }
        var apps: [pid_t: NSRunningApplication?] = [:]
        func app(_ pid: pid_t) -> NSRunningApplication? {
            if let known = apps[pid] { return known }
            let running = NSRunningApplication(processIdentifier: pid)
            apps[pid] = running
            return running
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidates = entries.filter {
            WindowRules.isCandidate($0, ownPID: ownPID, isHidden: { app($0)?.isHidden ?? false })
        }
        if candidates.isEmpty { return [] }

        var pids: [pid_t] = []
        for c in candidates where !pids.contains(c.pid) { pids.append(c.pid) }
        let deadline = max(0.01, min(timeout, axDeadline))
        let axWindows = AXWindowReader.read(pids: pids, deadline: deadline)

        let matched = WindowRules.match(candidates: candidates, axWindows: axWindows)
        return matched.enumerated().map { order, pair in
            let running = app(pair.entry.pid)
            return WindowInfo(windowID: pair.entry.windowID, pid: pair.entry.pid,
                              appName: running?.localizedName ?? pair.entry.ownerName,
                              bundleIdentifier: running?.bundleIdentifier, title: pair.ax.title ?? "",
                              frame: pair.entry.frame, order: order, axWindow: pair.ax.element)
        }
    }

    /// Brings `window` to the front and gives its app keyboard focus. Returns false when that failed.
    /// Main thread.
    @discardableResult
    public static func focus(_ window: WindowInfo) -> Bool {
        WindowFocuser.focus(window)
    }

    /// Whether `pid` owns an on-screen normal window that intersects `rect` (CG global). Any thread.
    /// True when the window server cannot be asked (the caller then keeps its default).
    public static func hasWindow(of pid: pid_t, in rect: CGRect) -> Bool {
        guard let entries = WindowList.onScreen() else { return true }
        return WindowRules.hasWindow(of: pid, in: rect, entries: entries)
    }

    /// pid of the app owning the frontmost normal window that intersects `rect` (CG global), excluding skey.
    /// Any thread.
    public static func topmostWindowOwner(in rect: CGRect) -> pid_t? {
        guard let entries = WindowList.onScreen() else { return nil }
        return WindowRules.topmostOwner(in: rect, entries: entries, ownPID: ProcessInfo.processInfo.processIdentifier)
    }
}

/// The window server's list of on-screen windows.
enum WindowList {
    /// `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements])`: windows of the current
    /// Space on every display, front to back; nil when the window server could not be asked.
    static func onScreen() -> [CGWindowEntry]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return WindowRules.parse(list)
    }
}

/// Reads the AX windows of several apps concurrently.
enum AXWindowReader {
    private static let windowAttributes = [AXName.role, AXName.subrole, AXName.title, AXName.position, AXName.size,
                                           AXName.minimized] as CFArray

    /// AX windows per pid. A pid that did not answer within `deadline` (seconds) or whose windows could not be
    /// read is missing from the result.
    static func read(pids: [pid_t], deadline: TimeInterval) -> [pid_t: [AXWindowRecord<AXUIElement>]] {
        let box = ResultBox()
        let group = DispatchGroup()
        for pid in pids {
            group.enter()
            DispatchQueue.global(qos: .userInteractive).async {
                defer { group.leave() }
                guard let records = windows(of: pid) else { return }
                box.set(pid, records)
            }
        }
        if group.wait(timeout: .now() + deadline) == .timedOut {
            Log.ax.debug("window list: AX deadline passed, \(pids.count - box.count) app(s) left out")
        }
        return box.snapshot()
    }

    /// The app's `kAXWindows` with role, subrole, title, frame, minimized state and window ID; nil when the app
    /// does not answer.
    static func windows(of pid: pid_t) -> [AXWindowRecord<AXUIElement>]? {
        let app = AXUIElementCreateApplication(pid)
        guard let value = AXRead.attribute(app, AXName.windows, timeout: WindowCatalog.messagingTimeout) else {
            return nil
        }
        return AXRead.elements(value).compactMap { record(for: $0) }
    }

    static func record(for element: AXUIElement) -> AXWindowRecord<AXUIElement>? {
        guard let v = AXRead.values(element, windowAttributes, count: 6, timeout: WindowCatalog.messagingTimeout) else {
            return nil
        }
        return AXWindowRecord(element: element, windowID: PrivateSymbols.windowID(of: element),
                              role: AXRead.string(v[0]) ?? "", subrole: AXRead.string(v[1]),
                              title: AXRead.text(v[2]), frame: AXRead.frame(position: v[3], size: v[4]),
                              minimized: AXRead.bool(v[5]) ?? false)
    }

    /// Results written by the reader threads; late writers (past the deadline) write into a box nobody reads.
    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [pid_t: [AXWindowRecord<AXUIElement>]] = [:]

        func set(_ pid: pid_t, _ records: [AXWindowRecord<AXUIElement>]) {
            lock.lock(); defer { lock.unlock() }
            results[pid] = records
        }

        var count: Int {
            lock.lock(); defer { lock.unlock() }
            return results.count
        }

        func snapshot() -> [pid_t: [AXWindowRecord<AXUIElement>]] {
            lock.lock(); defer { lock.unlock() }
            return results
        }
    }
}
