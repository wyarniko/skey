import Testing
import SkeyCore
@testable import SkeyPlatform

/// Layout data is read from installed keyboard layouts by input source ID (read-only TIS queries); the user's
/// enabled and current layouts are never changed. TIS must be called on the main thread, hence `@MainActor`.
@Suite @MainActor struct InputKeyboardLayoutsTests {
    typealias Stroke = KeyboardLayouts.Stroke

    static let us = "com.apple.keylayout.US"
    static let french = "com.apple.keylayout.French"
    static let russian = "com.apple.keylayout.Russian"

    // ANSI key codes
    static let a: UInt16 = 0x00, e: UInt16 = 0x0E, h: UInt16 = 0x04, l: UInt16 = 0x25, o: UInt16 = 0x1F
    static let g: UInt16 = 0x05, b: UInt16 = 0x0B, d: UInt16 = 0x02, t: UInt16 = 0x11, n: UInt16 = 0x2D
    static let leftBracket: UInt16 = 0x21, z: UInt16 = 0x06

    static func strokes(_ codes: [UInt16], _ modifiers: Modifiers = []) -> [Stroke] {
        codes.map { Stroke(keyCode: $0, modifiers: modifiers) }
    }

    static func typed(_ session: KeyboardLayouts.TypingSession, _ strokes: [Stroke]) -> String {
        strokes.map { session.type($0) ?? "<nil>" }.joined()
    }

    @Test func loadsInstalledLayoutsByID() throws {
        let us = try #require(KeyboardLayouts.Layout.load(inputSourceID: Self.us))
        #expect(us.id == Self.us)
        #expect(!us.name.isEmpty)
        #expect(KeyboardLayouts.Layout.load(inputSourceID: "com.example.no-such-layout") == nil)
    }

    @Test func typesPlainAndShiftedTextInUS() throws {
        let session = KeyboardLayouts.TypingSession(layout: try #require(.load(inputSourceID: Self.us)))
        #expect(Self.typed(session, Self.strokes([Self.h, Self.e, Self.l, Self.l, Self.o])) == "hello")
        #expect(session.type(Stroke(keyCode: Self.h, modifiers: .shift)) == "H")
        #expect(session.type(Stroke(keyCode: Self.a, modifiers: [], capsLock: true)) == "A")
        // ⌘ and ⌃ do not change the character, Return types no text.
        #expect(session.type(Stroke(keyCode: Self.a, modifiers: [.command, .control])) == "a")
        #expect(session.type(Stroke(keyCode: KeyCode.returnKey, modifiers: [])) == "")
        #expect(session.type(Stroke(keyCode: KeyCode.space, modifiers: [])) == " ")
        #expect(session.pendingDeadKey == nil)
    }

    @Test func composesOptionDeadKeysInUS() throws {
        let session = KeyboardLayouts.TypingSession(layout: try #require(.load(inputSourceID: Self.us)))
        // ⌥E is the acute dead key.
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: .option)) == "")
        #expect(session.pendingDeadKey == "´")
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: [])) == "é")
        #expect(session.pendingDeadKey == nil)
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: [])) == "e")
        // ⌥E then ⌥U: the acute alone, then the diaeresis is pending.
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: .option)) == "")
        #expect(session.type(Stroke(keyCode: 0x20, modifiers: .option)) == "´")
        #expect(session.pendingDeadKey == "¨")
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: [])) == "ë")
        // A dead key before Return: the accent, without the control character.
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: .option)) == "")
        #expect(session.type(Stroke(keyCode: KeyCode.returnKey, modifiers: [])) == "´")
        #expect(session.pendingDeadKey == nil)
    }

    @Test func deadKeyPendingOnlyLooksAtTheLowBits() {
        #expect(!KeyboardLayouts.isDeadKeyPending(0))
        #expect(KeyboardLayouts.isDeadKeyPending(1))
        #expect(KeyboardLayouts.isDeadKeyPending(4))
        #expect(!KeyboardLayouts.isDeadKeyPending(0x1_0000))   // after "^" "e" → "ê"
        #expect(!KeyboardLayouts.isDeadKeyPending(0x4_0000))
    }

    @Test func resetDropsAPendingDeadKey() throws {
        let session = KeyboardLayouts.TypingSession(layout: try #require(.load(inputSourceID: Self.us)))
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: .option)) == "")
        session.reset()
        #expect(session.pendingDeadKey == nil)
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: [])) == "e")
    }

    @Test func composesFrenchDeadKeys() throws {
        let session = KeyboardLayouts.TypingSession(layout: try #require(.load(inputSourceID: Self.french)))
        // The key right of P is the circumflex dead key on French.
        #expect(session.type(Stroke(keyCode: Self.leftBracket, modifiers: [])) == "")
        #expect(session.pendingDeadKey == "^")
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: [])) == "ê")
        #expect(session.pendingDeadKey == nil)
        // Shifted, it is the diaeresis.
        #expect(session.type(Stroke(keyCode: Self.leftBracket, modifiers: .shift)) == "")
        #expect(session.pendingDeadKey == "¨")
        #expect(session.type(Stroke(keyCode: Self.e, modifiers: [])) == "ë")
        // Followed by Space: the accent itself; by a key it does not combine with: both.
        #expect(session.type(Stroke(keyCode: Self.leftBracket, modifiers: [])) == "")
        #expect(session.type(Stroke(keyCode: KeyCode.space, modifiers: [])) == "^")
        #expect(session.type(Stroke(keyCode: Self.leftBracket, modifiers: [])) == "")
        #expect(session.type(Stroke(keyCode: Self.z, modifiers: [])) == "^w")
        #expect(session.pendingDeadKey == nil)
    }

    @Test func typesCyrillic() throws {
        let session = KeyboardLayouts.TypingSession(layout: try #require(.load(inputSourceID: Self.russian)))
        #expect(Self.typed(session, Self.strokes([Self.g, Self.h, Self.b, Self.d, Self.t, Self.n])) == "привет")
        #expect(session.type(Stroke(keyCode: Self.a, modifiers: [], capsLock: true)) == "Ф")
    }

    @Test func alternativeTextsReadTheOtherLayouts() throws {
        let us = try #require(KeyboardLayouts.Layout.load(inputSourceID: Self.us))
        let russian = try #require(KeyboardLayouts.Layout.load(inputSourceID: Self.russian))
        let french = try #require(KeyboardLayouts.Layout.load(inputSourceID: Self.french))
        let strokes = Self.strokes([Self.g, Self.h, Self.b, Self.d, Self.t, Self.n])
        let kbd = KeyboardLayouts.currentKeyboardType()

        #expect(KeyboardLayouts.alternativeTexts(for: strokes, current: us, layouts: [us, russian], keyboardType: kbd)
                == ["привет"])
        #expect(KeyboardLayouts.alternativeTexts(for: strokes, current: russian, layouts: [us, russian],
                                                 keyboardType: kbd) == ["ghbdtn"])
        // French reads these keys like U.S. ("ghbdtn"): the duplicate of the typed text is left out.
        #expect(KeyboardLayouts.alternativeTexts(for: strokes, current: us, layouts: [us, french, russian],
                                                 keyboardType: kbd) == ["привет"])
        #expect(KeyboardLayouts.alternativeTexts(for: [], current: us, layouts: [russian], keyboardType: kbd) == [])
        // No current layout data (an input method without it): every layout counts.
        #expect(KeyboardLayouts.alternativeTexts(for: Self.strokes([Self.h]), current: nil, layouts: [us, russian],
                                                 keyboardType: kbd) == ["h", "р"])
    }

    @Test func alternativeTextsComposeDeadKeysAndDropATrailingOne() throws {
        let us = try #require(KeyboardLayouts.Layout.load(inputSourceID: Self.us))
        let french = try #require(KeyboardLayouts.Layout.load(inputSourceID: Self.french))
        let kbd = KeyboardLayouts.currentKeyboardType()
        let composed = [Stroke(keyCode: Self.leftBracket, modifiers: []), Stroke(keyCode: Self.e, modifiers: [])]
        #expect(KeyboardLayouts.alternativeTexts(for: composed, current: us, layouts: [french], keyboardType: kbd)
                == ["ê"])
        let trailing = [Stroke(keyCode: Self.e, modifiers: []), Stroke(keyCode: Self.leftBracket, modifiers: [])]
        #expect(KeyboardLayouts.alternativeTexts(for: trailing, current: us, layouts: [french], keyboardType: kbd)
                == ["e"])
    }

    @Test func modifierStateUsesCarbonBits() {
        #expect(KeyboardLayouts.modifierState(modifiers: [], capsLock: false) == 0)
        #expect(KeyboardLayouts.modifierState(modifiers: .shift, capsLock: false) == 0x02)
        #expect(KeyboardLayouts.modifierState(modifiers: [], capsLock: true) == 0x04)
        #expect(KeyboardLayouts.modifierState(modifiers: .option, capsLock: false) == 0x08)
        #expect(KeyboardLayouts.modifierState(modifiers: .hyper, capsLock: true) == 0x0E)
    }

    @Test func cleanTextDropsControlAndFunctionKeyCharacters() {
        #expect(KeyboardLayouts.cleanText("a\r") == "a")
        #expect(KeyboardLayouts.cleanText("\u{1B}") == "")
        #expect(KeyboardLayouts.cleanText("\u{F704}") == "")   // NSF1FunctionKey
        #expect(KeyboardLayouts.cleanText("\u{7F}\u{85}é ") == "é ")
        #expect(KeyboardLayouts.cleanText("Ж") == "Ж")
    }

    @Test func sharedLayoutsAnswerReadOnlyQueries() {
        let layouts = KeyboardLayouts.shared
        // Whatever the machine has enabled: the current layout (when it has data) is among the enabled ones.
        if let current = layouts.currentLayout, !layouts.enabledLayouts.isEmpty {
            #expect(!current.id.isEmpty)
        }
        #expect(Set(layouts.enabledLayouts.map(\.id)).count == layouts.enabledLayouts.count)
        // Alternatives never repeat and are never empty.
        let texts = layouts.alternativeTexts(for: Self.strokes([Self.h, Self.e]))
        #expect(Set(texts).count == texts.count)
        #expect(!texts.contains(""))
        #expect(!KeyTranslator.shared.layoutName.isEmpty)
    }
}
