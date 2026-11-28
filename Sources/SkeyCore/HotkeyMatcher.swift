import Foundation

/// Detects global hotkeys in the raw key event stream. Pure state machine, driven by event timestamps.
///
/// Semantics (see `HotkeyTrigger`):
/// - `.press`: fires on a non-repeat key down whose `keyCode` matches and whose held modifiers equal
///   `combo.modifiers` exactly. That key down is consumed, and so are its repeats and its key up.
/// - `.tap`: the modifier key `combo.keyCode` goes down while exactly `combo.modifiers` are held
///   (excluding the tapped key's own modifier), then goes up within `tapThreshold`, with no other key
///   event (any key down, or another modifier key going down) and no pointer click in between. Fires on
///   the key up. Modifier events are never consumed.
/// - `.doubleTap`: a second qualifying tap of the same key whose key up comes within
///   `doubleTapInterval` of the first tap's key up. Fires on the second key up. A combo bound as
///   `.tap` on the same key still fires on each tap (no waiting/disambiguation in v0.1).
/// - Caps lock (keyCode 0x39) never participates in taps.
///
/// Details of this implementation:
/// - `.press` only matches non-modifier key events (modifier keys only produce flagsChanged events).
///   `.tap` / `.doubleTap` only match modifier key events.
/// - fn (`.function`) is compared like any other modifier, except for keys on which macOS sets the
///   secondary-fn flag by itself (arrows, F1–F20, Home, End, Page Up/Down, Forward Delete, Help): for those
///   fn is ignored on both sides, so "⌃←" matches whether or not the event or the combo carries fn.
/// - A tap is not clean (never fires) when the opposite-side key of the same modifier is already held
///   (left ⌘ held, right ⌘ tapped).
/// - Caps lock events are ignored completely: they neither start, complete nor interrupt a tap.
/// - Pointer clicks are detected through `KeyEvent.pointerInputCount`: the value is stored when the modifier
///   goes down, and a different value at its key up (a ⌘-click or ⌥-click made with the key held) means the
///   tap is not clean. A different value at the second tap's key down than at the first tap's key up (a click
///   between the two taps) breaks the double-tap sequence. In both cases the double-tap record is cleared.
/// - Any non-modifier key down (including auto-repeat) or another modifier key going down also breaks a
///   double-tap sequence. After a double tap is recognized, the sequence starts over, so a third tap does
///   not fire a second double tap.
public typealias HotkeyMatcher = KeyComboMatcher<HotkeyAction>

/// The matcher behind `HotkeyMatcher`, generic over what a combo fires (global hotkey actions, or a mode's own
/// commands such as `GridCommand`).
public final class KeyComboMatcher<Action: Equatable & Sendable> {
    public struct Output: Equatable, Sendable {
        public var fired: [Action]
        public var disposition: KeyDisposition

        public init(fired: [Action] = [], disposition: KeyDisposition = .pass) {
            self.fired = fired
            self.disposition = disposition
        }
    }

    public var bindings: [(action: Action, combo: KeyCombo)]
    public var tapThreshold: TimeInterval
    public var doubleTapInterval: TimeInterval

    /// A modifier key that went down and may still become a tap.
    private struct PendingTap {
        var keyCode: UInt16
        var downTime: TimeInterval
        /// Modifiers held besides the tapped key's own modifier.
        var otherModifiers: Modifiers
        /// Another key event happened (or the tap was not clean from the start).
        var interrupted: Bool
        /// `KeyEvent.pointerInputCount` at the key down.
        var pointerInputCount: UInt32
    }

    /// The last clean tap, for double-tap detection.
    private struct CompletedTap {
        var keyCode: UInt16
        var upTime: TimeInterval
        var otherModifiers: Modifiers
        /// `KeyEvent.pointerInputCount` at the key up.
        var pointerInputCount: UInt32
    }

    /// Key codes whose key down fired a `.press` combo: their repeats and key up are consumed too.
    private var consumedKeyCodes = Set<UInt16>()
    private var pendingTap: PendingTap?
    private var lastTap: CompletedTap?
    /// Side-specific modifier keys currently held (physical state, pruned against every event's modifiers).
    private var heldModifierKeys = Set<UInt16>()

    public init(bindings: [(action: Action, combo: KeyCombo)] = [],
                tapThreshold: TimeInterval = 0.25,
                doubleTapInterval: TimeInterval = 0.30) {
        self.bindings = bindings
        self.tapThreshold = tapThreshold
        self.doubleTapInterval = doubleTapInterval
    }

    public func process(_ event: KeyEvent) -> Output {
        if event.isModifierKey {
            return Output(fired: processModifier(event), disposition: .pass)
        }
        return processKey(event)
    }

    /// Forget all in-flight state (pending taps, consumed keys).
    /// The set of physically held modifier keys is kept (it is corrected by the next event anyway).
    public func reset() {
        consumedKeyCodes.removeAll()
        pendingTap = nil
        lastTap = nil
    }

    // MARK: - Non-modifier keys (.press)

    private func processKey(_ event: KeyEvent) -> Output {
        pruneHeldModifiers(event.modifiers)
        switch event.phase {
        case .down:
            // Any key down breaks a modifier tap in progress and a double-tap sequence.
            pendingTap?.interrupted = true
            lastTap = nil

            if consumedKeyCodes.contains(event.keyCode) {
                if event.isRepeat { return Output(disposition: .consume) }
                // A fresh key down while we still think it is held: its key up was lost. Re-evaluate.
                consumedKeyCodes.remove(event.keyCode)
            }
            guard !event.isRepeat else { return Output() }

            let fired = bindings.filter { binding in
                binding.combo.trigger == .press
                    && binding.combo.keyCode == event.keyCode
                    && !KeyCode.isModifier(binding.combo.keyCode)
                    && KeyComboModifierMatching.pressModifiersMatch(binding.combo.modifiers, event.modifiers, keyCode: event.keyCode)
            }.map(\.action)
            guard !fired.isEmpty else { return Output() }
            consumedKeyCodes.insert(event.keyCode)
            return Output(fired: fired, disposition: .consume)

        case .up:
            if consumedKeyCodes.remove(event.keyCode) != nil { return Output(disposition: .consume) }
            return Output()
        }
    }

    // MARK: - Modifier keys (.tap / .doubleTap)

    private func processModifier(_ event: KeyEvent) -> [Action] {
        let code = event.keyCode
        if code == KeyCode.capsLock { return [] }

        guard let own = KeyCode.modifierKeys[code] else {
            // Unknown flagsChanged key: treat a press as "another key" so it breaks taps in progress.
            if event.phase == .down {
                pendingTap?.interrupted = true
                lastTap = nil
            }
            pruneHeldModifiers(event.modifiers)
            return []
        }

        switch event.phase {
        case .down:
            pruneHeldModifiers(event.modifiers)
            // Opposite-side key of the same modifier already held → not a clean tap.
            let oppositeHeld = heldModifierKeys.contains { $0 != code && KeyCode.modifierKeys[$0] == own }
            heldModifierKeys.insert(code)
            if let last = lastTap, last.keyCode != code || last.pointerInputCount != event.pointerInputCount {
                // Another modifier, or a pointer click since the last tap: the sequence is broken.
                lastTap = nil
            }
            // A new modifier going down replaces (and thereby interrupts) any pending tap.
            pendingTap = PendingTap(keyCode: code, downTime: event.timestamp,
                                    otherModifiers: event.modifiers.subtracting(own),
                                    interrupted: oppositeHeld,
                                    pointerInputCount: event.pointerInputCount)
            return []

        case .up:
            heldModifierKeys.remove(code)
            pruneHeldModifiers(event.modifiers)
            guard let pending = pendingTap, pending.keyCode == code else { return [] }
            pendingTap = nil

            let duration = event.timestamp - pending.downTime
            // A pointer click while the key was held (⌘-click) makes it a modifier use, not a tap.
            let clicked = event.pointerInputCount != pending.pointerInputCount
            guard !pending.interrupted, !clicked, duration >= 0, duration <= tapThreshold else {
                lastTap = nil
                return []
            }

            let mods = pending.otherModifiers
            var fired = bindings.filter {
                $0.combo.trigger == .tap && $0.combo.keyCode == code && $0.combo.modifiers == mods
            }.map(\.action)

            if let last = lastTap, last.keyCode == code, last.otherModifiers == mods,
               event.timestamp - last.upTime >= 0, event.timestamp - last.upTime <= doubleTapInterval {
                fired += bindings.filter {
                    $0.combo.trigger == .doubleTap && $0.combo.keyCode == code && $0.combo.modifiers == mods
                }.map(\.action)
                lastTap = nil
            } else {
                lastTap = CompletedTap(keyCode: code, upTime: event.timestamp, otherModifiers: mods,
                                       pointerInputCount: event.pointerInputCount)
            }
            return fired
        }
    }

    /// Drops held modifier keys whose generic modifier is no longer reported (missed key ups).
    private func pruneHeldModifiers(_ modifiers: Modifiers) {
        heldModifierKeys = heldModifierKeys.filter { code in
            guard let m = KeyCode.modifierKeys[code] else { return false }
            return modifiers.contains(m)
        }
    }
}

/// Modifier comparison of `.press` combos (shared by every `KeyComboMatcher`).
enum KeyComboModifierMatching {
    /// Keys for which macOS sets the secondary-fn flag on its own.
    static let implicitFunctionKeys: Set<UInt16> = [
        KeyCode.arrowLeft, KeyCode.arrowRight, KeyCode.arrowUp, KeyCode.arrowDown,
        KeyCode.home, KeyCode.end, KeyCode.pageUp, KeyCode.pageDown, KeyCode.forwardDelete,
        0x72, // Help / Insert
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F, // F1–F12
        0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A, // F13–F20
    ]

    static func pressModifiersMatch(_ required: Modifiers, _ held: Modifiers, keyCode: UInt16) -> Bool {
        if implicitFunctionKeys.contains(keyCode) {
            return required.subtracting(.function) == held.subtracting(.function)
        }
        return required == held
    }
}
