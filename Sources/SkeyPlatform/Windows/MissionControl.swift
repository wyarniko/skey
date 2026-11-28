import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore

/// A clickable item of the Mission Control overview.
public struct MissionControlTarget: @unchecked Sendable {
    public enum Kind: Equatable, Sendable {
        /// A window thumbnail: pressing it focuses that window and leaves Mission Control.
        case window
        /// A desktop in the Spaces Bar: pressing it switches to that desktop.
        case space
    }

    public let element: AXUIElement
    public let kind: Kind
    public let title: String
    /// Thumbnail or tile frame, CG global.
    public let frame: CGRect

    public init(element: AXUIElement, kind: Kind, title: String, frame: CGRect) {
        self.element = element
        self.kind = kind
        self.title = title
        self.frame = frame
    }
}

/// Read access to the Mission Control overview through the Dock's private AX tree (macOS 13–26: Dock >
/// AXGroup "mc" > "mc.display" > "mc.windows" / "mc.spaces"; macOS 27: com.apple.WindowManager > "mc.display").
/// Behavior in docs/ARCHITECTURE.md ("Mission Control"). Best effort: every call returns nil / false when the tree
/// is not there or the Dock does not answer (0.5 s messaging timeout).
public enum MissionControl {
    /// Messaging timeout for every AX call to the Dock / WindowManager.
    static let messagingTimeout: Float = 0.5
    static let openNotifications = ["AXExposeShowAllWindows", "AXExposeShowFrontWindows"]
    static let exitNotification = "AXExposeExit"

    private static let nodeAttributes = [AXName.identifier, AXName.role, AXName.title, AXName.description,
                                         AXName.position, AXName.size, AXName.children, "wid"] as CFArray

    /// The overview's window thumbnails and desktop tiles on every display, or nil when Mission Control is not
    /// showing. About a millisecond. Any thread.
    ///
    /// Order: window thumbnails first (display by display, front to back as the tree lists them), then desktop
    /// tiles left to right; the window switcher labels them in this order.
    public static func snapshot() -> [MissionControlTarget]? {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        for host in MissionControlHost.lookupOrder(majorVersion: major) {
            guard let pid = HostProcess.pid(of: host) else { continue }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, messagingTimeout)
            var rootValue: AnyObject?
            let err = AXUIElementCopyAttributeValue(app, AXName.children as CFString, &rootValue)
            guard err == .success else {
                // A restarted Dock has a new pid; look it up again next time.
                if err == .invalidUIElement || err == .cannotComplete { HostProcess.forget(host) }
                continue
            }
            let onScreen: Set<CGWindowID>? = host == .windowManager
                ? WindowList.onScreen().map { Set($0.map(\.windowID)) } : nil
            guard let items = MissionControlTree.parse(host: host, appChildren: AXRead.elements(rootValue),
                                                       onScreen: onScreen, read: readNode) else { continue }
            return items.map {
                MissionControlTarget(element: $0.element, kind: $0.kind, title: $0.title, frame: $0.frame)
            }
        }
        return nil
    }

    /// Waits until the overview stops moving (two reads 50 ms apart with identical frames, at most `timeout`) and
    /// calls `completion` on the main queue with the settled targets, or nil when Mission Control is not showing.
    public static func settledSnapshot(timeout: TimeInterval = 1.0,
                                       completion: @escaping ([MissionControlTarget]?) -> Void) {
        settleQueue.async {
            let targets = MissionControlTree.waitUntilSettled(
                timeout: timeout, read: snapshot, layout: { ($0.kind, $0.frame) },
                now: { ProcessInfo.processInfo.systemUptime }, sleep: { Thread.sleep(forTimeInterval: $0) })
            DispatchQueue.main.async { completion(targets) }
        }
    }

    /// Pays the first Accessibility contact with the Dock (40–60 ms connection setup) on a background queue, so
    /// the first `snapshot()` (window switcher activation) is fast. Read-only, never calls back. Any thread.
    public static func prewarm() {
        settleQueue.async { _ = snapshot() }
    }

    /// AXPress on the target. Returns false when the press failed (the caller may click its center instead).
    @discardableResult
    public static func press(_ target: MissionControlTarget) -> Bool {
        AXUIElementSetMessagingTimeout(target.element, messagingTimeout)
        let err = AXUIElementPerformAction(target.element, AXName.press as CFString)
        if err != .success { Log.ax.debug("Mission Control AXPress failed: \(err.rawValue)") }
        return err == .success
    }

    /// Calls `onOpen` on the main thread whenever Mission Control opens (Dock AXExposeShowAllWindows /
    /// AXExposeShowFrontWindows). The observation lasts while the returned object is alive; nil when it could not
    /// be set up. Re-subscribes by itself when the Dock restarts.
    ///
    /// `onOpen` runs once per opening, when the overview's tree is there (so `snapshot()` is non-nil), not at the
    /// notification, which comes before the tree exists. An exit watchdog (AXExposeExit, else `snapshot()`
    /// becoming nil, polled every 100 ms) re-arms it for the next opening. Main thread.
    public static func observeOpening(_ onOpen: @escaping () -> Void) -> AnyObject? {
        MissionControlObserver(onOpen: onOpen)
    }

    // MARK: - Private

    private static let settleQueue = DispatchQueue(label: "dev.skey.missioncontrol.settle", qos: .userInteractive)

    private static func readNode(_ element: AXUIElement) -> MissionControlTree.Node<AXUIElement>? {
        guard let v = AXRead.values(element, nodeAttributes, count: 8, timeout: messagingTimeout) else { return nil }
        return MissionControlTree.Node(identifier: AXRead.string(v[0]), role: AXRead.string(v[1]) ?? "",
                                       title: AXRead.text(v[2]), detail: AXRead.text(v[3]),
                                       frame: AXRead.frame(position: v[4], size: v[5]),
                                       children: AXRead.elements(v[6]), windowID: windowID(v[7]))
    }

    private static func windowID(_ v: AnyObject?) -> CGWindowID? {
        guard let v, CFGetTypeID(v) == CFNumberGetTypeID() else { return nil }
        let n = (v as? NSNumber)?.uint32Value ?? 0
        return n == 0 ? nil : n
    }
}

/// pids of the Dock and WindowManager, cached (a lookup through NSRunningApplication costs more than the
/// snapshot itself) and forgotten when an AX call to them fails.
enum HostProcess {
    private static let lock = NSLock()
    private static var cache: [String: pid_t] = [:]

    static func pid(of host: MissionControlHost) -> pid_t? {
        let id = host.bundleIdentifier
        lock.lock()
        if let pid = cache[id] { lock.unlock(); return pid }
        lock.unlock()
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { !$0.isTerminated })?.processIdentifier else { return nil }
        lock.lock(); cache[id] = pid; lock.unlock()
        return pid
    }

    static func forget(_ host: MissionControlHost) {
        lock.lock(); defer { lock.unlock() }
        cache[host.bundleIdentifier] = nil
    }
}
