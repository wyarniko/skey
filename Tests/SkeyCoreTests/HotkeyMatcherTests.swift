import Foundation
import Testing
@testable import SkeyCore

// Event builders. `mods` are the modifiers held *after* the event, as KeyboardInterceptor reports them.
private func keyDown(_ code: UInt16, _ mods: Modifiers = [], at t: TimeInterval, repeat isRepeat: Bool = false) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .down, isRepeat: isRepeat, modifiers: mods, timestamp: t)
}

private func keyUp(_ code: UInt16, _ mods: Modifiers = [], at t: TimeInterval) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .up, modifiers: mods, timestamp: t)
}

/// `clicks` is the running pointer-click counter (`KeyEvent.pointerInputCount`) at the event.
private func modDown(_ code: UInt16, _ mods: Modifiers, at t: TimeInterval, clicks: UInt32 = 0) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .down, isModifierKey: true, modifiers: mods, timestamp: t, pointerInputCount: clicks)
}

private func modUp(_ code: UInt16, _ mods: Modifiers = [], at t: TimeInterval, clicks: UInt32 = 0) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .up, isModifierKey: true, modifiers: mods, timestamp: t, pointerInputCount: clicks)
}

private let pass = HotkeyMatcher.Output()
private let consumed = HotkeyMatcher.Output(disposition: .consume)
private func fires(_ actions: HotkeyAction...) -> HotkeyMatcher.Output { HotkeyMatcher.Output(fired: actions) }

private let rightCmdTap = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .tap)
private let optShiftJ = KeyCombo(keyCode: KeyCode.j, modifiers: [.option, .shift])

@Suite("HotkeyMatcher")
struct HotkeyMatcherTests {
    @Test func defaultBindingsFromConfig() {
        let m = HotkeyMatcher(bindings: HotkeysConfig().bindings)
        #expect(m.process(modDown(KeyCode.rightCommand, [.command], at: 1)) == pass)
        #expect(m.process(modUp(KeyCode.rightCommand, at: 1.1)) == fires(.hints))
        #expect(m.process(modDown(KeyCode.rightOption, [.option], at: 2)) == pass)
        #expect(m.process(modUp(KeyCode.rightOption, at: 2.1)) == fires(.grid))
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 3)) == HotkeyMatcher.Output(fired: [.scroll], disposition: .consume))
    }

    @Test func pressConsumesKeyDownRepeatsAndKeyUp() {
        let m = HotkeyMatcher(bindings: [(.scroll, optShiftJ)])
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0)) == HotkeyMatcher.Output(fired: [.scroll], disposition: .consume))
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0.4, repeat: true)) == consumed)
        // Repeats stay consumed even when modifiers change while the key is held.
        #expect(m.process(keyDown(KeyCode.j, [.option], at: 0.45, repeat: true)) == consumed)
        #expect(m.process(keyUp(KeyCode.j, [], at: 0.5)) == consumed)
        // The next key up of j (no matching consumed down) passes.
        #expect(m.process(keyUp(KeyCode.j, [], at: 0.6)) == pass)
        // Fires again on the next press.
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 1)).fired == [.scroll])
    }

    @Test func pressNeedsExactModifiers() {
        let m = HotkeyMatcher(bindings: [(.scroll, optShiftJ)])
        #expect(m.process(keyDown(KeyCode.j, [.option], at: 0)) == pass)
        #expect(m.process(keyUp(KeyCode.j, [.option], at: 0.1)) == pass)
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift, .command], at: 1)) == pass)
        #expect(m.process(keyDown(KeyCode.j, [], at: 2)) == pass)
        #expect(m.process(keyDown(KeyCode.k, [.option, .shift], at: 3)) == pass)
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift, .function], at: 4)) == pass)
    }

    @Test func pressOnRepeatAloneDoesNotFire() {
        let m = HotkeyMatcher(bindings: [(.scroll, optShiftJ)])
        // j was held before ⌥⇧ came down: only repeats arrive with the right modifiers.
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0, repeat: true)) == pass)
    }

    @Test func pressFiresAgainAfterLostKeyUp() {
        let m = HotkeyMatcher(bindings: [(.scroll, optShiftJ)])
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0)).fired == [.scroll])
        // Key up never arrived; a fresh (non-repeat) key down fires again.
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 1)).fired == [.scroll])
    }

    @Test func functionFlagIgnoredForArrowsAndFKeys() {
        let ctrlLeft = KeyCombo(keyCode: KeyCode.arrowLeft, modifiers: [.control])
        let f5 = KeyCombo(keyCode: 0x60, modifiers: [.function])
        let m = HotkeyMatcher(bindings: [(.grid, ctrlLeft), (.hints, f5)])
        #expect(m.process(keyDown(KeyCode.arrowLeft, [.control, .function], at: 0)).fired == [.grid])
        #expect(m.process(keyDown(KeyCode.arrowLeft, [.control], at: 1)).fired == [.grid])
        #expect(m.process(keyDown(KeyCode.arrowLeft, [.control, .shift, .function], at: 2)) == pass)
        #expect(m.process(keyDown(0x60, [], at: 3)).fired == [.hints])
        // For other keys fn is a real modifier.
        let fnJ = KeyCombo(keyCode: KeyCode.j, modifiers: [.function])
        let m2 = HotkeyMatcher(bindings: [(.scroll, fnJ)])
        #expect(m2.process(keyDown(KeyCode.j, [], at: 0)) == pass)
        #expect(m2.process(keyDown(KeyCode.j, [.function], at: 1)).fired == [.scroll])
    }

    @Test func severalBindingsOnTheSameComboAllFire() {
        let m = HotkeyMatcher(bindings: [(.scroll, optShiftJ), (.grid, optShiftJ)])
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0)).fired == [.scroll, .grid])
    }

    @Test func tapWithinThresholdFiresOnKeyUp() {
        let m = HotkeyMatcher(bindings: [(.hints, rightCmdTap)], tapThreshold: 0.25)
        #expect(m.process(modDown(KeyCode.rightCommand, [.command], at: 10)) == pass)
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 10.2)) == fires(.hints))
    }

    @Test func tapTooSlowDoesNotFire() {
        let m = HotkeyMatcher(bindings: [(.hints, rightCmdTap)], tapThreshold: 0.25)
        #expect(m.process(modDown(KeyCode.rightCommand, [.command], at: 10)) == pass)
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 10.3)) == pass)
        // A custom threshold is honored.
        m.tapThreshold = 0.5
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 11))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 11.4)) == fires(.hints))
    }

    @Test func tapInterruptedByAnotherKey() {
        let m = HotkeyMatcher(bindings: [(.hints, rightCmdTap)])
        // ⌘C with right command.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0))
        #expect(m.process(keyDown(KeyCode.c, [.command], at: 0.05)) == pass)
        #expect(m.process(keyUp(KeyCode.c, [.command], at: 0.08)) == pass)
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.1)) == pass)

        // Another modifier going down in between.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1))
        _ = m.process(modDown(KeyCode.leftShift, [.command, .shift], at: 1.05))
        _ = m.process(modUp(KeyCode.leftShift, [.command], at: 1.08))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.1)) == pass)

        // A clean tap afterwards works again.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 2))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 2.1)) == fires(.hints))
    }

    @Test func leftAndRightCommandAreDistinct() {
        let leftCmdTap = KeyCombo(keyCode: KeyCode.leftCommand, trigger: .tap)
        let onlyRight = HotkeyMatcher(bindings: [(.hints, rightCmdTap)])
        _ = onlyRight.process(modDown(KeyCode.leftCommand, [.command], at: 0))
        #expect(onlyRight.process(modUp(KeyCode.leftCommand, [], at: 0.1)) == pass)

        let both = HotkeyMatcher(bindings: [(.hints, rightCmdTap), (.grid, leftCmdTap)])
        _ = both.process(modDown(KeyCode.leftCommand, [.command], at: 1))
        #expect(both.process(modUp(KeyCode.leftCommand, [], at: 1.1)) == fires(.grid))
        _ = both.process(modDown(KeyCode.rightCommand, [.command], at: 2))
        #expect(both.process(modUp(KeyCode.rightCommand, [], at: 2.1)) == fires(.hints))
    }

    @Test func tapWhileOppositeSideIsHeldIsNotClean() {
        let m = HotkeyMatcher(bindings: [(.hints, rightCmdTap)])
        _ = m.process(modDown(KeyCode.leftCommand, [.command], at: 0))
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1))
        #expect(m.process(modUp(KeyCode.rightCommand, [.command], at: 1.1)) == pass)
        _ = m.process(modUp(KeyCode.leftCommand, [], at: 2))
        // Left released: a right tap is clean again.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 3))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 3.1)) == fires(.hints))
    }

    @Test func tapWithExtraRequiredModifier() {
        let ctrlRightOptTap = KeyCombo(keyCode: KeyCode.rightOption, modifiers: [.control], trigger: .tap)
        let rightOptTap = KeyCombo(keyCode: KeyCode.rightOption, trigger: .tap)
        let m = HotkeyMatcher(bindings: [(.grid, ctrlRightOptTap), (.hints, rightOptTap)])

        // Hold left control, tap right option.
        _ = m.process(modDown(KeyCode.leftControl, [.control], at: 0))
        _ = m.process(modDown(KeyCode.rightOption, [.control, .option], at: 0.5))
        #expect(m.process(modUp(KeyCode.rightOption, [.control], at: 0.6)) == fires(.grid))
        _ = m.process(modUp(KeyCode.leftControl, [], at: 0.8))

        // Without control only the plain combo fires.
        _ = m.process(modDown(KeyCode.rightOption, [.option], at: 1))
        #expect(m.process(modUp(KeyCode.rightOption, [], at: 1.1)) == fires(.hints))

        // With shift instead of control: neither.
        _ = m.process(modDown(KeyCode.leftShift, [.shift], at: 2))
        _ = m.process(modDown(KeyCode.rightOption, [.shift, .option], at: 2.5))
        #expect(m.process(modUp(KeyCode.rightOption, [.shift], at: 2.6)) == pass)
    }

    @Test func doubleTapWithinInterval() {
        let doubleRightCmd = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .doubleTap)
        let m = HotkeyMatcher(bindings: [(.hints, doubleRightCmd), (.grid, rightCmdTap)], doubleTapInterval: 0.3)
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.05)) == fires(.grid))
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.15))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.2)) == fires(.grid, .hints))
        // A third quick tap starts a new sequence: no second double tap.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.3))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.35)) == fires(.grid))
        // ... and a fourth completes it.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.45))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.5)) == fires(.grid, .hints))
    }

    @Test func doubleTapOutsideInterval() {
        let doubleRightCmd = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .doubleTap)
        let m = HotkeyMatcher(bindings: [(.hints, doubleRightCmd)], doubleTapInterval: 0.3)
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.05)) == pass)
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.4))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.45)) == pass)
        // The late tap becomes the first tap of a new pair.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.6))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.65)) == fires(.hints))
    }

    @Test func doubleTapBrokenByOtherKeysOrSlowTap() {
        let doubleRightCmd = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .doubleTap)
        let m = HotkeyMatcher(bindings: [(.hints, doubleRightCmd)])
        // Typing in between.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0))
        _ = m.process(modUp(KeyCode.rightCommand, [], at: 0.05))
        _ = m.process(keyDown(KeyCode.a, [], at: 0.1))
        _ = m.process(keyUp(KeyCode.a, [], at: 0.12))
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.15))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.2)) == pass)

        // Another modifier tapped in between.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1))
        _ = m.process(modUp(KeyCode.rightCommand, [], at: 1.05))
        _ = m.process(modDown(KeyCode.rightOption, [.option], at: 1.08))
        _ = m.process(modUp(KeyCode.rightOption, [], at: 1.1))
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1.15))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.2)) == pass)

        // Second press held too long is not a tap.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 2))
        _ = m.process(modUp(KeyCode.rightCommand, [], at: 2.05))
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 2.06))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 2.34)) == pass)
    }

    @Test func tapWithPointerClickInBetweenDoesNotFire() {
        let m = HotkeyMatcher(bindings: [(.hints, rightCmdTap)])
        // ⌘-click: right command held while the mouse button went down once.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0, clicks: 41))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.2, clicks: 42)) == pass)
        // The counter wraps around.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1, clicks: .max))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.1, clicks: 0)) == pass)

        // Unchanged counter (clicks before or after, not during): a clean tap fires.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 2, clicks: 50))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 2.1, clicks: 50)) == fires(.hints))
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 3, clicks: 57))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 3.1, clicks: 57)) == fires(.hints))
    }

    @Test func pointerClickClearsDoubleTapRecord() {
        let doubleRightCmd = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .doubleTap)
        let m = HotkeyMatcher(bindings: [(.hints, doubleRightCmd)], doubleTapInterval: 0.3)

        // Clean tap, then a ⌘-click: the click is not a tap and the first tap is forgotten...
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0, clicks: 5))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.05, clicks: 5)) == pass)
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.1, clicks: 5))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.15, clicks: 6)) == pass)
        // ... so the next clean tap is a first tap again, and the one after it completes the pair.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.2, clicks: 6))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.25, clicks: 6)) == pass)
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 0.3, clicks: 6))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 0.35, clicks: 6)) == fires(.hints))

        // A click between two clean taps breaks the pair too.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1, clicks: 6))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.05, clicks: 6)) == pass)
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1.15, clicks: 7))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.2, clicks: 7)) == pass)
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1.3, clicks: 7))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.35, clicks: 7)) == fires(.hints))
    }

    @Test func capsLockIsIgnored() {
        let capsTap = KeyCombo(keyCode: KeyCode.capsLock, trigger: .tap)
        let m = HotkeyMatcher(bindings: [(.grid, capsTap), (.hints, rightCmdTap)])
        #expect(m.process(modDown(KeyCode.capsLock, [], at: 0)) == pass)
        #expect(m.process(modUp(KeyCode.capsLock, [], at: 0.05)) == pass)
        // Caps lock in the middle of a tap does not interrupt it.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1))
        _ = m.process(modDown(KeyCode.capsLock, [.command], at: 1.02))
        _ = m.process(modUp(KeyCode.capsLock, [.command], at: 1.03))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.1)) == fires(.hints))
    }

    @Test func flagsChangedIsNeverConsumed() {
        // Even a (meaningless) press binding on a modifier key does not fire or consume.
        let pressRightCmd = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .press)
        let m = HotkeyMatcher(bindings: [(.scroll, pressRightCmd), (.hints, rightCmdTap)])
        #expect(m.process(modDown(KeyCode.rightCommand, [.command], at: 0)) == pass)
        let up = m.process(modUp(KeyCode.rightCommand, [], at: 0.1))
        #expect(up.fired == [.hints])
        #expect(up.disposition == .pass)
        for code in [KeyCode.leftShift, KeyCode.rightShift, KeyCode.leftOption, KeyCode.leftControl,
                     KeyCode.rightControl, KeyCode.function, KeyCode.capsLock] {
            #expect(m.process(modDown(code, [], at: 1)).disposition == .pass)
            #expect(m.process(modUp(code, [], at: 1.1)).disposition == .pass)
        }
    }

    @Test func tapBindingOnNonModifierKeyNeverFires() {
        let jTap = KeyCombo(keyCode: KeyCode.j, trigger: .tap)
        let m = HotkeyMatcher(bindings: [(.scroll, jTap)])
        #expect(m.process(keyDown(KeyCode.j, at: 0)) == pass)
        #expect(m.process(keyUp(KeyCode.j, at: 0.05)) == pass)
    }

    @Test func resetForgetsInFlightState() {
        let doubleRightCmd = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .doubleTap)
        let m = HotkeyMatcher(bindings: [(.scroll, optShiftJ), (.hints, rightCmdTap), (.grid, doubleRightCmd)])

        // Consumed key: after reset its key up passes.
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0)).disposition == .consume)
        m.reset()
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0.4, repeat: true)) == pass)
        #expect(m.process(keyUp(KeyCode.j, [], at: 0.5)) == pass)

        // Pending tap: after reset the key up does not fire.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 1))
        m.reset()
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 1.1)) == pass)

        // Completed first tap: after reset the next tap is not a double tap.
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 2))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 2.05)) == fires(.hints))
        m.reset()
        _ = m.process(modDown(KeyCode.rightCommand, [.command], at: 2.1))
        #expect(m.process(modUp(KeyCode.rightCommand, [], at: 2.15)) == fires(.hints))
    }

    @Test func rebindingTakesEffect() {
        let m = HotkeyMatcher()
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 0)) == pass)
        m.bindings = [(.scroll, optShiftJ)]
        #expect(m.process(keyDown(KeyCode.j, [.option, .shift], at: 1)).fired == [.scroll])
    }
}
