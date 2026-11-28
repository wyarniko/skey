import AppKit
import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

// The system services hint, grid and scroll mode use, as small protocols. The app passes the real objects
// (`MouseController`, `OverlayManager`, `AccessibilityScanner`, `MissionControlWatch`); the mode tests pass recorders,
// so the state machines run without posting events, opening panels or touching the AX tree. Main thread, like the
// objects.

/// Pointer operations of the modes (a subset of `MouseController`, same semantics).
protocol ModePointer: AnyObject {
    var cursorLocation: CGPoint { get }
    var isButtonDown: Bool { get }
    func move(to point: CGPoint)
    func click(at point: CGPoint, button: MouseButton, count: Int, modifiers: Modifiers)
    func mouseDown(at point: CGPoint, button: MouseButton, clickCount: Int, modifiers: Modifiers)
    func mouseUp(at point: CGPoint, button: MouseButton, modifiers: Modifiers)
    func dragMove(to point: CGPoint, button: MouseButton, duration: TimeInterval, completion: (() -> Void)?)
    func parkCursor(near point: CGPoint)
}

extension MouseController: ModePointer {}

/// Overlay operations of hint and grid mode (a subset of `OverlayManager`, same semantics).
protocol ModeOverlayDrawing: AnyObject {
    func showHints(_ state: HintOverlayState)
    func showGrid(_ state: GridOverlayState)
    func showHUD(_ text: String, screenPoint: CGPoint?)
    func flashHUD(_ text: String, duration: TimeInterval, screenPoint: CGPoint?)
    func hideHUD()
    func hideAll()
}

extension OverlayManager: ModeOverlayDrawing {}

/// The AX scan hint mode runs (a subset of `AccessibilityScanner`, same semantics: completion on main exactly once
/// unless cancelled, a new scan cancels the previous one).
protocol HintTargetScanning: AnyObject {
    func scanApplication(pid: pid_t, options: ScanOptions, completion: @escaping ([UIElementTarget]) -> Void)
    func cancel()
}

extension AccessibilityScanner: HintTargetScanning {}

/// Pointer operations of scroll mode (a subset of `MouseController`, same semantics).
protocol ScrollPointer: AnyObject {
    var cursorLocation: CGPoint { get }
    func move(to point: CGPoint)
    func scroll(dx: CGFloat, dy: CGFloat)
}

extension MouseController: ScrollPointer {}

/// Overlay operations of scroll mode (a subset of `OverlayManager`, same semantics).
protocol ScrollOverlayDrawing: AnyObject {
    func showScroll(_ state: ScrollOverlayState)
    func showHUD(_ text: String, screenPoint: CGPoint?)
    func flashHUD(_ text: String, duration: TimeInterval, screenPoint: CGPoint?)
    func hideAll()
}

extension OverlayManager: ScrollOverlayDrawing {}

/// A `MissionControlWatch` as hint and scroll mode use it: `start(onOpen)` while the mode is active (`onOpen` runs
/// once, on main, the first time the overview is showing; the watch is stopped before it runs; starting again
/// replaces the callback), `stop()` when it ends. Tests pass closures that record the calls and fire `onOpen`.
struct ModeMissionControlWatch {
    var start: (_ onOpen: @escaping () -> Void) -> Void
    var stop: () -> Void

    /// A new `MissionControlWatch` (polls `MissionControl.snapshot()` off main every 0.25 s while started).
    static func system() -> ModeMissionControlWatch {
        let watch = MissionControlWatch()
        return ModeMissionControlWatch(start: { watch.start(onOpen: $0) }, stop: { watch.stop() })
    }
}

/// Feedback sounds (`config.general.playSounds`).
enum ModeSound: Equatable, Sendable {
    /// "Tink": a click was performed.
    case click
    /// "Funk": a typed key matched nothing.
    case noMatch
}
