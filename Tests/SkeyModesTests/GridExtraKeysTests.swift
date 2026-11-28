import CoreGraphics
import Foundation
import Testing
import SkeyCore
import SkeyOverlay
@testable import SkeyModes

/// Hold keys, `grid.holdToNudge` and the extra grid commands (`grid.keys`), set up as a full keymap.
/// Default spec on the 1500 × 900 harness screen: "qy" selects the 60 × 100 leaf at the origin (center (30, 50)),
/// "qyw" its top-left subcell (center (10, 16.67)).
private let leafCenter = CGPoint(x: 30, y: 50)
private let qywCenter = CGPoint(x: 10, y: 100.0 / 6)

private func extraKeys(_ c: inout SkeyConfig) {
    c.general.holdKeys.move = ["leftOption"]
    c.general.holdKeys.drag = ["leftCommand"]
    c.general.holdKeys.rightButton = ["rightCommand"]
    c.grid.keys.executeMove = [KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap)]
    c.grid.keys.toggleContinuous = [KeyCombo(keyCode: 0x12)] // "1"
    c.grid.keys.cycleActionLevel = [KeyCombo(keyCode: 0x13)] // "2"
    c.grid.keys.previousScreen = [KeyCombo(keyCode: KeyCode.leftShift, trigger: .tap)]
    c.grid.keys.nextScreen = [KeyCombo(keyCode: KeyCode.rightShift, trigger: .tap)]
    c.grid.keys.increaseOpacity = [KeyCombo(keyCode: KeyCode.arrowUp)]
    c.grid.keys.decreaseOpacity = [KeyCombo(keyCode: KeyCode.arrowDown)]
}

private func close(_ a: CGPoint?, _ b: CGPoint, tolerance: CGFloat = 0.01) -> Bool {
    guard let a else { return false }
    return abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

/// A key down with side-specific modifier keys held (their generic modifiers are added).
private func down(_ c: String, holding keys: Set<UInt16>, at time: TimeInterval = 0) -> KeyEvent {
    var modifiers: Modifiers = []
    for key in keys { if let m = KeyCode.modifierKeys[key] { modifiers.insert(m) } }
    var event = ModeKeys.down(c, modifiers: modifiers)
    event.heldModifierKeys = keys
    event.timestamp = time
    return event
}

@MainActor
private extension GridHarness {
    /// Press and release of a modifier key 0.05 s apart (a tap).
    func tapModifier(_ keyCode: UInt16, at time: TimeInterval = 10) {
        let modifier = KeyCode.modifierKeys[keyCode] ?? []
        _ = mode.handle(KeyEvent(keyCode: keyCode, phase: .down, isModifierKey: true, modifiers: modifier,
                                 timestamp: time, heldModifierKeys: [keyCode]))
        _ = mode.handle(KeyEvent(keyCode: keyCode, phase: .up, isModifierKey: true, modifiers: [],
                                 timestamp: time + 0.05))
    }

    /// Press combo of a key that has no character (arrows, digits typed as key codes).
    func press(_ keyCode: UInt16, _ character: String? = nil) -> KeyDisposition {
        let disposition = mode.handle(KeyEvent(keyCode: keyCode, phase: .down, character: character))
        _ = mode.handle(KeyEvent(keyCode: keyCode, phase: .up, character: character))
        return disposition
    }
}

@MainActor
@Suite struct GridHoldKeysTests {
    @Test func holdForMoveMovesWithoutClicking() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(down("w", holding: [KeyCode.leftOption]))
        h.up("w")
        #expect(h.pointer.clicks.isEmpty)
        guard case let .move(point)? = h.pointer.calls.last else {
            Issue.record("no move: \(h.pointer.calls)")
            return
        }
        #expect(close(point, qywCenter))
        #expect(h.finishes == 1)
    }

    @Test func holdForRightButtonRightClicksWithoutThatModifier() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(down("w", holding: [KeyCode.rightCommand, KeyCode.leftShift]))
        h.up("w")
        guard case let .click(point, button, count, modifiers)? = h.pointer.clicks.first else {
            Issue.record("no click")
            return
        }
        #expect(close(point, qywCenter))
        #expect(button == .right && count == 1)
        // ⌘ was used by the hold key; ⇧ is still passed (⇧-right-click).
        #expect(modifiers == [.shift])
    }

    @Test func holdForDragPressesAndTheNextPointDrops() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(down("w", holding: [KeyCode.leftCommand]))
        h.up("w")
        guard case let .mouseDown(point, button, modifiers)? = h.pointer.calls.first else {
            Issue.record("no mouse down: \(h.pointer.calls)")
            return
        }
        #expect(close(point, qywCenter))
        #expect(button == .left && modifiers.isEmpty)
        #expect(h.finishes == 0)
        h.tap("qyw")
        #expect(h.pointer.calls.contains { if case .dragMove = $0 { return true } else { return false } })
    }

    @Test func otherModifierKeysStillModifyTheClick() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(down("w", holding: [KeyCode.rightOption]))
        h.up("w")
        guard case let .click(_, button, _, modifiers)? = h.pointer.clicks.first else {
            Issue.record("no click")
            return
        }
        #expect(button == .left && modifiers == [.option])
    }

    @Test func withoutHoldKeysModifiersAreClickModifiers() {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(down("w", holding: [KeyCode.leftOption]))
        h.up("w")
        guard case let .click(_, button, _, modifiers)? = h.pointer.clicks.first else {
            Issue.record("no click")
            return
        }
        #expect(button == .left && modifiers == [.option])
    }

    @Test func spaceUsesTheHoldKeys() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        var space = ModeKeys.special(KeyCode.space, modifiers: [.command])
        space.heldModifierKeys = [KeyCode.rightCommand]
        _ = h.mode.handle(space)
        guard case let .click(point, button, _, modifiers)? = h.pointer.clicks.first else {
            Issue.record("no click")
            return
        }
        #expect(close(point, leafCenter))
        #expect(button == .right && modifiers.isEmpty)
    }

    @Test func holdToNudgeOffActsOnTheKeyDown() {
        let h = GridHarness { $0.grid.holdToNudge = false }
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        guard case let .click(point, _, _, _)? = h.pointer.clicks.first else {
            Issue.record("no click on the key down")
            return
        }
        #expect(close(point, qywCenter))
        #expect(h.finishes == 1)
    }

    @Test func holdToNudgeOffKeepsHoldKeys() {
        let h = GridHarness {
            extraKeys(&$0)
            $0.grid.holdToNudge = false
        }
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(down("w", holding: [KeyCode.rightCommand]))
        guard case let .click(_, button, _, _)? = h.pointer.clicks.first else {
            Issue.record("no click")
            return
        }
        #expect(button == .right)
    }
}

@MainActor
@Suite struct GridCommandTests {
    @Test func leftOptionTapMovesToTheSelectionAndCloses() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        h.tapModifier(KeyCode.leftOption)
        #expect(h.pointer.clicks.isEmpty)
        guard case let .move(point)? = h.pointer.calls.last else {
            Issue.record("no move: \(h.pointer.calls)")
            return
        }
        #expect(close(point, leafCenter))
        #expect(h.finishes == 1)
    }

    @Test func leftOptionTapWithNothingSelectedMovesToTheCursor() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tapModifier(KeyCode.leftOption)
        #expect(h.pointer.calls == [.move(CGPoint(x: 100, y: 100))])
        #expect(h.finishes == 1)
    }

    @Test func leftOptionTapWhileASelectingKeyIsHeldMovesThere() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        h.tapModifier(KeyCode.leftOption)
        #expect(h.pointer.clicks.isEmpty)
        guard case let .move(point)? = h.pointer.calls.last else {
            Issue.record("no move")
            return
        }
        #expect(close(point, qywCenter))
        h.up("w")
        #expect(h.pointer.clicks.isEmpty)
    }

    @Test func holdingLeftOptionForAKeyIsNotATap() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(KeyEvent(keyCode: KeyCode.leftOption, phase: .down, isModifierKey: true,
                                   modifiers: [.option], timestamp: 10, heldModifierKeys: [KeyCode.leftOption]))
        _ = h.mode.handle(down("w", holding: [KeyCode.leftOption], at: 10.02))
        h.up("w")
        _ = h.mode.handle(KeyEvent(keyCode: KeyCode.leftOption, phase: .up, isModifierKey: true, timestamp: 10.05))
        // One move (the hold key), no second move from a tap.
        #expect(h.pointer.calls.count == 1)
    }

    @Test func claimsOnlyItsOwnCombosWhileActive() {
        let h = GridHarness(edit: extraKeys)
        let optionTap = KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap)
        #expect(!h.mode.claimsHotkey(optionTap))
        h.mode.activate()
        #expect(h.mode.claimsHotkey(optionTap))
        #expect(!h.mode.claimsHotkey(KeyCombo(keyCode: KeyCode.leftCommand, trigger: .tap)))
        #expect(!h.mode.claimsHotkey(KeyCombo(keyCode: KeyCode.leftOption, trigger: .doubleTap)))
    }

    @Test func shiftTapsSwitchDisplays() throws {
        let second = GridScreen(frame: CGRect(x: 1500, y: 0, width: 1000, height: 800), name: "External")
        let h = GridHarness(screens: [GridHarness.screen, second], edit: extraKeys)
        h.mode.activate()
        h.tapModifier(KeyCode.rightShift)
        #expect(try #require(h.overlay.lastGrid).bounds == second.frame)
        h.tapModifier(KeyCode.leftShift, at: 20)
        #expect(try #require(h.overlay.lastGrid).bounds == GridHarness.screen.frame)
        #expect(h.remembered.map(\.frame) == [GridHarness.screen.frame, second.frame, GridHarness.screen.frame])
    }

    @Test func digitOneTogglesContinuous() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        #expect(h.press(0x12, "1") == .consume)
        h.tap("qyw")
        #expect(h.pointer.clicks.count == 1)
        #expect(h.finishes == 0)
        _ = h.press(0x12, "1")
        h.tap("qyw")
        #expect(h.finishes == 1)
    }

    @Test func digitTwoCyclesTheActionLevel() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        _ = h.press(0x13, "2")
        #expect(h.overlay.flashes.last == "Action level: 2")
        h.tap("qy")
        guard case let .click(point, _, _, _)? = h.pointer.clicks.first else {
            Issue.record("no click at level 2")
            return
        }
        #expect(close(point, leafCenter))
    }

    @Test func actionLevelCycleWrapsAround() {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        _ = h.press(0x13, "2")
        _ = h.press(0x13, "2")
        #expect(h.overlay.flashes.last == "Action level: 1")
        _ = h.press(0x13, "2")
        #expect(h.overlay.flashes.last == "Action level: subgrid")
        h.tap("qy")
        #expect(h.pointer.clicks.isEmpty)
    }

    @Test func arrowsChangeAndSaveTheOpacity() throws {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        _ = h.press(KeyCode.arrowUp)
        #expect(h.store.config.grid.opacity == 1)
        _ = h.press(KeyCode.arrowDown)
        _ = h.press(KeyCode.arrowDown)
        #expect(h.store.config.grid.opacity == 0.8)
        #expect(abs(try #require(h.overlay.lastGrid).opacity - 0.8) < 0.001)
        #expect(h.overlay.flashes.last == "Opacity 80%")
    }

    @Test func boundArrowsNoLongerNudgeButOtherArrowsStill() throws {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        _ = h.press(KeyCode.arrowUp)
        #expect(close(try #require(h.overlay.lastGrid).virtualCursor, leafCenter))
        h.special(KeyCode.arrowRight)
        #expect(!close(try #require(h.overlay.lastGrid).virtualCursor, leafCenter))
    }

    @Test func noCommandsByDefault() {
        let h = GridHarness()
        h.mode.activate()
        h.tapModifier(KeyCode.leftOption)
        #expect(h.pointer.calls.isEmpty)
        #expect(h.finishes == 0)
        #expect(!h.mode.claimsHotkey(KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap)))
    }
}

/// A side-specific modifier key going down (`down: true`) or up, with `held` the keys down after it.
private func modifier(_ code: UInt16, down: Bool, held: Set<UInt16>) -> KeyEvent {
    var modifiers: Modifiers = []
    for key in held { if let m = KeyCode.modifierKeys[key] { modifiers.insert(m) } }
    return KeyEvent(keyCode: code, phase: down ? .down : .up, isModifierKey: true, modifiers: modifiers,
                    heldModifierKeys: held)
}

@MainActor
@Suite struct GridCursorActionTests {
    @Test func cursorShowsWhatTheHeldHoldKeyWillDo() throws {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("q")
        #expect(try #require(h.overlay.lastGrid).cursorAction == .primary)
        _ = h.mode.handle(modifier(KeyCode.rightCommand, down: true, held: [KeyCode.rightCommand]))
        #expect(try #require(h.overlay.lastGrid).cursorAction == .rightButton)
        _ = h.mode.handle(modifier(KeyCode.rightCommand, down: false, held: []))
        #expect(try #require(h.overlay.lastGrid).cursorAction == .primary)
        _ = h.mode.handle(modifier(KeyCode.leftCommand, down: true, held: [KeyCode.leftCommand]))
        #expect(try #require(h.overlay.lastGrid).cursorAction == .drag)
    }

    @Test func tabToMoveRecolorsTheCursor() throws {
        let h = GridHarness()
        h.mode.activate()
        h.tap("q")
        let before = h.overlay.grids.count
        _ = h.mode.handle(ModeKeys.special(KeyCode.tab))
        // ActionCycle.grid: left click → right click.
        #expect(h.overlay.grids.count > before)
        #expect(try #require(h.overlay.lastGrid).cursorAction == .rightButton)
    }

    @Test func aStartedDragShowsTheDrop() throws {
        let h = GridHarness(edit: extraKeys)
        h.mode.activate()
        h.tap("qy")
        _ = h.mode.handle(down("w", holding: [KeyCode.leftCommand]))
        h.up("w")
        _ = h.mode.handle(modifier(KeyCode.leftCommand, down: false, held: []))
        let grid = try #require(h.overlay.lastGrid)
        #expect(grid.dragOrigin != nil)
        #expect(grid.cursorAction == .drag)
    }

    @Test func pointerActionsMapToColorGroups() {
        #expect(GridCursorAction(.leftClick) == .primary)
        #expect(GridCursorAction(.rightClick) == .rightButton)
        #expect(GridCursorAction(.doubleClick) == .other)
        #expect(GridCursorAction(.middleClick) == .other)
        #expect(GridCursorAction(.move) == .move)
        #expect(GridCursorAction(PointerAction(kind: .drag, button: .right)) == .drag)
    }
}
