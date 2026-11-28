import Foundation
import Testing
@testable import SkeyCore

@Suite struct HoldKeysTests {
    private var standard: HoldKeys {
        var keys = HoldKeys()
        keys.move = ["leftOption"]
        keys.drag = ["leftCommand"]
        keys.rightButton = ["rightCommand"]
        return keys
    }

    @Test func modifierKeyNames() {
        #expect(ModifierKeyName.keyCode("leftCommand") == KeyCode.leftCommand)
        #expect(ModifierKeyName.keyCode(" RightOption ") == KeyCode.rightOption)
        #expect(ModifierKeyName.keyCode("command") == nil)
        #expect(ModifierKeyName.name(KeyCode.rightShift) == "rightShift")
        #expect(ModifierKeyName.name(KeyCode.a) == nil)
        for (name, code) in ModifierKeyName.all {
            #expect(ModifierKeyName.keyCode(name) == code)
            #expect(ModifierKeyName.name(code) == name)
        }
    }

    @Test func nothingHeldKeepsTheAction() {
        let r = standard.resolve(.doubleClick, held: [], allowDrag: true)
        #expect(r.action == .doubleClick)
        #expect(r.consumed.isEmpty)
    }

    @Test func moveDragAndButtons() {
        let keys = standard
        #expect(keys.resolve(.leftClick, held: [KeyCode.leftOption], allowDrag: true).action == .move)
        #expect(keys.resolve(.leftClick, held: [KeyCode.leftCommand], allowDrag: true).action == .drag)
        #expect(keys.resolve(.leftClick, held: [KeyCode.rightCommand], allowDrag: true).action == .rightClick)
        // A button hold key keeps the click count of a cycled action.
        #expect(keys.resolve(.doubleClick, held: [KeyCode.rightCommand], allowDrag: true).action
            == PointerAction(kind: .click, button: .right, clickCount: 2))
        // Drag with another button; drag wins over move.
        #expect(keys.resolve(.leftClick, held: [KeyCode.leftCommand, KeyCode.rightCommand], allowDrag: true).action
            == PointerAction(kind: .drag, button: .right))
        #expect(keys.resolve(.leftClick, held: [KeyCode.leftCommand, KeyCode.leftOption], allowDrag: true).action
            == .drag)
    }

    @Test func dragIsIgnoredWhereItIsNotAllowed() {
        let r = standard.resolve(.leftClick, held: [KeyCode.leftCommand], allowDrag: false)
        #expect(r.action == .leftClick)
        // The key is not a hold key there, so ⌘ stays a click modifier.
        #expect(r.consumed.isEmpty)
    }

    @Test func consumedModifiersAreThoseOfTheHeldHoldKeys() {
        let r = standard.resolve(.leftClick, held: [KeyCode.rightCommand, KeyCode.leftShift, KeyCode.rightOption],
                                  allowDrag: true)
        #expect(r.action == .rightClick)
        #expect(r.consumed == [.command])
    }

    @Test func otherSideIsNotAHoldKey() {
        let r = standard.resolve(.leftClick, held: [KeyCode.rightOption], allowDrag: true)
        #expect(r.action == .leftClick)
        #expect(r.consumed.isEmpty)
    }

    @Test func buttonPriorityIsRightMiddleBackForward() {
        var keys = HoldKeys()
        keys.middleButton = ["leftControl"]
        keys.forwardButton = ["rightControl"]
        keys.backButton = ["leftShift"]
        let r = keys.resolve(.leftClick, held: [KeyCode.leftControl, KeyCode.rightControl, KeyCode.leftShift],
                             allowDrag: true)
        #expect(r.action.button == .middle)
        #expect(r.consumed == [.control, .shift])
    }

    @Test func moveActionStaysAMoveWithAButtonKey() {
        #expect(standard.resolve(.move, held: [KeyCode.rightCommand], allowDrag: true).action == .move)
    }

    @Test func unknownNamesAreIgnored() {
        var keys = HoldKeys()
        keys.move = ["cmd", "leftOption"]
        #expect(keys.keyCodes == [KeyCode.leftOption])
        #expect(!keys.isEmpty)
        #expect(HoldKeys().isEmpty)
    }
}

@Suite struct HoldKeyConfigFieldsTests {
    @Test func defaultsKeepTheOldBehavior() {
        let config = SkeyConfig()
        #expect(config.general.holdKeys.isEmpty)
        #expect(config.grid.holdToNudge)
        #expect(config.grid.keys.isEmpty)
        #expect(config.free.scrollFastMultiplier == nil)
        #expect(config.free.scrollSlowMultiplier == nil)
    }

    @Test func newFieldsRoundTrip() throws {
        var config = SkeyConfig()
        config.general.holdKeys.move = ["leftOption"]
        config.general.holdKeys.rightButton = ["rightCommand"]
        config.grid.holdToNudge = false
        config.grid.monitor = .lastUsed
        config.grid.keys.executeMove = [KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap)]
        config.grid.keys.nextScreen = [KeyCombo(keyCode: KeyCode.rightShift, trigger: .tap)]
        config.grid.keys.increaseOpacity = [KeyCombo(keyCode: KeyCode.arrowUp)]
        config.free.scrollFastMultiplier = 4
        config.free.scrollSlowMultiplier = 0.25
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(SkeyConfig.self, from: data) == config)
    }

    @Test func oldFilesGetTheDefaults() throws {
        let json = #"{"general": {"enabled": true}, "grid": {"opacity": 0.5}, "free": {"speed": 900}}"#
        let config = try JSONDecoder().decode(SkeyConfig.self, from: Data(json.utf8))
        #expect(config.general.holdKeys == HoldKeys())
        #expect(config.grid.holdToNudge)
        #expect(config.grid.keys == GridKeys())
        #expect(config.free.scrollFastMultiplier == nil)
        #expect(config.grid.opacity == 0.5)
    }

    @Test func aBrokenGridComboDropsOnlyItself() throws {
        let json = #"""
        {"grid": {"keys": {"executeMove": [{"keyCode": 58, "trigger": "tap"}, {"trigger": "tap"},
                                           {"keyCode": 18, "trigger": "nonsense"}],
                           "toggleContinuous": "1"}}}
        """#
        let config = try JSONDecoder().decode(SkeyConfig.self, from: Data(json.utf8))
        #expect(config.grid.keys.executeMove == [KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap)])
        #expect(config.grid.keys.toggleContinuous.isEmpty)
    }

    @Test func lastUsedMonitorDecodes() throws {
        let json = #"{"grid": {"monitor": "lastUsed"}}"#
        #expect(try JSONDecoder().decode(SkeyConfig.self, from: Data(json.utf8)).grid.monitor == .lastUsed)
    }

    @Test func gridKeyBindingsInCommandOrder() {
        var keys = GridKeys()
        keys.decreaseOpacity = [KeyCombo(keyCode: KeyCode.arrowDown)]
        keys.executeMove = [KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap), KeyCombo(keyCode: KeyCode.space)]
        #expect(keys.bindings.map(\.action) == [.executeMove, .executeMove, .decreaseOpacity])
        keys[.toggleContinuous] = [KeyCombo(keyCode: 0x12)]
        #expect(keys.toggleContinuous == [KeyCombo(keyCode: 0x12)])
        for command in GridCommand.allCases {
            var k = GridKeys()
            k[command] = [KeyCombo(keyCode: 0x12)]
            #expect(k[command] == [KeyCombo(keyCode: 0x12)])
            #expect(k.bindings.count == 1)
        }
    }

    @Test func genericMatcherFiresModeCommands() {
        let matcher = KeyComboMatcher<GridCommand>(bindings: [
            (.executeMove, KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap)),
            (.toggleContinuous, KeyCombo(keyCode: 0x12)),
        ])
        _ = matcher.process(KeyEvent(keyCode: KeyCode.leftOption, phase: .down, isModifierKey: true,
                                     modifiers: [.option], timestamp: 1))
        let tap = matcher.process(KeyEvent(keyCode: KeyCode.leftOption, phase: .up, isModifierKey: true,
                                           timestamp: 1.1))
        #expect(tap.fired == [.executeMove])
        #expect(tap.disposition == .pass)
        let press = matcher.process(KeyEvent(keyCode: 0x12, phase: .down, timestamp: 2))
        #expect(press == KeyComboMatcher<GridCommand>.Output(fired: [.toggleContinuous], disposition: .consume))
        #expect(matcher.process(KeyEvent(keyCode: 0x12, phase: .up, timestamp: 2.1)).disposition == .consume)
    }
}
