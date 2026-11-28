import AppKit
import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Grid mode: two keys pick a cell, a third picks a subcell (fewer with `grid.actionLevel`).
/// Behavior in docs/ARCHITECTURE.md ("Grid mode", "Grid mode (v0.2)", "Mode handover", "Cursor after a click").
public final class GridMode: Mode {
    public let kind: ModeKind = .grid
    public var finish: () -> Void = {}
    public var switchMode: (ModeKind) -> Void = { _ in }

    /// The services the mode uses; `system` in the app, recorders in tests.
    struct Environment {
        var pointer: ModePointer
        var overlay: ModeOverlayDrawing
        /// The display the grid opens on for `GridConfig.monitor`; nil without any display.
        var activationScreen: (GridMonitor) -> GridScreen?
        /// Every display, left to right (`[` / `]`).
        var screensLeftToRight: () -> [GridScreen]
        /// Whether a key is physically down; a held-key nudge whose key is up without a key-up event (lost while
        /// the tap was disabled) runs its action.
        var isKeyDown: (UInt16) -> Bool
        var playSound: (ModeSound) -> Void
        /// Records the display the grid is on (`GridMonitor.lastUsed`).
        var rememberScreen: (GridScreen) -> Void = { _ in }

        static func system(mouse: MouseController, overlay: OverlayManager) -> Environment {
            func gridScreen(_ screen: NSScreen) -> GridScreen {
                GridScreen(frame: ScreenGeometry.cgFrame(of: screen), name: screen.localizedName)
            }
            return Environment(
                pointer: mouse,
                overlay: overlay,
                activationScreen: { monitor in
                    guard !NSScreen.screens.isEmpty else { return nil }
                    switch monitor {
                    case .withCursor: return gridScreen(ScreenGeometry.screenWithMouse())
                    case .main: return gridScreen(NSScreen.screens[0])
                    case .lastUsed:
                        if let frame = GridLastScreen.frame,
                           let screen = NSScreen.screens.first(where: { ScreenGeometry.cgFrame(of: $0) == frame }) {
                            return gridScreen(screen)
                        }
                        return gridScreen(ScreenGeometry.screenWithMouse())
                    }
                },
                screensLeftToRight: { ScreenGeometry.screensLeftToRight().map(gridScreen) },
                isKeyDown: { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) },
                playSound: ModeSounds.play,
                rememberScreen: { GridLastScreen.frame = $0.frame }
            )
        }
    }

    private let configStore: ConfigStore
    private let env: Environment

    private var isActive = false
    /// Bumped on activation and deactivation; a drag-move completion of an old session is dropped.
    private var token = 0
    private var config = GridConfig()
    /// `AppearanceConfig.grid`, read at activation.
    private var style = GridAppearance.skeyDark
    private var playSounds = false
    private var afterClick: CursorAfterClick = .stay
    private var actionLevel: GridActionLevel = .subgrid
    private var spec = GridSpec()
    /// Keys of the levels in use (`GridMath.activeKeys`).
    private var specKeys: Set<String> = []

    private var bounds: CGRect = .zero
    private var geometry = GridGeometry(spec: GridSpec(), bounds: .zero)
    private var selection = GridSelection(geometry: GridGeometry(spec: GridSpec(), bounds: .zero))
    private var level1Cells: [GridCell] = []
    private var leafCells: [GridCell] = []
    /// Level-1 nudges start from the mouse position (taken at the first arrow press while nothing is selected
    /// and the mouse is on the grid's screen), so arrows fine-tune the pointer instead of jumping to the screen
    /// center. nil → GridSelection's own nudge (from the bounds center). Cleared when the selection changes stage
    /// or is reset.
    private var level1Anchor: CGPoint?
    /// Nudge offset from `level1Anchor`, clamped to `bounds` like GridSelection's nudge.
    private var level1Offset: CGVector = .zero
    /// The selecting key is held: the action waits for its key up (held-key nudges).
    private var held: GridHeldNudge?
    /// Polls the held key while `held` is set (lost key ups).
    private var heldWatch: Timer?

    private var cycle = ActionCycle.grid
    private var continuous = false
    /// `general.holdKeys` at activation.
    private var holdKeys = HoldKeys()
    /// Extra grid commands (`grid.keys`); modifier taps and press combos.
    private let commandMatcher = KeyComboMatcher<GridCommand>()
    /// Set between the drag's mouseDown and its drop.
    private var dragOrigin: CGPoint?
    /// The side-specific modifier keys down at the last key event (hold keys change the action, and so the cursor
    /// color).
    private var heldKeys: Set<UInt16> = []
    private var dragButton: MouseButton = .left
    /// True while the drop animation (dragMove) runs; keys other than Esc are ignored meanwhile.
    private var dropping = false

    private static let clickModifiers: Modifiers = [.command, .shift, .option, .control]
    private static let fastNudgeFactor: CGFloat = 4
    private static let heldWatchInterval: TimeInterval = 0.1

    public convenience init(configStore: ConfigStore, mouse: MouseController = .shared,
                            overlay: OverlayManager = .shared) {
        self.init(configStore: configStore, environment: .system(mouse: mouse, overlay: overlay))
    }

    init(configStore: ConfigStore, environment: Environment) {
        self.configStore = configStore
        self.env = environment
    }

    deinit {
        heldWatch?.invalidate()
    }

    public func activate() {
        if isActive { deactivate() }
        let snapshot = configStore.config
        config = snapshot.grid
        style = snapshot.appearance.grid
        playSounds = snapshot.general.playSounds
        afterClick = snapshot.general.afterClick
        holdKeys = snapshot.general.holdKeys
        commandMatcher.bindings = config.keys.bindings
        commandMatcher.tapThreshold = snapshot.general.tapThreshold
        commandMatcher.doubleTapInterval = snapshot.general.doubleTapInterval
        commandMatcher.reset()
        actionLevel = config.actionLevel
        cycle = .grid
        if !cycle.select(config.startAction.pointerAction) { cycle.reset() }
        continuous = config.continuousByDefault
        dragOrigin = nil
        heldKeys = []
        dropping = false
        held = nil
        isActive = true
        token &+= 1

        guard let screen = env.activationScreen(config.monitor), !screen.frame.isEmpty else {
            Log.modes.error("Grid mode: no display to cover")
            end()
            return
        }
        setScreen(screen)
        updateHUD()
    }

    public func deactivate() {
        guard isActive else { return }
        isActive = false
        token &+= 1
        clearHeld()
        if env.pointer.isButtonDown {
            env.pointer.mouseUp(at: env.pointer.cursorLocation, button: dragButton, modifiers: [])
        }
        dragOrigin = nil
        dropping = false
        heldKeys = []
        env.overlay.hideAll()
    }

    /// Combos of `grid.keys` (a modifier tap that is also a global hotkey runs the grid command while the grid is open).
    public func claimsHotkey(_ combo: KeyCombo) -> Bool {
        isActive && config.keys.bindings.contains { $0.combo == combo }
    }

    public func handle(_ event: KeyEvent) -> KeyDisposition {
        guard isActive else { return .pass }
        let commands = commandMatcher.process(event)
        let actionBefore = cursorAction
        heldKeys = event.heldModifierKeys
        if event.isModifierKey {
            // Modifier taps of `grid.keys` (left ⌥ tap: move, ⇧ taps: other display).
            for command in commands.fired where isActive && !dropping {
                perform(command)
            }
            // A hold key went down or up: the cursor shows the action it makes.
            if isActive, cursorAction != actionBefore { redraw() }
            return .pass
        }
        if !commands.fired.isEmpty {
            // A press combo of `grid.keys` (fires on a non-repeat key down; its repeats and key up are consumed).
            for command in commands.fired where isActive && !dropping {
                perform(command)
            }
            return .consume
        }
        if commands.disposition == .consume { return .consume }
        if !event.isDown {
            // The held selecting key goes up: act at the (nudged) point.
            if let held, event.keyCode == held.keyCode {
                runHeld()
                return .consume
            }
            return .pass
        }

        if dropping {
            if event.special == .escape { end() } // deactivate releases the button where the cursor is
            return .consume
        }

        if let held {
            switch event.special {
            case .escape:
                // Cancels the pending action and ends the mode (a drag in progress is released where it is).
                clearHeld()
                releaseDrag()
                end()
                return .consume
            case .arrowLeft, .arrowRight, .arrowUp, .arrowDown:
                nudgeHeld(event.special)
                return .consume
            case .space:
                // Space acts now: the pending action is the action.
                if !event.isRepeat { runHeld() }
                return .consume
            case .backspace:
                // Takes back the selecting key: no action, the stage stays where it was before that key.
                clearHeld()
                redraw()
                return .consume
            default:
                // Repeats of the held key; otherwise another key: the pending action runs first.
                if event.keyCode == held.keyCode { return .consume }
                runHeld()
                guard isActive, !dropping else { return .consume }
            }
        }

        let mods = event.modifiers
        switch event.special {
        case .escape:
            releaseDrag()
            end()
        case .space:
            if !event.isRepeat { executeAtSpace(modifiers: mods, heldKeys: event.heldModifierKeys) }
        case .backspace:
            selection.undo() // no-op at level 1, so a level-1 anchor (only set there) stays valid
            redraw()
        case .arrowLeft, .arrowRight, .arrowUp, .arrowDown:
            nudge(event.special, fast: mods.contains(.shift))
        case .tab:
            if !event.isRepeat {
                if mods.contains(.shift) { cycle.previous() } else { cycle.next() }
                updateHUD(flash: cycle.current.displayName)
                redraw()
            }
        case .returnKey:
            if !event.isRepeat { toggleContinuous() }
        default:
            guard !event.isRepeat, let c = event.character else { break }
            if (c == "[" || c == "]") && !specKeys.contains(c) {
                switchScreen(by: c == "[" ? -1 : 1)
                break
            }
            let stageBefore = selection.stage
            switch selection.type(c) {
            case .advanced:
                clearLevel1Anchor()
                redraw()
            case .selected(let point):
                guard config.holdToNudge else {
                    // holdToNudge off: act on the key down.
                    execute(at: point, modifiers: mods, heldKeys: event.heldModifierKeys)
                    break
                }
                let cell = selection.lastSelectedCell
                    ?? GridMath.cell(selectedBy: c, at: stageBefore, geometry: geometry)
                    ?? CGRect(origin: point, size: .zero)
                beginHeld(GridHeldNudge(keyCode: event.keyCode, point: point, modifiers: mods,
                                        heldModifierKeys: event.heldModifierKeys, cell: cell))
            case .ignored:
                if playSounds, specKeys.contains(c.lowercased()), mods.isDisjoint(with: [.command, .control]) {
                    env.playSound(.noMatch)
                }
            }
        }
        return .consume
    }

    // MARK: - Geometry

    /// Layout for `screen` (`GridConfig.spec(forDisplayName:isPortrait:)`), then its bounds.
    private func setScreen(_ screen: GridScreen) {
        env.rememberScreen(screen)
        spec = config.spec(forDisplayName: screen.name, isPortrait: screen.isPortrait)
        specKeys = GridMath.activeKeys(spec: spec, actionLevel: actionLevel)
        setBounds(screen.frame)
    }

    private func setBounds(_ newBounds: CGRect) {
        bounds = newBounds
        geometry = GridGeometry(spec: spec, bounds: newBounds)
        selection = GridSelection(geometry: geometry, actionLevel: actionLevel)
        clearLevel1Anchor()
        clearHeld()
        let cells = GridMath.overlayCells(geometry: geometry, actionLevel: actionLevel)
        level1Cells = cells.level1
        leafCells = cells.leaves
        redraw()
    }

    /// [ / ]: previous / next screen in left-to-right order (wrapping). A pending drag is kept, so it can be
    /// dropped on another display.
    private func switchScreen(by delta: Int) {
        let screens = env.screensLeftToRight().filter { !$0.frame.isEmpty }
        guard let next = GridMath.screenIndex(from: bounds, by: delta, in: screens.map(\.frame)) else { return }
        setScreen(screens[next])
        updateHUD()
    }

    // MARK: - Extra commands (`grid.keys`)

    private func perform(_ command: GridCommand) {
        switch command {
        case .executeMove:
            // Moves to the point a held selecting key would act at, else where Space would act.
            let point = held?.point ?? actionPoint
            clearHeld()
            execute(at: point, modifiers: [], heldKeys: [], forced: .move)
            return
        default:
            break
        }
        // Any other command: a pending held action runs first (like any other key).
        if held != nil {
            runHeld()
            guard isActive, !dropping else { return }
        }
        switch command {
        case .executeMove:
            break
        case .toggleContinuous:
            toggleContinuous()
        case .cycleActionLevel:
            cycleActionLevel()
        case .previousScreen:
            switchScreen(by: -1)
        case .nextScreen:
            switchScreen(by: 1)
        case .increaseOpacity:
            changeOpacity(by: Self.opacityStep)
        case .decreaseOpacity:
            changeOpacity(by: -Self.opacityStep)
        }
    }

    private func toggleContinuous() {
        continuous.toggle()
        updateHUD(continuousNote: continuous ? "Continuous on" : "Continuous off")
    }

    /// subgrid → level 2 → level 1 → subgrid, for this activation. The selection starts over (a pending drag stays).
    private func cycleActionLevel() {
        switch actionLevel {
        case .subgrid: actionLevel = .level2
        case .level2: actionLevel = .level1
        case .level1: actionLevel = .subgrid
        }
        specKeys = GridMath.activeKeys(spec: spec, actionLevel: actionLevel)
        setBounds(bounds)
        updateHUD(flash: actionLevel.hudName)
    }

    static let opacityStep = 0.1
    static let minimumOpacity = 0.1

    /// `grid.opacity` ± `opacityStep`, kept in 0.1...1 and saved to the config file.
    private func changeOpacity(by delta: Double) {
        let current = config.opacity.isFinite ? config.opacity : GridConfig().opacity
        let value = ((min(1, max(Self.minimumOpacity, current + delta))) * 100).rounded() / 100
        guard value != config.opacity else { return }
        config.opacity = value
        var stored = configStore.config
        stored.grid.opacity = value
        configStore.config = stored
        redraw()
        updateHUD(flash: "Opacity \(Int((value * 100).rounded()))%")
    }

    private func nudge(_ key: SpecialKey?, fast: Bool) {
        guard let unit = GridMath.arrowVector(key) else { return }
        let step = CGFloat(config.nudgeStep) * (fast ? Self.fastNudgeFactor : 1)
        let dx = unit.dx * step, dy = unit.dy * step
        guard selection.stage == .level1 else {
            selection.nudge(dx: dx, dy: dy)
            redraw()
            return
        }
        // First level-1 nudge: anchor at the mouse when it is on this grid (else keep the center-based nudge).
        if level1Anchor == nil && selection.nudge == .zero {
            let mouseLocation = env.pointer.cursorLocation
            if bounds.contains(mouseLocation) { level1Anchor = mouseLocation }
        }
        if let anchor = level1Anchor {
            let target = GridMath.clamp(CGPoint(x: anchor.x + level1Offset.dx + dx,
                                                y: anchor.y + level1Offset.dy + dy), to: bounds)
            level1Offset = CGVector(dx: target.x - anchor.x, dy: target.y - anchor.y)
        } else {
            selection.nudge(dx: dx, dy: dy)
        }
        redraw()
    }

    private func clearLevel1Anchor() {
        level1Anchor = nil
        level1Offset = .zero
    }

    /// Back to level 1 with nothing selected or nudged.
    private func resetSelection() {
        selection.reset()
        clearLevel1Anchor()
        clearHeld()
    }

    /// The crosshair is shown once something is selected or nudged.
    private var showsVirtualCursor: Bool {
        selection.stage != .level1 || selection.nudge != .zero || level1Anchor != nil
    }

    /// Where Space acts once `showsVirtualCursor`: the level-1 anchor plus its offset, else
    /// `selection.virtualCursor` (current rect center plus nudge).
    private var virtualCursor: CGPoint {
        if selection.stage == .level1, let anchor = level1Anchor {
            return CGPoint(x: anchor.x + level1Offset.dx, y: anchor.y + level1Offset.dy)
        }
        return selection.virtualCursor
    }

    // MARK: - Held-key nudges

    private func beginHeld(_ nudge: GridHeldNudge) {
        held = nudge
        startHeldWatch(keyCode: nudge.keyCode)
        redraw()
    }

    private func nudgeHeld(_ arrow: SpecialKey?) {
        guard var nudge = held, let arrow else { return }
        nudge.nudge(arrow, nudgesPerCell: config.nudgesPerCell, bounds: bounds)
        held = nudge
        redraw()
    }

    /// Runs the pending action at its point with its key-down modifiers.
    private func runHeld() {
        guard let nudge = held else { return }
        clearHeld()
        execute(at: nudge.point, modifiers: nudge.modifiers, heldKeys: nudge.heldModifierKeys)
    }

    private func clearHeld() {
        held = nil
        heldWatch?.invalidate()
        heldWatch = nil
    }

    /// The key-up event can get lost (tap disabled by a timeout, secure input): when the key is no longer down,
    /// act as if its key up had arrived.
    private func startHeldWatch(keyCode: UInt16) {
        heldWatch?.invalidate()
        let t = Timer(timeInterval: Self.heldWatchInterval, repeats: true) { [weak self] _ in
            guard let self, self.isActive, let held = self.held, held.keyCode == keyCode else { return }
            if !self.env.isKeyDown(keyCode) {
                Log.modes.debug("Grid mode: held key \(keyCode) is up without a key-up event; acting")
                self.runHeld()
            }
        }
        t.tolerance = Self.heldWatchInterval * 0.2
        RunLoop.main.add(t, forMode: .common)
        heldWatch = t
    }

    // MARK: - Executing

    private func executeAtSpace(modifiers: Modifiers, heldKeys: Set<UInt16>) {
        execute(at: actionPoint, modifiers: modifiers, heldKeys: heldKeys)
    }

    /// Where Space acts: the virtual cursor once something is selected or nudged, else where the mouse is.
    private var actionPoint: CGPoint {
        showsVirtualCursor ? virtualCursor : env.pointer.cursorLocation
    }

    /// What the next selection will do, for the cursor color: the drop of a drag in progress, else the current
    /// action as the held hold keys change it (those of a held selecting key: they were captured at its key down).
    private var cursorAction: GridCursorAction {
        if dragOrigin != nil { return .drag }
        var action = cycle.current
        if !holdKeys.isEmpty {
            action = holdKeys.resolve(action, held: held?.heldModifierKeys ?? heldKeys, allowDrag: true).action
        }
        return GridCursorAction(action)
    }

    /// Runs the current action (or `forced`) at `point`. Without `forced`, held hold keys (`general.holdKeys`) change
    /// the action and are not passed to the click as modifiers.
    private func execute(at point: CGPoint, modifiers: Modifiers, heldKeys: Set<UInt16>,
                         forced: PointerAction? = nil) {
        var mods = modifiers.intersection(Self.clickModifiers)
        var action = forced ?? cycle.current
        if forced == nil, !holdKeys.isEmpty {
            let resolved = holdKeys.resolve(action, held: heldKeys, allowDrag: true)
            action = resolved.action
            mods.subtract(resolved.consumed)
        }
        if dragOrigin != nil {
            drop(at: point, modifiers: mods)
            return
        }
        switch action.kind {
        case .drag:
            dragButton = action.button
            env.pointer.mouseDown(at: point, button: dragButton, clickCount: 1, modifiers: mods)
            dragOrigin = point
            resetSelection()
            redraw()
            updateHUD()
            return
        case .click:
            let oneShot = !continuous
            let origin = env.pointer.cursorLocation
            if oneShot { env.overlay.hideAll() }
            env.pointer.click(at: point, button: action.button, count: action.clickCount, modifiers: mods)
            if playSounds { env.playSound(.click) }
            // Continuous clicks keep the cursor where they clicked (the next selection starts from there).
            if oneShot {
                AfterClick.apply(afterClick, origin: origin, clickPoint: point, targetRole: nil, mouse: env.pointer)
            }
        case .move:
            env.pointer.move(to: point)
            if config.freeModeAfterMove {
                // "Quick select + free mode": free mode takes over at the point (the cursor is already there),
                // in continuous mode too.
                handOver(to: .free)
                return
            }
        }
        actionDone()
    }

    private func drop(at point: CGPoint, modifiers: Modifiers) {
        dropping = true
        let button = dragButton
        let t = token
        let pointer = env.pointer
        if !continuous { env.overlay.hideAll() }
        pointer.dragMove(to: point, button: button, duration: max(0, config.dragDuration)) { [weak self] in
            // Deactivated meanwhile → deactivate() already released the button.
            guard let self, self.isActive, self.token == t else { return }
            if pointer.isButtonDown { pointer.mouseUp(at: point, button: button, modifiers: modifiers) }
            self.dropping = false
            self.dragOrigin = nil
            self.actionDone()
        }
    }

    /// Esc with a drag in progress: release where the cursor is.
    private func releaseDrag() {
        guard dragOrigin != nil else { return }
        if env.pointer.isButtonDown {
            env.pointer.mouseUp(at: env.pointer.cursorLocation, button: dragButton, modifiers: [])
        }
        dragOrigin = nil
    }

    private func actionDone() {
        if continuous {
            resetSelection()
            redraw()
            updateHUD()
        } else {
            end()
        }
    }

    // MARK: - UI

    private func redraw() {
        guard isActive else { return }
        var highlight: CGRect?
        var subgridCells: [GridCell] = []
        switch selection.stage {
        case .level1:
            break
        case .level2:
            highlight = selection.currentRect
        case .subgrid:
            highlight = selection.currentRect
            subgridCells = geometry.subgridCells(in: selection.currentRect)
        }
        var cursor = showsVirtualCursor ? virtualCursor : nil
        if let held {
            // The selected cell (level-1 cell, leaf or subcell) and the point the action will run at.
            highlight = held.cell
            cursor = held.point
        }
        let state = GridOverlayState(
            bounds: bounds,
            level1Cells: level1Cells,
            leafCells: leafCells,
            subgridCells: subgridCells,
            highlight: highlight,
            typedPrefix: selection.typedPrefix,
            virtualCursor: cursor,
            dragOrigin: dragOrigin,
            opacity: CGFloat(min(1, max(0, config.opacity))),
            backdropOpacity: CGFloat(config.backdropOpacity),
            labelScale: CGFloat(config.labelScale),
            style: style,
            cursorAction: cursorAction
        )
        env.overlay.showGrid(state)
    }

    /// Visible while a drag waits for its drop point, or when the action is not the default (left click) or
    /// continuous mode is on. `flash` / `continuousNote` give feedback when nothing else would be shown.
    private func updateHUD(continuousNote: String? = nil, flash: String? = nil) {
        guard isActive else { return }
        var parts: [String] = []
        if dragOrigin != nil {
            parts.append("Drag: choose drop point")
        } else if cycle.index != 0 {
            parts.append(cycle.current.displayName)
        }
        if continuous {
            parts.append(continuousNote ?? "Continuous")
        } else if let continuousNote, !parts.isEmpty {
            parts.append(continuousNote)
        }
        let screenPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        if parts.isEmpty {
            if let text = flash ?? continuousNote {
                env.overlay.flashHUD(text, duration: 1.0, screenPoint: screenPoint)
            } else {
                env.overlay.hideHUD()
            }
        } else {
            env.overlay.showHUD(parts.joined(separator: " · "), screenPoint: screenPoint)
        }
    }

    // MARK: - Ending

    private func end() {
        deactivate()
        finish()
    }

    /// `Mode.switchMode`: the coordinator deactivates this mode (hiding the grid) and activates `kind`; nothing here
    /// touches the overlay afterwards. When nobody took over (no coordinator), the action finishes as usual.
    private func handOver(to kind: ModeKind) {
        switchMode(kind)
        if isActive { actionDone() }
    }
}

extension GridMode: AppSwitchTolerant {
    /// Continuous clicks and the drag's own mouseDown activate the app under the pointer; that must not
    /// close the grid. A one-shot grid still closes on an unrelated app switch.
    var toleratesAppSwitch: Bool {
        isActive && (continuous || dragOrigin != nil || dropping)
    }
}

/// The display the grid was last shown on (`GridMonitor.lastUsed`). Main thread only.
enum GridLastScreen {
    nonisolated(unsafe) static var frame: CGRect?
}

extension GridActionLevel {
    /// HUD text after `GridCommand.cycleActionLevel`.
    var hudName: String {
        switch self {
        case .subgrid: return "Action level: subgrid"
        case .level2: return "Action level: 2"
        case .level1: return "Action level: 1"
        }
    }
}
