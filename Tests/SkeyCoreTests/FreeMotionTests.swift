import CoreGraphics
import Foundation
import Testing
@testable import SkeyCore

private func key(_ character: String?, code: UInt16 = 0x7F, phase: KeyPhase = .down,
                 modifiers: Modifiers = []) -> KeyEvent {
    KeyEvent(keyCode: code, phase: phase, modifiers: modifiers, character: character)
}

private func code(_ keyCode: UInt16, phase: KeyPhase = .down) -> KeyEvent {
    KeyEvent(keyCode: keyCode, phase: phase)
}

@Suite("Free keymap")
struct FreeKeymapTests {
    @Test func defaultBindings() {
        let map = FreeKeymap(FreeKeys())
        #expect(map.problems.isEmpty)
        #expect(map.action(for: key("i")) == .move(.up))
        #expect(map.action(for: key("k")) == .move(.down))
        #expect(map.action(for: key("j")) == .move(.left))
        #expect(map.action(for: key("l")) == .move(.right))
        #expect(map.action(for: code(KeyCode.arrowUp)) == .move(.up))
        #expect(map.action(for: code(KeyCode.arrowDown)) == .move(.down))
        #expect(map.action(for: code(KeyCode.arrowLeft)) == .move(.left))
        #expect(map.action(for: code(KeyCode.arrowRight)) == .move(.right))
        #expect(map.action(for: code(KeyCode.space)) == .button(.left))
        #expect(map.action(for: key("r")) == .button(.right))
        #expect(map.action(for: key("e")) == .button(.middle))
        #expect(map.action(for: key("q")) == .button(.back))
        #expect(map.action(for: key("w")) == .button(.forward))
        #expect(map.action(for: key("m")) == .scroll(.up))
        #expect(map.action(for: key(",")) == .scroll(.down))
        #expect(map.action(for: key(".")) == .scroll(.left))
        #expect(map.action(for: key("/")) == .scroll(.right))
        #expect(map.action(for: key("s")) == .fast)
        #expect(map.action(for: key("d")) == .fast)
        #expect(map.action(for: key("f")) == .fast)
        #expect(map.action(for: key("a")) == .slow)
    }

    @Test func unboundKeys() {
        let map = FreeKeymap(FreeKeys())
        #expect(map.action(for: key("x")) == nil)
        #expect(map.action(for: code(KeyCode.escape)) == nil)
        #expect(map.action(for: code(KeyCode.returnKey)) == nil)
        #expect(map.action(for: code(KeyCode.tab)) == nil)
        #expect(map.action(for: KeyEvent(keyCode: KeyCode.leftShift, phase: .down, isModifierKey: true)) == nil)
    }

    @Test func modifiersAndPhaseAreIgnored() {
        let map = FreeKeymap(FreeKeys())
        #expect(map.action(for: key("i", phase: .up)) == .move(.up))
        #expect(map.action(for: key("i", modifiers: [.shift])) == .move(.up))
        #expect(map.action(for: key("i", modifiers: [.command, .option])) == .move(.up))
        #expect(map.action(for: KeyEvent(keyCode: KeyCode.space, phase: .up, modifiers: [.command])) == .button(.left))
    }

    @Test func charactersComeFromTheLayoutNotTheKeyCode() {
        let map = FreeKeymap(FreeKeys())
        // AZERTY: the key at the ANSI "q" position types "a".
        #expect(map.action(for: key("a", code: KeyCode.q)) == .slow)
        #expect(map.action(for: key("I", code: KeyCode.i)) == .move(.up))
        // No character (synthetic event): the ANSI character of the key code.
        #expect(map.action(for: key(nil, code: KeyCode.i)) == .move(.up))
        #expect(map.action(for: key(nil, code: KeyCode.comma)) == .scroll(.down))
        #expect(map.action(for: key(nil, code: 0x7A)) == nil)   // F1
    }

    @Test func namedKeysAreCaseInsensitiveAndReturnCoversEnter() {
        var keys = FreeKeys()
        keys.up = ["ArrowUp", "W"]
        keys.leftButton = ["SPACE", " return "]
        keys.rightButton = ["tab"]
        keys.forwardButton = []
        let map = FreeKeymap(keys)
        #expect(map.problems.isEmpty)
        #expect(map.action(for: code(KeyCode.arrowUp)) == .move(.up))
        #expect(map.action(for: key("w")) == .move(.up))
        #expect(map.action(for: code(KeyCode.space)) == .button(.left))
        #expect(map.action(for: code(KeyCode.returnKey)) == .button(.left))
        #expect(map.action(for: code(KeyCode.keypadEnter)) == .button(.left))
        #expect(map.action(for: code(KeyCode.tab)) == .button(.right))
        // Keeping "w" on the forward button too would be a conflict.
        var clash = keys
        clash.forwardButton = ["w"]
        #expect(FreeKeymap(clash).problems == ["w"])
    }

    @Test func duplicatesAreProblemsAndTheFirstActionWins() {
        var keys = FreeKeys()
        keys.scrollUp = ["i"]           // also `up`
        keys.slow = ["A", "space"]      // "space" is the left button
        keys.fast = ["s", "s", "d"]     // twice for the same action is fine
        let map = FreeKeymap(keys)
        #expect(map.problems == ["i", "space"])
        #expect(map.action(for: key("i")) == .move(.up))
        #expect(map.action(for: code(KeyCode.space)) == .button(.left))
        #expect(map.action(for: key("a")) == .slow)
    }

    @Test func caseVariantsAreTheSameKey() {
        var keys = FreeKeys()
        keys.rightButton = ["I"]
        #expect(FreeKeymap(keys).problems == ["I"])
        var named = FreeKeys()
        named.scrollUp = ["arrowup"]
        #expect(FreeKeymap(named).problems == ["arrowup"])
    }

    @Test func invalidNames() {
        var keys = FreeKeys()
        keys.up = ["i", "foo", "F1"]
        keys.down = ["k", "\u{7}", "", "   "]
        keys.left = ["j", "escape", "foo"]
        let map = FreeKeymap(keys)
        #expect(map.problems == ["foo", "F1", "\u{7}", "escape"])
        #expect(map.action(for: key("i")) == .move(.up))
        #expect(map.action(for: key("k")) == .move(.down))
        #expect(!FreeKeymap.isValidKeyName("foo"))
        #expect(FreeKeymap.isValidKeyName(" ArrowLeft "))
        #expect(FreeKeymap.isValidKeyName("ö"))   // a key types it on German layouts
        #expect(!FreeKeymap.isValidKeyName(""))
    }

    /// What an ABC / U.S. layout types per key code (the US-ANSI table).
    private static func abc(_ code: UInt16) -> String? { FreeKeymap.ansiCharacter(for: code) }

    /// Like a German layout where this test looks: ö on the ANSI ";" key, ü on "[", z and y swapped.
    private static func german(_ code: UInt16) -> String? {
        switch code {
        case KeyCode.semicolon: return "ö"
        case KeyCode.ansiKeyCode(for: "["): return "ü"
        case KeyCode.z: return "y"
        case KeyCode.y: return "z"
        default: return abc(code)
        }
    }

    @Test func defaultsAreReachable() {
        #expect(FreeKeymap.unreachableNames(FreeKeys(), characterForKeyCode: Self.abc).isEmpty)
        #expect(FreeKeymap.unreachableNames(FreeKeys(), characterForKeyCode: Self.german).isEmpty)
    }

    @Test func namesNoKeyTypesAreUnreachable() {
        var keys = FreeKeys()
        keys.up = ["ш", "arrowUp", "i"]          // "ш" is the I key in the Russian input source
        keys.rightButton = ["?", "r"]            // needs Shift
        keys.scrollUp = [" Ж ", "ж", "foo", "F1"]
        keys.slow = ["ш"]
        // A valid name, so not a problem, but `action(for:)` never sees it: the key reports "i".
        #expect(FreeKeymap(keys).problems == ["foo", "F1", "ш"])
        #expect(FreeKeymap(keys).action(for: key("i", code: KeyCode.i)) == .move(.up))
        #expect(FreeKeymap.unreachableNames(keys, characterForKeyCode: Self.abc) == ["ш", "?", "Ж", "ж"])
    }

    @Test func reachabilityFollowsTheLayout() {
        var keys = FreeKeys()
        keys.scrollUp = ["ö"]
        keys.scrollDown = [";"]
        keys.leftButton = ["Ü"]
        keys.backButton = ["z"]
        #expect(FreeKeymap.unreachableNames(keys, characterForKeyCode: Self.german) == [";"])
        #expect(FreeKeymap.unreachableNames(keys, characterForKeyCode: Self.abc) == ["Ü", "ö"])   // FreeKeys order
    }

    @Test func reachabilityMatchesHowEventsResolve() {
        var keys = FreeKeys()
        keys.up = ["ä"]
        keys.down = ["1"]
        // A character on a named key (here Tab) does not count: that key only matches its name.
        let onTab: (UInt16) -> String? = { $0 == KeyCode.tab ? "ä" : Self.abc($0) }
        #expect(FreeKeymap.unreachableNames(keys, characterForKeyCode: onTab) == ["ä"])
        #expect(FreeKeymap(keys).action(for: key("ä", code: KeyCode.tab)) == nil)
        // Without characters (no layout data) events fall back to US-ANSI, and so does reachability.
        #expect(FreeKeymap.unreachableNames(FreeKeys(), characterForKeyCode: { _ in nil }).isEmpty)
        #expect(FreeKeymap(FreeKeys()).action(for: key(nil, code: KeyCode.i)) == .move(.up))
        // A key that types an empty string types nothing.
        #expect(FreeKeymap.unreachableNames(keys, characterForKeyCode: { $0 == KeyCode.ansiKeyCode(for: "1") ? "" : Self.abc($0) })
                    == ["ä", "1"])
    }

    @Test func emptyBindingsAreAllowed() {
        var keys = FreeKeys()
        keys.middleButton = []
        keys.backButton = []
        let map = FreeKeymap(keys)
        #expect(map.problems.isEmpty)
        #expect(map.action(for: key("e")) == nil)
    }
}

/// Runs `seconds` of steps of `dt`, returning the total displacement.
@discardableResult
private func run(_ motion: inout FreeMotion, _ direction: CGVector, seconds: Double, dt: Double = 1.0 / 120,
                 fast: Int = 0, slow: Bool = false) -> CGVector {
    var total = CGVector.zero
    var t = 0.0
    while t < seconds - 1e-9 {
        let d = motion.step(direction: direction, fastCount: fast, slow: slow, dt: dt)
        total.dx += d.dx
        total.dy += d.dy
        t += dt
    }
    return total
}

/// Steps with nothing held until the cursor stops (at most 2 s), returning the glide distance.
private func glide(_ motion: inout FreeMotion, dt: Double = 1.0 / 120) -> CGVector {
    var total = CGVector.zero
    for _ in 0 ..< 240 where motion.velocity != .zero {
        let d = motion.step(direction: .zero, fastCount: 0, slow: false, dt: dt)
        total.dx += d.dx
        total.dy += d.dy
    }
    return total
}

private func speed(_ v: CGVector) -> Double { (Double(v.dx * v.dx + v.dy * v.dy)).squareRoot() }

private func instant(_ change: (inout FreeConfig) -> Void = { _ in }) -> FreeConfig {
    var config = FreeConfig()
    config.easing = 1
    change(&config)
    return config
}

@Suite("Free motion")
struct FreeMotionTests {
    @Test func restsWithoutInput() {
        var motion = FreeMotion(config: FreeConfig())
        #expect(motion.step(direction: .zero, fastCount: 0, slow: false, dt: 1.0 / 60) == .zero)
        #expect(motion.velocity == .zero)
        #expect(!motion.isMoving)
        #expect(motion.heldTime == 0)
    }

    @Test func accelerationRampIsQuadratic() {
        // Easing 1 = velocity equals the target at once, so the target speed can be read directly.
        var motion = FreeMotion(config: instant())
        _ = motion.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 0)
        #expect(motion.velocity == .zero)                     // dt 0: α = 0, nothing changes
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 0.3, dt: 0.01)
        #expect(abs(motion.heldTime - 0.3) < 1e-9)
        #expect(abs(Double(motion.velocity.dx) - (250 + 1250 * 0.25)) < 1e-6)   // ramp (0.3/0.6)² = 0.25
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 0.3, dt: 0.01)
        #expect(abs(Double(motion.velocity.dx) - 1500) < 1e-6)
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 1, dt: 0.01)
        #expect(abs(Double(motion.velocity.dx) - 1500) < 1e-6)  // no faster than `speed`
        #expect(motion.velocity.dy == 0)
    }

    @Test func directions() {
        for (direction, expected) in [(CGVector(dx: 0, dy: -1), CGVector(dx: 0, dy: -250)),
                                      (CGVector(dx: 0, dy: 1), CGVector(dx: 0, dy: 250)),
                                      (CGVector(dx: -1, dy: 0), CGVector(dx: -250, dy: 0))] {
            var motion = FreeMotion(config: instant { $0.accelerationTime = 1000 })
            _ = motion.step(direction: direction, fastCount: 0, slow: false, dt: 0.001)
            #expect(abs(motion.velocity.dx - expected.dx) < 0.01 && abs(motion.velocity.dy - expected.dy) < 0.01)
        }
    }

    @Test func diagonalsAreNotFaster() {
        var straight = FreeMotion(config: FreeConfig())
        var diagonal = FreeMotion(config: FreeConfig())
        let a = run(&straight, CGVector(dx: 1, dy: 0), seconds: 1)
        let b = run(&diagonal, CGVector(dx: 1, dy: 1), seconds: 1)
        #expect(abs(speed(a) - speed(b)) < 1e-6)
        #expect(abs(b.dx - b.dy) < 1e-9)
        #expect(abs(speed(straight.velocity) - speed(diagonal.velocity)) < 1e-6)
        // Opposite keys cancel: nothing held as far as motion goes.
        var cancelled = FreeMotion(config: FreeConfig())
        #expect(run(&cancelled, CGVector(dx: 0, dy: 0), seconds: 0.2) == .zero)
    }

    @Test func fastKeysStackAndTheSpeedIsCapped() {
        var one = FreeMotion(config: instant())
        run(&one, CGVector(dx: 1, dy: 0), seconds: 1, dt: 0.01, fast: 1)
        #expect(abs(Double(one.velocity.dx) - 3000) < 1e-6)
        var two = FreeMotion(config: instant())
        run(&two, CGVector(dx: 1, dy: 0), seconds: 1, dt: 0.01, fast: 2)
        #expect(abs(Double(two.velocity.dx) - 6000) < 1e-6)
        var three = FreeMotion(config: instant())
        run(&three, CGVector(dx: 1, dy: 0), seconds: 1, dt: 0.01, fast: 3)
        #expect(abs(Double(three.velocity.dx) - FreeMotion.maxSpeed) < 1e-6)   // 12000 capped
        var diagonal = FreeMotion(config: instant())
        run(&diagonal, CGVector(dx: 1, dy: 1), seconds: 1, dt: 0.01, fast: 5)
        #expect(abs(speed(diagonal.velocity) - FreeMotion.maxSpeed) < 1e-6)
    }

    @Test func slowStaysAtStartSpeed() {
        var motion = FreeMotion(config: instant())
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 2, dt: 0.01, slow: true)
        #expect(abs(Double(motion.velocity.dx) - 250 * 0.25) < 1e-6)
        // Releasing slow while still holding the direction continues the ramp from the held time.
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 0.01, dt: 0.01)
        #expect(abs(Double(motion.velocity.dx) - 1500) < 1e-6)
        // Fast and slow combine.
        var both = FreeMotion(config: instant())
        run(&both, CGVector(dx: 0, dy: 1), seconds: 0.5, dt: 0.01, fast: 1, slow: true)
        #expect(abs(Double(both.velocity.dy) - 250 * 0.25 * 2) < 1e-6)
    }

    @Test func multiplier() {
        let motion = FreeMotion(config: FreeConfig())
        #expect(motion.multiplier(fastCount: 0, slow: false) == 1)
        #expect(motion.multiplier(fastCount: 3, slow: false) == 8)
        #expect(motion.multiplier(fastCount: 1, slow: true) == 0.5)
        #expect(motion.multiplier(fastCount: -2, slow: false) == 1)
    }

    @Test func easingWhileHeld() {
        // One 1/60 s step closes `easing` of the gap; two 1/120 s steps close the same fraction in total.
        var coarse = FreeMotion(config: { var c = FreeConfig(); c.accelerationTime = 1000; return c }())
        _ = coarse.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 1.0 / 60)
        #expect(abs(Double(coarse.velocity.dx) - 250 * 0.3) < 0.01)
        var fine = FreeMotion(config: coarse.config)
        _ = fine.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 1.0 / 120)
        _ = fine.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 1.0 / 120)
        #expect(abs(Double(fine.velocity.dx) - Double(coarse.velocity.dx)) < 0.01)
    }

    @Test func easingOnReleaseIsAtLeastOneHalf() {
        var motion = FreeMotion(config: FreeConfig())
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 1)
        let before = Double(motion.velocity.dx)
        #expect(motion.heldTime > 0.99)
        let d = motion.step(direction: .zero, fastCount: 0, slow: false, dt: 1.0 / 60)
        #expect(motion.heldTime == 0)
        #expect(abs(Double(motion.velocity.dx) - before * 0.5) < 1e-6)
        #expect(abs(Double(d.dx) - before * 0.5 / 60) < 1e-6)

        var snappy = FreeMotion(config: { var c = FreeConfig(); c.easing = 0.8; return c }())
        run(&snappy, CGVector(dx: 1, dy: 0), seconds: 1)
        let fast = Double(snappy.velocity.dx)
        _ = snappy.step(direction: .zero, fastCount: 0, slow: false, dt: 1.0 / 60)
        #expect(abs(Double(snappy.velocity.dx) - fast * 0.2) < 1e-6)
    }

    @Test func stopsBelowFivePointsPerSecond() {
        var motion = FreeMotion(config: FreeConfig())
        run(&motion, CGVector(dx: 1, dy: 1), seconds: 0.2)
        #expect(motion.isMoving)
        var last = speed(motion.velocity)
        var steps = 0
        while motion.velocity != .zero, steps < 1000 {
            _ = motion.step(direction: .zero, fastCount: 0, slow: false, dt: 1.0 / 120)
            let now = speed(motion.velocity)
            #expect(now < last || now == 0)
            #expect(now == 0 || now >= FreeMotion.stopSpeed)
            last = now
            steps += 1
        }
        #expect(motion.velocity == .zero)
        #expect(!motion.isMoving)
        #expect(motion.step(direction: .zero, fastCount: 0, slow: false, dt: 1.0 / 120) == .zero)
    }

    @Test func dtIsClamped() {
        var long = FreeMotion(config: FreeConfig())
        var capped = FreeMotion(config: FreeConfig())
        let a = long.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 2)
        let b = capped.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 1.0 / 30)
        #expect(a == b)
        #expect(abs(long.heldTime - 1.0 / 30) < 1e-12)
        var negative = FreeMotion(config: FreeConfig())
        #expect(negative.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: -1) == .zero)
        #expect(negative.velocity == .zero)
        #expect(negative.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: .nan) == .zero)
        #expect(negative.step(direction: CGVector(dx: CGFloat.nan, dy: 0), fastCount: 0, slow: false, dt: 0.01) == .zero)
    }

    @Test func frameRateIndependent() {
        var at60 = FreeMotion(config: FreeConfig())
        var at120 = FreeMotion(config: FreeConfig())
        let a = run(&at60, CGVector(dx: 1, dy: 0), seconds: 0.9, dt: 1.0 / 60).dx + glide(&at60, dt: 1.0 / 60).dx
        let b = run(&at120, CGVector(dx: 1, dy: 0), seconds: 0.9, dt: 1.0 / 120).dx + glide(&at120, dt: 1.0 / 120).dx
        #expect(abs(a - b) / b < 0.03, "60 Hz \(a) vs 120 Hz \(b)")
    }

    @Test func documentedFeel() {
        // About 25 pt for a quick (0.1 s) tap.
        var tap = FreeMotion(config: FreeConfig())
        let tapDistance = run(&tap, CGVector(dx: 1, dy: 0), seconds: 0.1).dx + glide(&tap).dx
        #expect(tapDistance > 18 && tapDistance < 32, "tap \(tapDistance)")
        // About 6 pt with slow held.
        var slowTap = FreeMotion(config: FreeConfig())
        let slowDistance = run(&slowTap, CGVector(dx: 1, dy: 0), seconds: 0.1, slow: true).dx + glide(&slowTap).dx
        #expect(slowDistance > 4 && slowDistance < 8, "slow tap \(slowDistance)")
        // A 1728 pt wide screen in about 1.5 s.
        var cross = FreeMotion(config: FreeConfig())
        var x: CGFloat = 0
        var t = 0.0
        while x < 1728, t < 5 {
            x += cross.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 1.0 / 120).dx
            t += 1.0 / 120
        }
        #expect(t > 1.4 && t < 1.65, "crossed in \(t) s")
    }

    @Test func stopForgetsVelocityAndHeldTime() {
        var motion = FreeMotion(config: FreeConfig())
        run(&motion, CGVector(dx: -1, dy: 0), seconds: 0.5)
        #expect(motion.isMoving)
        motion.stop()
        #expect(motion.velocity == .zero)
        #expect(motion.heldTime == 0)
        #expect(!motion.isMoving)
    }

    @Test func changingDirectionKeepsTheRamp() {
        var motion = FreeMotion(config: instant())
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 0.6, dt: 0.01)
        run(&motion, CGVector(dx: 0, dy: 1), seconds: 0.01, dt: 0.01)
        #expect(abs(Double(motion.velocity.dy) - 1500) < 1e-6)
        #expect(abs(motion.velocity.dx) < 1e-9)
    }

    @Test func badConfigValuesAreSanitized() {
        var frozen = FreeMotion(config: instant { $0.startSpeed = -10; $0.speed = -5 })
        #expect(run(&frozen, CGVector(dx: 1, dy: 0), seconds: 1, fast: 50) == .zero)

        var noRamp = FreeMotion(config: instant { $0.accelerationTime = 0 })
        _ = noRamp.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 0.001)
        #expect(abs(Double(noRamp.velocity.dx) - 1500) < 1e-6)

        var weird = FreeMotion(config: instant { $0.fastMultiplier = 0; $0.slowMultiplier = .nan })
        _ = weird.step(direction: CGVector(dx: 1, dy: 0), fastCount: 2, slow: true, dt: 0.001)
        #expect(abs(Double(weird.velocity.dx) - 250) < 1e-6)   // both multipliers count as 1, slow = no ramp

        var sticky = FreeMotion(config: { var c = FreeConfig(); c.easing = 0; return c }())
        _ = sticky.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 1.0 / 60)
        #expect(sticky.velocity.dx > 0)                          // clamped to 0.01, still moves

        var nanEasing = FreeMotion(config: { var c = FreeConfig(); c.easing = .nan; c.accelerationTime = .infinity; return c }())
        _ = nanEasing.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 1.0 / 60)
        #expect(abs(Double(nanEasing.velocity.dx) - 250 * 0.3) < 1e-6)    // easing 0.3; never accelerates

        var nanTime = FreeMotion(config: instant { $0.accelerationTime = .nan })
        _ = nanTime.step(direction: CGVector(dx: 1, dy: 0), fastCount: 0, slow: false, dt: 0.001)
        #expect(abs(Double(nanTime.velocity.dx) - 1500) < 1e-6)                // no ramp

        var huge = FreeMotion(config: instant())
        _ = huge.step(direction: CGVector(dx: 1, dy: 0), fastCount: Int.max, slow: false, dt: 0.001)
        #expect(Double(huge.velocity.dx) == FreeMotion.maxSpeed)
    }

    @Test func configCanChangeWhileMoving() {
        var motion = FreeMotion(config: instant())
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 1, dt: 0.01)
        motion.config.speed = 800
        run(&motion, CGVector(dx: 1, dy: 0), seconds: 0.01, dt: 0.01)
        #expect(abs(Double(motion.velocity.dx) - 800) < 1e-6)
    }
}
