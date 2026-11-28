import Foundation

/// Result of handling a keyboard event: let it reach the focused app or swallow it.
public enum KeyDisposition: Sendable, Equatable {
    case pass
    case consume
}

public enum KeyPhase: Sendable, Equatable {
    case down
    case up
}

/// Non-printing keys that modes care about.
public enum SpecialKey: Sendable, Equatable {
    case escape, tab, space, returnKey, backspace, forwardDelete
    case arrowUp, arrowDown, arrowLeft, arrowRight
    case home, end, pageUp, pageDown

    public static func from(keyCode: UInt16) -> SpecialKey? {
        switch keyCode {
        case KeyCode.escape: return .escape
        case KeyCode.tab: return .tab
        case KeyCode.space: return .space
        case KeyCode.returnKey, KeyCode.keypadEnter: return .returnKey
        case KeyCode.backspace: return .backspace
        case KeyCode.forwardDelete: return .forwardDelete
        case KeyCode.arrowUp: return .arrowUp
        case KeyCode.arrowDown: return .arrowDown
        case KeyCode.arrowLeft: return .arrowLeft
        case KeyCode.arrowRight: return .arrowRight
        case KeyCode.home: return .home
        case KeyCode.end: return .end
        case KeyCode.pageUp: return .pageUp
        case KeyCode.pageDown: return .pageDown
        default: return nil
        }
    }
}

/// A keyboard event as seen by the hotkey matcher and the modes.
///
/// Produced by `KeyboardInterceptor` (SkeyPlatform) from CGEvents of type keyDown, keyUp and flagsChanged.
/// A flagsChanged event becomes `isModifierKey == true` with `phase == .down` when the modifier key
/// identified by `keyCode` went down and `.up` when it was released.
public struct KeyEvent: Sendable, Equatable {
    public var keyCode: UInt16
    public var phase: KeyPhase
    /// Keyboard auto-repeat (key held down).
    public var isRepeat: Bool
    /// True for flagsChanged events (a modifier key or caps lock changed state).
    public var isModifierKey: Bool
    /// Generic modifiers held *after* this event was applied.
    public var modifiers: Modifiers
    /// Base character of the physical key in the user's ASCII-capable keyboard layout: lowercased and
    /// unshifted ("j", ";", "1"), so labels work even when a Cyrillic input source is active.
    /// nil for non-printing keys (Esc, Tab, Space, arrows, modifiers, F-keys).
    public var character: String?
    /// Key down only: the text this key types in the CURRENT input source with the held Shift / Option /
    /// Caps Lock state ("Ж", "?", "é"), as the focused app would receive it. nil for key ups, non-printing
    /// keys, control characters, and while ⌘ or ⌃ is held. Used by search mode; labels use `character`.
    public var text: String?
    /// Caps Lock is on (key events only; flagsChanged of Caps Lock is reported as a modifier key).
    public var capsLock: Bool
    public var special: SpecialKey?
    /// Seconds, monotonic clock (CGEvent timestamp converted to seconds, or ProcessInfo.systemUptime).
    public var timestamp: TimeInterval
    /// Modifier (flagsChanged) events only: running total of system-wide mouse-button presses
    /// (HID counters for left/right/other mouse down), wrapping. If it differs between a modifier's
    /// down and up, a pointer click happened while the modifier was held (⌘-click), so it is not a tap.
    /// 0 when unknown (tests, non-modifier events).
    public var pointerInputCount: UInt32
    /// Side-specific modifier keys held after this event (`KeyCode.leftCommand`, ...), from the event's device
    /// flags. A modifier whose event carries no device bits counts as both sides held. Empty when unknown (tests).
    public var heldModifierKeys: Set<UInt16>

    public init(keyCode: UInt16, phase: KeyPhase, isRepeat: Bool = false, isModifierKey: Bool = false,
                modifiers: Modifiers = [], character: String? = nil, special: SpecialKey? = nil,
                timestamp: TimeInterval = 0, pointerInputCount: UInt32 = 0, text: String? = nil,
                capsLock: Bool = false, heldModifierKeys: Set<UInt16> = []) {
        self.keyCode = keyCode
        self.phase = phase
        self.isRepeat = isRepeat
        self.isModifierKey = isModifierKey
        self.modifiers = modifiers
        self.character = character
        self.text = text
        self.capsLock = capsLock
        self.special = special ?? SpecialKey.from(keyCode: keyCode)
        self.timestamp = timestamp
        self.pointerInputCount = pointerInputCount
        self.heldModifierKeys = heldModifierKeys
    }

    public var isDown: Bool { phase == .down }
}
