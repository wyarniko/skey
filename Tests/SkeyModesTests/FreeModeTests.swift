import CoreGraphics
import Foundation
import Testing
@testable import SkeyCore
@testable import SkeyModes
@testable import SkeyOverlay

// Pure parts of free mode only: no overlay, no posted events.

private func key(_ code: UInt16, _ character: String? = nil, mods: Modifiers = [], isRepeat: Bool = false,
                 up: Bool = false) -> KeyEvent {
    KeyEvent(keyCode: code, phase: up ? .up : .down, isRepeat: isRepeat, modifiers: mods, character: character)
}

/// Constant-speed motion: `speed` pt/s along the held direction, no easing, stops at once.
private struct FakeMotion: FreeMotionStepping {
    var speed: CGFloat = 120
    var velocity = CGVector.zero
    var lastFastCount = 0
    var lastSlow = false
    var isMoving: Bool { velocity != .zero }

    mutating func step(direction: CGVector, fastCount: Int, slow: Bool, dt: TimeInterval) -> CGVector {
        lastFastCount = fastCount
        lastSlow = slow
        velocity = CGVector(dx: direction.dx * speed, dy: direction.dy * speed)
        return CGVector(dx: velocity.dx * CGFloat(dt), dy: velocity.dy * CGFloat(dt))
    }

    mutating func stop() { velocity = .zero }
}

/// Effects equal up to floating-point noise in the positions.
private func same(_ a: [FreeEffect], _ b: [FreeEffect]) -> Bool {
    guard a.count == b.count else { return false }
    for (x, y) in zip(a, b) {
        switch (x, y) {
        case (.move(let p), .move(let q)):
            if abs(p.x - q.x) > 1e-6 || abs(p.y - q.y) > 1e-6 { return false }
        default:
            if x != y { return false }
        }
    }
    return true
}

private let screenA = CGRect(x: 0, y: 0, width: 1000, height: 800)
private let screenB = CGRect(x: 1000, y: 0, width: 800, height: 600)

private func engine(cursor: CGPoint = CGPoint(x: 500, y: 400), now: TimeInterval = 100,
                    configure: (inout FreeConfig) -> Void = { _ in }) -> FreeController<FakeMotion> {
    var config = FreeConfig()
    configure(&config)
    return FreeController(motion: FakeMotion(), settings: FreeSettings(config, doubleClickInterval: 0.3),
                          cursor: cursor, now: now)
}

@Suite struct FreeKeyRouterTests {
    @Test func escapeExitsUnlessShortcut() {
        #expect(FreeKeyRouter.route(key(KeyCode.escape), action: nil) == .exit)
        #expect(FreeKeyRouter.route(key(KeyCode.escape, mods: [.shift]), action: nil) == .exit)
        #expect(FreeKeyRouter.route(key(KeyCode.escape, mods: [.option, .command]), action: nil) == .pass)
    }

    @Test func commandAndControlShortcutsPass() {
        #expect(FreeKeyRouter.route(key(KeyCode.c, "c", mods: [.command]), action: nil) == .pass)
        #expect(FreeKeyRouter.route(key(KeyCode.j, "j", mods: [.control]), action: .move(.left)) == .pass)
        #expect(FreeKeyRouter.route(key(KeyCode.r, "r", mods: [.command]), action: .button(.right)) == .pass)
        #expect(FreeKeyRouter.route(key(KeyCode.m, "m", mods: [.command]), action: .scroll(.up)) == .pass)
        #expect(FreeKeyRouter.route(key(KeyCode.c, "c", mods: [.command], isRepeat: true), action: nil) == .pass)
    }

    @Test func leftButtonTakesEveryModifier() {
        let all: Modifiers = [.command, .control, .shift, .option]
        #expect(FreeKeyRouter.route(key(KeyCode.space, mods: [.command]), action: .button(.left))
            == .press(.left, [.command]))
        #expect(FreeKeyRouter.route(key(KeyCode.space, mods: all.union(.function)), action: .button(.left))
            == .press(.left, all))
    }

    @Test func otherButtonsTakeShiftAndOption() {
        #expect(FreeKeyRouter.route(key(KeyCode.r, "r", mods: [.shift]), action: .button(.right))
            == .press(.right, [.shift]))
        #expect(FreeKeyRouter.route(key(KeyCode.e, "e", mods: [.option, .shift]), action: .button(.middle))
            == .press(.middle, [.option, .shift]))
        #expect(FreeKeyRouter.pressModifiers(for: .back, held: [.command, .shift]) == [.shift])
    }

    @Test func repeatsAreIgnored() {
        #expect(FreeKeyRouter.route(key(KeyCode.j, "j", isRepeat: true), action: .move(.left)) == .ignore)
        #expect(FreeKeyRouter.route(key(KeyCode.space, isRepeat: true), action: .button(.left)) == .ignore)
    }

    @Test func shiftMoveJumps() {
        #expect(FreeKeyRouter.route(key(KeyCode.j, "j", mods: [.shift]), action: .move(.left)) == .jump(.left))
        #expect(FreeKeyRouter.route(key(KeyCode.arrowUp, mods: [.shift]), action: .move(.up)) == .jump(.up))
        #expect(FreeKeyRouter.route(key(KeyCode.j, "j", mods: [.option]), action: .move(.left))
            == .hold(.move(.left)))
    }

    @Test func holdsAndUnbound() {
        #expect(FreeKeyRouter.route(key(KeyCode.m, "m"), action: .scroll(.up)) == .hold(.scroll(.up)))
        #expect(FreeKeyRouter.route(key(KeyCode.s, "s"), action: .fast) == .hold(.fast))
        #expect(FreeKeyRouter.route(key(KeyCode.a, "a"), action: .slow) == .hold(.slow))
        #expect(FreeKeyRouter.route(key(KeyCode.x, "x"), action: nil) == .ignore)
        #expect(FreeKeyRouter.route(key(KeyCode.tab), action: nil) == .ignore)
    }
}

@Suite struct FreeHeldKeysTests {
    @Test func directionsCountOnceAndCancel() {
        var keys = FreeHeldKeys()
        keys.hold(KeyCode.l, .move(.right))
        keys.hold(KeyCode.arrowRight, .move(.right))
        #expect(keys.direction == CGVector(dx: 1, dy: 0))
        keys.hold(KeyCode.k, .move(.down))
        #expect(keys.direction == CGVector(dx: 1, dy: 1))
        keys.hold(KeyCode.j, .move(.left))
        #expect(keys.direction == CGVector(dx: 0, dy: 1))
        #expect(keys.release(KeyCode.l) == .move)
        #expect(keys.direction == CGVector(dx: 0, dy: 1)) // → still holds right
        #expect(keys.release(KeyCode.arrowRight) == .move)
        #expect(keys.direction == CGVector(dx: -1, dy: 1))
    }

    @Test func scrollDirectionUsesWheelConvention() {
        var keys = FreeHeldKeys()
        keys.hold(KeyCode.m, .scroll(.up))
        #expect(keys.scrollDirection == CGVector(dx: 0, dy: -1))
        #expect(keys.isScrolling)
        keys.hold(KeyCode.period, .scroll(.left))
        #expect(keys.scrollDirection == CGVector(dx: -1, dy: -1))
        keys.release(KeyCode.m)
        keys.release(KeyCode.period)
        #expect(!keys.isScrolling)
        #expect(keys.scrollDirection == .zero)
    }

    @Test func fastStacksSlowFlags() {
        var keys = FreeHeldKeys()
        keys.hold(KeyCode.s, .fast)
        keys.hold(KeyCode.d, .fast)
        keys.hold(KeyCode.a, .slow)
        #expect(keys.fastCount == 2)
        #expect(keys.isSlow)
        #expect(keys.release(KeyCode.s) == .fast)
        #expect(keys.release(KeyCode.a) == .slow)
        #expect(keys.fastCount == 1)
        #expect(!keys.isSlow)
    }

    @Test func oneButtonAtATime() {
        var keys = FreeHeldKeys()
        #expect(keys.setButton(KeyCode.space, .left) == nil)
        #expect(keys.setButton(KeyCode.r, .right) == .left)
        #expect(keys.button?.button == .right)
        #expect(keys.release(KeyCode.space) == nil) // its button was already released
        #expect(keys.release(KeyCode.r) == .button(.right))
        #expect(keys.isEmpty)
    }

    @Test func keyCodesAndUnknownRelease() {
        var keys = FreeHeldKeys()
        keys.hold(KeyCode.l, .move(.right))
        keys.hold(KeyCode.m, .scroll(.up))
        keys.setButton(KeyCode.space, .left)
        #expect(keys.keyCodes == [KeyCode.l, KeyCode.space, KeyCode.m].sorted())
        #expect(keys.release(KeyCode.x) == nil)
        keys.hold(KeyCode.l, .fast) // re-assigned
        #expect(keys.direction == .zero)
        #expect(keys.fastCount == 1)
    }
}

@Suite struct FreeClickCounterTests {
    @Test func quickPressesNearbyCount() {
        var counter = FreeClickCounter(interval: 0.3)
        let p = CGPoint(x: 10, y: 10)
        #expect(counter.press(.left, at: p, time: 1.0) == 1)
        #expect(counter.press(.left, at: CGPoint(x: 13, y: 10), time: 1.2) == 2)
        #expect(counter.press(.left, at: p, time: 1.4) == 3)
        #expect(counter.press(.left, at: p, time: 1.6) == 3) // capped
    }

    @Test func slowFarOrOtherButtonResets() {
        var counter = FreeClickCounter(interval: 0.3)
        let p = CGPoint(x: 10, y: 10)
        #expect(counter.press(.left, at: p, time: 1.0) == 1)
        #expect(counter.press(.left, at: p, time: 1.5) == 1) // too late
        #expect(counter.press(.left, at: CGPoint(x: 20, y: 10), time: 1.6) == 1) // too far
        #expect(counter.press(.right, at: CGPoint(x: 20, y: 10), time: 1.7) == 1) // other button
        #expect(counter.press(.right, at: CGPoint(x: 20, y: 10), time: 1.8) == 2)
        counter.reset()
        #expect(counter.press(.right, at: CGPoint(x: 20, y: 10), time: 1.9) == 1)
    }
}

@Suite struct FreeScrollAccumulatorTests {
    @Test func carriesFractions() {
        var wheel = FreeScrollAccumulator()
        // 90 pt/s for 1/120 s = 0.75 pt per tick.
        let dt = 1.0 / 120.0
        let down = CGVector(dx: 0, dy: 1)
        #expect(wheel.step(direction: down, speed: 90, dt: dt) == .zero)
        #expect(wheel.step(direction: down, speed: 90, dt: dt) == CGVector(dx: 0, dy: 1))
        #expect(wheel.step(direction: down, speed: 90, dt: dt) == CGVector(dx: 0, dy: 1)) // 0.5 + 0.75 = 1.25
        #expect(abs(wheel.carry.dy - 0.25) < 1e-9)
        #expect(wheel.step(direction: .zero, speed: 90, dt: dt) == .zero)
        #expect(wheel.carry == .zero)
    }

    @Test func negativeAndClampedStep() {
        var wheel = FreeScrollAccumulator()
        // dt is clamped to 1/30 s: 1200 pt/s → 40 pt.
        #expect(wheel.step(direction: CGVector(dx: -1, dy: 0), speed: 1200, dt: 1) == CGVector(dx: -40, dy: 0))
        #expect(wheel.step(direction: CGVector(dx: 0, dy: -1), speed: .nan, dt: 0.01) == .zero)
    }
}

@Suite struct FreeGeometryTests {
    @Test func clampKeepsPointOnScreen() {
        #expect(FreeGeometry.clamp(CGPoint(x: -5, y: 900), into: screenA) == CGPoint(x: 0, y: 799))
        #expect(FreeGeometry.clamp(CGPoint(x: 1500, y: 10), into: screenA) == CGPoint(x: 999, y: 10))
    }

    @Test func keepOnScreenAllowsCrossingIntoAnotherScreen() {
        let screens = [screenA, screenB]
        // Moving right from screen A into screen B is fine.
        #expect(FreeGeometry.keepOnScreen(CGPoint(x: 1010, y: 100), from: CGPoint(x: 995, y: 100), screens: screens)
            == CGPoint(x: 1010, y: 100))
        // Below screen B (it is shorter): clamped into B, where it came from.
        #expect(FreeGeometry.keepOnScreen(CGPoint(x: 1200, y: 650), from: CGPoint(x: 1200, y: 590), screens: screens)
            == CGPoint(x: 1200, y: 600 - FreeGeometry.motionMargin))
        // Off the left edge of A.
        #expect(FreeGeometry.keepOnScreen(CGPoint(x: -3, y: 400), from: CGPoint(x: 2, y: 400), screens: screens)
            == CGPoint(x: 0, y: 400))
        // No screens: unchanged.
        #expect(FreeGeometry.keepOnScreen(CGPoint(x: -3, y: 4), from: .zero, screens: []) == CGPoint(x: -3, y: 4))
    }

    @Test func edgePoints() {
        let p = CGPoint(x: 300, y: 200)
        #expect(FreeGeometry.edgePoint(from: p, direction: .up, screen: screenA) == CGPoint(x: 300, y: 0))
        #expect(FreeGeometry.edgePoint(from: p, direction: .down, screen: screenA) == CGPoint(x: 300, y: 799))
        #expect(FreeGeometry.edgePoint(from: p, direction: .left, screen: screenA) == CGPoint(x: 0, y: 200))
        #expect(FreeGeometry.edgePoint(from: p, direction: .right, screen: screenA) == CGPoint(x: 999, y: 200))
        #expect(FreeGeometry.edgePoint(from: CGPoint(x: 1100, y: 50), direction: .left, screen: screenB)
            == CGPoint(x: 1000, y: 50))
    }

    @Test func screenForPoint() {
        #expect(FreeGeometry.screen(for: CGPoint(x: 1100, y: 10), screens: [screenA, screenB]) == screenB)
        #expect(FreeGeometry.screen(for: CGPoint(x: 1100, y: 650), screens: [screenA, screenB]) == screenB)
        #expect(FreeGeometry.screen(for: .zero, screens: []) == nil)
    }

    @Test func distanceToPath() {
        let path = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)]
        #expect(FreeGeometry.distance(CGPoint(x: 5, y: 3), toPath: path) == 3)
        #expect(FreeGeometry.distance(CGPoint(x: 13, y: 5), toPath: path) == 3)
        #expect(FreeGeometry.distance(CGPoint(x: 3, y: 4), toPath: [.zero]) == 5)
        #expect(FreeGeometry.distance(.zero, toPath: []) == .infinity)
    }
}

@Suite struct FreeControllerTests {
    @Test func holdingADirectionMovesEveryFrame() {
        var e = engine()
        let down = e.keyDown(key(KeyCode.l, "l"), action: .move(.right), now: 100, cursor: CGPoint(x: 500, y: 400),
                             screens: [screenA])
        #expect(down.route == .hold(.move(.right)))
        #expect(down.effects.isEmpty)
        #expect(e.needsFrames)
        e.framesStarted(now: 100)
        // 120 pt/s, first frame advances one frame interval → 1 pt.
        let first = e.frame(now: 100, cursor: CGPoint(x: 500, y: 400), screens: [screenA])
        #expect(same(first, [.move(CGPoint(x: 501, y: 400))]))
        // Next frame 1/60 s later, cursor reported where the engine put it.
        let second = e.frame(now: 100 + 1.0 / 60.0, cursor: CGPoint(x: 501, y: 400), screens: [screenA])
        #expect(same(second, [.move(CGPoint(x: 503, y: 400))]))
        // Release: the fake motion stops at once.
        _ = e.keyUp(KeyCode.l, now: 100.1, cursor: CGPoint(x: 503, y: 400))
        #expect(e.frame(now: 100.11, cursor: CGPoint(x: 503, y: 400), screens: [screenA]).isEmpty)
        #expect(!e.needsFrames)
    }

    @Test func multipliersReachTheMotion() {
        var e = engine()
        _ = e.keyDown(key(KeyCode.l, "l"), action: .move(.right), now: 100, cursor: CGPoint(x: 500, y: 400),
                      screens: [screenA])
        _ = e.keyDown(key(KeyCode.s, "s"), action: .fast, now: 100, cursor: CGPoint(x: 500, y: 400), screens: [screenA])
        _ = e.keyDown(key(KeyCode.d, "d"), action: .fast, now: 100, cursor: CGPoint(x: 500, y: 400), screens: [screenA])
        _ = e.keyDown(key(KeyCode.a, "a"), action: .slow, now: 100, cursor: CGPoint(x: 500, y: 400), screens: [screenA])
        _ = e.frame(now: 100, cursor: CGPoint(x: 500, y: 400), screens: [screenA])
        #expect(e.motion.lastFastCount == 2)
        #expect(e.motion.lastSlow)
    }

    @Test func toleratesLagAndResyncsAfterUserMove() {
        var e = engine()
        _ = e.keyDown(key(KeyCode.l, "l"), action: .move(.right), now: 100, cursor: CGPoint(x: 500, y: 400),
                      screens: [screenA])
        e.framesStarted(now: 100)
        _ = e.frame(now: 100, cursor: CGPoint(x: 500, y: 400), screens: [screenA]) // → 501
        // The reported location lags one frame behind: no resync, keeps integrating from 501.
        #expect(same(e.frame(now: 100 + 1.0 / 120.0, cursor: CGPoint(x: 500, y: 400), screens: [screenA]),
                     [.move(CGPoint(x: 502, y: 400))]))
        // The user moved the mouse far away: the next frame starts from there.
        #expect(same(e.frame(now: 100 + 2.0 / 120.0, cursor: CGPoint(x: 100, y: 100), screens: [screenA]),
                     [.move(CGPoint(x: 101, y: 100))]))
    }

    @Test func pushingPastTheScreenEdgeClamps() {
        var e = engine(cursor: CGPoint(x: 998.5, y: 400))
        _ = e.keyDown(key(KeyCode.l, "l"), action: .move(.right), now: 100, cursor: CGPoint(x: 998.5, y: 400),
                      screens: [screenA])
        e.framesStarted(now: 100)
        // 999.5 is still on the screen.
        #expect(same(e.frame(now: 100, cursor: CGPoint(x: 998.5, y: 400), screens: [screenA]),
                     [.move(CGPoint(x: 999.5, y: 400))]))
        // 1000.5 is on no screen: clamped into the screen it came from.
        #expect(same(e.frame(now: 100 + 1.0 / 120.0, cursor: CGPoint(x: 999.5, y: 400), screens: [screenA]),
                     [.move(CGPoint(x: 999.99, y: 400))]))
        // Already at the edge: nothing more to post, even though the system reports a whole-point location.
        #expect(e.frame(now: 100 + 2.0 / 120.0, cursor: CGPoint(x: 999, y: 400), screens: [screenA]).isEmpty)
        #expect(e.frame(now: 100 + 3.0 / 120.0, cursor: CGPoint(x: 999, y: 400), screens: [screenA]).isEmpty)
    }

    @Test func buttonPressCountsAndReleases() {
        var e = engine()
        let p = CGPoint(x: 500, y: 400)
        let press = e.keyDown(key(KeyCode.space), action: .button(.left), now: 100, cursor: p, screens: [screenA])
        #expect(press.route == .press(.left, []))
        #expect(press.effects == [.mouseDown(p, .left, clickCount: 1, modifiers: [])])
        #expect(e.heldButton == .left)
        #expect(e.indicatorStyle == .buttonDown)
        let release = e.keyUp(KeyCode.space, now: 100.05, cursor: p)
        #expect(release.released == .button(.left))
        #expect(release.effects == [.mouseUp(p, .left)])
        let second = e.keyDown(key(KeyCode.space, mods: [.command]), action: .button(.left), now: 100.1, cursor: p,
                               screens: [screenA])
        #expect(second.effects == [.mouseDown(p, .left, clickCount: 2, modifiers: [.command])])
    }

    @Test func anotherButtonReleasesTheFirst() {
        var e = engine()
        let p = CGPoint(x: 500, y: 400)
        _ = e.keyDown(key(KeyCode.space), action: .button(.left), now: 100, cursor: p, screens: [screenA])
        let right = e.keyDown(key(KeyCode.r, "r"), action: .button(.right), now: 100.5, cursor: p, screens: [screenA])
        #expect(right.effects == [.mouseUp(p, .left), .mouseDown(p, .right, clickCount: 1, modifiers: [])])
        // The first key's key up no longer releases anything.
        #expect(e.keyUp(KeyCode.space, now: 100.6, cursor: p).effects.isEmpty)
        #expect(e.heldButton == .right)
    }

    @Test func lostKeyUpsAreReleased() {
        var e = engine()
        let p = CGPoint(x: 500, y: 400)
        _ = e.keyDown(key(KeyCode.space), action: .button(.left), now: 100, cursor: p, screens: [screenA])
        _ = e.keyDown(key(KeyCode.l, "l"), action: .move(.right), now: 100, cursor: p, screens: [screenA])
        let effects = e.releaseLostKeys(now: 101, cursor: p) { $0 == KeyCode.l }
        #expect(effects == [.mouseUp(p, .left)])
        #expect(e.heldButton == nil)
        #expect(e.keys.direction == CGVector(dx: 1, dy: 0))
        #expect(e.releaseLostKeys(now: 101, cursor: p) { _ in false }.isEmpty)
        #expect(e.keys.isEmpty)
    }

    @Test func dragMovesFromThePressPoint() {
        var e = engine()
        let p = CGPoint(x: 500, y: 400)
        _ = e.keyDown(key(KeyCode.space), action: .button(.left), now: 100, cursor: p, screens: [screenA])
        _ = e.keyDown(key(KeyCode.k, "k"), action: .move(.down), now: 100, cursor: p, screens: [screenA])
        e.framesStarted(now: 100)
        #expect(same(e.frame(now: 100, cursor: p, screens: [screenA]), [.move(CGPoint(x: 500, y: 401))]))
        let release = e.keyUp(KeyCode.space, now: 100.2, cursor: CGPoint(x: 500, y: 401)).effects
        guard case .mouseUp(let at, .left)? = release.first, release.count == 1 else {
            Issue.record("expected one left mouseUp, got \(release)")
            return
        }
        #expect(abs(at.y - 401) < 1e-6)
    }

    @Test func shiftJumpsToTheEdge() {
        var e = engine(cursor: CGPoint(x: 1100, y: 300))
        let jump = e.keyDown(key(KeyCode.i, "i", mods: [.shift]), action: .move(.up), now: 100,
                             cursor: CGPoint(x: 1100, y: 300), screens: [screenA, screenB])
        #expect(jump.route == .jump(.up))
        #expect(jump.effects == [.move(CGPoint(x: 1100, y: 0))])
        #expect(e.position == CGPoint(x: 1100, y: 0))
        #expect(!e.needsFrames)
    }

    @Test func wheelKeysScroll() {
        var e = engine { $0.scrollSpeed = 1200 }
        let p = CGPoint(x: 500, y: 400)
        _ = e.keyDown(key(KeyCode.comma, ","), action: .scroll(.down), now: 100, cursor: p, screens: [screenA])
        #expect(e.needsFrames)
        #expect(e.indicatorStyle == .scrolling)
        e.framesStarted(now: 100)
        #expect(e.frame(now: 100, cursor: p, screens: [screenA]) == [.scroll(dx: 0, dy: 10)])
        _ = e.keyDown(key(KeyCode.f, "f"), action: .fast, now: 100, cursor: p, screens: [screenA])
        #expect(e.scrollSpeed == 2400)
        #expect(e.frame(now: 100 + 1.0 / 120.0, cursor: p, screens: [screenA]) == [.scroll(dx: 0, dy: 20)])
        _ = e.keyUp(KeyCode.comma, now: 100.1, cursor: p)
        #expect(!e.needsFrames)
        #expect(e.indicatorStyle == .normal)
    }

    @Test func idleTimeoutNeedsNothingHeld() {
        var e = engine(now: 100) { $0.idleTimeout = 5 }
        let p = CGPoint(x: 500, y: 400)
        #expect(!e.idleExpired(now: 104.9))
        #expect(e.idleExpired(now: 105))
        _ = e.keyDown(key(KeyCode.x, "x"), action: nil, now: 106, cursor: p, screens: [screenA]) // activity
        #expect(!e.idleExpired(now: 110.5))
        _ = e.keyDown(key(KeyCode.s, "s"), action: .fast, now: 111, cursor: p, screens: [screenA])
        #expect(!e.idleExpired(now: 200)) // a key is held
        _ = e.keyUp(KeyCode.s, now: 200, cursor: p)
        #expect(!e.idleExpired(now: 204))
        #expect(e.idleExpired(now: 205))
    }

    @Test func zeroIdleTimeoutNeverExpires() {
        let e = engine(now: 0) { $0.idleTimeout = 0 }
        #expect(!e.idleExpired(now: 1_000_000))
    }

    @Test func passAndExitHaveNoEffects() {
        var e = engine()
        let p = CGPoint(x: 500, y: 400)
        #expect(e.keyDown(key(KeyCode.escape), action: nil, now: 100, cursor: p, screens: [screenA]).route == .exit)
        let pass = e.keyDown(key(KeyCode.l, "l", mods: [.command]), action: .move(.right), now: 100, cursor: p,
                             screens: [screenA])
        #expect(pass.route == .pass)
        #expect(pass.effects.isEmpty)
        #expect(e.keys.isEmpty)
    }

    @Test func deactivationReleasesWhereTheEngineIs() {
        // A fast drag: 50 pt per frame, and the reported cursor trails the posted points by a frame.
        let start = CGPoint(x: 100, y: 400)
        var e = FreeController(motion: FakeMotion(speed: 6000),
                               settings: FreeSettings(FreeConfig(), doubleClickInterval: 0.3), cursor: start, now: 100)
        _ = e.keyDown(key(KeyCode.space), action: .button(.left), now: 100, cursor: start, screens: [screenA])
        _ = e.keyDown(key(KeyCode.l, "l"), action: .move(.right), now: 100, cursor: start, screens: [screenA])
        e.framesStarted(now: 100)
        #expect(same(e.frame(now: 100, cursor: start, screens: [screenA]), [.move(CGPoint(x: 150, y: 400))]))
        #expect(same(e.frame(now: 100 + 1.0 / 120.0, cursor: start, screens: [screenA]),
                     [.move(CGPoint(x: 200, y: 400))]))
        // Esc mid-drag, the system still reports 150: the button goes up at 200, not 50 pt back.
        let at = e.releasePoint(cursor: CGPoint(x: 150, y: 400))
        #expect(abs(at.x - 200) < 1e-6 && abs(at.y - 400) < 1e-6)
        // The user moved the mouse meanwhile: release where the real cursor is.
        #expect(e.releasePoint(cursor: CGPoint(x: 700, y: 100)) == CGPoint(x: 700, y: 100))
    }

    @Test func wheelMultipliersDefaultToTheMovementOnes() {
        var config = FreeConfig()
        config.fastMultiplier = 3
        config.slowMultiplier = 0.5
        var s = FreeSettings(config, doubleClickInterval: 0.3)
        #expect(s.scrollFastMultiplier == 3)
        #expect(s.scrollSlowMultiplier == 0.5)
        config.scrollFastMultiplier = 4
        config.scrollSlowMultiplier = -1
        s = FreeSettings(config, doubleClickInterval: 0.3)
        #expect(s.scrollFastMultiplier == 4)
        #expect(s.scrollSlowMultiplier == 1) // sanitized like the others
    }

    @Test func settingsAreSanitized() {
        var config = FreeConfig()
        config.scrollSpeed = -1
        config.fastMultiplier = 0
        config.slowMultiplier = .nan
        config.idleTimeout = -3
        let s = FreeSettings(config, doubleClickInterval: 0)
        #expect(s.scrollSpeed == FreeConfig().scrollSpeed)
        #expect(s.fastMultiplier == 1)
        #expect(s.slowMultiplier == 1)
        #expect(s.idleTimeout == 0)
        #expect(s.doubleClickInterval == 0.5)
    }
}

@Suite struct FreeModeActivityTests {
    @Test func idleSystemSleepStaysAllowed() {
        // "Close after: Never" must not keep a laptop awake overnight.
        #expect(!FreeMode.activityOptions.contains(.idleSystemSleepDisabled))
        #expect(FreeMode.activityOptions.contains(.userInitiatedAllowingIdleSystemSleep)) // no App Nap
        #expect(FreeMode.activityOptions.contains(.latencyCritical)) // 120 Hz frames
    }
}

/// Focus double for `FreeTextInputCheck`: elements are names. The check calls it on its queue; the tests change it
/// only while that queue is idle.
private final class FakeFocus {
    var focused: FreeFocus<String> = .none
    var isTextInput = false
    /// Elements the click point lies in.
    var inside: Set<String> = []
    private(set) var reads = 0

    var probe: FreeFocusProbe<String> {
        FreeFocusProbe(focusedElement: { self.reads += 1; return self.focused },
                       isTextInputFocused: { self.isTextInput },
                       contains: { element, _ in self.inside.contains(element) },
                       same: { $0 == $1 })
    }
}

@Suite struct FreeTextInputRuleTests {
    private func clickFocusedTextInput(before: FreeFocus<String>, after: FreeFocus<String>, textInput: Bool = true,
                                       inside: Set<String> = []) -> Bool {
        let focus = FakeFocus()
        focus.focused = after
        focus.isTextInput = textInput
        focus.inside = inside
        return FreeTextInputCheck.clickFocusedTextInput(before: before, probe: focus.probe, point: CGPoint(x: 5, y: 5))
    }

    @Test func focusAlreadyInATextInputDoesNotCountForClicksElsewhere() {
        // Terminal, Xcode, chat apps: the text view keeps focus while a toolbar button, a tab or a scroll bar is
        // clicked.
        #expect(!clickFocusedTextInput(before: .element("text"), after: .element("text")))
    }

    @Test func aClickIntoTheFocusedInputCounts() {
        #expect(clickFocusedTextInput(before: .element("text"), after: .element("text"), inside: ["text"]))
    }

    @Test func focusMovingIntoATextInputCounts() {
        #expect(clickFocusedTextInput(before: .element("button"), after: .element("field")))
        #expect(clickFocusedTextInput(before: .none, after: .element("field")))
    }

    @Test func unknownFocusAtThePressNeedsTheClickInside() {
        #expect(!clickFocusedTextInput(before: .unknown, after: .element("field")))
        #expect(clickFocusedTextInput(before: .unknown, after: .element("field"), inside: ["field"]))
    }

    @Test func noTextInputAfterwardsNeverCounts() {
        #expect(!clickFocusedTextInput(before: .element("button"), after: .element("list"), textInput: false,
                                       inside: ["list"]))
        #expect(!clickFocusedTextInput(before: .none, after: .none))
        #expect(!clickFocusedTextInput(before: .none, after: .unknown))
    }
}

@MainActor
@Suite struct FreeTextInputCheckTests {
    let point = CGPoint(x: 5, y: 5)

    private func release(_ check: FreeTextInputCheck<String>) async -> Bool {
        await withCheckedContinuation { continuation in
            check.buttonUp(.left, at: point) { continuation.resume(returning: $0) }
        }
    }

    @Test func comparesTheFocusAtThePressWithTheFocusAfterTheRelease() async {
        let focus = FakeFocus()
        focus.focused = .element("text")
        focus.isTextInput = true
        let queue = DispatchQueue(label: "dev.skey.tests.free-focus")
        let check = FreeTextInputCheck(probe: focus.probe, queue: queue, delay: 0)
        // A text area has focus and keeps it: the click hit something else.
        check.buttonDown(.left)
        queue.sync {}
        #expect(await release(check) == false)
        // The next click moves focus into a field.
        check.buttonDown(.left)
        queue.sync {}
        focus.focused = .element("field")
        #expect(await release(check) == true)
        #expect(focus.reads == 4) // one read at each press, one after each release
    }

    @Test func otherButtonsAreNotChecked() async throws {
        let focus = FakeFocus()
        focus.focused = .element("field")
        focus.isTextInput = true
        let queue = DispatchQueue(label: "dev.skey.tests.free-focus-right")
        let check = FreeTextInputCheck(probe: focus.probe, queue: queue, delay: 0)
        var completions = 0
        for button in [MouseButton.right, .middle, .back, .forward] {
            check.buttonDown(button)
            check.buttonUp(button, at: point) { _ in completions += 1 }
        }
        queue.sync {}
        try await settleModeTests(0.05)
        #expect(completions == 0)
        #expect(focus.reads == 0)
    }
}
