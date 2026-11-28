import AppKit

/// Gives keyboard focus back to the app the user was in when the last skey window closes.
///
/// skey is an accessory app: when its settings or onboarding window closes, macOS can leave skey active
/// with no window, so typing goes nowhere and the next hint hotkey would label skey itself. The same
/// happens when `open skey://…` (without `-g`) brings skey forward; `returnFocusIfStranded()` covers that.
@MainActor
final class FocusReturner {
    private var lastOtherApp: NSRunningApplication?
    private var observer: NSObjectProtocol?
    /// Extra condition, e.g. "no mode is active" (activating another app ends a mode).
    var shouldReturn: () -> Bool = { true }

    init() {
        let own = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own {
            lastOtherApp = front
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != own else { return }
            MainActor.assumeIsolated {
                self?.lastOtherApp = app
            }
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    /// Call from `windowWillClose`. Runs after the close finishes.
    func windowWillClose(_ window: NSWindow) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shouldReturn() else { return }
            self.returnFocusIfStranded(ignoring: window)
        }
    }

    /// When skey is active but shows no titled window (other than `ignoring`), activates the app the user
    /// was in before. Returns true when it did. Does not check `shouldReturn`.
    @discardableResult
    func returnFocusIfStranded(ignoring window: NSWindow? = nil) -> Bool {
        guard NSApp.isActive else { return false }
        let stillOpen = NSApp.windows.contains {
            $0 !== window && $0.isVisible && $0.styleMask.contains(.titled)
        }
        guard !stillOpen, let app = lastOtherApp, !app.isTerminated else { return false }
        return app.activate(options: [])
    }
}
