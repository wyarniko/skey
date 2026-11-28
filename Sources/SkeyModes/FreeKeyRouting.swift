import CoreGraphics
import Foundation
import SkeyCore

/// What free mode does with one key down, before any state is touched. Pure; see `FreeKeyRouter.route`.
enum FreeKeyDown: Equatable {
    /// Esc: release a held button and leave free mode.
    case exit
    /// A shortcut for the app (⌘ or ⌃ held): the event passes through untouched.
    case pass
    /// Consumed without effect (auto-repeat, unbound key). Still counts as activity.
    case ignore
    /// ⇧ + a move key: jump to that edge of the current screen (one step, no hold).
    case jump(FreeDirection)
    /// Start holding a move, scroll, fast or slow key (tracked by key code until its key up).
    case hold(FreeKeyAction)
    /// Press a mouse button with these modifiers; it is released on the key's key up.
    case press(MouseButton, Modifiers)
}

/// Key-down routing rules of free mode (docs/ARCHITECTURE.md, "Free mode").
enum FreeKeyRouter {
    /// Modifiers a button press passes on: ⇧ and ⌥ for every button, ⌘ and ⌃ too on the left button
    /// (⌘-click opens a link in a new tab, ⇧-click extends a selection).
    static func pressModifiers(for button: MouseButton, held: Modifiers) -> Modifiers {
        let allowed: Modifiers = button == .left ? [.shift, .option, .command, .control] : [.shift, .option]
        return held.intersection(allowed)
    }

    /// - Esc → `.exit`, unless ⌘ or ⌃ is held (⌥⌘Esc must still reach Force Quit).
    /// - A button key → `.press` (also with ⌘ / ⌃ on the left button); with ⌘ or ⌃ on any other button the
    ///   key passes like every shortcut. Auto-repeats are ignored.
    /// - Any other key with ⌘ or ⌃ held → `.pass`.
    /// - Auto-repeat → `.ignore` (held keys are tracked from the first key down to the key up).
    /// - ⇧ + move key → `.jump`; move / scroll / fast / slow keys → `.hold`; unbound → `.ignore`.
    static func route(_ event: KeyEvent, action: FreeKeyAction?) -> FreeKeyDown {
        let mods = event.modifiers
        let shortcut = mods.contains(.command) || mods.contains(.control)
        if event.special == .escape {
            return shortcut ? .pass : .exit
        }
        if case .button(let button)? = action {
            if shortcut && button != .left { return .pass }
            if event.isRepeat { return .ignore }
            return .press(button, pressModifiers(for: button, held: mods))
        }
        if shortcut { return .pass }
        guard !event.isRepeat, let action else { return .ignore }
        switch action {
        case .move(let direction):
            return mods.contains(.shift) ? .jump(direction) : .hold(action)
        case .scroll, .fast, .slow:
            return .hold(action)
        case .button:
            return .ignore // handled above
        }
    }
}

/// Keys free mode currently holds, by key code. Pure.
///
/// A key belongs to one category (the keymap resolves one action per key). Several keys can hold the same
/// direction (`l` and →); the direction counts once. At most one button key is held (`setButton` replaces it).
struct FreeHeldKeys: Equatable {
    private(set) var moves: [UInt16: FreeDirection] = [:]
    private(set) var scrolls: [UInt16: FreeDirection] = [:]
    private(set) var fast: Set<UInt16> = []
    private(set) var slow: Set<UInt16> = []
    /// The held button key and its button.
    private(set) var button: (keyCode: UInt16, button: MouseButton)?

    /// What a released key was holding.
    enum Released: Equatable {
        case move, scroll, fast, slow
        case button(MouseButton)
    }

    static func == (a: FreeHeldKeys, b: FreeHeldKeys) -> Bool {
        a.moves == b.moves && a.scrolls == b.scrolls && a.fast == b.fast && a.slow == b.slow
            && a.button?.keyCode == b.button?.keyCode && a.button?.button == b.button?.button
    }

    /// Starts holding `keyCode` for a move, scroll, fast or slow action (a button action is ignored here, use
    /// `setButton`). A key that was held for something else is re-assigned.
    mutating func hold(_ keyCode: UInt16, _ action: FreeKeyAction) {
        removeHold(keyCode)
        switch action {
        case .move(let direction): moves[keyCode] = direction
        case .scroll(let direction): scrolls[keyCode] = direction
        case .fast: fast.insert(keyCode)
        case .slow: slow.insert(keyCode)
        case .button: break
        }
    }

    /// Makes `keyCode` the held button key. Returns the button that was held before (by another key), which the
    /// caller must release first; nil when none.
    @discardableResult
    mutating func setButton(_ keyCode: UInt16, _ newButton: MouseButton) -> MouseButton? {
        let previous = button?.button
        removeHold(keyCode)
        button = (keyCode, newButton)
        return previous
    }

    /// Forgets the held button without a key up (the mode released it itself).
    mutating func clearButton() { button = nil }

    /// The key went up (or was found up): what it held, nil when it held nothing.
    @discardableResult
    mutating func release(_ keyCode: UInt16) -> Released? {
        if let held = button, held.keyCode == keyCode {
            button = nil
            return .button(held.button)
        }
        if moves.removeValue(forKey: keyCode) != nil { return .move }
        if scrolls.removeValue(forKey: keyCode) != nil { return .scroll }
        if fast.remove(keyCode) != nil { return .fast }
        if slow.remove(keyCode) != nil { return .slow }
        return nil
    }

    private mutating func removeHold(_ keyCode: UInt16) {
        moves[keyCode] = nil
        scrolls[keyCode] = nil
        fast.remove(keyCode)
        slow.remove(keyCode)
        if button?.keyCode == keyCode { button = nil }
    }

    /// Every held key code (for the HID key-state check), sorted for determinism.
    var keyCodes: [UInt16] {
        var codes = Set(moves.keys).union(scrolls.keys).union(fast).union(slow)
        if let button { codes.insert(button.keyCode) }
        return codes.sorted()
    }

    var isEmpty: Bool { moves.isEmpty && scrolls.isEmpty && fast.isEmpty && slow.isEmpty && button == nil }

    /// (right − left, down − up), components -1, 0 or 1 (y grows down).
    var direction: CGVector { Self.vector(Set(moves.values)) }

    /// Held scroll directions in `MouseController.scroll` convention: dy > 0 reveals content below (scroll down),
    /// dx > 0 reveals content to the right. Components -1, 0 or 1.
    var scrollDirection: CGVector { Self.vector(Set(scrolls.values)) }

    var isScrolling: Bool { !scrolls.isEmpty }
    var fastCount: Int { fast.count }
    var isSlow: Bool { !slow.isEmpty }

    private static func vector(_ directions: Set<FreeDirection>) -> CGVector {
        func v(_ d: FreeDirection) -> CGFloat { directions.contains(d) ? 1 : 0 }
        return CGVector(dx: v(.right) - v(.left), dy: v(.down) - v(.up))
    }
}

/// Click counting for keyboard buttons: repeated presses of the same button within the double-click interval
/// and `radius` points of the previous press raise the click count (double, triple click). Pure.
struct FreeClickCounter: Equatable {
    var interval: TimeInterval
    var radius: CGFloat = 4

    private var last: (button: MouseButton, time: TimeInterval, point: CGPoint, count: Int)?

    init(interval: TimeInterval, radius: CGFloat = 4) {
        self.interval = interval
        self.radius = radius
    }

    static func == (a: FreeClickCounter, b: FreeClickCounter) -> Bool {
        a.interval == b.interval && a.radius == b.radius && a.last?.button == b.last?.button
            && a.last?.time == b.last?.time && a.last?.point == b.last?.point && a.last?.count == b.last?.count
    }

    /// Records a press and returns its click count, 1...3 (a fourth quick press stays a triple click).
    mutating func press(_ button: MouseButton, at point: CGPoint, time: TimeInterval) -> Int {
        var count = 1
        if let last, last.button == button, time >= last.time, time - last.time <= interval,
           FreeGeometry.distance(point, last.point) <= radius {
            count = min(3, last.count + 1)
        }
        last = (button, time, point, count)
        return count
    }

    mutating func reset() { last = nil }
}

/// Wheel keys: `speed` points per second along the held directions, whole pixels per event with the
/// fractional rest carried to the next tick (like scroll mode). Pure.
struct FreeScrollAccumulator: Equatable {
    private(set) var carry: CGVector = .zero

    /// The whole-pixel delta to post for this tick (zero when nothing should be posted). `direction` components
    /// are -1, 0 or 1; `dt` is clamped to 0…`FreeTiming.maxStep`.
    mutating func step(direction: CGVector, speed: Double, dt: TimeInterval) -> CGVector {
        guard direction != .zero, speed.isFinite, speed > 0 else {
            carry = .zero
            return .zero
        }
        let t = CGFloat(min(max(0, dt), FreeTiming.maxStep))
        let s = CGFloat(speed)
        let x = direction.dx * s * t + carry.dx
        let y = direction.dy * s * t + carry.dy
        let ix = x.rounded(.towardZero)
        let iy = y.rounded(.towardZero)
        carry = CGVector(dx: x - ix, dy: y - iy)
        return CGVector(dx: ix, dy: iy)
    }

    mutating func reset() { carry = .zero }
}

/// Screen geometry of free mode. Pure; every rect and point is CG global.
enum FreeGeometry {
    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    /// Distance from `p` to the segment a–b.
    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x, aby = b.y - a.y
        let lengthSquared = abx * abx + aby * aby
        guard lengthSquared > 0 else { return distance(p, a) }
        let t = min(1, max(0, ((p.x - a.x) * abx + (p.y - a.y) * aby) / lengthSquared))
        return distance(p, CGPoint(x: a.x + t * abx, y: a.y + t * aby))
    }

    /// Distance from `p` to the path through `points` (one point → distance to it; none → infinity).
    static func distance(_ p: CGPoint, toPath points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return .infinity }
        guard points.count > 1 else { return distance(p, first) }
        var best = CGFloat.infinity
        for i in 1 ..< points.count {
            best = min(best, distance(p, toSegment: points[i - 1], points[i]))
        }
        return best
    }

    /// `p` clamped into `rect`: x in [minX, maxX − margin], y in [minY, maxY − margin] (`CGRect.contains`
    /// excludes the far edges, so the point stays on that screen).
    static func clamp(_ p: CGPoint, into rect: CGRect, margin: CGFloat = 1) -> CGPoint {
        let r = rect.standardized
        return CGPoint(x: min(max(p.x, r.minX), max(r.minX, r.maxX - margin)),
                       y: min(max(p.y, r.minY), max(r.minY, r.maxY - margin)))
    }

    /// Margin to the far edges when motion is clamped. Tiny, so a cursor pushed against the right or bottom edge
    /// stays put: with 1 pt, steps smaller than 1 pt would land back on the screen and alternate with the clamp.
    static let motionMargin: CGFloat = 0.01

    /// The screen containing `p`, else the one nearest to it; nil without screens.
    static func screen(for p: CGPoint, screens: [CGRect]) -> CGRect? {
        if let containing = screens.first(where: { $0.contains(p) }) { return containing }
        return screens.min { distance(p, clamp(p, into: $0)) < distance(p, clamp(p, into: $1)) }
    }

    /// Keeps a moved point on screen: `next` when some screen contains it, else `next` clamped into the screen
    /// `previous` was on (or the screen nearest to `previous`), `motionMargin` inside its far edges.
    /// Unchanged without screens.
    static func keepOnScreen(_ next: CGPoint, from previous: CGPoint, screens: [CGRect]) -> CGPoint {
        if screens.contains(where: { $0.contains(next) }) { return next }
        guard let origin = screen(for: previous, screens: screens) else { return next }
        return clamp(next, into: origin, margin: motionMargin)
    }

    /// ⇧ + move key: the point on that edge of `screen` (the other coordinate kept, clamped into the screen).
    static func edgePoint(from p: CGPoint, direction: FreeDirection, screen: CGRect) -> CGPoint {
        let r = screen.standardized
        let inside = clamp(p, into: r)
        switch direction {
        case .up: return CGPoint(x: inside.x, y: r.minY)
        case .down: return CGPoint(x: inside.x, y: max(r.minY, r.maxY - 1))
        case .left: return CGPoint(x: r.minX, y: inside.y)
        case .right: return CGPoint(x: max(r.minX, r.maxX - 1), y: inside.y)
        }
    }
}
