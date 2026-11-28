import CoreGraphics
import Foundation

/// What a key does in free mode (`FreeKeys`).
public enum FreeKeyAction: Hashable, Sendable {
    case move(FreeDirection)
    case button(MouseButton)
    case scroll(FreeDirection)
    case fast
    case slow
}

public enum FreeDirection: Hashable, Sendable, CaseIterable {
    case up, down, left, right
}

/// Resolves key events to free-mode actions. Behavior in docs/ARCHITECTURE.md ("Free mode").
///
/// Key names (see `FreeKeys`): a single character, matched against `KeyEvent.character` (the base character in
/// the user's ASCII-capable layout, so a binding means the key that types it), or one of the names in
/// `FreeKeymap.namedKeys`, matched by key code.
///
/// Details of this implementation:
/// - Names are trimmed; letters and key names are case-insensitive ("I" = "i", "ArrowUp" = "arrowup").
///   Empty names (from "i, , k" in the settings field) are skipped silently.
/// - "return" also matches keypad Enter.
/// - When an event has no `character` (synthetic events, tests), the US-ANSI character of its key code is used.
/// - A name bound to several actions keeps the first one in `FreeKeys` order (up, down, left, right, the five
///   buttons, the four scroll directions, fast, slow) and is listed in `problems`. Listing it twice for the
///   same action is fine.
/// - A single character that is whitespace or a control character is not a valid name. Esc is not bindable
///   (it always exits free mode).
/// - A valid character name that no key of the layout types (Cyrillic, a shifted symbol) is not in `problems`,
///   because the keymap does not know the layout; `unreachableNames(_:characterForKeyCode:)` lists those.
public struct FreeKeymap: Sendable {
    /// Named keys and their key codes.
    public static let namedKeys: [String: [UInt16]] = [
        "space": [KeyCode.space],
        "return": [KeyCode.returnKey, KeyCode.keypadEnter],
        "tab": [KeyCode.tab],
        "arrowup": [KeyCode.arrowUp],
        "arrowdown": [KeyCode.arrowDown],
        "arrowleft": [KeyCode.arrowLeft],
        "arrowright": [KeyCode.arrowRight],
    ]

    private enum Key: Hashable {
        case named(String)
        case character(String)
    }

    private var byKeyCode: [UInt16: FreeKeyAction] = [:]
    private var byCharacter: [String: FreeKeyAction] = [:]
    private var foundProblems: [String] = []

    public init(_ keys: FreeKeys) {
        var bound: [Key: FreeKeyAction] = [:]
        var problems: [String] = []
        func report(_ name: String) {
            if !problems.contains(name) { problems.append(name) }
        }
        for (names, action) in FreeKeymap.bindings(of: keys) {
            for raw in names {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                guard let key = FreeKeymap.key(named: name) else {
                    report(name)
                    continue
                }
                if let existing = bound[key] {
                    if existing != action { report(name) }
                    continue
                }
                bound[key] = action
                switch key {
                case let .named(n):
                    for code in FreeKeymap.namedKeys[n] ?? [] { byKeyCode[code] = action }
                case let .character(c):
                    byCharacter[c] = action
                }
            }
        }
        foundProblems = problems
    }

    /// The action of the key in `event` (key down or up; modifiers ignored), nil when unbound.
    public func action(for event: KeyEvent) -> FreeKeyAction? {
        guard !event.isModifierKey else { return nil }
        if FreeKeymap.namedKeyCodes.contains(event.keyCode) { return byKeyCode[event.keyCode] }
        guard let character = event.character?.lowercased() ?? FreeKeymap.ansiCharacter(for: event.keyCode) else {
            return nil
        }
        return byCharacter[character]
    }

    /// Key names bound to more than one action, or not valid key names. Empty when the keymap is fine.
    public var problems: [String] { foundProblems }

    /// Whether `name` is a valid key name (a single printable character or one of `namedKeys`). Valid does not
    /// mean that a key types it: see `unreachableNames(_:characterForKeyCode:)`.
    public static func isValidKeyName(_ name: String) -> Bool {
        key(named: name.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }

    /// Character key names in `keys` that no key of the user's layout types, so the binding can never fire:
    /// `KeyEvent.character` comes from the ASCII-capable layout (`characterForKeyCode` gives what a key code types
    /// unshifted there, e.g. `KeyTranslator.character(for:)`), so "ж" or a shifted symbol like "?" is never seen.
    ///
    /// Details of this implementation:
    /// - It asks about key codes 0…0x7F as `action(for:)` resolves them: the codes of `namedKeys` are skipped
    ///   (those keys only ever match their names), and a code without a character falls back to its US-ANSI
    ///   character, like an event without `character`.
    /// - Named keys and invalid names (those are in `problems`) are not listed. Names are trimmed and compared
    ///   lowercased; the result is in binding order (`FreeKeys` order), each name once, as written.
    public static func unreachableNames(_ keys: FreeKeys, characterForKeyCode: (UInt16) -> String?) -> [String] {
        var reachable = Set<String>()
        for code in UInt16(0) ... 0x7F where !namedKeyCodes.contains(code) {
            guard let text = characterForKeyCode(code)?.lowercased() ?? ansiCharacter(for: code),
                  !text.isEmpty else { continue }
            reachable.insert(text)
        }
        var result: [String] = []
        for (names, _) in bindings(of: keys) {
            for raw in names {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard case .character(let character)? = key(named: name) else { continue }
                if !reachable.contains(character), !result.contains(name) { result.append(name) }
            }
        }
        return result
    }

    // MARK: Helpers

    private static let namedKeyCodes: Set<UInt16> = Set(namedKeys.values.joined())

    private static func key(named name: String) -> Key? {
        let lower = name.lowercased()
        if namedKeys[lower] != nil { return .named(lower) }
        guard name.count == 1, let character = name.first, !character.isWhitespace,
              !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return nil
        }
        return .character(lower)
    }

    /// Unshifted US-ANSI character of a main-block key ("i" for 0x22), nil for other keys.
    static func ansiCharacter(for keyCode: UInt16) -> String? {
        guard keyCode < 0x30, let name = KeyCode.names[keyCode], name.count == 1 else { return nil }
        return name.lowercased()
    }

    /// The bindings of `keys` in precedence order.
    static func bindings(of keys: FreeKeys) -> [(names: [String], action: FreeKeyAction)] {
        [
            (keys.up, .move(.up)), (keys.down, .move(.down)), (keys.left, .move(.left)), (keys.right, .move(.right)),
            (keys.leftButton, .button(.left)), (keys.rightButton, .button(.right)),
            (keys.middleButton, .button(.middle)), (keys.backButton, .button(.back)),
            (keys.forwardButton, .button(.forward)),
            (keys.scrollUp, .scroll(.up)), (keys.scrollDown, .scroll(.down)),
            (keys.scrollLeft, .scroll(.left)), (keys.scrollRight, .scroll(.right)),
            (keys.fast, .fast), (keys.slow, .slow),
        ]
    }
}

/// Cursor velocity integrator for free mode. Pure; the mode calls `step` from its frame timer.
///
/// Model (docs/ARCHITECTURE.md, "Free mode"), per step with `dt` clamped to 0…1/30 s:
/// - u = direction / |direction| (diagonals are not faster), 0 when nothing is held;
/// - `heldTime` grows by dt while a direction is held and is 0 when none is; ramp = slow ? 0 :
///   min(1, heldTime / accelerationTime)²;
/// - speed = (startSpeed + (speed − startSpeed) × ramp) × `multiplier(fastCount:slow:)`, capped at `maxSpeed`;
/// - e = easing while a direction is held, max(easing, 0.5) after release; α = 1 − (1 − e)^(dt × 60);
///   velocity += (u × speed − velocity) × α; with nothing held and |velocity| < 5 pt/s the velocity becomes 0;
/// - displacement = velocity × dt (the new velocity).
///
/// Details of this implementation:
/// - Config values are sanitized on use: negative or non-finite speeds count as 0, a non-positive or non-finite
///   multiplier counts as 1, easing is clamped to 0.01…1 (non-finite → 0.3), accelerationTime ≤ 0 or NaN means no
///   ramp (full speed at once) and +∞ means no acceleration (start speed only). A negative `fastCount` counts as
///   0; non-finite direction components as 0.
public struct FreeMotion: Sendable {
    /// Current velocity, points per second (y grows down).
    public private(set) var velocity: CGVector = .zero
    /// Settings in use; may be replaced while moving (the next step uses them).
    public var config: FreeConfig
    /// Seconds a direction has been held without a break (0 while none is).
    public private(set) var heldTime: TimeInterval = 0

    /// Speed cap, points per second.
    public static let maxSpeed: Double = 6000
    /// Longest step; a longer frame gap (a stall) is integrated as this.
    public static let maxStep: TimeInterval = 1.0 / 30
    /// Below this speed (points per second) with nothing held, the cursor stops.
    public static let stopSpeed: Double = 5

    public init(config: FreeConfig) {
        self.config = config
    }

    /// Advances by `dt` seconds (clamped to 0…1/30) toward the target velocity given by the held direction keys
    /// and multipliers, returning the displacement to apply to the cursor. `direction` components are -1, 0 or 1.
    /// Model in docs/ARCHITECTURE.md ("Free mode").
    public mutating func step(direction: CGVector, fastCount: Int, slow: Bool, dt: TimeInterval) -> CGVector {
        let dt = dt.isFinite ? min(max(dt, 0), Self.maxStep) : 0
        let dx = direction.dx.isFinite ? Double(direction.dx) : 0
        let dy = direction.dy.isFinite ? Double(direction.dy) : 0
        let length = (dx * dx + dy * dy).squareRoot()
        let isHeld = length > 0

        heldTime = isHeld ? heldTime + dt : 0
        var targetX = 0.0, targetY = 0.0
        if isHeld {
            let speed = targetSpeed(fastCount: fastCount, slow: slow)
            targetX = dx / length * speed
            targetY = dy / length * speed
        }

        let e = isHeld ? easing : max(easing, 0.5)
        let alpha = 1 - pow(1 - e, dt * 60)
        var vx = Double(velocity.dx), vy = Double(velocity.dy)
        vx += (targetX - vx) * alpha
        vy += (targetY - vy) * alpha
        if !isHeld, (vx * vx + vy * vy).squareRoot() < Self.stopSpeed {
            vx = 0
            vy = 0
        }
        velocity = CGVector(dx: vx, dy: vy)
        return CGVector(dx: vx * dt, dy: vy * dt)
    }

    /// True while the velocity is not (almost) zero.
    public var isMoving: Bool { abs(velocity.dx) > 0.5 || abs(velocity.dy) > 0.5 }

    /// Stops at once and forgets the held time (exit, lost key ups).
    public mutating func stop() {
        velocity = .zero
        heldTime = 0
    }

    /// Speed factor of the held speed keys: fastMultiplier^fastCount × (slow ? slowMultiplier : 1).
    /// Free mode also applies it to the wheel keys' `scrollSpeed`.
    public func multiplier(fastCount: Int, slow: Bool) -> Double {
        let fast = Self.positive(config.fastMultiplier)
        let slowFactor = slow ? Self.positive(config.slowMultiplier) : 1
        return pow(fast, Double(max(0, fastCount))) * slowFactor
    }

    // MARK: Model parts

    /// Target speed for the current held time, points per second.
    private func targetSpeed(fastCount: Int, slow: Bool) -> Double {
        let start = Self.nonNegative(config.startSpeed)
        let top = Self.nonNegative(config.speed)
        let ramp: Double
        if slow {
            ramp = 0
        } else if config.accelerationTime > 0 {
            let progress = min(1, heldTime / config.accelerationTime)
            ramp = progress * progress
        } else {
            ramp = 1
        }
        let base = start + (top - start) * ramp
        guard base > 0 else { return 0 }
        let speed = base * multiplier(fastCount: fastCount, slow: slow)
        guard speed.isFinite else { return Self.maxSpeed }
        return min(max(speed, 0), Self.maxSpeed)
    }

    private var easing: Double {
        guard config.easing.isFinite else { return 0.3 }
        return min(max(config.easing, 0.01), 1)
    }

    private static func nonNegative(_ value: Double) -> Double { value.isFinite ? max(0, value) : 0 }
    private static func positive(_ value: Double) -> Double { value.isFinite && value > 0 ? value : 1 }
}
