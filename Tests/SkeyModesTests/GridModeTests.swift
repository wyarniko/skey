import CoreGraphics
import Foundation
import Testing
import SkeyCore
import SkeyOverlay
@testable import SkeyModes

/// Grid mode driven with fakes. Default spec on a 1500 × 900 screen: level-1 cells 300 × 300, leaves 60 × 100,
/// subcells 20 × 33.3. "q y w" picks the top-left subcell, centered at (10, 16.67).
@MainActor
final class GridHarness {
    nonisolated static let screen = GridScreen(frame: CGRect(x: 0, y: 0, width: 1500, height: 900), name: "Built-in Display")

    let pointer = ModeFakePointer(cursor: CGPoint(x: 100, y: 100))
    let overlay = ModeFakeOverlay()
    var screens: [GridScreen]
    var keyIsDown = true
    var sounds: [ModeSound] = []
    var handovers: [ModeKind] = []
    var finishes = 0
    /// Every `rememberScreen` call (`GridMonitor.lastUsed`).
    var remembered: [GridScreen] = []
    let store: ConfigStore
    private(set) var mode: GridMode!

    init(screens: [GridScreen] = [GridHarness.screen], edit: (inout SkeyConfig) -> Void = { _ in }) {
        self.screens = screens
        let store = ModeFakeStores.make(edit)
        self.store = store
        let env = GridMode.Environment(
            pointer: pointer,
            overlay: overlay,
            activationScreen: { [unowned self] _ in self.screens.first },
            screensLeftToRight: { [unowned self] in self.screens },
            isKeyDown: { [unowned self] _ in self.keyIsDown },
            playSound: { [unowned self] in self.sounds.append($0) },
            rememberScreen: { [unowned self] in self.remembered.append($0) }
        )
        mode = GridMode(configStore: store, environment: env)
        mode.finish = { [unowned self] in self.finishes += 1 }
        // Like the coordinator: record the handover and deactivate the mode.
        mode.switchMode = { [unowned self] kind in
            self.handovers.append(kind)
            self.mode.deactivate()
        }
    }

    func down(_ c: String, _ modifiers: Modifiers = []) { _ = mode.handle(ModeKeys.down(c, modifiers: modifiers)) }
    func up(_ c: String) { _ = mode.handle(ModeKeys.up(c)) }
    func tap(_ characters: String) { ModeKeys.tap(characters, into: mode) }
    func special(_ keyCode: UInt16, _ modifiers: Modifiers = []) {
        _ = mode.handle(ModeKeys.special(keyCode, modifiers: modifiers))
    }
}

private func close(_ a: CGPoint, _ b: CGPoint, tolerance: CGFloat = 0.01) -> Bool {
    abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

private func clickPoint(_ call: ModeFakePointer.Call?) -> CGPoint? {
    if case let .click(point, _, _, _) = call { return point }
    return nil
}

@MainActor
@Suite struct GridModeTests {
    private let qywCenter = CGPoint(x: 10, y: 100.0 / 6)

    @Test func selectingKeyActsOnKeyUpAtTheNudgedPoint() throws {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        #expect(h.pointer.clicks.isEmpty)
        let shown = try #require(h.overlay.lastGrid)
        #expect(close(try #require(shown.virtualCursor), qywCenter))
        let highlight = try #require(shown.highlight)
        #expect(abs(highlight.width - 20) < 0.01 && abs(highlight.height - 100.0 / 3) < 0.01)

        // nudgesPerCell 4: (20 / 4, 33.3 / 4) per arrow.
        h.special(KeyCode.arrowRight)
        h.special(KeyCode.arrowDown)
        #expect(h.pointer.clicks.isEmpty)
        #expect(close(try #require(h.overlay.lastGrid?.virtualCursor), CGPoint(x: 15, y: 25)))

        h.up("w")
        #expect(h.pointer.clicks.count == 1)
        #expect(close(try #require(clickPoint(h.pointer.clicks.first)), CGPoint(x: 15, y: 25)))
        #expect(h.finishes == 1)
        #expect(h.overlay.hideAllCount >= 1)
    }

    @Test func heldNudgesAreClampedToTheGrid() throws {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        for _ in 0 ..< 20 {
            h.special(KeyCode.arrowUp)
            h.special(KeyCode.arrowLeft)
        }
        h.up("w")
        #expect(close(try #require(clickPoint(h.pointer.clicks.first)), .zero))
    }

    @Test func nudgesPerCellSetsTheStep() throws {
        let h = GridHarness { $0.grid.nudgesPerCell = 2 }
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        h.special(KeyCode.arrowRight)
        h.up("w")
        #expect(close(try #require(clickPoint(h.pointer.clicks.first)), CGPoint(x: 20, y: qywCenter.y)))
    }

    @Test func clickUsesTheKeyDownModifiers() throws {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w", [.command, .shift])
        h.up("w")
        guard case let .click(_, button, count, modifiers) = try #require(h.pointer.clicks.first) else {
            Issue.record("no click")
            return
        }
        #expect(button == .left && count == 1)
        #expect(modifiers == [.command, .shift])
    }

    @Test func escapeWhileHeldCancelsAndEnds() {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        h.special(KeyCode.escape)
        h.up("w")
        #expect(h.pointer.calls.isEmpty)
        #expect(h.finishes == 1)
    }

    @Test func anotherGridKeyRunsThePendingActionFirst() throws {
        let h = GridHarness { $0.grid.continuousByDefault = true }
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        h.down("q") // before w's key up
        #expect(h.pointer.clicks.count == 1)
        #expect(close(try #require(clickPoint(h.pointer.clicks.first)), qywCenter))
        // q was then typed normally: level 2 of cell q (highlighted), still in continuous mode.
        #expect(h.overlay.lastGrid?.highlight == CGRect(x: 0, y: 0, width: 300, height: 300))
        h.up("w")
        h.up("q")
        #expect(h.pointer.clicks.count == 1)
        #expect(h.finishes == 0)
    }

    @Test func spaceWhileHeldActsOnce() {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        h.special(KeyCode.space)
        h.up("w")
        #expect(h.pointer.clicks.count == 1)
        #expect(h.finishes == 1)
    }

    @Test func backspaceWhileHeldTakesTheKeyBack() throws {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        h.special(KeyCode.backspace)
        h.up("w")
        #expect(h.pointer.calls.isEmpty)
        #expect(h.finishes == 0)
        h.tap("e") // another subcell of the same leaf
        #expect(close(try #require(clickPoint(h.pointer.clicks.first)), CGPoint(x: 30, y: 100.0 / 6)))
    }

    @Test func repeatsOfTheHeldKeyDoNothing() {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        _ = h.mode.handle(ModeKeys.down("w", isRepeat: true))
        #expect(h.pointer.calls.isEmpty)
        h.up("w")
        #expect(h.pointer.clicks.count == 1)
    }

    @Test func lostKeyUpStillActs() async throws {
        let h = GridHarness()
        h.mode.activate()
        h.tap("qy")
        h.down("w")
        h.keyIsDown = false // released, but the key-up event never arrives
        for _ in 0 ..< 20 where h.pointer.clicks.isEmpty {
            try await settleModeTests(0.05)
        }
        #expect(h.pointer.clicks.count == 1)
        #expect(h.finishes == 1)
    }

    @Test func startActionMoveWithFreeModeAfterMoveHandsOver() throws {
        let h = GridHarness {
            $0.grid.startAction = .move
            $0.grid.freeModeAfterMove = true
        }
        h.mode.activate()
        #expect(h.overlay.huds.last == "Move")
        h.tap("qyw")
        #expect(h.pointer.clicks.isEmpty)
        guard case let .move(point) = try #require(h.pointer.calls.last) else {
            Issue.record("expected a move")
            return
        }
        #expect(close(point, qywCenter))
        #expect(h.handovers == [.free])
        #expect(h.finishes == 0)
    }

    @Test func freeModeAfterMoveAlsoInContinuousMode() {
        let h = GridHarness {
            $0.grid.startAction = .move
            $0.grid.freeModeAfterMove = true
            $0.grid.continuousByDefault = true
        }
        h.mode.activate()
        h.tap("qyw")
        #expect(h.handovers == [.free])
    }

    @Test func moveWithoutFreeModeFinishes() {
        let h = GridHarness { $0.grid.startAction = .move }
        h.mode.activate()
        h.tap("qyw")
        #expect(h.handovers.isEmpty)
        #expect(h.finishes == 1)
    }

    @Test func freeModeAfterMoveIgnoresClicks() {
        let h = GridHarness { $0.grid.freeModeAfterMove = true }
        h.mode.activate()
        h.tap("qyw")
        #expect(h.pointer.clicks.count == 1)
        #expect(h.handovers.isEmpty)
        #expect(h.finishes == 1)
    }

    @Test func startActionIsTheFirstActionAndTabCyclesOn() {
        let h = GridHarness { $0.grid.startAction = .rightClick }
        h.mode.activate()
        #expect(h.overlay.huds.last == "Right click")
        h.special(KeyCode.tab)
        #expect(h.overlay.huds.last == "Double click")
        h.tap("qyw")
        guard case let .click(_, button, count, _) = h.pointer.clicks.first else {
            Issue.record("no click")
            return
        }
        #expect(button == .left && count == 2)
    }

    @Test func dragStartsAndDropsOnKeyUps() throws {
        let h = GridHarness { $0.grid.startAction = .drag }
        h.mode.activate()
        h.tap("qyw")
        guard case let .mouseDown(origin, .left, _) = try #require(h.pointer.calls.last) else {
            Issue.record("expected a mouse down")
            return
        }
        #expect(close(origin, qywCenter))
        #expect(h.overlay.huds.last == "Drag: choose drop point")
        #expect(h.finishes == 0)
        h.tap("qye")
        let drop = CGPoint(x: 30, y: 100.0 / 6)
        #expect(h.pointer.calls.contains { if case let .dragMove(p, _) = $0 { return close(p, drop) } else { return false } })
        #expect(h.pointer.calls.contains { if case let .mouseUp(p, _) = $0 { return close(p, drop) } else { return false } })
        #expect(h.finishes == 1)
    }

    @Test func oneShotClickRestoresTheCursor() async throws {
        let h = GridHarness { $0.general.afterClick = .restore }
        h.mode.activate()
        h.tap("qyw")
        try await settleModeTests()
        #expect(h.pointer.calls.last == .move(CGPoint(x: 100, y: 100)))
    }

    @Test func continuousClicksSkipAfterClick() async throws {
        let h = GridHarness {
            $0.general.afterClick = .restore
            $0.grid.continuousByDefault = true
        }
        h.mode.activate()
        h.tap("qyw")
        try await settleModeTests()
        #expect(h.pointer.calls.count == 1)
        #expect(clickPoint(h.pointer.calls.first) != nil)
    }

    @Test func soundsForClicksAndMisses() {
        let h = GridHarness { $0.general.playSounds = true }
        h.mode.activate()
        h.tap("y") // a level-2 key at level 1
        #expect(h.sounds == [.noMatch])
        h.tap("1") // not a grid key at all
        #expect(h.sounds == [.noMatch])
        h.tap("qyw")
        #expect(h.sounds == [.noMatch, .click])
    }

    @Test func noSoundsWhenOff() {
        let h = GridHarness()
        h.mode.activate()
        h.tap("y")
        h.tap("qyw")
        #expect(h.sounds.isEmpty)
    }

    @Test func perDisplaySpec() throws {
        var custom = GridSpec()
        custom.level1 = GridLevelSpec(columns: 2, rows: 1, keys: "ab")
        custom.level2 = GridLevelSpec(columns: 2, rows: 1, keys: "cd")
        custom.subgrid = GridLevelSpec(columns: 1, rows: 1, keys: "e")
        let studio = GridScreen(frame: CGRect(x: 1500, y: 0, width: 1000, height: 800), name: "Studio Display")
        let h = GridHarness(screens: [studio, GridHarness.screen]) {
            $0.grid.displaySpecs = [GridDisplaySpec(displayName: "studio display", spec: custom)]
        }
        h.mode.activate()
        let grid = try #require(h.overlay.lastGrid)
        #expect(grid.bounds == studio.frame)
        #expect(grid.level1Cells.map(\.label) == ["a", "b"])
        #expect(grid.leafCells.map(\.label) == ["ac", "ad", "bc", "bd"])
        h.tap("ace")
        #expect(close(try #require(clickPoint(h.pointer.clicks.first)), CGPoint(x: 1625, y: 400)))
    }

    @Test func portraitDisplaysUseThePortraitSpec() throws {
        var portrait = GridSpec()
        portrait.level1 = GridLevelSpec(columns: 3, rows: 5, keys: "qwertasdfgzxcvb")
        let tall = GridScreen(frame: CGRect(x: 0, y: 0, width: 900, height: 1500), name: "Portrait")
        let h = GridHarness(screens: [tall]) { $0.grid.portraitSpec = portrait }
        h.mode.activate()
        let grid = try #require(h.overlay.lastGrid)
        #expect(grid.level1Cells.count == 15)
        #expect(grid.level1Cells[1].rect == CGRect(x: 300, y: 0, width: 300, height: 300))
    }

    @Test func screenSwitchPicksTheNextDisplaysSpec() throws {
        var custom = GridSpec()
        custom.level1 = GridLevelSpec(columns: 2, rows: 1, keys: "ab")
        let right = GridScreen(frame: CGRect(x: 1500, y: 0, width: 1000, height: 800), name: "Right")
        let h = GridHarness(screens: [GridHarness.screen, right]) {
            $0.grid.displaySpecs = [GridDisplaySpec(displayName: "Right", spec: custom)]
        }
        h.mode.activate()
        #expect(h.overlay.lastGrid?.level1Cells.count == 15)
        h.tap("]")
        let grid = try #require(h.overlay.lastGrid)
        #expect(grid.bounds == right.frame)
        #expect(grid.level1Cells.map(\.label) == ["a", "b"])
        h.tap("[")
        #expect(h.overlay.lastGrid?.bounds == GridHarness.screen.frame)
    }

    @Test func level1ActionLevelLabelsLevel1Cells() throws {
        let h = GridHarness { $0.grid.actionLevel = .level1 }
        h.mode.activate()
        let grid = try #require(h.overlay.lastGrid)
        #expect(grid.leafCells == grid.level1Cells)
        #expect(grid.leafCells.first?.label == "q")
    }

    /// Action level "1 key", arrows, then a level-1 key. With the mouse on the grid the arrows move from the mouse
    /// (GridMode's own anchor), which never reaches the selected point: the key acts at its cell's center. With the
    /// mouse off the grid the arrows go to `GridSelection`, and the key acts where `GridSelection` selects (the plain
    /// cell center once it ignores the level-1 nudge at action level 1, see its tests), so both cases agree.
    @Test func level1KeyActsWhereGridSelectionSelects() throws {
        let qCenter = CGPoint(x: 150, y: 150)
        var reference = GridSelection(
            geometry: GridGeometry(spec: GridConfig().spec(forDisplayName: GridHarness.screen.name, isPortrait: false),
                                   bounds: GridHarness.screen.frame),
            actionLevel: .level1)
        reference.nudge(dx: 24, dy: 0) // ⇧→: nudgeStep 6 × 4
        reference.nudge(dx: 0, dy: 6) // ↓
        guard case let .selected(offGridPoint) = reference.type("q") else {
            Issue.record("expected a selection")
            return
        }
        for (cursor, expected) in [(CGPoint(x: 100, y: 100), qCenter), (CGPoint(x: -500, y: -500), offGridPoint)] {
            let h = GridHarness { $0.grid.actionLevel = .level1 }
            h.pointer.cursorLocation = cursor
            h.mode.activate()
            h.special(KeyCode.arrowRight, [.shift])
            h.special(KeyCode.arrowDown)
            #expect(h.overlay.lastGrid?.virtualCursor != nil, "cursor \(cursor)")
            h.down("q")
            #expect(close(try #require(h.overlay.lastGrid?.virtualCursor), expected), "cursor \(cursor)")
            h.up("q")
            #expect(close(try #require(clickPoint(h.pointer.clicks.first)), expected), "cursor \(cursor)")
        }
    }

    @Test func noDisplayEndsAtOnce() {
        let h = GridHarness(screens: [])
        h.mode.activate()
        #expect(h.finishes == 1)
        #expect(h.overlay.grids.isEmpty)
    }

    @Test func toleratesAppSwitchOnlyWhileContinuousOrDragging() {
        let oneShot = GridHarness()
        oneShot.mode.activate()
        #expect(!oneShot.mode.toleratesAppSwitch)
        let continuous = GridHarness { $0.grid.continuousByDefault = true }
        continuous.mode.activate()
        #expect(continuous.mode.toleratesAppSwitch)
    }
}
