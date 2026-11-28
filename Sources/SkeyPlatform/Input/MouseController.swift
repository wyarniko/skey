import AppKit
import CoreGraphics
import Foundation
import SkeyCore

/// Synthesizes mouse and scroll-wheel events (CGEvent posted to `.cghidEventTap`).
/// All points are CG global coordinates. Every posted event carries `SyntheticEventMarker.value`
/// in kCGEventSourceUserData. Main thread only.
///
/// Mouse events look like a real mouse's: each press gets a new kCGMouseEventNumber that its dragged events and
/// its release repeat (macOS 27 ignores synthetic clicks and drags in Mission Control otherwise); dragged events
/// carry the press's button, flags and click state; moved and dragged events carry the movement since the
/// previous position in kCGMouseEventDeltaX/Y (whole points, fractions carried to the next event; apps that track
/// drags by delta need it).
public final class MouseController {
    public static let shared = MouseController()

    /// One source for everything skey posts; its userData marks the events as skey's own.
    private let source: CGEventSource?

    /// Button and flags of the press started by `mouseDown`, used for drags and the release.
    private var downButton: MouseButton = .left
    private var downFlags: CGEventFlags = []
    /// kCGMouseEventClickState of the held press (repeated on its drags and its mouseUp).
    private var downClickState: Int64 = 1
    /// kCGMouseEventNumber of the held press (repeated on its drags and its mouseUp).
    private var downEventNumber: Int64 = 0
    /// Last kCGMouseEventNumber handed out; every press takes the next one.
    private var lastEventNumber: Int64 = MouseController.firstEventNumber - 1
    /// Where the last posted mouse event put the cursor, and when (for movement deltas).
    private var lastPosted: (point: CGPoint, time: TimeInterval)?
    /// Fractions of a point not yet reported in the integer delta fields (free mode moves by fractions).
    private var deltaRemainder = CGVector.zero

    private struct DragAnimation {
        var start: CGPoint
        var end: CGPoint
        var steps: Int
        var step: Int
        var button: MouseButton
        /// false: no button is held, the animation posts plain mouseMoved events.
        var pressed: Bool
        var flags: CGEventFlags
        var completion: (() -> Void)?
    }

    private var drag: DragAnimation?
    private var dragTimer: Timer?

    public init() {
        source = CGEventSource(stateID: .hidSystemState)
        source?.userData = SyntheticEventMarker.value
        // By default the system suppresses local hardware input for 0.25 s after a posted event, which
        // would swallow the user's next keystrokes (chain clicks) and freeze the real mouse.
        source?.localEventsSuppressionInterval = 0
    }

    /// Current cursor position (CG global).
    public var cursorLocation: CGPoint {
        ScreenGeometry.mouseLocation()
    }

    /// Moves the cursor (mouseMoved event, so hover effects trigger).
    /// While a button is held (between `mouseDown` and `mouseUp`) a dragged event is posted instead,
    /// so the press is not broken.
    public func move(to point: CGPoint) {
        let delta = movementDelta(to: point)
        if isButtonDown {
            post(mouseEvent(Self.draggedType(for: downButton), at: point, button: downButton,
                            flags: downFlags, clickState: downClickState, eventNumber: downEventNumber,
                            delta: delta))
        } else {
            post(mouseEvent(.mouseMoved, at: point, button: .left, flags: [], clickState: 0, delta: delta))
        }
    }

    /// Moves to `point` and clicks `count` times (1...3). For count n, posts n down/up pairs with
    /// kCGMouseEventClickState = 1...n so apps see a real double/triple click. `modifiers` are set as the
    /// event flags (⌘-click opens links in a new tab, ⇧-click extends selection).
    /// Buttons: left/right use their own event types; middle/back/forward use otherMouseDown/Up with
    /// button numbers 2/3/4.
    public func click(at point: CGPoint, button: MouseButton = .left, count: Int = 1, modifiers: Modifiers = []) {
        for event in clickEvents(at: point, button: button, count: count, modifiers: modifiers) {
            post(event)
        }
    }

    /// `.click` → click(at:button:count:modifiers:), `.move` → move(to:). `.drag` is not handled here
    /// (use mouseDown / dragMove / mouseUp) and is treated as a move.
    public func perform(_ action: PointerAction, at point: CGPoint, modifiers: Modifiers = []) {
        switch action.kind {
        case .click:
            click(at: point, button: action.button, count: action.clickCount, modifiers: modifiers)
        case .move, .drag:
            move(to: point)
        }
    }

    /// True between `mouseDown` and `mouseUp`.
    public private(set) var isButtonDown = false

    /// Presses `button` at `point`. `clickCount` (1...3) is the kCGMouseEventClickState of this press, so a
    /// keyboard "button" pressed twice quickly makes a real double click (free mode); the dragged events of the
    /// press and `mouseUp` repeat it, and its event number.
    public func mouseDown(at point: CGPoint, button: MouseButton = .left, clickCount: Int = 1,
                          modifiers: Modifiers = []) {
        if isButtonDown {
            // Never leave a press dangling: release the previous one where the cursor is.
            mouseUp(at: recentPostedPoint() ?? cursorLocation, button: downButton)
        }
        cancelDragAnimation()
        let flags = Self.cgFlags(for: modifiers)
        let state = Int64(max(1, min(3, clickCount)))
        let number = nextEventNumber()
        post(mouseEvent(.mouseMoved, at: point, button: button, flags: flags, clickState: 0,
                        delta: movementDelta(to: point)))
        post(mouseEvent(Self.downType(for: button), at: point, button: button, flags: flags, clickState: state,
                        eventNumber: number))
        isButtonDown = true
        downButton = button
        downFlags = flags
        downClickState = state
        downEventNumber = number
    }

    /// Animates the cursor from its current position to `point` over `duration` (at most `maxDragDuration`) posting
    /// left/right/otherMouseDragged events (~60 Hz, at least 8 steps so drag thresholds are crossed).
    /// `completion` runs on the main thread when the cursor arrives.
    ///
    /// While a button is held, the dragged events use the held button (and the modifiers of the
    /// `mouseDown`); without a press the cursor is animated with plain mouseMoved events.
    /// A new `dragMove` or a `mouseUp` cancels an animation in flight; its completion is then not called.
    public func dragMove(to point: CGPoint, button: MouseButton = .left, duration: TimeInterval = 0.15,
                         completion: (() -> Void)? = nil) {
        cancelDragAnimation()
        let pressed = isButtonDown
        // The last posted position when recent: the real cursor may not have caught up with it yet (a
        // `mouseDown` right before), and starting behind it would make the drag jump back first.
        drag = DragAnimation(start: recentPostedPoint() ?? cursorLocation,
                             end: point,
                             steps: Self.dragStepCount(duration: duration),
                             step: 0,
                             button: pressed ? downButton : button,
                             pressed: pressed,
                             flags: pressed ? downFlags : [],
                             completion: completion)
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.dragTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        dragTimer = timer
    }

    public func mouseUp(at point: CGPoint, button: MouseButton = .left, modifiers: Modifiers = []) {
        cancelDragAnimation()
        guard isButtonDown else {
            Log.input.debug("MouseController.mouseUp without a matching mouseDown; ignored")
            return
        }
        // Release the button that is actually held (it may differ from the `button` argument).
        let held = downButton
        let flags = Self.cgFlags(for: modifiers).union(downFlags)
        let previous = recentPostedPoint() ?? cursorLocation
        if Self.distance(previous, point) > 0.5 {
            post(mouseEvent(Self.draggedType(for: held), at: point, button: held, flags: flags,
                            clickState: downClickState, eventNumber: downEventNumber,
                            delta: movementDelta(to: point)))
        }
        post(mouseEvent(Self.upType(for: held), at: point, button: held, flags: flags, clickState: downClickState,
                        eventNumber: downEventNumber))
        isButtonDown = false
        downButton = .left
        downFlags = []
        downClickState = 1
        downEventNumber = 0
    }

    /// `CursorAfterClick.hide`: moves the cursor out of the way on the screen containing `point`.
    ///
    /// A background app cannot hide the cursor, so it is parked: one plain mouseMoved event (not
    /// CGWarpMouseCursorPosition, which skips hover updates and suppresses real input for 0.25 s) to the middle of
    /// an edge of that screen, 1 pt inside it, so the arrow's body is mostly off screen. Edge order: right, bottom,
    /// left; an edge is skipped when the Dock is on it or another screen touches it; never the top edge (menu bar
    /// in full screen, the notch) and never a corner (hot corners). No edge left, or a button held: nothing.
    public func parkCursor(near point: CGPoint) {
        guard !isButtonDown else {
            Log.input.debug("MouseController.parkCursor while a button is held; ignored")
            return
        }
        let screen = ScreenGeometry.screen(containing: point) ?? ScreenGeometry.screenWithMouse()
        let frame = ScreenGeometry.cgFrame(of: screen)
        let others = NSScreen.screens.filter { $0 !== screen }.map(ScreenGeometry.cgFrame(of:))
        guard let target = Self.parkPoint(screenFrame: frame, otherScreens: others, dockEdge: Self.dockEdge()) else {
            Log.input.debug("MouseController.parkCursor: no free edge on this screen; cursor stays")
            return
        }
        cancelDragAnimation()
        post(mouseEvent(.mouseMoved, at: target, button: .left, flags: [], clickState: 0,
                        delta: movementDelta(to: target)))
    }

    /// A screen edge, for `parkPoint`.
    enum ScreenEdge: String, CaseIterable, Sendable {
        case left, right, top, bottom
    }

    /// Where `parkCursor` puts the cursor on a screen with CG frame `screenFrame`; nil when no edge qualifies.
    /// Pure: `otherScreens` are the other screens' CG frames, `dockEdge` the edge the Dock is on.
    static func parkPoint(screenFrame frame: CGRect, otherScreens: [CGRect], dockEdge: ScreenEdge) -> CGPoint? {
        let frame = frame.standardized
        guard frame.width >= 3, frame.height >= 3, frame.width.isFinite, frame.height.isFinite else { return nil }
        for edge in parkEdgeOrder where edge != dockEdge {
            if otherScreens.contains(where: { touches($0.standardized, frame, along: edge) }) { continue }
            switch edge {
            case .right: return CGPoint(x: frame.maxX - 1, y: frame.midY)
            case .bottom: return CGPoint(x: frame.midX, y: frame.maxY - 1)
            case .left: return CGPoint(x: frame.minX + 1, y: frame.midY)
            case .top: continue
            }
        }
        return nil
    }

    /// Edges `parkCursor` tries, in order (never the top).
    static let parkEdgeOrder: [ScreenEdge] = [.right, .bottom, .left]

    /// Whether `other` shares a stretch (more than 1 pt) of `frame`'s `edge`. Screens meeting only at a corner do
    /// not count. 1 pt of slack for rounding in display arrangements.
    static func touches(_ other: CGRect, _ frame: CGRect, along edge: ScreenEdge) -> Bool {
        let slack: CGFloat = 1
        func overlap(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> CGFloat {
            min(a1, b1) - max(a0, b0)
        }
        switch edge {
        case .right:
            return abs(other.minX - frame.maxX) <= slack
                && overlap(other.minY, other.maxY, frame.minY, frame.maxY) > slack
        case .left:
            return abs(other.maxX - frame.minX) <= slack
                && overlap(other.minY, other.maxY, frame.minY, frame.maxY) > slack
        case .bottom:
            return abs(other.minY - frame.maxY) <= slack
                && overlap(other.minX, other.maxX, frame.minX, frame.maxX) > slack
        case .top:
            return abs(other.maxY - frame.minY) <= slack
                && overlap(other.minX, other.maxX, frame.minX, frame.maxX) > slack
        }
    }

    /// The Dock's edge from `com.apple.dock` `orientation` ("left", "right", "bottom"; missing = bottom).
    static func dockEdge() -> ScreenEdge {
        let value = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString)
        return dockEdge(orientation: value as? String)
    }

    static func dockEdge(orientation: String?) -> ScreenEdge {
        switch orientation?.lowercased() {
        case "left": return .left
        case "right": return .right
        default: return .bottom
        }
    }

    /// Posts one pixel-unit scroll-wheel event at the current cursor position.
    /// `dy > 0` scrolls the content **down** (reveals what is below, like pressing ↓ / j);
    /// `dx > 0` reveals what is to the right. Implementation maps this to CGEvent wheel values
    /// (wheel1 = -dy, wheel2 = -dx) so it matches a classic, non-natural mouse wheel.
    public func scroll(dx: CGFloat, dy: CGFloat) {
        if let event = scrollEvent(dx: dx, dy: dy) {
            post(event)
        }
    }

    // MARK: - Event construction (no posting; internal for inspection)

    /// The mouseMoved + n × (down, up) sequence `click` posts; each down/up pair has its own event number.
    func clickEvents(at point: CGPoint, button: MouseButton, count: Int, modifiers: Modifiers) -> [CGEvent] {
        let n = max(1, min(3, count))
        let flags = Self.cgFlags(for: modifiers)
        var events: [CGEvent] = []
        if let moved = mouseEvent(.mouseMoved, at: point, button: button, flags: flags, clickState: 0,
                                  delta: movementDelta(to: point)) {
            events.append(moved)
        }
        for i in 1...n {
            let number = nextEventNumber()
            if let down = mouseEvent(Self.downType(for: button), at: point, button: button, flags: flags,
                                     clickState: Int64(i), eventNumber: number) {
                events.append(down)
            }
            if let up = mouseEvent(Self.upType(for: button), at: point, button: button, flags: flags,
                                   clickState: Int64(i), eventNumber: number) {
                events.append(up)
            }
        }
        return events
    }

    /// The scroll event `scroll(dx:dy:)` posts, or nil when both rounded deltas are zero.
    func scrollEvent(dx: CGFloat, dy: CGFloat) -> CGEvent? {
        let wheel1 = Self.wheelValue(-dy)
        let wheel2 = Self.wheelValue(-dx)
        guard wheel1 != 0 || wheel2 != 0 else { return nil }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: wheel1, wheel2: wheel2, wheel3: 0) else { return nil }
        // Explicit empty flags: a held ⇧ (scroll mode's "dash") must not turn vertical scrolling horizontal.
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
        return event
    }

    /// One mouse event. `eventNumber` 0 leaves kCGMouseEventNumber alone (moved events); `delta` sets
    /// kCGMouseEventDeltaX/Y (integer fields: rounded).
    func mouseEvent(_ type: CGEventType, at point: CGPoint, button: MouseButton, flags: CGEventFlags,
                    clickState: Int64, eventNumber: Int64 = 0, delta: CGVector? = nil) -> CGEvent? {
        let number = Self.buttonNumber(for: button)
        guard let cgButton = CGMouseButton(rawValue: UInt32(number)),
              let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: cgButton) else {
            Log.input.error("MouseController: could not create mouse event")
            return nil
        }
        event.flags = flags
        if type != .mouseMoved {
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }
        if eventNumber != 0 {
            event.setIntegerValueField(.mouseEventNumber, value: eventNumber)
        }
        if let delta, delta.dx.isFinite, delta.dy.isFinite {
            event.setIntegerValueField(.mouseEventDeltaX, value: Self.deltaFieldValue(delta.dx))
            event.setIntegerValueField(.mouseEventDeltaY, value: Self.deltaFieldValue(delta.dy))
        }
        event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
        return event
    }

    // MARK: - Event numbers and deltas

    /// First kCGMouseEventNumber skey hands out (any positive value works; real events count up from the
    /// window server's own counter).
    static let firstEventNumber: Int64 = 32_000

    /// The event number for a new press; wraps before Int32.max (the field is 32-bit in the window server).
    func nextEventNumber() -> Int64 {
        lastEventNumber = Self.eventNumber(after: lastEventNumber)
        return lastEventNumber
    }

    static func eventNumber(after number: Int64) -> Int64 {
        number >= Int64(Int32.max) || number < firstEventNumber ? firstEventNumber : number + 1
    }

    /// How long the last posted position is trusted as the cursor's (the real cursor follows posted events within
    /// a frame; after that the user may have moved the mouse).
    static let postedPointLifetime: TimeInterval = 0.5

    private func recentPostedPoint() -> CGPoint? {
        guard let lastPosted,
              ProcessInfo.processInfo.systemUptime - lastPosted.time <= Self.postedPointLifetime else { return nil }
        return lastPosted.point
    }

    /// Movement from the previous position (the last posted one when recent, else the real cursor) to `point`,
    /// in whole points; the fraction is carried to the next event so the deltas add up to the distance moved.
    private func movementDelta(to point: CGPoint) -> CGVector {
        let previous: CGPoint
        if let recent = recentPostedPoint() {
            previous = recent
        } else {
            previous = cursorLocation
            deltaRemainder = .zero
        }
        return Self.wholeDelta(CGVector(dx: point.x - previous.x, dy: point.y - previous.y),
                               remainder: &deltaRemainder)
    }

    /// `delta` plus the carried `remainder`, rounded to whole points; `remainder` keeps what was left out.
    static func wholeDelta(_ delta: CGVector, remainder: inout CGVector) -> CGVector {
        guard delta.dx.isFinite, delta.dy.isFinite else {
            remainder = .zero
            return .zero
        }
        let total = CGVector(dx: delta.dx + remainder.dx, dy: delta.dy + remainder.dy)
        let whole = CGVector(dx: total.dx.rounded(), dy: total.dy.rounded())
        remainder = CGVector(dx: total.dx - whole.dx, dy: total.dy - whole.dy)
        return whole
    }

    /// A delta as the integer field value, clamped to a sane range.
    static func deltaFieldValue(_ value: CGFloat) -> Int64 {
        Int64(max(-100_000, min(100_000, value.rounded())))
    }

    // MARK: - Drag animation

    private func dragTick() {
        guard var anim = drag else {
            cancelDragAnimation()
            return
        }
        anim.step += 1
        let t = min(1, Double(anim.step) / Double(anim.steps))
        let point = Self.interpolate(from: anim.start, to: anim.end, t: Self.easeOut(t))
        let delta = movementDelta(to: point)
        if anim.pressed && isButtonDown {
            post(mouseEvent(Self.draggedType(for: anim.button), at: point, button: anim.button,
                            flags: anim.flags, clickState: downClickState, eventNumber: downEventNumber,
                            delta: delta))
        } else {
            post(mouseEvent(.mouseMoved, at: point, button: .left, flags: [], clickState: 0, delta: delta))
        }
        if anim.step >= anim.steps {
            dragTimer?.invalidate()
            dragTimer = nil
            drag = nil
            anim.completion?()
        } else {
            drag = anim
        }
    }

    private func cancelDragAnimation() {
        dragTimer?.invalidate()
        dragTimer = nil
        drag = nil
    }

    // MARK: - Helpers

    private func post(_ event: CGEvent?) {
        guard let event else { return }
        event.post(tap: .cghidEventTap)
        if event.type != .scrollWheel {
            lastPosted = (event.location, ProcessInfo.processInfo.systemUptime)
        }
    }

    /// Longest drag animation: a hand-edited config must not hold the button down for minutes (or overflow the
    /// step count).
    static let maxDragDuration: TimeInterval = 2

    /// Number of intermediate dragged events: one per 60 Hz frame of `duration` (at most `maxDragDuration`), at
    /// least 8.
    static func dragStepCount(duration: TimeInterval) -> Int {
        guard duration.isFinite, duration > 0 else { return 8 }
        return max(8, Int((min(duration, maxDragDuration) * 60).rounded()))
    }

    static func easeOut(_ t: Double) -> Double {
        let c = max(0, min(1, t))
        return 1 - (1 - c) * (1 - c)
    }

    static func interpolate(from a: CGPoint, to b: CGPoint, t: Double) -> CGPoint {
        let f = CGFloat(t)
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    /// Rounds a pixel delta to a wheel value, guarding against NaN/∞ and Int32 overflow.
    static func wheelValue(_ value: CGFloat) -> Int32 {
        guard value.isFinite else { return 0 }
        let clamped = max(-1_000_000, min(1_000_000, value.rounded()))
        return Int32(clamped)
    }

    /// Generic modifiers → event flags, including the left-side device bits a real keyboard would set.
    static func cgFlags(for modifiers: Modifiers) -> CGEventFlags {
        var raw: UInt64 = 0
        if modifiers.contains(.command) { raw |= CGEventFlags.maskCommand.rawValue | 0x08 }
        if modifiers.contains(.shift) { raw |= CGEventFlags.maskShift.rawValue | 0x02 }
        if modifiers.contains(.option) { raw |= CGEventFlags.maskAlternate.rawValue | 0x20 }
        if modifiers.contains(.control) { raw |= CGEventFlags.maskControl.rawValue | 0x01 }
        if modifiers.contains(.function) { raw |= CGEventFlags.maskSecondaryFn.rawValue }
        return CGEventFlags(rawValue: raw)
    }

    /// kCGMouseEventButtonNumber: left 0, right 1, middle 2, back 3, forward 4.
    static func buttonNumber(for button: MouseButton) -> Int {
        switch button {
        case .left: return 0
        case .right: return 1
        case .middle: return 2
        case .back: return 3
        case .forward: return 4
        }
    }

    static func downType(for button: MouseButton) -> CGEventType {
        switch button {
        case .left: return .leftMouseDown
        case .right: return .rightMouseDown
        case .middle, .back, .forward: return .otherMouseDown
        }
    }

    static func upType(for button: MouseButton) -> CGEventType {
        switch button {
        case .left: return .leftMouseUp
        case .right: return .rightMouseUp
        case .middle, .back, .forward: return .otherMouseUp
        }
    }

    static func draggedType(for button: MouseButton) -> CGEventType {
        switch button {
        case .left: return .leftMouseDragged
        case .right: return .rightMouseDragged
        case .middle, .back, .forward: return .otherMouseDragged
        }
    }
}
