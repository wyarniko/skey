import Foundation

public enum ScrollDirection: Sendable, Equatable, CaseIterable {
    case up, down, left, right
}

public enum ScrollIntent: Sendable, Equatable {
    /// Key went down: start continuous scrolling in this direction (until `.stop` for it).
    case start(ScrollDirection)
    /// Key went up.
    case stop(ScrollDirection)
    /// d / u: scroll by half a page.
    case halfPage(ScrollDirection)
    /// gg → `.up` (top), G → `.down` (bottom).
    case edge(ScrollDirection)
    /// Tab / Ctrl+n … next area; Shift-Tab / Ctrl+p … previous area.
    /// (Arrow keys scroll like hjkl, they do not switch areas.)
    case nextArea
    case previousArea
    /// Digit 1-9 → index 0-8.
    case selectArea(Int)
    case exit
}

/// Maps key events to scroll intents with vim keys.
///
/// - j / k / h / l: key down (non-repeat) → `.start(.down/.up/.left/.right)`, key up → `.stop(...)`.
///   Repeats produce nothing. Shift does not change the direction (it is read live by the mode for dash).
/// - d → `.halfPage(.down)`, u → `.halfPage(.up)` on key down (repeats allowed).
/// - g then g within 0.5 s → `.edge(.up)`; Shift+g (G) → `.edge(.down)`. A lone g followed by another
///   key is forgotten.
/// - Tab → `.nextArea`, Shift+Tab → `.previousArea`; Ctrl+n / Ctrl+p also next/previous.
/// - 1…9 → `.selectArea(0…8)`.
/// - Esc → `.exit`.
/// - Everything else → [].
/// Uses `KeyEvent.character` (layout-independent base character) for letters and digits.
///
/// Details of this implementation:
/// - Arrow keys behave exactly like hjkl (↑ up, ↓ down, ← left, → right), as in ARCHITECTURE.md.
/// - Direction keys ignore held modifiers; their key up always yields `.stop` (even if modifiers changed).
/// - Modifier (flagsChanged) events produce nothing and do not reset a pending g. Key ups of other keys do
///   not reset it either; any other key down does. Auto-repeats of g / G produce nothing.
/// - The gg window is measured between the two key downs with `KeyEvent.timestamp`, inclusive.
public struct ScrollKeyParser: Sendable {
    /// Maximum time between the two g key downs of "gg", seconds.
    public static let doubleGInterval: TimeInterval = 0.5

    /// Timestamp of a lone g waiting for its second g.
    private var pendingG: TimeInterval?

    public init() {}

    public mutating func process(_ event: KeyEvent) -> [ScrollIntent] {
        if event.isModifierKey { return [] }

        let character = event.character?.lowercased()
        let direction = Self.direction(character: character, special: event.special)

        guard event.phase == .down else {
            if let direction { return [.stop(direction)] }
            return []
        }

        // g / G
        if character == "g" {
            guard !event.isRepeat else { return [] }
            if event.modifiers.contains(.shift) {
                pendingG = nil
                return [.edge(.down)]
            }
            if let first = pendingG, event.timestamp - first >= 0, event.timestamp - first <= Self.doubleGInterval {
                pendingG = nil
                return [.edge(.up)]
            }
            pendingG = event.timestamp
            return []
        }
        // Any other key down forgets a lone g.
        pendingG = nil

        if event.special == .escape { return [.exit] }

        if let direction {
            return event.isRepeat ? [] : [.start(direction)]
        }

        if event.special == .tab {
            return [event.modifiers.contains(.shift) ? .previousArea : .nextArea]
        }

        guard let character else { return [] }

        if event.modifiers.contains(.control) {
            if character == "n" { return [.nextArea] }
            if character == "p" { return [.previousArea] }
        }

        switch character {
        case "d": return [.halfPage(.down)]
        case "u": return [.halfPage(.up)]
        default: break
        }

        if character.count == 1, let digit = Int(character), (1 ... 9).contains(digit) {
            return [.selectArea(digit - 1)]
        }
        return []
    }

    private static func direction(character: String?, special: SpecialKey?) -> ScrollDirection? {
        switch special {
        case .arrowUp: return .up
        case .arrowDown: return .down
        case .arrowLeft: return .left
        case .arrowRight: return .right
        default: break
        }
        switch character {
        case "j": return .down
        case "k": return .up
        case "h": return .left
        case "l": return .right
        default: return nil
        }
    }
}
