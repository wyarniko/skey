import Foundation

/// Names of the side-specific modifier keys in config files ("leftCommand", "rightOption", ...).
/// Matching is case-insensitive.
public enum ModifierKeyName {
    public static let all: [(name: String, keyCode: UInt16)] = [
        ("leftCommand", KeyCode.leftCommand), ("rightCommand", KeyCode.rightCommand),
        ("leftOption", KeyCode.leftOption), ("rightOption", KeyCode.rightOption),
        ("leftShift", KeyCode.leftShift), ("rightShift", KeyCode.rightShift),
        ("leftControl", KeyCode.leftControl), ("rightControl", KeyCode.rightControl),
        ("fn", KeyCode.function),
    ]

    /// Key code of a modifier key name, nil for an unknown name.
    public static func keyCode(_ name: String) -> UInt16? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        return all.first { $0.name.lowercased() == key }?.keyCode
    }

    /// Config name of a side-specific modifier key code, nil for other codes.
    public static func name(_ keyCode: UInt16) -> String? {
        all.first { $0.keyCode == keyCode }?.name
    }
}

/// "Hold for" keys: a side-specific modifier key held while the key that performs the action goes
/// down changes the action of grid and hint mode. Each list holds modifier key names (`ModifierKeyName`); unknown
/// names are ignored. All lists are empty by default (a held modifier is then passed to the click, ⇧-click etc.).
///
/// A hold key in use is not passed to the click as a modifier (holding left ⌥ for "move" does not ⌥-click).
public struct HoldKeys: Codable, Equatable, Sendable {
    /// Move the cursor there without clicking.
    public var move: [String] = []
    /// Grid mode: press the button there; the next point chosen is the drop point.
    public var drag: [String] = []
    public var rightButton: [String] = []
    public var middleButton: [String] = []
    public var backButton: [String] = []
    public var forwardButton: [String] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HoldKeys()
        move = c.value(.move, d.move)
        drag = c.value(.drag, d.drag)
        rightButton = c.value(.rightButton, d.rightButton)
        middleButton = c.value(.middleButton, d.middleButton)
        backButton = c.value(.backButton, d.backButton)
        forwardButton = c.value(.forwardButton, d.forwardButton)
    }

    public var isEmpty: Bool {
        move.isEmpty && drag.isEmpty && rightButton.isEmpty && middleButton.isEmpty && backButton.isEmpty
            && forwardButton.isEmpty
    }

    /// Every key code named in any list (to tell whether a modifier key is a hold key).
    public var keyCodes: Set<UInt16> {
        Set([move, drag, rightButton, middleButton, backButton, forwardButton].flatMap { $0 }
            .compactMap(ModifierKeyName.keyCode))
    }

    /// What the hold keys make of `action` while the side-specific modifier keys `held` are down.
    ///
    /// - Button: the first list with a held key among right, middle, back, forward replaces the button.
    /// - Kind: drag (when `allowDrag`) wins over move; otherwise the kind of `action` stays. A drag that is not
    ///   allowed (hint mode) is ignored.
    /// - `consumed`: the generic modifiers of the held hold keys, to remove from the click modifiers.
    public func resolve(_ action: PointerAction, held: Set<UInt16>, allowDrag: Bool)
        -> (action: PointerAction, consumed: Modifiers) {
        var consumed: Modifiers = []
        func isHeld(_ names: [String]) -> Bool {
            var any = false
            for code in names.compactMap(ModifierKeyName.keyCode) where held.contains(code) {
                any = true
                if let m = KeyCode.modifierKeys[code] { consumed.insert(m) }
            }
            return any
        }
        let moveHeld = isHeld(move)
        let dragHeld = allowDrag && isHeld(drag)
        var button = action.button
        let buttons: [([String], MouseButton)] = [
            (rightButton, .right), (middleButton, .middle), (backButton, .back), (forwardButton, .forward),
        ]
        var buttonSet = false
        for (names, b) in buttons where isHeld(names) && !buttonSet {
            button = b
            buttonSet = true
        }

        let result: PointerAction
        if dragHeld {
            result = PointerAction(kind: .drag, button: button)
        } else if moveHeld {
            result = .move
        } else if action.kind == .click {
            result = PointerAction(kind: .click, button: button, clickCount: action.clickCount)
        } else if action.kind == .drag {
            result = PointerAction(kind: .drag, button: button)
        } else {
            result = action
        }
        return (result, consumed)
    }
}
