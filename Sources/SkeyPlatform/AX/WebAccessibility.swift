import ApplicationServices
import Foundation
import SkeyCore

/// Turns on the accessibility tree of web engines that build it lazily.
///
/// - Chromium / Electron: `AXManualAccessibility = true` on the application element. Native apps reject
///   the attribute (kAXErrorAttributeUnsupported), so a successful set doubles as Chromium detection.
/// - Gecko (Firefox, Zen) ignores AXManualAccessibility; it builds its tree after
///   `AXEnhancedUserInterface = true`. That attribute has side effects (Gecko accessibility overhead,
///   window-manager animation glitches), so it is only set when the caller opts in.
///
/// The outcome is remembered per pid: an app that rejects the attributes is not asked again, a set that
/// did not complete (app busy past the messaging timeout) is retried on later scans.
enum WebAccessibility {
    private enum State: Equatable {
        /// The attribute that was switched on.
        case enabled(String)
        /// Setting the attribute did not complete (messaging timeout, app busy). The app may still have
        /// applied it, so it is switched off like an enabled one; later scans try again.
        case pending(String, attempts: Int)
        /// The app rejected the attributes. `retryForGecko`: a Gecko app seen while Gecko was not
        /// allowed, tried again once it is.
        case unsupported(retryForGecko: Bool)
    }

    private static let lock = NSLock()
    private static var states: [pid_t: State] = [:]
    private static let maxAttempts = 3

    /// Returns true when this call just switched the app's web accessibility on (the first scan after
    /// that may still see an unpopulated tree). `bundleURL` is used to recognize Gecko apps.
    static func enableIfNeeded(app: AXUIElement, pid: pid_t, bundleURL: URL?, allowGecko: Bool) -> Bool {
        lock.lock()
        let known = states[pid]
        lock.unlock()
        var attempts = 1
        switch known {
        case nil:
            break
        case .enabled:
            return false
        case .pending(_, let n):
            if n >= maxAttempts { return false }
            attempts = n + 1
        case .unsupported(let retryForGecko):
            if !(retryForGecko && allowGecko) { return false }
        }

        let state = attempt(app, bundleURL: bundleURL, allowGecko: allowGecko, attempts: attempts)

        lock.lock()
        defer { lock.unlock() }
        if states[pid] != known { return false }  // another scanner raced us
        states[pid] = state
        switch state {
        case .enabled(let attribute):
            Log.ax.info("enabled \(attribute, privacy: .public) for pid \(pid)")
            return true
        case .pending(let attribute, let n):
            Log.ax.debug("setting \(attribute, privacy: .public) for pid \(pid) did not complete (attempt \(n))")
            return false
        case .unsupported:
            return false
        }
    }

    /// Switches the attribute back off in one app when the option that turned it on is now off (the
    /// user changed the setting). Nothing to do, and no Accessibility call, otherwise.
    static func disableIfNotAllowed(app: AXUIElement, pid: pid_t, allowManual: Bool, allowGecko: Bool) {
        lock.lock()
        let attribute: String
        switch states[pid] {
        case .enabled(let a)?, .pending(let a, _)?:
            attribute = a
        default:
            lock.unlock()
            return
        }
        let allowed = attribute == AXName.enhancedUserInterface ? allowManual && allowGecko : allowManual
        if allowed {
            lock.unlock()
            return
        }
        states[pid] = nil  // asked again when the option is switched back on
        lock.unlock()
        AXUIElementSetMessagingTimeout(app, AXRead.messagingTimeout)
        _ = AXUIElementSetAttributeValue(app, attribute as CFString, kCFBooleanFalse)
        Log.ax.info("disabled \(attribute, privacy: .public) for pid \(pid)")
    }

    /// Switches the attribute back off for every process it was switched on in (call at quit: a
    /// browser left in accessibility mode stays slower).
    static func resetAll() {
        lock.lock()
        let snapshot = states
        states.removeAll()
        lock.unlock()
        for (pid, state) in snapshot {
            let attribute: String
            switch state {
            case .enabled(let a), .pending(let a, _): attribute = a
            case .unsupported: continue
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, AXRead.messagingTimeout)
            _ = AXUIElementSetAttributeValue(app, attribute as CFString, kCFBooleanFalse)
        }
    }

    private static func attempt(_ app: AXUIElement, bundleURL: URL?, allowGecko: Bool, attempts: Int) -> State {
        AXUIElementSetMessagingTimeout(app, AXRead.messagingTimeout)
        let err = AXUIElementSetAttributeValue(app, AXName.manualAccessibility as CFString, kCFBooleanTrue)
        if err == .success { return .enabled(AXName.manualAccessibility) }
        if isTransient(err) { return .pending(AXName.manualAccessibility, attempts: attempts) }
        guard isGecko(bundleURL) else { return .unsupported(retryForGecko: false) }
        guard allowGecko else { return .unsupported(retryForGecko: true) }
        let e = AXUIElementSetAttributeValue(app, AXName.enhancedUserInterface as CFString, kCFBooleanTrue)
        if e == .success { return .enabled(AXName.enhancedUserInterface) }
        if isTransient(e) { return .pending(AXName.enhancedUserInterface, attempts: attempts) }
        return .unsupported(retryForGecko: false)
    }

    /// Errors that say nothing about the app's support for the attribute: the messaging timeout ran out
    /// (cannotComplete), a generic failure, or Accessibility is not available to skey yet.
    private static func isTransient(_ err: AXError) -> Bool {
        err == .cannotComplete || err == .failure || err == .apiDisabled
    }

    /// Firefox-family apps ship their engine as Contents/MacOS/XUL.
    static func isGecko(_ bundleURL: URL?) -> Bool {
        guard let bundleURL else { return false }
        return FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("Contents/MacOS/XUL").path)
    }

    private static var chromiumBundles: [String: Bool] = [:]

    /// Chromium-based apps (Chrome, Edge, Brave, Arc, Electron apps) ship the engine as a framework with
    /// Chromium's resource packs: Contents/Frameworks/<Name>.framework/Resources/chrome_100_percent.pak.
    /// Cached per bundle path.
    static func isChromium(_ bundleURL: URL?) -> Bool {
        guard let bundleURL else { return false }
        let key = bundleURL.path
        lock.lock()
        let known = chromiumBundles[key]
        lock.unlock()
        if let known { return known }
        let result = hasChromiumFramework(bundleURL)
        lock.lock()
        chromiumBundles[key] = result
        lock.unlock()
        return result
    }

    static func hasChromiumFramework(_ bundleURL: URL) -> Bool {
        let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: frameworks.path) else { return false }
        return names.contains { name in
            name.hasSuffix(".framework") && fm.fileExists(
                atPath: frameworks.appendingPathComponent(name).appendingPathComponent("Resources/chrome_100_percent.pak").path)
        }
    }
}

/// Reads a window's tree breadth-first down to its web areas (and their direct children), so a Chromium
/// app starts building the web tree it builds only for an Accessibility client that asks for it.
public enum WebTreeWarmer {
    static let maxNodes = 150
    static let budget: TimeInterval = 0.1

    public struct Result: Sendable, Equatable {
        /// Round trips spent.
        public var reads = 0
        /// Web areas reached.
        public var webAreas = 0
    }

    @discardableResult
    static func touch(window: AXUIElement) -> Result {
        let deadline = axNow() + budget
        var queue = [window]
        var result = Result()
        var head = 0
        while head < queue.count, result.reads < maxNodes, axNow() < deadline {
            let element = queue[head]
            head += 1
            let names = [AXName.role, AXName.children] as CFArray
            guard let v = AXRead.values(element, names, count: 2) else { continue }
            result.reads += 1
            let children = AXRead.elements(v[1])
            if AXRead.string(v[0]) == AXName.webArea {
                // Asking for the web area's children is what makes Chromium send the page tree.
                result.webAreas += 1
                for child in children.prefix(4) { _ = AXRead.attribute(child, AXName.role) }
                result.reads += min(children.count, 4)
                continue
            }
            queue.append(contentsOf: children)
        }
        return result
    }
}
