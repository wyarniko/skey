import Foundation
import SkeyCore

/// Captures one hotkey for the settings UI (backs `ModeCoordinator.recordNextCombo`). Main thread only.
///
/// Rules (see the doc comment of `recordNextCombo`):
/// - A non-repeat, non-modifier key down while at least one of ⌘ ⌥ ⌃ ⇧ is held → `.press` with the held
///   modifiers exactly as the interceptor reports them (fn included, so the matcher's exact compare works).
///   Function keys (no character, no special meaning, e.g. F13) are also accepted without modifiers.
///   Any other bare key is ignored (consumed) and recording continues.
/// - A modifier key going down and up within `tapThreshold` with no other key going down in between and no
///   mouse button pressed meanwhile (`KeyEvent.pointerInputCount` unchanged, so a ⌘-click is not a tap) →
///   a tap of that side-specific key code, with the other modifiers held at its key down. The recorder then
///   waits `doubleTapInterval` (Timer); a second qualifying tap of the same key whose key up comes within
///   `doubleTapInterval` of the first key up completes with `.doubleTap`, otherwise `.tap` completes when
///   the timer fires. While a tap is pending, any other gesture completes the pending `.tap` immediately,
///   except Esc (cancel) and a full `.press` combo (which wins).
/// - Esc with no modifiers → nil.
/// - Caps lock never participates.
/// - The completion is delivered on main, asynchronously, exactly once.
final class HotkeyRecorder {
    private struct Candidate {
        let keyCode: UInt16
        let modifiers: Modifiers
        let downAt: TimeInterval
        /// `KeyEvent.pointerInputCount` at the key down; a different value at the key up means a click.
        let pointerInputCount: UInt32
    }

    private struct Tap {
        let keyCode: UInt16
        let modifiers: Modifiers
        let upAt: TimeInterval

        var combo: KeyCombo { KeyCombo(keyCode: keyCode, modifiers: modifiers, trigger: .tap) }
    }

    private var completion: ((KeyCombo?) -> Void)?
    private var tapThreshold: TimeInterval = 0.25
    private var doubleTapInterval: TimeInterval = 0.30
    private var candidate: Candidate?
    private var pendingTap: Tap?
    private var timer: Timer?

    /// Called synchronously whenever a recording ends (completed or cancelled), before the completion runs.
    var onEnd: (() -> Void)?

    var isRecording: Bool { completion != nil }

    /// Starts a recording. A recording in progress is cancelled first (its completion gets nil).
    func begin(tapThreshold: TimeInterval, doubleTapInterval: TimeInterval,
               completion: @escaping (KeyCombo?) -> Void) {
        end(with: nil)
        self.tapThreshold = tapThreshold > 0 ? tapThreshold : 0.25
        self.doubleTapInterval = doubleTapInterval > 0 ? doubleTapInterval : 0.30
        self.completion = completion
    }

    func cancel() {
        end(with: nil)
    }

    /// Every event is consumed while recording (the interceptor still passes modifier events).
    func handle(_ event: KeyEvent) -> KeyDisposition {
        guard isRecording else { return .pass }
        if event.isModifierKey {
            handleModifier(event)
        } else if event.isDown && !event.isRepeat {
            handleKeyDown(event)
        }
        return .consume
    }

    // MARK: - Private

    private static let realModifiers: Modifiers = [.command, .option, .control, .shift]

    private func handleKeyDown(_ event: KeyEvent) {
        candidate = nil
        let mods = event.modifiers
        if event.special == .escape && mods.intersection(Self.realModifiers).isEmpty {
            end(with: nil)
            return
        }
        if !mods.intersection(Self.realModifiers).isEmpty || Self.isStandaloneKey(event) {
            end(with: KeyCombo(keyCode: event.keyCode, modifiers: mods, trigger: .press))
            return
        }
        // A bare key cannot be a hotkey. If a tap is waiting for its double tap, the user moved on: keep the tap.
        if let tap = pendingTap {
            end(with: tap.combo)
        }
    }

    private func handleModifier(_ event: KeyEvent) {
        guard event.keyCode != KeyCode.capsLock, let own = KeyCode.modifierKeys[event.keyCode] else { return }
        if event.isDown {
            let mods = event.modifiers.subtracting(own)
            if let tap = pendingTap, !(tap.keyCode == event.keyCode && tap.modifiers == mods) {
                // A different modifier gesture started: the pending single tap is the answer.
                end(with: tap.combo)
                return
            }
            // Another modifier going down also invalidates an earlier candidate (replaced here).
            candidate = Candidate(keyCode: event.keyCode, modifiers: mods, downAt: event.timestamp,
                                  pointerInputCount: event.pointerInputCount)
            return
        }
        // Key up. Another modifier going up does not invalidate the candidate.
        guard let c = candidate, c.keyCode == event.keyCode else { return }
        candidate = nil
        guard event.timestamp - c.downAt <= tapThreshold else { return } // held too long: not a tap
        // A mouse click while the modifier was held (⌘-click, ⌥-click): a modifier-click, not a tap.
        guard event.pointerInputCount == c.pointerInputCount else { return }
        if let tap = pendingTap {
            if tap.keyCode == c.keyCode && tap.modifiers == c.modifiers
                && event.timestamp - tap.upAt <= doubleTapInterval {
                end(with: KeyCombo(keyCode: c.keyCode, modifiers: c.modifiers, trigger: .doubleTap))
            } else {
                end(with: tap.combo)
            }
            return
        }
        pendingTap = Tap(keyCode: c.keyCode, modifiers: c.modifiers, upAt: event.timestamp)
        startTimer()
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: doubleTapInterval, repeats: false) { [weak self] _ in
            self?.timerFired()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func timerFired() {
        timer = nil
        guard let tap = pendingTap else { return }
        end(with: tap.combo)
    }

    private func end(with combo: KeyCombo?) {
        timer?.invalidate()
        timer = nil
        candidate = nil
        pendingTap = nil
        guard let completion else { return }
        self.completion = nil
        onEnd?()
        DispatchQueue.main.async { completion(combo) }
    }

    /// Keys that make sense as a hotkey without modifiers: F-keys and other non-printing keys that are not
    /// navigation/editing keys (no character, no `SpecialKey`, not a modifier).
    private static func isStandaloneKey(_ event: KeyEvent) -> Bool {
        event.character == nil && event.special == nil && !KeyCode.isModifier(event.keyCode)
    }
}
