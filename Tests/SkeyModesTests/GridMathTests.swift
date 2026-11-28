import CoreGraphics
import Foundation
import Testing
import SkeyCore
@testable import SkeyModes

@Suite struct GridMathTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1500, height: 900)

    @Test func arrowVectorsAreYDown() {
        #expect(GridMath.arrowVector(.arrowLeft) == CGVector(dx: -1, dy: 0))
        #expect(GridMath.arrowVector(.arrowRight) == CGVector(dx: 1, dy: 0))
        #expect(GridMath.arrowVector(.arrowUp) == CGVector(dx: 0, dy: -1))
        #expect(GridMath.arrowVector(.arrowDown) == CGVector(dx: 0, dy: 1))
        #expect(GridMath.arrowVector(.space) == nil)
        #expect(GridMath.arrowVector(nil) == nil)
    }

    @Test func clampKeepsThePointOnTheScreen() {
        #expect(GridMath.clamp(CGPoint(x: -5, y: 2000), to: bounds) == CGPoint(x: 0, y: 899))
        #expect(GridMath.clamp(CGPoint(x: 1500, y: -1), to: bounds) == CGPoint(x: 1499, y: 0))
        #expect(GridMath.clamp(CGPoint(x: 10, y: 20), to: bounds) == CGPoint(x: 10, y: 20))
        let offset = CGRect(x: 1500, y: -200, width: 800, height: 600)
        #expect(GridMath.clamp(.zero, to: offset) == CGPoint(x: 1500, y: 0))
        #expect(GridMath.clamp(CGPoint(x: 5, y: 5), to: .zero) == .zero)
    }

    @Test func activeKeysFollowTheActionLevel() {
        let spec = GridSpec()
        #expect(GridMath.activeKeys(spec: spec, actionLevel: .level1) == Set(spec.level1.keyList))
        #expect(GridMath.activeKeys(spec: spec, actionLevel: .level2)
            == Set(spec.level1.keyList + spec.level2.keyList))
        #expect(GridMath.activeKeys(spec: spec, actionLevel: .subgrid)
            == Set(spec.level1.keyList + spec.level2.keyList + spec.subgrid.keyList))
    }

    @Test func bracketsSwitchScreensUnlessALevelUsesThem() {
        var spec = GridSpec()
        spec.subgrid = GridLevelSpec(columns: 3, rows: 3, keys: "wersdfxc]")
        #expect(GridMath.activeKeys(spec: spec, actionLevel: .subgrid).contains("]"))
        // With no subgrid stage the subgrid keys are free again.
        #expect(!GridMath.activeKeys(spec: spec, actionLevel: .level2).contains("]"))
    }

    @Test func overlayCellsPerActionLevel() {
        let geometry = GridGeometry(spec: GridSpec(), bounds: bounds)
        let one = GridMath.overlayCells(geometry: geometry, actionLevel: .level1)
        #expect(one.level1.count == 15)
        #expect(one.leaves == one.level1)
        #expect(one.leaves.map(\.label).joined() == "qwertasdfgzxcvb")
        for level in [GridActionLevel.level2, .subgrid] {
            let cells = GridMath.overlayCells(geometry: geometry, actionLevel: level)
            #expect(cells.leaves.count == 225)
            #expect(cells.leaves.first?.label == "qy")
        }
    }

    @Test func cellSelectedByAKey() throws {
        let geometry = GridGeometry(spec: GridSpec(), bounds: bounds)
        #expect(GridMath.cell(selectedBy: "w", at: .level1, geometry: geometry)
            == CGRect(x: 300, y: 0, width: 300, height: 300))
        #expect(GridMath.cell(selectedBy: "u", at: .level2(level1: 1), geometry: geometry)
            == CGRect(x: 360, y: 0, width: 60, height: 100))
        let sub = try #require(GridMath.cell(selectedBy: "e", at: .subgrid(level1: 0, level2: 0), geometry: geometry))
        #expect(sub.minX == 20 && sub.width == 20 && sub.minY == 0)
        #expect(GridMath.cell(selectedBy: "1", at: .level1, geometry: geometry) == nil)
        #expect(GridMath.cell(selectedBy: "q", at: .level2(level1: 99), geometry: geometry) == nil)
    }

    @Test func screenIndexWraps() {
        let a = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let b = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let c = CGRect(x: 1500, y: 0, width: 800, height: 600)
        let frames = [a, b, c]
        #expect(GridMath.screenIndex(from: b, by: 1, in: frames) == 2)
        #expect(GridMath.screenIndex(from: c, by: 1, in: frames) == 0)
        #expect(GridMath.screenIndex(from: a, by: -1, in: frames) == 2)
        // A display whose frame changed slightly: found by its center.
        #expect(GridMath.screenIndex(from: CGRect(x: 0, y: 0, width: 1400, height: 900), by: -1, in: frames) == 0)
        #expect(GridMath.screenIndex(from: b, by: 1, in: [b]) == nil)
    }
}

@Suite struct GridHeldNudgeTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1500, height: 900)
    private let cell = CGRect(x: 100, y: 200, width: 40, height: 20)

    @Test func stepIsAFractionOfTheCell() {
        #expect(GridHeldNudge.step(cell: cell, nudgesPerCell: 4) == CGSize(width: 10, height: 5))
        #expect(GridHeldNudge.step(cell: cell, nudgesPerCell: 1) == CGSize(width: 40, height: 20))
        // Invalid counts behave like 1.
        #expect(GridHeldNudge.step(cell: cell, nudgesPerCell: 0) == CGSize(width: 40, height: 20))
        #expect(GridHeldNudge.step(cell: cell, nudgesPerCell: -3) == CGSize(width: 40, height: 20))
    }

    @Test func nudgeMovesAndClamps() {
        var held = GridHeldNudge(keyCode: KeyCode.w, point: CGPoint(x: 120, y: 210), modifiers: [.shift], cell: cell)
        held.nudge(.arrowRight, nudgesPerCell: 4, bounds: bounds)
        held.nudge(.arrowDown, nudgesPerCell: 4, bounds: bounds)
        #expect(held.point == CGPoint(x: 130, y: 215))
        held.nudge(.arrowLeft, nudgesPerCell: 2, bounds: bounds)
        held.nudge(.arrowUp, nudgesPerCell: 2, bounds: bounds)
        #expect(held.point == CGPoint(x: 110, y: 205))
        held.nudge(.space, nudgesPerCell: 4, bounds: bounds)
        #expect(held.point == CGPoint(x: 110, y: 205))
        for _ in 0 ..< 100 { held.nudge(.arrowUp, nudgesPerCell: 1, bounds: bounds) }
        #expect(held.point.y == 0)
        #expect(held.modifiers == [.shift])
        #expect(held.keyCode == KeyCode.w)
    }
}
