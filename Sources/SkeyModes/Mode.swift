import Foundation
import SkeyCore

public enum ModeKind: String, CaseIterable, Sendable {
    case hints, scroll, grid, free, search, windows

    public var hotkeyAction: HotkeyAction {
        switch self {
        case .hints: return .hints
        case .scroll: return .scroll
        case .grid: return .grid
        case .free: return .free
        case .search: return .search
        case .windows: return .windows
        }
    }

    public init(_ action: HotkeyAction) {
        switch action {
        case .hints: self = .hints
        case .scroll: self = .scroll
        case .grid: self = .grid
        case .free: self = .free
        case .search: self = .search
        case .windows: self = .windows
        }
    }

    /// Menu and settings title: "Hints", "Free mode", "Window switcher".
    public var title: String {
        switch self {
        case .hints: return "Hints"
        case .scroll: return "Scroll"
        case .grid: return "Grid"
        case .free: return "Free mode"
        case .search: return "Search"
        case .windows: return "Window switcher"
        }
    }
}

/// A keyboard-modal state. While a mode is active the coordinator routes every keyboard event to it.
///
/// Contract:
/// - `activate()` shows UI and starts async work (scans); it must return immediately.
/// - `handle(_:)` returns `.consume` for keys it uses. Unused printable keys should also be consumed so
///   they do not leak into the app; modifier events (`isModifierKey`) are always passed by the
///   interceptor, whatever is returned.
/// - When the mode is done (click performed, Esc), it calls `finish()`. The coordinator then calls
///   `deactivate()`. `deactivate()` must hide the overlay, stop timers, cancel scans, release a held
///   mouse button, and be idempotent.
/// - To hand over to another mode (grid → free mode after a move, hints → search on "/"), the mode calls
///   `switchMode(kind)`. The coordinator deactivates this mode and activates a fresh `kind` mode (same
///   checks as a hotkey; a refused activation just ends this mode). Safe to call from inside `handle(_:)`;
///   the mode must not touch the overlay after the call.
public protocol Mode: AnyObject {
    var kind: ModeKind { get }
    /// Set by the coordinator; call it to request exit.
    var finish: () -> Void { get set }
    /// Set by the coordinator; call it to replace this mode with another one.
    var switchMode: (ModeKind) -> Void { get set }
    func activate()
    func deactivate()
    func handle(_ event: KeyEvent) -> KeyDisposition
    /// Whether this mode uses `combo` itself while it is active, so the global hotkey bound to the same combo does
    /// not fire and the events reach `handle(_:)` instead (grid mode: left ⌥ tap moves the cursor although it is the
    /// free-mode hotkey). Default: false.
    func claimsHotkey(_ combo: KeyCombo) -> Bool
}

public extension Mode {
    func claimsHotkey(_ combo: KeyCombo) -> Bool { false }
}
