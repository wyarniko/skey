import Foundation
import SkeyCore

/// What `ModeCoordinator` does for a request to change modes. Pure; the coordinator carries it out.
///
/// The three requests (docs/ARCHITECTURE.md, "Default global hotkeys", "Mode handover", "Commands"):
/// - toggle (hotkey, menu, URL `skey://grid`): the active mode's own toggle closes it; any other is activated,
///   switching from the active mode;
/// - set (URL / skeyctl `on` and `off`): `on` activates unless that mode is already active, `off` closes it only
///   when it is the active one;
/// - handover (`Mode.switchMode`): the active mode is replaced by a fresh `next` (same kind → restarted).
/// Closing is always allowed. Activating or switching is refused while a blocker is reported (keyboard tap not
/// running, Secure Event Input); the active mode, which would get no keys either, is closed and the reason shown.
enum ModeTransition: Equatable {
    /// Nothing to do.
    case none
    /// Deactivate the active mode (idle notification).
    case close
    /// Deactivate the active mode, if any, and flash the reason.
    case refuse(String)
    /// Nothing is active: activate `kind`.
    case activate(ModeKind)
    /// Deactivate the active mode and activate `kind`, without an intermediate idle notification.
    case replace(ModeKind)

    static func toggle(_ kind: ModeKind, active: ModeKind?, blocker: String?) -> ModeTransition {
        if active == kind { return .close }
        return start(kind, active: active, blocker: blocker)
    }

    static func set(_ kind: ModeKind, on: Bool, active: ModeKind?, blocker: String?) -> ModeTransition {
        let isActive = active == kind
        guard on != isActive else { return .none }
        return on ? start(kind, active: active, blocker: blocker) : .close
    }

    /// Only an active mode hands over; with nothing active the request is stale and ignored.
    static func handover(to next: ModeKind, active: ModeKind?, blocker: String?) -> ModeTransition {
        guard active != nil else { return .none }
        if let blocker { return .refuse(blocker) }
        return .replace(next)
    }

    private static func start(_ kind: ModeKind, active: ModeKind?, blocker: String?) -> ModeTransition {
        if let blocker { return .refuse(blocker) }
        return active == nil ? .activate(kind) : .replace(kind)
    }

    /// False for a refused activation: the coordinator then treats the hotkey that asked for it like a suppressed
    /// one (the HUD explains why), so its key reaches the app.
    var acted: Bool {
        switch self {
        case .refuse: return false
        case .none, .close, .activate, .replace: return true
        }
    }
}
