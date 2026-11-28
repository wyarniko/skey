import Foundation

public enum MouseButton: String, Codable, CaseIterable, Sendable {
    case left, right, middle, back, forward
}

public enum PointerActionKind: String, Codable, Sendable {
    /// Press and release `button` `clickCount` times.
    case click
    /// Move the cursor without clicking (hover).
    case move
    /// Grid mode only: first execution presses the button down at point A, the next one drags to point B and releases.
    case drag
}

/// What a mode does at the chosen point.
public struct PointerAction: Codable, Equatable, Hashable, Sendable {
    public var kind: PointerActionKind
    public var button: MouseButton
    /// 1...3
    public var clickCount: Int

    public init(kind: PointerActionKind, button: MouseButton = .left, clickCount: Int = 1) {
        self.kind = kind
        self.button = button
        self.clickCount = max(1, min(3, clickCount))
    }

    public static let leftClick = PointerAction(kind: .click)
    public static let rightClick = PointerAction(kind: .click, button: .right)
    public static let middleClick = PointerAction(kind: .click, button: .middle)
    public static let doubleClick = PointerAction(kind: .click, clickCount: 2)
    public static let tripleClick = PointerAction(kind: .click, clickCount: 3)
    public static let move = PointerAction(kind: .move)
    public static let drag = PointerAction(kind: .drag)

    /// Short name for the HUD: "Left click", "Right click", "Double click", "Move", "Drag".
    public var displayName: String {
        switch kind {
        case .move: return "Move"
        case .drag: return "Drag"
        case .click:
            switch (button, clickCount) {
            case (.left, 1): return "Left click"
            case (.left, 2): return "Double click"
            case (.left, 3): return "Triple click"
            case (.right, _): return "Right click"
            case (.middle, _): return "Middle click"
            case (.back, _): return "Back click"
            case (.forward, _): return "Forward click"
            default: return "\(button.rawValue.capitalized) ×\(clickCount)"
            }
        }
    }
}

/// Cycles through a fixed list of actions (bound to Tab inside modes). Starts at the first one.
public struct ActionCycle: Sendable, Equatable {
    public let actions: [PointerAction]
    public private(set) var index: Int = 0

    public init(_ actions: [PointerAction]) {
        precondition(!actions.isEmpty, "ActionCycle needs at least one action")
        self.actions = actions
    }

    public var current: PointerAction { actions[index] }
    public mutating func next() { index = (index + 1) % actions.count }
    public mutating func previous() { index = (index - 1 + actions.count) % actions.count }
    public mutating func reset() { index = 0 }
    /// Makes `action` current when it is in the list; returns false (and changes nothing) otherwise.
    @discardableResult
    public mutating func select(_ action: PointerAction) -> Bool {
        guard let i = actions.firstIndex(of: action) else { return false }
        index = i
        return true
    }

    /// Hint mode: no drag (labels point at elements, not free coordinates).
    public static let hints = ActionCycle([.leftClick, .rightClick, .doubleClick, .middleClick, .move])
    /// Grid mode.
    public static let grid = ActionCycle([.leftClick, .rightClick, .doubleClick, .middleClick, .move, .drag])
}
