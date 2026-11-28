import Foundation

/// Pure state machine for the Hyperkey: Caps Lock remapped to `KeyCode.f18`. Driven by the keyboard
/// interceptor for every keyboard event. Behavior in docs/ARCHITECTURE.md ("Hyperkey").
///
/// Details of this implementation:
/// - F18 key down starts a press ("held", alone so far); its repeats and its key up are swallowed too. A key up
///   that ends no press (after `reset`) is still swallowed and never sends Escape.
/// - A press is a tap when no other key event (key down, key up, repeat or flagsChanged) and no mouse button press
///   (`pointerButtonPressed(at:)`) came between its key down and key up and the key up came within `tapThreshold`
///   (0 ≤ duration ≤ threshold, like modifier taps in `HotkeyMatcher`).
/// - A second F18 key down while held (its key up was lost) starts a new press.
/// - An F18 repeat while not held (the state was reset while Caps Lock stayed down) makes it held again, but that
///   press is never a tap.
/// - F18 reported as a flagsChanged event is not the hyper key (it cannot happen; it is treated like any other
///   modifier event).
public struct HyperkeyState: Sendable {
    public enum Decision: Equatable, Sendable {
        /// The event is the hyper key itself: swallow it. `sendEscape` on the key up of a press that was alone
        /// (no other key in between) and shorter than the tap threshold, when the alone action is `.escape`.
        case consume(sendEscape: Bool)
        /// Another key while hyper is held: deliver it with ⌃⌥⇧⌘ added.
        case addHyper
        /// Hyper is not held: deliver unchanged.
        case pass
    }

    public var aloneAction: CapsLockAloneAction
    public var tapThreshold: TimeInterval
    public private(set) var isHeld = false
    /// Nothing else happened since the hyper key went down.
    private var isAlone = false
    private var pressTimestamp: TimeInterval = 0

    public init(aloneAction: CapsLockAloneAction = .nothing, tapThreshold: TimeInterval = 0.25) {
        self.aloneAction = aloneAction
        self.tapThreshold = tapThreshold
    }

    /// `isModifierKey`: a flagsChanged event (it also interrupts an alone press and gets hyper added).
    public mutating func process(keyCode: UInt16, isDown: Bool, isRepeat: Bool, isModifierKey: Bool,
                                 timestamp: TimeInterval) -> Decision {
        guard keyCode == KeyCode.f18, !isModifierKey else {
            guard isHeld else { return .pass }
            isAlone = false
            return .addHyper
        }
        if isDown {
            if isRepeat {
                if !isHeld {
                    isHeld = true
                    isAlone = false
                }
            } else {
                isHeld = true
                isAlone = true
                pressTimestamp = timestamp
            }
            return .consume(sendEscape: false)
        }
        let duration = timestamp - pressTimestamp
        let isTap = isHeld && isAlone && duration >= 0 && duration <= tapThreshold
        isHeld = false
        isAlone = false
        return .consume(sendEscape: isTap && aloneAction == .escape)
    }

    /// A mouse button went down at `timestamp` (same clock as `process`). A press of the hyper key that started at
    /// or before it is no tap any more: Caps Lock held for a click is a modifier use, like a ⌘-click is no ⌘ tap.
    /// The interceptor reports the latest mouse down before it processes the hyper key's key up.
    public mutating func pointerButtonPressed(at timestamp: TimeInterval) {
        guard isHeld, timestamp >= pressTimestamp else { return }
        isAlone = false
    }

    /// Forget everything (tap restarted, settings changed).
    public mutating func reset() {
        isHeld = false
        isAlone = false
        pressTimestamp = 0
    }
}
