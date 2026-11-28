import Foundation
import SkeyCore
import SkeyPlatform

/// Owns the Accessibility permission state and the keyboard tap lifecycle.
///
/// - Not trusted: polls `Permissions.isAccessibilityTrusted` every second.
/// - Trusted but the tap is not running: calls `interceptor.start()` on every tick until it succeeds.
/// - Running: checks every few seconds that trust was not revoked. A tap left installed after the user
///   removes skey from the Accessibility list can stall keyboard input, so it is stopped right away.
@MainActor
final class AccessibilityController: NSObject, ObservableObject {
    @Published private(set) var isTrusted = false
    @Published private(set) var isTapRunning = false
    @Published private(set) var isSecureInputEnabled = false

    /// Trust went from false to true (the onboarding window closes).
    var onTrustGained: (() -> Void)?
    /// Trust went from true to false while running (the onboarding window reopens).
    var onTrustLost: (() -> Void)?

    private let interceptor: KeyboardInterceptor
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    /// Trust as seen by the previous `tick()`, nil before the first one. Only `tick()` reads and writes it:
    /// `refresh()` also updates the published `isTrusted`, and a transition it saw first must still fire
    /// `onTrustGained` / `onTrustLost` on the next tick.
    private var lastEvaluatedTrust: Bool?
    private var loggedStartFailure = false

    private static let waitingInterval: TimeInterval = 1
    private static let runningInterval: TimeInterval = 3

    init(interceptor: KeyboardInterceptor) {
        self.interceptor = interceptor
        super.init()
    }

    /// First evaluation at launch: starts the tap when trusted, then keeps polling.
    func begin() {
        tick()
    }

    /// Re-reads the permission state (no side effects). Cheap; call from menuWillOpen / onAppear.
    func refresh() {
        assign(\.isTrusted, Permissions.isAccessibilityTrusted)
        assign(\.isTapRunning, interceptor.isRunning)
        assign(\.isSecureInputEnabled, Permissions.isSecureInputEnabled)
    }

    /// Asks macOS to list skey in Privacy & Security → Accessibility and opens that pane.
    func openSystemSettings() {
        if !Permissions.isAccessibilityTrusted {
            Permissions.requestAccessibility(prompt: true)
        }
        Permissions.openAccessibilitySettings()
    }

    /// Immediate re-check (used by "retry" menu items).
    func retryNow() {
        tick()
    }

    /// True when the keyboard tap runs, after trying to start it right away when it does not. Modes need
    /// the tap: without it no key reaches them (an open grid could not even be closed with Esc).
    func ensureTapRunning() -> Bool {
        if interceptor.isRunning { return true }
        tick()
        return interceptor.isRunning
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Polling

    @objc private func timerFired(_ timer: Timer) {
        tick()
    }

    private func tick() {
        let previousTrust = lastEvaluatedTrust
        let wasTrusted = previousTrust ?? false
        let trusted = Permissions.isAccessibilityTrusted

        if trusted {
            if !interceptor.isRunning {
                if interceptor.start() {
                    loggedStartFailure = false
                    Log.input.info("Keyboard tap started")
                } else if !loggedStartFailure {
                    loggedStartFailure = true
                    Log.input.error("Accessibility is trusted but the keyboard tap could not be created; retrying every second")
                }
            }
        } else if interceptor.isRunning {
            Log.input.error("Accessibility permission was revoked; stopping the keyboard tap")
            interceptor.stop()
        }

        assign(\.isTrusted, trusted)
        assign(\.isTapRunning, interceptor.isRunning)
        assign(\.isSecureInputEnabled, Permissions.isSecureInputEnabled)

        // Recorded before the callbacks, so a re-entrant tick (retryNow) does not report the change twice.
        lastEvaluatedTrust = trusted
        if trusted != wasTrusted {
            if trusted {
                onTrustGained?()
            } else if previousTrust != nil {
                onTrustLost?()
            }
        }
        schedule(interval: isTapRunning ? Self.runningInterval : Self.waitingInterval)
    }

    private func schedule(interval: TimeInterval) {
        if let timer, timer.isValid, timerInterval == interval { return }
        timer?.invalidate()
        let t = Timer(timeInterval: interval, target: self, selector: #selector(timerFired(_:)),
                      userInfo: nil, repeats: true)
        t.tolerance = interval * 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
        timerInterval = interval
    }

    /// Publishes only real changes so SwiftUI does not re-render every poll.
    private func assign(_ keyPath: ReferenceWritableKeyPath<AccessibilityController, Bool>, _ value: Bool) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}
