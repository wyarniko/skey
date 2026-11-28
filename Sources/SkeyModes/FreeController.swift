import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay

/// What free mode needs from its velocity integrator: `FreeMotion` (SkeyCore); tests drive the engine with a fake.
protocol FreeMotionStepping {
    var isMoving: Bool { get }
    mutating func step(direction: CGVector, fastCount: Int, slow: Bool, dt: TimeInterval) -> CGVector
    mutating func stop()
}

extension FreeMotion: FreeMotionStepping {}

/// Clocks of free mode (docs/ARCHITECTURE.md, "Free mode").
enum FreeTiming {
    /// Frame timer: 120 Hz while a direction or wheel key is held or the cursor still glides.
    static let frameInterval: TimeInterval = 1.0 / 120.0
    /// Housekeeping timer while no frames run: indicator follows the real mouse, lost key ups, idle timeout.
    static let idleInterval: TimeInterval = 1.0 / 20.0
    /// A stalled main thread must not turn into one huge jump.
    static let maxStep: TimeInterval = 1.0 / 30.0
    /// After the left-button key's release, the text-input check runs this much later.
    static let textInputCheckDelay: TimeInterval = 0.15
}

/// A side effect the free-mode engine asks for. `FreeMode` applies them in order through `MouseController`.
enum FreeEffect: Equatable {
    /// Move the cursor (a dragged event while a button is held).
    case move(CGPoint)
    case mouseDown(CGPoint, MouseButton, clickCount: Int, modifiers: Modifiers)
    case mouseUp(CGPoint, MouseButton)
    /// One wheel event, `MouseController.scroll` convention.
    case scroll(dx: CGFloat, dy: CGFloat)
}

/// The numbers of `FreeConfig` the engine uses itself (the motion model reads its own), sanitized like
/// `FreeMotion` does: a negative or non-finite speed falls back to the default, a non-positive or non-finite
/// multiplier counts as 1, a non-positive idle timeout means never.
struct FreeSettings: Equatable {
    var scrollSpeed: Double
    var fastMultiplier: Double
    var slowMultiplier: Double
    /// Wheel keys: `scrollFastMultiplier` / `scrollSlowMultiplier`, else the movement multipliers.
    var scrollFastMultiplier: Double
    var scrollSlowMultiplier: Double
    /// Seconds without a key press (and nothing held) before free mode exits; 0 = never.
    var idleTimeout: TimeInterval
    /// `NSEvent.doubleClickInterval` at activation.
    var doubleClickInterval: TimeInterval

    /// Wheel keys never scroll faster than this, points per second.
    static let maxScrollSpeed: Double = 30_000

    init(_ config: FreeConfig, doubleClickInterval: TimeInterval) {
        func multiplier(_ v: Double) -> Double { v.isFinite && v > 0 ? v : 1 }
        scrollSpeed = config.scrollSpeed.isFinite && config.scrollSpeed >= 0 ? config.scrollSpeed
            : FreeConfig().scrollSpeed
        fastMultiplier = multiplier(config.fastMultiplier)
        slowMultiplier = multiplier(config.slowMultiplier)
        scrollFastMultiplier = config.scrollFastMultiplier.map(multiplier) ?? fastMultiplier
        scrollSlowMultiplier = config.scrollSlowMultiplier.map(multiplier) ?? slowMultiplier
        idleTimeout = config.idleTimeout.isFinite && config.idleTimeout > 0 ? config.idleTimeout : 0
        self.doubleClickInterval = doubleClickInterval.isFinite && doubleClickInterval > 0 ? doubleClickInterval : 0.5
    }
}

/// The pure part of free mode: held keys, the floating-point cursor, motion, buttons, wheel keys and the idle
/// clock. No side effects: every call returns the `FreeEffect`s to apply. Main thread (owned by `FreeMode`).
///
/// Cursor position: the engine keeps a floating-point position that starts at the cursor and is re-synced
/// whenever the real cursor is more than `syncTolerance` from the path of the last few points the engine posted
/// (the user moved the mouse; one or two frames of lag in the reported location are tolerated).
struct FreeController<Motion: FreeMotionStepping> {
    let settings: FreeSettings
    private(set) var keys = FreeHeldKeys()
    private(set) var motion: Motion
    /// Where the engine last put the cursor (CG global, fractional).
    private(set) var position: CGPoint
    /// Monotonic seconds of the last key down, or of the last tick with something held or gliding.
    private(set) var lastActivity: TimeInterval

    private var clicks: FreeClickCounter
    private var wheel = FreeScrollAccumulator()
    /// Recently posted points, oldest first (at most `postedHistory`).
    private var posted: [CGPoint]
    private var lastFrame: TimeInterval?

    static var syncTolerance: CGFloat { 2 }
    private static var postedHistory: Int { 3 }
    /// Smaller moves are not posted.
    private static var minimumMove: CGFloat { 0.01 }

    init(motion: Motion, settings: FreeSettings, cursor: CGPoint, now: TimeInterval) {
        self.motion = motion
        self.settings = settings
        clicks = FreeClickCounter(interval: settings.doubleClickInterval)
        position = cursor
        posted = [cursor]
        lastActivity = now
    }

    // MARK: - Keys

    /// A key down with its keymap action. Every key down counts as activity (also the ones that pass).
    /// The caller handles `.exit` and `.pass` (the returned effects are then empty).
    mutating func keyDown(_ event: KeyEvent, action: FreeKeyAction?, now: TimeInterval, cursor: CGPoint,
                          screens: [CGRect]) -> (route: FreeKeyDown, effects: [FreeEffect]) {
        lastActivity = now
        let route = FreeKeyRouter.route(event, action: action)
        switch route {
        case .exit, .pass, .ignore:
            return (route, [])
        case .hold(let held):
            keys.hold(event.keyCode, held)
            return (route, [])
        case .jump(let direction):
            sync(cursor)
            guard let screen = FreeGeometry.screen(for: position, screens: screens) else { return (route, []) }
            motion.stop()
            return (route, moveTo(FreeGeometry.edgePoint(from: position, direction: direction, screen: screen)))
        case .press(let button, let modifiers):
            sync(cursor)
            var effects: [FreeEffect] = []
            // One button at a time: another button key releases the held button first.
            if let previous = keys.setButton(event.keyCode, button) {
                effects.append(.mouseUp(position, previous))
            }
            let count = clicks.press(button, at: position, time: now)
            effects.append(.mouseDown(position, button, clickCount: count, modifiers: modifiers))
            return (route, effects)
        }
    }

    /// A key up (or a key found up by the HID check). Releases what that key held; a button key releases its
    /// button where the cursor is.
    mutating func keyUp(_ keyCode: UInt16, now: TimeInterval, cursor: CGPoint)
        -> (released: FreeHeldKeys.Released?, effects: [FreeEffect]) {
        guard let released = keys.release(keyCode) else { return (nil, []) }
        lastActivity = now
        switch released {
        case .button(let button):
            sync(cursor)
            return (released, [.mouseUp(position, button)])
        case .scroll:
            if !keys.isScrolling { wheel.reset() }
            return (released, [])
        case .move, .fast, .slow:
            return (released, [])
        }
    }

    /// Releases every held key the HID system no longer reports as down (lost key ups: tap timeout, Space switch).
    mutating func releaseLostKeys(now: TimeInterval, cursor: CGPoint, isKeyDown: (UInt16) -> Bool) -> [FreeEffect] {
        var effects: [FreeEffect] = []
        for code in keys.keyCodes where !isKeyDown(code) {
            effects += keyUp(code, now: now, cursor: cursor).effects
        }
        return effects
    }

    /// Forgets the held button after the mode released it on its own (deactivation).
    mutating func forgetButton() { keys.clearButton() }

    /// Where the mode releases a button it lets go of on its own (deactivation): where it last put the cursor, or
    /// the real cursor when the user moved the mouse (`sync`). The reported location trails the posted points by up
    /// to a frame; releasing there would post a small drag backwards first.
    mutating func releasePoint(cursor: CGPoint) -> CGPoint {
        sync(cursor)
        return position
    }

    // MARK: - Frames

    /// True while the frame timer has work: a direction or wheel key is held, or the cursor still glides.
    var needsFrames: Bool { !keys.moves.isEmpty || !keys.scrolls.isEmpty || motion.isMoving }

    /// The frame timer starts: the first frame (run right away) advances by one frame interval, so a short
    /// tap still moves.
    mutating func framesStarted(now: TimeInterval) {
        lastFrame = now - FreeTiming.frameInterval
    }

    /// The frame timer stopped: the next start measures from scratch, and only the last posted point still
    /// counts as "where the engine put the cursor".
    mutating func framesStopped() {
        lastFrame = nil
        wheel.reset()
        posted = [posted.last ?? position]
    }

    /// One frame: motion step (dt = real elapsed time, clamped to 0…1/30 s), cursor kept on screen, wheel keys.
    mutating func frame(now: TimeInterval, cursor: CGPoint, screens: [CGRect]) -> [FreeEffect] {
        let elapsed = lastFrame.map { now - $0 } ?? FreeTiming.frameInterval
        lastFrame = now
        let dt = min(max(0, elapsed), FreeTiming.maxStep)
        sync(cursor)

        var effects: [FreeEffect] = []
        let d = motion.step(direction: keys.direction, fastCount: keys.fastCount, slow: keys.isSlow, dt: dt)
        if d.dx.isFinite, d.dy.isFinite, d.dx != 0 || d.dy != 0 {
            let next = CGPoint(x: position.x + d.dx, y: position.y + d.dy)
            effects += moveTo(FreeGeometry.keepOnScreen(next, from: position, screens: screens))
        }
        let scroll = wheel.step(direction: keys.scrollDirection, speed: scrollSpeed, dt: dt)
        if scroll != .zero { effects.append(.scroll(dx: scroll.dx, dy: scroll.dy)) }
        if !keys.isEmpty || motion.isMoving { lastActivity = now }
        return effects
    }

    /// Wheel speed with the held fast / slow keys applied, points per second.
    var scrollSpeed: Double {
        var speed = settings.scrollSpeed * pow(settings.scrollFastMultiplier, Double(keys.fastCount))
        if keys.isSlow { speed *= settings.scrollSlowMultiplier }
        return speed.isFinite ? min(speed, FreeSettings.maxScrollSpeed) : FreeSettings.maxScrollSpeed
    }

    /// Re-syncs the position with the real cursor when the user moved the mouse.
    mutating func sync(_ cursor: CGPoint) {
        guard FreeGeometry.distance(cursor, toPath: posted) > Self.syncTolerance else { return }
        position = cursor
        posted = [cursor]
    }

    private mutating func moveTo(_ point: CGPoint) -> [FreeEffect] {
        let previous = posted.last ?? position
        position = point
        guard FreeGeometry.distance(point, previous) >= Self.minimumMove else { return [] }
        posted.append(point)
        if posted.count > Self.postedHistory { posted.removeFirst(posted.count - Self.postedHistory) }
        return [.move(point)]
    }

    // MARK: - State

    /// `free.idleTimeout` elapsed since the last activity with nothing held and nothing gliding.
    func idleExpired(now: TimeInterval) -> Bool {
        settings.idleTimeout > 0 && keys.isEmpty && !motion.isMoving && now - lastActivity >= settings.idleTimeout
    }

    var heldButton: MouseButton? { keys.button?.button }

    /// Indicator dot style: a held button wins over a held wheel key.
    var indicatorStyle: CursorIndicatorState.Style {
        if keys.button != nil { return .buttonDown }
        if keys.isScrolling { return .scrolling }
        return .normal
    }
}
