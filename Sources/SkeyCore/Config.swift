import Foundation

// All config structs decode tolerantly: a missing or invalid field falls back to its default,
// so old config files keep working when new settings are added.

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

// MARK: - Root

public struct SkeyConfig: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var general = GeneralConfig()
    public var hotkeys = HotkeysConfig()
    public var hints = HintsConfig()
    public var scroll = ScrollConfig()
    public var grid = GridConfig()
    public var free = FreeConfig()
    public var search = SearchConfig()
    public var windows = WindowsConfig()
    public var hyperkey = HyperkeyConfig()
    /// Colors, fonts and sizes of the grid, hint labels and free mode's indicator.
    public var appearance = AppearanceConfig()

    public init() {}
    public static let `default` = SkeyConfig()

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.value(.version, 1)
        general = c.value(.general, GeneralConfig())
        hotkeys = c.value(.hotkeys, HotkeysConfig())
        hints = c.value(.hints, HintsConfig())
        scroll = c.value(.scroll, ScrollConfig())
        grid = c.value(.grid, GridConfig())
        free = c.value(.free, FreeConfig())
        search = c.value(.search, SearchConfig())
        windows = c.value(.windows, WindowsConfig())
        hyperkey = c.value(.hyperkey, HyperkeyConfig())
        // Before Appearance only the hint labels had a choice of look (`hints.theme`): a file without an
        // `appearance` key keeps it. `hints.theme` stays in the file for older builds.
        appearance = c.value(.appearance, AppearanceConfig.legacy(hintTheme: hints.theme))

        // v0.1 → v0.2: `hints.restoreCursor: true` became `general.afterClick: "restore"`. Only a file without an
        // `afterClick` key migrates (one with an invalid value keeps the default, like any invalid field).
        let generalProbe = (try? c.decodeIfPresent(LegacyGeneralProbe.self, forKey: .general)) ?? nil
        let hintsProbe = (try? c.decodeIfPresent(LegacyHintsProbe.self, forKey: .hints)) ?? nil
        if generalProbe?.hasAfterClick != true, hintsProbe?.restoreCursor == true {
            general.afterClick = .restore
        }
    }

    /// Whether `general` has an `afterClick` key at all (whatever its value).
    private struct LegacyGeneralProbe: Decodable {
        var hasAfterClick: Bool

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            hasAfterClick = c.contains(.afterClick)
        }

        enum CodingKeys: String, CodingKey { case afterClick }
    }

    private struct LegacyHintsProbe: Decodable {
        var restoreCursor: Bool?
    }
}

// MARK: - General

public struct GeneralConfig: Codable, Equatable, Sendable {
    /// Master switch. When false no hotkey activates any mode.
    public var enabled = true
    public var launchAtLogin = false
    /// Bundle identifiers of apps where hotkeys are ignored (key passes through to the app).
    public var ignoredApps: [String] = []
    /// Play a short system sound on click / on "no match".
    public var playSounds = false
    /// Max time between press and release for a modifier tap, seconds.
    public var tapThreshold: Double = 0.25
    /// Max time between two taps for a double tap, seconds.
    public var doubleTapInterval: Double = 0.30
    /// What happens to the cursor after a click in hint, search and grid mode.
    public var afterClick: CursorAfterClick = .stay
    /// "Hold for" modifier keys of grid and hint mode: e.g. right ⌘ held on the last key right-clicks.
    public var holdKeys = HoldKeys()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneralConfig()
        enabled = c.value(.enabled, d.enabled)
        launchAtLogin = c.value(.launchAtLogin, d.launchAtLogin)
        ignoredApps = c.value(.ignoredApps, d.ignoredApps)
        playSounds = c.value(.playSounds, d.playSounds)
        tapThreshold = c.value(.tapThreshold, d.tapThreshold)
        doubleTapInterval = c.value(.doubleTapInterval, d.doubleTapInterval)
        afterClick = c.value(.afterClick, d.afterClick)
        holdKeys = c.value(.holdKeys, d.holdKeys)
    }
}

public enum CursorAfterClick: String, Codable, CaseIterable, Sendable {
    /// Leave the cursor where it clicked.
    case stay
    /// Move the cursor back to where it was before the mode moved it.
    case restore
    /// Move the cursor out of the way (see `MouseController.parkCursor`).
    case hide
}

// MARK: - Hotkeys

/// Global actions that can be bound to a hotkey.
public enum HotkeyAction: String, Codable, CaseIterable, Sendable {
    case hints, scroll, grid, free, search, windows
}

/// Defaults avoid the defaults of Homerow (⇧⌘Space, ⇧⌘J) and other keyboard-mouse apps (left ⌘ tap, left ⌥ tap)
/// so skey can run next to them.
public struct HotkeysConfig: Codable, Equatable, Sendable {
    /// nil = unbound. Encoded as JSON null so that "unbound" survives a save/load round trip.
    public var hints: KeyCombo? = KeyCombo(keyCode: KeyCode.rightCommand, trigger: .tap)
    public var scroll: KeyCombo? = KeyCombo(keyCode: KeyCode.j, modifiers: [.option, .shift])
    public var grid: KeyCombo? = KeyCombo(keyCode: KeyCode.rightOption, trigger: .tap)
    public var free: KeyCombo? = KeyCombo(keyCode: KeyCode.m, modifiers: [.option, .shift])
    public var search: KeyCombo? = KeyCombo(keyCode: KeyCode.slash, modifiers: [.option, .shift])
    public var windows: KeyCombo? = KeyCombo(keyCode: KeyCode.w, modifiers: [.option, .shift])

    public init() {}

    public subscript(action: HotkeyAction) -> KeyCombo? {
        get {
            switch action {
            case .hints: return hints
            case .scroll: return scroll
            case .grid: return grid
            case .free: return free
            case .search: return search
            case .windows: return windows
            }
        }
        set {
            switch action {
            case .hints: hints = newValue
            case .scroll: scroll = newValue
            case .grid: grid = newValue
            case .free: free = newValue
            case .search: search = newValue
            case .windows: windows = newValue
            }
        }
    }

    public var bindings: [(action: HotkeyAction, combo: KeyCombo)] {
        HotkeyAction.allCases.compactMap { a in self[a].map { (a, $0) } }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HotkeysConfig()
        // Key present with null → unbound; key absent → default.
        func combo(_ k: CodingKeys, _ fallback: KeyCombo?) -> KeyCombo? {
            guard c.contains(k) else { return fallback }
            if (try? c.decodeNil(forKey: k)) == true { return nil }
            return (try? c.decode(KeyCombo.self, forKey: k)) ?? fallback
        }
        hints = combo(.hints, d.hints)
        scroll = combo(.scroll, d.scroll)
        grid = combo(.grid, d.grid)
        free = combo(.free, d.free)
        search = combo(.search, d.search)
        windows = combo(.windows, d.windows)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hints, forKey: .hints)
        try c.encode(scroll, forKey: .scroll)
        try c.encode(grid, forKey: .grid)
        try c.encode(free, forKey: .free)
        try c.encode(search, forKey: .search)
        try c.encode(windows, forKey: .windows)
    }

    enum CodingKeys: String, CodingKey { case hints, scroll, grid, free, search, windows }
}

// MARK: - Hints

public enum HintTheme: String, Codable, CaseIterable, Sendable {
    /// Dark pill, white text.
    case dark
    /// Light pill, dark text.
    case light
    /// Vimium-style yellow label.
    case classic
}

public enum LabelPosition: String, Codable, CaseIterable, Sendable {
    /// Top-left corner of the element's visible frame.
    case topLeft
    /// Vertically centered on the element's left edge.
    case leftCenter
    /// Centered on the element.
    case center
}

public enum HintDisplays: String, Codable, CaseIterable, Sendable {
    /// The frontmost app's windows on every display (v0.1 behavior).
    case all
    /// Only the display with the mouse cursor. When the frontmost app has no window there, the app that owns
    /// the topmost window on that display is labeled instead.
    case withCursor
    /// Only the display of the frontmost app's focused window.
    case withFocusedWindow
}

public struct HintsConfig: Codable, Equatable, Sendable {
    /// Characters used to build labels. Lowercase, unique. Home-row keys first.
    public var alphabet = "sadfjklewcmpgh"
    public var theme: HintTheme = .dark
    public var fontSize: Double = 12
    public var position: LabelPosition = .leftCenter
    /// Label the frontmost app's menu bar items.
    public var includeMenuBar = true
    /// Start hint mode with chain clicks on: the mode stays open after a click and relabels.
    public var chainByDefault = false
    /// Delay before relabeling after a click in chain mode, seconds.
    public var chainDelay: Double = 0.35
    /// Hard cap on labeled elements per scan.
    public var maxElements = 1500
    /// Scan time budget, seconds.
    public var scanTimeout: Double = 1.0
    /// Set AXManualAccessibility on Chromium/Electron apps so web content exposes its elements (when the app
    /// becomes frontmost and at a scan).
    public var enableChromiumAccessibility = true
    /// Firefox / Zen (Gecko) only expose web content after AXEnhancedUserInterface is set. On by default
    /// (without it hints see only the browser's menu bar); it can disturb window animations and window
    /// managers, so it can be turned off.
    public var enableGeckoAccessibility = true
    /// Which displays get labels (hint and search mode).
    public var displays: HintDisplays = .all

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HintsConfig()
        alphabet = c.value(.alphabet, d.alphabet)
        theme = c.value(.theme, d.theme)
        fontSize = c.value(.fontSize, d.fontSize)
        position = c.value(.position, d.position)
        includeMenuBar = c.value(.includeMenuBar, d.includeMenuBar)
        chainByDefault = c.value(.chainByDefault, d.chainByDefault)
        chainDelay = c.value(.chainDelay, d.chainDelay)
        maxElements = c.value(.maxElements, d.maxElements)
        scanTimeout = c.value(.scanTimeout, d.scanTimeout)
        enableChromiumAccessibility = c.value(.enableChromiumAccessibility, d.enableChromiumAccessibility)
        enableGeckoAccessibility = c.value(.enableGeckoAccessibility, d.enableGeckoAccessibility)
        displays = c.value(.displays, d.displays)
    }

    /// `alphabet` normalized: lowercased, duplicates and whitespace removed. Falls back to the default
    /// when fewer than 2 usable characters remain.
    public var normalizedAlphabet: String {
        var seen = Set<Character>()
        let chars = alphabet.lowercased().filter { !$0.isWhitespace && seen.insert($0).inserted }
        return chars.count >= 2 ? String(chars) : HintsConfig().alphabet
    }
}

// MARK: - Scroll

public struct ScrollConfig: Codable, Equatable, Sendable {
    /// Continuous scroll speed while j/k/h/l is held, points per second.
    public var speed: Double = 1200
    /// Speed multiplier while Shift is held.
    public var dashMultiplier: Double = 3
    /// Fraction of the scroll area's height scrolled by d/u.
    public var halfPageFraction: Double = 0.5
    /// Invert all directions (for users whose synthetic scroll is reversed by a third-party tool).
    public var invert = false
    /// Put the cursor over the active area (scroll events go to the view under the cursor).
    public var moveCursorToArea = true
    /// Put the cursor back where it was when scroll mode exits.
    public var restoreCursorOnExit = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScrollConfig()
        speed = c.value(.speed, d.speed)
        dashMultiplier = c.value(.dashMultiplier, d.dashMultiplier)
        halfPageFraction = c.value(.halfPageFraction, d.halfPageFraction)
        invert = c.value(.invert, d.invert)
        moveCursorToArea = c.value(.moveCursorToArea, d.moveCursorToArea)
        restoreCursorOnExit = c.value(.restoreCursorOnExit, d.restoreCursorOnExit)
    }
}

// MARK: - Grid

/// One level of the grid. `keys` are laid out row-major over `columns × rows` cells
/// (key i → row i / columns, column i % columns). Keys must be unique within a level.
public struct GridLevelSpec: Codable, Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var keys: String

    public init(columns: Int, rows: Int, keys: String) {
        self.columns = columns
        self.rows = rows
        self.keys = keys
    }

    /// `columns × rows`; 0 when either is < 1, `Int.max` on overflow (both make the level invalid).
    public var cellCount: Int {
        guard columns >= 1, rows >= 1 else { return 0 }
        let (count, overflow) = columns.multipliedReportingOverflow(by: rows)
        return overflow ? Int.max : count
    }
    /// Lowercased keys as single-character strings, truncated to `cellCount`.
    public var keyList: [String] { Array(keys.lowercased().map(String.init).prefix(cellCount)) }
    /// columns, rows ≥ 1 and at least `cellCount` unique keys.
    public var isValid: Bool {
        guard columns >= 1, rows >= 1 else { return false }
        let list = keys.lowercased().map(String.init)
        return list.count >= cellCount && Set(list.prefix(cellCount)).count == cellCount
    }
}

/// Default layout mirrors the keyboard: each level's keys form a block whose physical position
/// matches the screen region (q is top-left, b is bottom-right of level 1).
public struct GridSpec: Codable, Equatable, Sendable {
    public var level1 = GridLevelSpec(columns: 5, rows: 3, keys: "qwertasdfgzxcvb")
    public var level2 = GridLevelSpec(columns: 5, rows: 3, keys: "yuiophjkl;nm,./")
    public var subgrid = GridLevelSpec(columns: 3, rows: 3, keys: "wersdfxcv")

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GridSpec()
        level1 = c.value(.level1, d.level1)
        level2 = c.value(.level2, d.level2)
        subgrid = c.value(.subgrid, d.subgrid)
    }

    public var isValid: Bool { level1.isValid && level2.isValid && subgrid.isValid }
}

public enum GridMonitor: String, Codable, CaseIterable, Sendable {
    /// The display under the mouse cursor.
    case withCursor
    /// The primary display (menu bar).
    case main
    /// The display the grid was last shown on (moved there with the screen keys too); the display with the cursor
    /// the first time and when that display is gone.
    case lastUsed
}

/// At which stage a grid key performs the action.
public enum GridActionLevel: String, Codable, CaseIterable, Sendable {
    /// The level-1 key acts at the level-1 cell's center (one key).
    case level1
    /// The level-2 key acts at the leaf's center (two keys, no subgrid).
    case level2
    /// The subgrid key acts at the subcell's center (three keys, v0.1 behavior).
    case subgrid
}

/// The action grid mode starts with (Tab still cycles from there).
public enum GridStartAction: String, Codable, CaseIterable, Sendable {
    case leftClick, rightClick, doubleClick, middleClick, move, drag

    public var pointerAction: PointerAction {
        switch self {
        case .leftClick: return .leftClick
        case .rightClick: return .rightClick
        case .doubleClick: return .doubleClick
        case .middleClick: return .middleClick
        case .move: return .move
        case .drag: return .drag
        }
    }
}

/// A grid layout used on one display, matched by `NSScreen.localizedName`.
public struct GridDisplaySpec: Codable, Equatable, Sendable {
    public var displayName: String
    public var spec: GridSpec

    public init(displayName: String, spec: GridSpec) {
        self.displayName = displayName
        self.spec = spec
    }

    /// `displayName` is required; a missing or invalid `spec` is the default layout.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displayName = try c.decode(String.self, forKey: .displayName)
        spec = c.value(.spec, GridSpec())
    }
}

/// Decodes one element of an array without failing the whole array (invalid elements become nil).
struct Lossy<T: Decodable>: Decodable {
    var value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

/// Extra grid commands.
public enum GridCommand: String, CaseIterable, Sendable {
    /// Move the cursor to the selected point (the virtual cursor) without clicking, whatever the action.
    case executeMove
    /// Same as Return: continuous mode on/off until the grid closes.
    case toggleContinuous
    /// Action level subgrid → level2 → level1 → subgrid, for this activation; the selection starts over.
    case cycleActionLevel
    /// Same as [ and ]: the grid moves to the previous / next display.
    case previousScreen, nextScreen
    /// `GridConfig.opacity` ± 0.1 (0.1...1), saved to the config file.
    case increaseOpacity, decreaseOpacity
}

/// Key combos of the extra grid commands (all empty by default). Space, Backspace, Esc, Tab, Return, the arrows and
/// [ ] keep their built-in meaning unless a combo here uses the same key: a combo here wins. A `.tap` combo of a
/// modifier key also works when it is a global hotkey: while the grid is open the tap runs the grid command (e.g.
/// left ⌥ tap moves the cursor in the grid and toggles free mode elsewhere).
public struct GridKeys: Codable, Equatable, Sendable {
    public var executeMove: [KeyCombo] = []
    public var toggleContinuous: [KeyCombo] = []
    public var cycleActionLevel: [KeyCombo] = []
    public var previousScreen: [KeyCombo] = []
    public var nextScreen: [KeyCombo] = []
    public var increaseOpacity: [KeyCombo] = []
    public var decreaseOpacity: [KeyCombo] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Combo by combo, so one broken combo does not drop the others.
        func combos(_ k: CodingKeys) -> [KeyCombo] { c.value(k, [Lossy<KeyCombo>]()).compactMap(\.value) }
        executeMove = combos(.executeMove)
        toggleContinuous = combos(.toggleContinuous)
        cycleActionLevel = combos(.cycleActionLevel)
        previousScreen = combos(.previousScreen)
        nextScreen = combos(.nextScreen)
        increaseOpacity = combos(.increaseOpacity)
        decreaseOpacity = combos(.decreaseOpacity)
    }

    public subscript(command: GridCommand) -> [KeyCombo] {
        get {
            switch command {
            case .executeMove: return executeMove
            case .toggleContinuous: return toggleContinuous
            case .cycleActionLevel: return cycleActionLevel
            case .previousScreen: return previousScreen
            case .nextScreen: return nextScreen
            case .increaseOpacity: return increaseOpacity
            case .decreaseOpacity: return decreaseOpacity
            }
        }
        set {
            switch command {
            case .executeMove: executeMove = newValue
            case .toggleContinuous: toggleContinuous = newValue
            case .cycleActionLevel: cycleActionLevel = newValue
            case .previousScreen: previousScreen = newValue
            case .nextScreen: nextScreen = newValue
            case .increaseOpacity: increaseOpacity = newValue
            case .decreaseOpacity: decreaseOpacity = newValue
            }
        }
    }

    /// Every (command, combo) pair, in `GridCommand` order.
    public var bindings: [(action: GridCommand, combo: KeyCombo)] {
        GridCommand.allCases.flatMap { command in self[command].map { (command, $0) } }
    }

    public var isEmpty: Bool { bindings.isEmpty }
}

public struct GridConfig: Codable, Equatable, Sendable {
    public var spec = GridSpec()
    public var monitor: GridMonitor = .withCursor
    /// Keep the grid open after an action.
    public var continuousByDefault = false
    /// Arrow-key nudge of the virtual cursor, points.
    public var nudgeStep: Double = 6
    /// Overall overlay opacity 0...1.
    public var opacity: Double = 0.9
    /// Opacity of what the grid lays over the screen, 0...1 (1 = the full look): the cell tints, the dimming
    /// around the selected cell, the highlight tint and the dark chips under the labels. Lines, label text, the
    /// cursor marker and outlines keep their strength; label text gets a dark outline as the chips fade.
    /// A value outside 0...1 is clamped when the file is read.
    public var backdropOpacity: Double = 1
    /// Size of the grid labels relative to the automatic size (picked from the cell size), 0.5...2.
    /// A value outside is clamped when the file is read.
    public var labelScale: Double = 1
    /// Duration of the animated drag movement, seconds (0...2; a value outside is clamped when the file is read).
    public var dragDuration: Double = 0.15
    /// Stage at which a key performs the action.
    public var actionLevel: GridActionLevel = .subgrid
    /// Action selected when the grid opens.
    public var startAction: GridStartAction = .leftClick
    /// After a `.move` action, switch to free mode at that point ("quick select + free mode").
    public var freeModeAfterMove = false
    /// While the acting key is held, arrows nudge the point by (cell size / nudgesPerCell). ≥ 1 (a smaller value
    /// in the file falls back to the default).
    public var nudgesPerCell = 4
    /// Layout for portrait displays (taller than wide). nil = use `spec`.
    public var portraitSpec: GridSpec?
    /// Per-display layouts, matched by display name before `portraitSpec` and `spec`. Entries without a display name
    /// are dropped when the file is read.
    public var displaySpecs: [GridDisplaySpec] = []
    /// true: the action of a selecting key waits for its key up, so arrows can nudge the point while it is held.
    /// false: the action runs on the key down.
    public var holdToNudge = true
    /// Extra grid commands.
    public var keys = GridKeys()

    public init() {}

    /// Allowed `labelScale` values.
    public static let labelScaleRange: ClosedRange<Double> = 0.5...2

    /// "Quick select + free mode": two keys move the cursor, then free mode takes over for fine-tuning.
    public mutating func applyQuickSelectPreset() {
        actionLevel = .level2
        startAction = .move
        freeModeAfterMove = true
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GridConfig()
        spec = c.value(.spec, d.spec)
        monitor = c.value(.monitor, d.monitor)
        continuousByDefault = c.value(.continuousByDefault, d.continuousByDefault)
        nudgeStep = c.value(.nudgeStep, d.nudgeStep)
        opacity = c.value(.opacity, d.opacity)
        let backdrop = c.value(.backdropOpacity, d.backdropOpacity)
        backdropOpacity = backdrop.isFinite ? min(max(backdrop, 0), 1) : d.backdropOpacity
        let scale = c.value(.labelScale, d.labelScale)
        labelScale = scale.isFinite ? min(max(scale, Self.labelScaleRange.lowerBound), Self.labelScaleRange.upperBound)
            : d.labelScale
        let drag = c.value(.dragDuration, d.dragDuration)
        dragDuration = drag.isFinite ? min(max(drag, 0), 2) : d.dragDuration
        actionLevel = c.value(.actionLevel, d.actionLevel)
        startAction = c.value(.startAction, d.startAction)
        freeModeAfterMove = c.value(.freeModeAfterMove, d.freeModeAfterMove)
        nudgesPerCell = c.value(.nudgesPerCell, d.nudgesPerCell)
        if nudgesPerCell < 1 { nudgesPerCell = d.nudgesPerCell }
        portraitSpec = c.value(.portraitSpec, d.portraitSpec)
        // Entry by entry, so one broken entry (no display name) does not drop the others.
        displaySpecs = c.value(.displaySpecs, [Lossy<GridDisplaySpec>]()).compactMap(\.value)
        holdToNudge = c.value(.holdToNudge, d.holdToNudge)
        keys = c.value(.keys, d.keys)
    }

    /// The layout for a display: a valid `displaySpecs` entry whose name matches (case-insensitive), else a valid
    /// `portraitSpec` when `isPortrait`, else `spec` when valid, else `GridSpec()`.
    public func spec(forDisplayName name: String?, isPortrait: Bool) -> GridSpec {
        if let name, let match = displaySpecs.first(where: {
            $0.displayName.caseInsensitiveCompare(name) == .orderedSame && $0.spec.isValid
        }) {
            return match.spec
        }
        if isPortrait, let portraitSpec, portraitSpec.isValid { return portraitSpec }
        return spec.isValid ? spec : GridSpec()
    }
}


// MARK: - Free mode

/// Keys of free mode. Each binding lists key names: a single character as `KeyEvent.character` reports it
/// ("i", ",", "/"), or one of "space", "return", "tab", "arrowUp", "arrowDown", "arrowLeft", "arrowRight".
public struct FreeKeys: Codable, Equatable, Sendable {
    public var up = ["i", "arrowUp"]
    public var down = ["k", "arrowDown"]
    public var left = ["j", "arrowLeft"]
    public var right = ["l", "arrowRight"]
    public var leftButton = ["space"]
    public var rightButton = ["r"]
    public var middleButton = ["e"]
    public var backButton = ["q"]
    public var forwardButton = ["w"]
    public var scrollUp = ["m"]
    public var scrollDown = [","]
    public var scrollLeft = ["."]
    public var scrollRight = ["/"]
    /// Each held fast key multiplies the speed by `FreeConfig.fastMultiplier` (they stack).
    public var fast = ["s", "d", "f"]
    /// While held, the speed is multiplied by `FreeConfig.slowMultiplier`.
    public var slow = ["a"]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FreeKeys()
        up = c.value(.up, d.up)
        down = c.value(.down, d.down)
        left = c.value(.left, d.left)
        right = c.value(.right, d.right)
        leftButton = c.value(.leftButton, d.leftButton)
        rightButton = c.value(.rightButton, d.rightButton)
        middleButton = c.value(.middleButton, d.middleButton)
        backButton = c.value(.backButton, d.backButton)
        forwardButton = c.value(.forwardButton, d.forwardButton)
        scrollUp = c.value(.scrollUp, d.scrollUp)
        scrollDown = c.value(.scrollDown, d.scrollDown)
        scrollLeft = c.value(.scrollLeft, d.scrollLeft)
        scrollRight = c.value(.scrollRight, d.scrollRight)
        fast = c.value(.fast, d.fast)
        slow = c.value(.slow, d.slow)
    }
}

public enum FreeIndicator: String, Codable, CaseIterable, Sendable {
    /// A small dot next to the cursor.
    case dot
    /// The HUD pill ("Free mode").
    case hud
    case both
    case none
}

public struct FreeConfig: Codable, Equatable, Sendable {
    /// Speed right after a direction key goes down, points per second.
    public var startSpeed: Double = 250
    /// Speed reached after holding a direction for `accelerationTime`, points per second (no multiplier).
    public var speed: Double = 1500
    /// Seconds from `startSpeed` to `speed` (ease-in curve).
    public var accelerationTime: Double = 0.6
    /// Speed factor per held fast key; several fast keys stack (multiply).
    public var fastMultiplier: Double = 2
    /// Speed factor while the slow key is held (the speed then stays at `startSpeed`, no acceleration).
    public var slowMultiplier: Double = 0.25
    /// How fast the velocity reaches its target, 0.05 (smooth, glides) … 1 (instant). Fraction of the
    /// remaining difference closed per 1/60 s, applied frame-rate independently.
    public var easing: Double = 0.3
    /// Wheel-key scroll speed, points per second (multipliers apply too).
    public var scrollSpeed: Double = 1200
    /// Wheel speed factor per held fast key; nil = `fastMultiplier`.
    public var scrollFastMultiplier: Double?
    /// Wheel speed factor while the slow key is held; nil = `slowMultiplier`.
    public var scrollSlowMultiplier: Double?
    /// Exit after this many seconds without a key press; 0 = never.
    public var idleTimeout: Double = 15
    /// Exit when a click focuses a text field (typing should go to the field).
    public var exitOnTextInput = true
    public var indicator: FreeIndicator = .dot
    public var keys = FreeKeys()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FreeConfig()
        startSpeed = c.value(.startSpeed, d.startSpeed)
        speed = c.value(.speed, d.speed)
        accelerationTime = c.value(.accelerationTime, d.accelerationTime)
        fastMultiplier = c.value(.fastMultiplier, d.fastMultiplier)
        slowMultiplier = c.value(.slowMultiplier, d.slowMultiplier)
        easing = c.value(.easing, d.easing)
        scrollSpeed = c.value(.scrollSpeed, d.scrollSpeed)
        scrollFastMultiplier = c.value(.scrollFastMultiplier, d.scrollFastMultiplier)
        scrollSlowMultiplier = c.value(.scrollSlowMultiplier, d.scrollSlowMultiplier)
        idleTimeout = c.value(.idleTimeout, d.idleTimeout)
        exitOnTextInput = c.value(.exitOnTextInput, d.exitOnTextInput)
        indicator = c.value(.indicator, d.indicator)
        keys = c.value(.keys, d.keys)
    }
}

// MARK: - Search mode

public struct SearchConfig: Codable, Equatable, Sendable {
    /// Labels are shown on at most this many best matches.
    public var maxResults = 40
    /// Click as soon as exactly one element matches the query.
    public var autoClickSingleMatch = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SearchConfig()
        maxResults = c.value(.maxResults, d.maxResults)
        autoClickSingleMatch = c.value(.autoClickSingleMatch, d.autoClickSingleMatch)
    }
}

// MARK: - Window switcher

public struct WindowsConfig: Codable, Equatable, Sendable {
    /// Label characters, in order of preference (one letter per window while there are enough).
    public var alphabet = "asdfjklqweruiopghzxcvnmtyb"
    public var fontSize: Double = 18
    /// Show the app name and window title next to the letter.
    public var showTitles = true
    /// After focusing a window, move the cursor to its label anchor (`WindowLabelPlacement`: the center of the
    /// largest part of the window that was visible when the switcher opened), which is not always the window's
    /// center. ⇧ on the last label letter inverts the setting.
    public var moveCursorToWindow = false
    /// Start the window switcher by itself whenever Mission Control opens (it then labels the overview).
    public var autoActivateInMissionControl = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WindowsConfig()
        alphabet = c.value(.alphabet, d.alphabet)
        fontSize = c.value(.fontSize, d.fontSize)
        showTitles = c.value(.showTitles, d.showTitles)
        moveCursorToWindow = c.value(.moveCursorToWindow, d.moveCursorToWindow)
        autoActivateInMissionControl = c.value(.autoActivateInMissionControl, d.autoActivateInMissionControl)
    }

    /// Same normalization as `HintsConfig.normalizedAlphabet`, falling back to this type's default.
    public var normalizedAlphabet: String {
        var seen = Set<Character>()
        let chars = alphabet.lowercased().filter { !$0.isWhitespace && seen.insert($0).inserted }
        return chars.count >= 2 ? String(chars) : WindowsConfig().alphabet
    }
}

// MARK: - Hyperkey

public enum CapsLockAloneAction: String, Codable, CaseIterable, Sendable {
    /// Caps Lock pressed and released alone does nothing.
    case nothing
    /// Caps Lock pressed and released alone sends Escape.
    case escape
}

public struct HyperkeyConfig: Codable, Equatable, Sendable {
    /// Turn Caps Lock into Hyper (⌃⌥⇧⌘ held together) while skey runs.
    public var capsLockToHyper = false
    public var capsLockAlone: CapsLockAloneAction = .nothing

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HyperkeyConfig()
        capsLockToHyper = c.value(.capsLockToHyper, d.capsLockToHyper)
        capsLockAlone = c.value(.capsLockAlone, d.capsLockAlone)
    }
}
