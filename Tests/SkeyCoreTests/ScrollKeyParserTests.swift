import Foundation
import Testing
@testable import SkeyCore

private func down(_ char: String, _ code: UInt16, _ mods: Modifiers = [], at t: TimeInterval = 0,
                  repeat isRepeat: Bool = false) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .down, isRepeat: isRepeat, modifiers: mods, character: char, timestamp: t)
}

private func up(_ char: String, _ code: UInt16, _ mods: Modifiers = [], at t: TimeInterval = 0) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .up, modifiers: mods, character: char, timestamp: t)
}

private func special(_ code: UInt16, _ phase: KeyPhase = .down, _ mods: Modifiers = [], at t: TimeInterval = 0,
                     repeat isRepeat: Bool = false) -> KeyEvent {
    KeyEvent(keyCode: code, phase: phase, isRepeat: isRepeat, modifiers: mods, timestamp: t)
}

@Suite("ScrollKeyParser")
struct ScrollKeyParserTests {
    @Test func vimKeysStartAndStop() {
        var p = ScrollKeyParser()
        let keys: [(String, UInt16, ScrollDirection)] = [
            ("j", KeyCode.j, .down), ("k", KeyCode.k, .up), ("h", KeyCode.h, .left), ("l", KeyCode.l, .right),
        ]
        for (char, code, dir) in keys {
            #expect(p.process(down(char, code)) == [.start(dir)])
            #expect(p.process(up(char, code)) == [.stop(dir)])
        }
    }

    @Test func arrowsStartAndStop() {
        var p = ScrollKeyParser()
        let keys: [(UInt16, ScrollDirection)] = [
            (KeyCode.arrowDown, .down), (KeyCode.arrowUp, .up), (KeyCode.arrowLeft, .left), (KeyCode.arrowRight, .right),
        ]
        for (code, dir) in keys {
            #expect(p.process(special(code, .down, [.function])) == [.start(dir)])
            #expect(p.process(special(code, .down, [.function], repeat: true)) == [])
            #expect(p.process(special(code, .up, [.function])) == [.stop(dir)])
        }
    }

    @Test func repeatsProduceNothingAndShiftKeepsDirection() {
        var p = ScrollKeyParser()
        #expect(p.process(down("j", KeyCode.j)) == [.start(.down)])
        #expect(p.process(down("j", KeyCode.j, repeat: true)) == [])
        #expect(p.process(down("j", KeyCode.j, [.shift], repeat: true)) == [])
        // Shift released before the key up: still stops.
        #expect(p.process(up("j", KeyCode.j, [.shift])) == [.stop(.down)])
        #expect(p.process(down("k", KeyCode.k, [.shift])) == [.start(.up)])
        #expect(p.process(up("k", KeyCode.k)) == [.stop(.up)])
    }

    @Test func halfPage() {
        var p = ScrollKeyParser()
        #expect(p.process(down("d", KeyCode.d)) == [.halfPage(.down)])
        #expect(p.process(down("d", KeyCode.d, repeat: true)) == [.halfPage(.down)])
        #expect(p.process(up("d", KeyCode.d)) == [])
        #expect(p.process(down("u", KeyCode.u)) == [.halfPage(.up)])
        #expect(p.process(up("u", KeyCode.u)) == [])
    }

    @Test func ggWithinWindow() {
        var p = ScrollKeyParser()
        #expect(p.process(down("g", KeyCode.g, at: 1.0)) == [])
        #expect(p.process(up("g", KeyCode.g, at: 1.1)) == [])
        #expect(p.process(down("g", KeyCode.g, at: 1.4)) == [.edge(.up)])
        // The pair is used up: the next g starts over.
        #expect(p.process(down("g", KeyCode.g, at: 1.5)) == [])
    }

    @Test func ggOutsideWindow() {
        var p = ScrollKeyParser()
        #expect(p.process(down("g", KeyCode.g, at: 1.0)) == [])
        #expect(p.process(down("g", KeyCode.g, at: 1.6)) == [])
        // The late g became the first of a new pair.
        #expect(p.process(down("g", KeyCode.g, at: 1.9)) == [.edge(.up)])
    }

    @Test func loneGIsForgottenAfterAnotherKey() {
        var p = ScrollKeyParser()
        #expect(p.process(down("g", KeyCode.g, at: 1.0)) == [])
        #expect(p.process(down("j", KeyCode.j, at: 1.1)) == [.start(.down)])
        #expect(p.process(down("g", KeyCode.g, at: 1.2)) == [])
        // Modifier events and key ups do not reset a pending g.
        #expect(p.process(up("j", KeyCode.j, at: 1.25)) == [.stop(.down)])
        #expect(p.process(KeyEvent(keyCode: KeyCode.leftShift, phase: .down, isModifierKey: true,
                                   modifiers: [.shift], timestamp: 1.3)) == [])
        #expect(p.process(KeyEvent(keyCode: KeyCode.leftShift, phase: .up, isModifierKey: true,
                                   modifiers: [], timestamp: 1.35)) == [])
        #expect(p.process(down("g", KeyCode.g, at: 1.4)) == [.edge(.up)])
        // Auto-repeat of a held g is not a second g.
        #expect(p.process(down("g", KeyCode.g, at: 2.0)) == [])
        #expect(p.process(down("g", KeyCode.g, at: 2.3, repeat: true)) == [])
        #expect(p.process(down("g", KeyCode.g, at: 3.0)) == [])
    }

    @Test func shiftGGoesToBottom() {
        var p = ScrollKeyParser()
        #expect(p.process(down("g", KeyCode.g, [.shift], at: 0)) == [.edge(.down)])
        // g then G: the pending g is dropped, G wins.
        #expect(p.process(down("g", KeyCode.g, at: 1)) == [])
        #expect(p.process(down("g", KeyCode.g, [.shift], at: 1.1)) == [.edge(.down)])
        #expect(p.process(down("g", KeyCode.g, at: 1.2)) == [])
    }

    @Test func areaSwitching() {
        var p = ScrollKeyParser()
        #expect(p.process(special(KeyCode.tab)) == [.nextArea])
        #expect(p.process(special(KeyCode.tab, .down, [.shift])) == [.previousArea])
        #expect(p.process(special(KeyCode.tab, .up)) == [])
        #expect(p.process(down("n", KeyCode.n, [.control])) == [.nextArea])
        #expect(p.process(down("p", KeyCode.p, [.control])) == [.previousArea])
        #expect(p.process(down("n", KeyCode.n)) == [])
        #expect(p.process(down("p", KeyCode.p)) == [])
    }

    @Test func digitsSelectAreas() {
        var p = ScrollKeyParser()
        let codes: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]
        for (i, code) in codes.enumerated() {
            #expect(p.process(down(String(i + 1), code)) == [.selectArea(i)])
        }
        #expect(p.process(down("0", 0x1D)) == [])
    }

    @Test func escapeExits() {
        var p = ScrollKeyParser()
        #expect(p.process(special(KeyCode.escape)) == [.exit])
        #expect(p.process(special(KeyCode.escape, .up)) == [])
    }

    @Test func everythingElseIsIgnored() {
        var p = ScrollKeyParser()
        #expect(p.process(down("x", KeyCode.x)) == [])
        #expect(p.process(down(";", 0x29)) == [])
        #expect(p.process(special(KeyCode.space)) == [])
        #expect(p.process(special(KeyCode.returnKey)) == [])
        #expect(p.process(KeyEvent(keyCode: KeyCode.rightCommand, phase: .down, isModifierKey: true,
                                   modifiers: [.command])) == [])
    }

    @Test func usesCharacterNotKeyCode() {
        // Dvorak-style layout: the physical key at kVK_ANSI_C prints "j".
        var p = ScrollKeyParser()
        #expect(p.process(down("j", KeyCode.c)) == [.start(.down)])
        #expect(p.process(up("j", KeyCode.c)) == [.stop(.down)])
        #expect(p.process(down("q", KeyCode.j)) == [])
    }
}
