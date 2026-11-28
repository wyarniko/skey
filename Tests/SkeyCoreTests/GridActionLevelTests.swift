import CoreGraphics
import Testing
@testable import SkeyCore

private let bounds = CGRect(x: 0, y: 0, width: 1500, height: 900)

private func selection(_ level: GridActionLevel) -> GridSelection {
    GridSelection(geometry: GridGeometry(spec: GridSpec(), bounds: bounds), actionLevel: level)
}

private func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

@Suite("Grid action levels")
struct GridActionLevelTests {
    @Test func defaultIsTheSubgrid() {
        let s = GridSelection(geometry: GridGeometry(spec: GridSpec(), bounds: bounds))
        #expect(s.actionLevel == .subgrid)
        #expect(s.lastSelectedCell == nil)
    }

    @Test func levelOneActsOnTheFirstKey() {
        var s = selection(.level1)
        let cells = s.geometry.level1Cells()
        #expect(s.type("q") == .selected(center(cells[0].rect)))
        #expect(s.stage == .level1)
        #expect(s.lastSelectedCell == cells[0].rect)
        #expect(s.type("B") == .selected(center(cells[14].rect)))
        #expect(s.lastSelectedCell == cells[14].rect)
        #expect(s.type("y") == .ignored)                 // a level-2 key
        #expect(s.lastSelectedCell == cells[14].rect)
        #expect(s.stage == .level1)
    }

    @Test func levelTwoActsOnTheSecondKey() {
        var s = selection(.level2)
        #expect(s.type("w") == .advanced)
        #expect(s.stage == .level2(level1: 1))
        #expect(s.lastSelectedCell == nil)
        let leaves = s.geometry.level2Cells(inLevel1: 1)
        #expect(s.type("y") == .selected(center(leaves[0].rect)))
        #expect(s.stage == .level2(level1: 1))           // unchanged: the caller resets or finishes
        #expect(s.lastSelectedCell == leaves[0].rect)
        #expect(s.type("/") == .selected(center(leaves[14].rect)))
        #expect(s.lastSelectedCell == leaves[14].rect)
        #expect(s.type("1") == .ignored)
        // No subgrid stage.
        #expect(s.stage == .level2(level1: 1))
    }

    @Test func subgridRecordsTheSubcell() {
        var s = selection(.subgrid)
        #expect(s.type("q") == .advanced)
        #expect(s.type("y") == .advanced)
        #expect(s.lastSelectedCell == nil)
        let leaf = s.geometry.level2Cells(inLevel1: 0)[0].rect
        let sub = s.geometry.subgridCells(in: leaf)
        #expect(s.type("d") == .selected(center(sub[4].rect)))   // "wersdfxcv": d is the middle
        #expect(s.lastSelectedCell == sub[4].rect)
        #expect(s.stage == .subgrid(level1: 0, level2: 0))
    }

    @Test func levelOneKeyIgnoresTheLevelOneNudge() {
        // The level-1 nudge moved the virtual cursor from the screen center (grid mode does this when the mouse
        // is off the grid); a level-1 key acts at its cell's center, as when grid mode anchors at the mouse.
        var s = selection(.level1)
        s.nudge(dx: 120, dy: -5)
        let cell = s.geometry.level1Cells()[0].rect
        #expect(s.type("q") == .selected(center(cell)))
        #expect(s.lastSelectedCell == cell)
        #expect(s.stage == .level1)
        // Other action levels: the level-1 nudge is dropped when the stage changes (v0.1).
        var l2 = selection(.level2)
        l2.nudge(dx: 120, dy: -5)
        #expect(l2.type("q") == .advanced)
        #expect(l2.nudge == .zero)
        #expect(l2.type("y") == .selected(center(l2.geometry.level2Cells(inLevel1: 0)[0].rect)))
    }

    @Test func nudgeAppliesToTheSelectedPoint() {
        var s = selection(.level2)
        _ = s.type("w")
        s.nudge(dx: 10, dy: -5)
        let chosen = s.geometry.level2Cells(inLevel1: 1)[6].rect
        #expect(s.type("j") == .selected(CGPoint(x: chosen.midX + 10, y: chosen.midY - 5)))
        #expect(s.lastSelectedCell == chosen)          // the cell itself, without the nudge

        var sub = selection(.subgrid)
        _ = sub.type("q")
        _ = sub.type("y")
        sub.nudge(dx: 3, dy: 4)
        let subcell = sub.geometry.subgridCells(in: sub.geometry.level2Cells(inLevel1: 0)[0].rect)[0].rect
        #expect(sub.type("w") == .selected(CGPoint(x: subcell.midX + 3, y: subcell.midY + 4)))

        var l2 = selection(.level2)
        _ = l2.type("q")
        l2.nudge(dx: -1000, dy: 0)                     // clamped to the bounds
        let leaf = l2.geometry.level2Cells(inLevel1: 0)[0].rect
        guard case let .selected(p) = l2.type("y") else {
            Issue.record("expected a selection")
            return
        }
        #expect(p.x >= bounds.minX && p.x < leaf.midX)
        #expect(p.y == leaf.midY)
    }

    @Test func lastSelectedCellSurvivesUndoAndReset() {
        var s = selection(.level2)
        _ = s.type("e")
        _ = s.type("k")
        let cell = s.lastSelectedCell
        #expect(cell != nil)
        s.undo()
        #expect(s.stage == .level1)
        #expect(s.lastSelectedCell == cell)
        s.reset()
        #expect(s.lastSelectedCell == cell)
    }

    @Test func undoAndAdvanceAtLevelTwo() {
        var s = selection(.level2)
        _ = s.type("t")
        s.undo()
        #expect(s.stage == .level1)
        #expect(s.type("g") == .advanced)
        #expect(s.typedPrefix == "g")
        #expect(s.currentRect == s.geometry.level1Cells()[9].rect)
    }

    @Test func invalidSpecCellsAreIgnored() {
        var spec = GridSpec()
        spec.level1 = GridLevelSpec(columns: 0, rows: 3, keys: "qwe")
        var s = GridSelection(geometry: GridGeometry(spec: spec, bounds: bounds), actionLevel: .level1)
        #expect(s.type("q") == .ignored)
        #expect(s.lastSelectedCell == nil)
    }
}
