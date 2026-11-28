import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore

/// `WindowCatalog.focus`: AltTab's recipe (docs/ARCHITECTURE.md, "Window switcher"). Since macOS 14
/// `NSRunningApplication.activate` is only advisory for a background app, so the window server is asked
/// directly through SkyLight. Every private symbol is optional and a missing one skips only its own step; the
/// public AX path is the fallback when the process cannot be fronted.
enum WindowFocuser {
    /// Delay before checking that no other app's window covers the focused one.
    static let recheckDelay: TimeInterval = 0.1

    /// The private functions of the SkyLight steps; each one may be missing.
    struct SkyLightSymbols {
        var getProcessForPID: PrivateSymbols.GetProcessForPID?
        var setFrontProcess: PrivateSymbols.SetFrontProcessWithOptions?
        var postEventRecord: PrivateSymbols.PostEventRecordTo?

        /// The ones the running macOS has.
        static var system: SkyLightSymbols {
            SkyLightSymbols(getProcessForPID: PrivateSymbols.getProcessForPID,
                            setFrontProcess: PrivateSymbols.setFrontProcess,
                            postEventRecord: PrivateSymbols.postEventRecord)
        }
    }

    static func focus(_ window: WindowInfo) -> Bool {
        var fronted = frontWithSkyLight(pid: window.pid, windowID: window.windowID)
        if fronted { raise(window) } else { fronted = publicFocus(window) }

        let windowID = window.windowID
        DispatchQueue.main.asyncAfter(deadline: .now() + recheckDelay) {
            guard let entries = WindowList.onScreen(),
                  WindowRules.isCovered(windowID: windowID, entries: entries,
                                        ownPID: ProcessInfo.processInfo.processIdentifier) else { return }
            Log.ax.debug("window \(windowID) still covered after focusing, raising again")
            raise(window)
        }
        if !fronted { Log.ax.info("could not focus window \(window.windowID) of \(window.appName, privacy: .public)") }
        return fronted
    }

    /// The SkyLight steps: `GetProcessForPID` → `_SLPSSetFrontProcessWithOptions(&psn, windowID, 0x200)` → the
    /// make-key-window record through `SLPSPostEventRecordTo`. True when the process was fronted. Fronting needs the
    /// first two functions (false when either is missing or fails); without `SLPSPostEventRecordTo` only the record
    /// is skipped, and a record that fails does not change the result.
    static func frontWithSkyLight(pid: pid_t, windowID: CGWindowID, symbols: SkyLightSymbols = .system) -> Bool {
        guard let getPSN = symbols.getProcessForPID, let setFront = symbols.setFrontProcess else { return false }
        var psn = ProcessSerialNumber()
        let psnErr = getPSN(pid, &psn)
        guard psnErr == noErr else {
            Log.ax.debug("GetProcessForPID(\(pid)) failed: \(psnErr)")
            return false
        }
        let err = setFront(&psn, windowID, PrivateSymbols.userGeneratedMode)
        guard err == .success else {
            Log.ax.debug("_SLPSSetFrontProcessWithOptions failed: \(err.rawValue)")
            return false
        }
        guard let post = symbols.postEventRecord else {
            Log.ax.debug("window \(windowID) fronted without the make-key-window record (SLPSPostEventRecordTo is missing)")
            return true
        }
        var record = WindowRules.makeKeyWindowRecord(windowID: windowID)
        let postErr = record.withUnsafeMutableBufferPointer { buffer -> CGError in
            guard let base = buffer.baseAddress else { return .failure }
            return post(&psn, base)
        }
        if postErr != .success { Log.ax.debug("make-key-window record failed: \(postErr.rawValue)") }
        return true
    }

    /// Public fallback: AXMain on the window, AXFrontmost on the app, AXRaise; when AXFrontmost is refused,
    /// `NSRunningApplication.activate` (advisory on macOS 14+).
    private static func publicFocus(_ window: WindowInfo) -> Bool {
        if let element = window.axWindow ?? resolve(window) {
            AXUIElementSetMessagingTimeout(element, WindowCatalog.messagingTimeout)
            _ = AXUIElementSetAttributeValue(element, AXName.main as CFString, kCFBooleanTrue)
        }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, WindowCatalog.messagingTimeout)
        var fronted = AXUIElementSetAttributeValue(app, AXName.frontmost as CFString, kCFBooleanTrue) == .success
        raise(window)
        if !fronted, let running = NSRunningApplication(processIdentifier: window.pid) {
            fronted = running.activate(options: [])
        }
        return fronted
    }

    /// AXRaise on the window; the element is re-resolved by window ID once when it went stale.
    @discardableResult
    static func raise(_ window: WindowInfo) -> Bool {
        guard let element = window.axWindow ?? resolve(window) else { return false }
        var err = performRaise(element)
        if err == .invalidUIElement, let fresh = resolve(window) { err = performRaise(fresh) }
        if err != .success { Log.ax.debug("AXRaise failed: \(err.rawValue)") }
        return err == .success
    }

    private static func performRaise(_ element: AXUIElement) -> AXError {
        AXUIElementSetMessagingTimeout(element, WindowCatalog.messagingTimeout)
        return AXUIElementPerformAction(element, AXName.raise as CFString)
    }

    /// The app's AX window with `window.windowID` (by `_AXUIElementGetWindow`, else by frame).
    private static func resolve(_ window: WindowInfo) -> AXUIElement? {
        guard let records = AXWindowReader.windows(of: window.pid) else { return nil }
        if let byID = records.first(where: { $0.windowID == window.windowID }) { return byID.element }
        return records.first {
            $0.windowID == nil && $0.frame.map {
                RectMath.nearlyEqual($0, window.frame, tolerance: WindowRules.frameTolerance)
            } == true
        }?.element
    }
}
