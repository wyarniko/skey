import Foundation
import Testing
@testable import SkeyCore

private extension HyperkeyState {
    mutating func hyper(_ down: Bool, repeat isRepeat: Bool = false, at t: TimeInterval) -> Decision {
        process(keyCode: KeyCode.f18, isDown: down, isRepeat: isRepeat, isModifierKey: false, timestamp: t)
    }

    mutating func key(_ down: Bool, code: UInt16 = KeyCode.j, repeat isRepeat: Bool = false,
                      at t: TimeInterval) -> Decision {
        process(keyCode: code, isDown: down, isRepeat: isRepeat, isModifierKey: false, timestamp: t)
    }

    mutating func modifier(_ down: Bool, code: UInt16 = KeyCode.leftShift, at t: TimeInterval) -> Decision {
        process(keyCode: code, isDown: down, isRepeat: false, isModifierKey: true, timestamp: t)
    }
}

@Suite("Hyperkey state")
struct HyperkeyStateTests {
    @Test func passesWhileNotHeld() {
        var state = HyperkeyState()
        #expect(state.key(true, at: 0) == .pass)
        #expect(state.key(false, at: 0.1) == .pass)
        #expect(state.modifier(true, at: 0.2) == .pass)
        #expect(!state.isHeld)
    }

    @Test func holdAddsHyperToEveryOtherEvent() {
        var state = HyperkeyState(aloneAction: .escape)
        #expect(state.hyper(true, at: 0) == .consume(sendEscape: false))
        #expect(state.isHeld)
        #expect(state.key(true, at: 0.01) == .addHyper)
        #expect(state.key(true, repeat: true, at: 0.02) == .addHyper)
        #expect(state.key(false, at: 0.03) == .addHyper)
        #expect(state.modifier(true, at: 0.04) == .addHyper)
        #expect(state.modifier(false, at: 0.05) == .addHyper)
        // Not alone: no Escape, even within the threshold.
        #expect(state.hyper(false, at: 0.1) == .consume(sendEscape: false))
        #expect(!state.isHeld)
        #expect(state.key(true, at: 1) == .pass)
    }

    @Test func tapSendsEscapeOnlyWhenConfigured() {
        var escape = HyperkeyState(aloneAction: .escape, tapThreshold: 0.25)
        #expect(escape.hyper(true, at: 10) == .consume(sendEscape: false))
        #expect(escape.hyper(false, at: 10.1) == .consume(sendEscape: true))

        var nothing = HyperkeyState(aloneAction: .nothing, tapThreshold: 0.25)
        #expect(nothing.hyper(true, at: 10) == .consume(sendEscape: false))
        #expect(nothing.hyper(false, at: 10.1) == .consume(sendEscape: false))
    }

    @Test func tapThresholdBoundary() {
        var state = HyperkeyState(aloneAction: .escape, tapThreshold: 0.25)
        _ = state.hyper(true, at: 1)
        #expect(state.hyper(false, at: 1.25) == .consume(sendEscape: true))
        _ = state.hyper(true, at: 2)
        #expect(state.hyper(false, at: 2.2501) == .consume(sendEscape: false))
        // Threshold changes apply to the next key up.
        state.tapThreshold = 0.5
        _ = state.hyper(true, at: 3)
        #expect(state.hyper(false, at: 3.4) == .consume(sendEscape: true))
    }

    @Test func ownRepeatsAreSwallowedAndDoNotBreakTheTap() {
        var state = HyperkeyState(aloneAction: .escape, tapThreshold: 1)
        _ = state.hyper(true, at: 0)
        #expect(state.hyper(true, repeat: true, at: 0.5) == .consume(sendEscape: false))
        #expect(state.hyper(true, repeat: true, at: 0.58) == .consume(sendEscape: false))
        #expect(state.isHeld)
        #expect(state.hyper(false, at: 0.6) == .consume(sendEscape: true))
    }

    @Test func modifierEventsInterruptTheTap() {
        var state = HyperkeyState(aloneAction: .escape)
        _ = state.hyper(true, at: 0)
        #expect(state.modifier(true, code: KeyCode.leftCommand, at: 0.01) == .addHyper)
        #expect(state.hyper(false, at: 0.05) == .consume(sendEscape: false))
    }

    @Test func keyUpOfAKeyPressedBeforeInterruptsToo() {
        var state = HyperkeyState(aloneAction: .escape)
        #expect(state.key(true, at: 0) == .pass)
        _ = state.hyper(true, at: 0.01)
        #expect(state.key(false, at: 0.02) == .addHyper)
        #expect(state.hyper(false, at: 0.05) == .consume(sendEscape: false))
    }

    @Test func timeoutHoldIsNotATap() {
        var state = HyperkeyState(aloneAction: .escape, tapThreshold: 0.25)
        _ = state.hyper(true, at: 0)
        #expect(state.hyper(false, at: 3) == .consume(sendEscape: false))
    }

    @Test func clockGoingBackwardsIsNotATap() {
        var state = HyperkeyState(aloneAction: .escape)
        _ = state.hyper(true, at: 5)
        #expect(state.hyper(false, at: 4) == .consume(sendEscape: false))
    }

    @Test func resetForgetsTheHold() {
        var state = HyperkeyState(aloneAction: .escape)
        _ = state.hyper(true, at: 0)
        state.reset()
        #expect(!state.isHeld)
        #expect(state.key(true, at: 0.01) == .pass)
        // The lost press's key up is swallowed but is no tap.
        #expect(state.hyper(false, at: 0.05) == .consume(sendEscape: false))
        #expect(state.key(false, at: 0.06) == .pass)
    }

    @Test func repeatAfterResetHoldsAgainWithoutATap() {
        var state = HyperkeyState(aloneAction: .escape, tapThreshold: 10)
        _ = state.hyper(true, at: 0)
        state.reset()
        #expect(state.hyper(true, repeat: true, at: 0.5) == .consume(sendEscape: false))
        #expect(state.isHeld)
        #expect(state.key(true, at: 0.6) == .addHyper)
        state.reset()
        _ = state.hyper(true, repeat: true, at: 0.7)
        #expect(state.hyper(false, at: 0.8) == .consume(sendEscape: false))
    }

    @Test func secondKeyDownStartsANewPress() {
        var state = HyperkeyState(aloneAction: .escape, tapThreshold: 0.25)
        _ = state.hyper(true, at: 0)
        _ = state.key(true, at: 0.05)                          // not alone any more
        #expect(state.hyper(true, at: 2) == .consume(sendEscape: false))   // key up was lost
        #expect(state.hyper(false, at: 2.1) == .consume(sendEscape: true))
    }

    @Test func f18AsAModifierEventIsNotTheHyperKey() {
        var state = HyperkeyState(aloneAction: .escape)
        #expect(state.modifier(true, code: KeyCode.f18, at: 0) == .pass)
        _ = state.hyper(true, at: 1)
        #expect(state.modifier(false, code: KeyCode.f18, at: 1.01) == .addHyper)
    }

    /// Caps Lock held for a click (a Hyper-click attempt) is a modifier use: no Escape when it is released.
    @Test func mouseButtonPressDuringThePressIsNoTap() {
        var state = HyperkeyState(aloneAction: .escape, tapThreshold: 0.25)
        _ = state.hyper(true, at: 10)
        state.pointerButtonPressed(at: 10.05)
        #expect(state.hyper(false, at: 10.1) == .consume(sendEscape: false))
        // At the very time of the key down counts too.
        _ = state.hyper(true, at: 20)
        state.pointerButtonPressed(at: 20)
        #expect(state.hyper(false, at: 20.1) == .consume(sendEscape: false))
    }

    @Test func mouseButtonPressBeforeThePressKeepsTheTap() {
        var state = HyperkeyState(aloneAction: .escape, tapThreshold: 0.25)
        _ = state.hyper(true, at: 10)
        state.pointerButtonPressed(at: 9.99)
        state.pointerButtonPressed(at: -.infinity)
        #expect(state.hyper(false, at: 10.1) == .consume(sendEscape: true))
        // While not held it changes nothing (the next press starts alone).
        state.pointerButtonPressed(at: 11)
        _ = state.hyper(true, at: 12)
        #expect(state.hyper(false, at: 12.1) == .consume(sendEscape: true))
    }

    @Test func aloneActionCanChangeWhileHeld() {
        var state = HyperkeyState(aloneAction: .nothing)
        _ = state.hyper(true, at: 0)
        state.aloneAction = .escape
        #expect(state.hyper(false, at: 0.1) == .consume(sendEscape: true))
    }
}
