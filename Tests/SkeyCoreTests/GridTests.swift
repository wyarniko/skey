import CoreGraphics
import Testing
@testable import SkeyCore

private let eps: CGFloat = 1e-9

private func approx(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = eps) -> Bool {
    abs(a - b) <= tolerance * max(1, abs(a), abs(b))
}

/// Checks that `cells` (row-major, `columns × rows`) tile `parent` exactly: correct count, inside the
/// parent, outer edges on the parent's edges, shared edges coincide, no overlap, areas sum to the parent.
private func expectTiles(_ cells: [CGRect], _ parent: CGRect, columns: Int, rows: Int,
                         sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(cells.count == columns * rows, sourceLocation: sourceLocation)
    guard cells.count == columns * rows else { return }
    func cell(_ r: Int, _ c: Int) -> CGRect { cells[r * columns + c] }

    for r in 0 ..< rows {
        #expect(cell(r, 0).minX == parent.minX, sourceLocation: sourceLocation)
        #expect(approx(cell(r, columns - 1).maxX, parent.maxX), sourceLocation: sourceLocation)
        for c in 0 ..< columns - 1 {
            #expect(approx(cell(r, c).maxX, cell(r, c + 1).minX), "row \(r) col \(c)", sourceLocation: sourceLocation)
        }
    }
    for c in 0 ..< columns {
        #expect(cell(0, c).minY == parent.minY, sourceLocation: sourceLocation)
        #expect(approx(cell(rows - 1, c).maxY, parent.maxY), sourceLocation: sourceLocation)
        for r in 0 ..< rows - 1 {
            #expect(approx(cell(r, c).maxY, cell(r + 1, c).minY), "row \(r) col \(c)", sourceLocation: sourceLocation)
        }
    }
    // Same column → same x extent; same row → same y extent.
    for r in 0 ..< rows {
        for c in 0 ..< columns {
            #expect(cell(r, c).minX == cell(0, c).minX && cell(r, c).width == cell(0, c).width,
                    sourceLocation: sourceLocation)
            #expect(cell(r, c).minY == cell(r, 0).minY && cell(r, c).height == cell(r, 0).height,
                    sourceLocation: sourceLocation)
        }
    }

    let tol = 1e-6
    var area: CGFloat = 0
    for (i, a) in cells.enumerated() {
        #expect(a.width > 0 && a.height > 0, sourceLocation: sourceLocation)
        #expect(a.minX >= parent.minX - tol && a.maxX <= parent.maxX + tol
                    && a.minY >= parent.minY - tol && a.maxY <= parent.maxY + tol,
                "cell \(i) inside", sourceLocation: sourceLocation)
        area += a.width * a.height
        for b in cells[(i + 1)...] {
            let overlapW = min(a.maxX, b.maxX) - max(a.minX, b.minX)
            let overlapH = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            if overlapW > tol && overlapH > tol {
                Issue.record("cells overlap: \(a) \(b)", sourceLocation: sourceLocation)
            }
        }
    }
    #expect(approx(area, parent.width * parent.height, 1e-9), "area sum", sourceLocation: sourceLocation)
}

@Suite("GridGeometry")
struct GridGeometryTests {
    static let boundsList: [CGRect] = [
        CGRect(x: 12.5, y: 30, width: 1511, height: 981.5),
        CGRect(x: -1920, y: -200, width: 1920, height: 1080), // second screen left of the primary one
        CGRect(x: 0, y: 0, width: 1512, height: 982),
        CGRect(x: 1512, y: 0.25, width: 2560.5, height: 1439.75),
    ]

    @Test(arguments: boundsList)
    func cellsTileBoundsExactly(bounds: CGRect) {
        let g = GridGeometry(spec: GridSpec(), bounds: bounds)
        let level1 = g.level1Cells()
        expectTiles(level1.map(\.rect), bounds, columns: 5, rows: 3)
        for i in level1.indices {
            let leaves = g.level2Cells(inLevel1: i)
            expectTiles(leaves.map(\.rect), level1[i].rect, columns: 5, rows: 3)
            for leaf in [leaves.first!, leaves.last!] {
                expectTiles(g.subgridCells(in: leaf.rect).map(\.rect), leaf.rect, columns: 3, rows: 3)
            }
        }
        // All 225 leaves tile the whole bounds too.
        let leaves = g.leafCells().map(\.rect)
        #expect(leaves.count == 225)
        let area = leaves.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        #expect(approx(area, bounds.width * bounds.height))
    }

    @Test func rowZeroIsAtMinYAndKeysAreRowMajor() {
        let bounds = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let g = GridGeometry(spec: GridSpec(), bounds: bounds)
        let cells = g.level1Cells()
        #expect(cells[0].rect == CGRect(x: -1920, y: -200, width: 384, height: 360))
        #expect(cells[0].label == "q")
        // "s" is key 6 → row 1, column 1.
        #expect(cells[6].label == "s")
        #expect(cells[6].rect == CGRect(x: -1536, y: 160, width: 384, height: 360))
        #expect(cells[14].label == "b")
        #expect(cells[14].rect.maxX == bounds.maxX && cells[14].rect.maxY == bounds.maxY)
        #expect(cells.map(\.index) == Array(0 ..< 15))
    }

    @Test func labels() {
        let g = GridGeometry(spec: GridSpec(), bounds: CGRect(x: 12.5, y: 30, width: 1511, height: 981.5))
        #expect(g.level1Cells().map(\.label).joined() == "qwertasdfgzxcvb")
        let q = g.level2Cells(inLevel1: 0)
        #expect(q.map(\.label) == "yuiophjkl;nm,./".map { "q" + String($0) })
        #expect(q.map(\.index) == Array(0 ..< 15))
        #expect(g.level2Cells(inLevel1: 1).first?.label == "wy")

        let leaves = g.leafCells()
        #expect(leaves.count == 225)
        #expect(Set(leaves.map(\.label)).count == 225)
        #expect(leaves.allSatisfy { $0.label.count == 2 })
        #expect(leaves[0].label == "qy" && leaves[14].label == "q/" && leaves[15].label == "wy")
        #expect(leaves.last?.label == "b/")

        let sub = g.subgridCells(in: leaves[0].rect)
        #expect(sub.map(\.label).joined() == "wersdfxcv")
        #expect(sub.map(\.index) == Array(0 ..< 9))
    }

    @Test func keyLookup() {
        let g = GridGeometry(spec: GridSpec(), bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(g.level1Index(forKey: "q") == 0)
        #expect(g.level1Index(forKey: "Q") == 0)
        #expect(g.level1Index(forKey: "b") == 14)
        #expect(g.level1Index(forKey: "y") == nil)
        #expect(g.level2Index(forKey: ";") == 9)
        #expect(g.level2Index(forKey: "/") == 14)
        #expect(g.level2Index(forKey: "q") == nil)
        #expect(g.subgridIndex(forKey: "v") == 8)
        #expect(g.subgridIndex(forKey: "a") == nil)
    }

    @Test func subgridOfArbitraryRect() {
        let g = GridGeometry(spec: GridSpec(), bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        let rect = CGRect(x: -333.3, y: 17.7, width: 101.1, height: 65.5)
        let cells = g.subgridCells(in: rect)
        expectTiles(cells.map(\.rect), rect, columns: 3, rows: 3)
        #expect(cells[4].label == "d")
        #expect(approx(cells[4].rect.midX, rect.midX, 1e-9) && approx(cells[4].rect.midY, rect.midY, 1e-9))
    }

    @Test func outOfRangeAndInvalidSpecs() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let g = GridGeometry(spec: GridSpec(), bounds: bounds)
        #expect(g.level2Cells(inLevel1: -1).isEmpty)
        #expect(g.level2Cells(inLevel1: 15).isEmpty)

        var spec = GridSpec()
        spec.level1 = GridLevelSpec(columns: 0, rows: 3, keys: "abc")
        #expect(GridGeometry(spec: spec, bounds: bounds).level1Cells().isEmpty)
        #expect(GridGeometry(spec: spec, bounds: bounds).leafCells().isEmpty)

        // Too few keys: cells still tile, missing keys get empty labels.
        spec.level1 = GridLevelSpec(columns: 2, rows: 2, keys: "ab")
        let cells = GridGeometry(spec: spec, bounds: bounds).level1Cells()
        expectTiles(cells.map(\.rect), bounds, columns: 2, rows: 2)
        #expect(cells.map(\.label) == ["a", "b", "", ""])
        #expect(GridGeometry(spec: spec, bounds: bounds).level2Cells(inLevel1: 3).allSatisfy { $0.label.isEmpty })

        // Absurd sizes do not crash or allocate.
        spec.level1 = GridLevelSpec(columns: Int.max, rows: 2, keys: "ab")
        #expect(GridGeometry(spec: spec, bounds: bounds).level1Cells().isEmpty)
        spec.level1 = GridLevelSpec(columns: -4, rows: 2, keys: "ab")
        #expect(GridGeometry(spec: spec, bounds: bounds).level1Cells().isEmpty)
    }
}

@Suite("GridSelection")
struct GridSelectionTests {
    let bounds = CGRect(x: 12.5, y: 30, width: 1511, height: 981.5)
    var geometry: GridGeometry { GridGeometry(spec: GridSpec(), bounds: bounds) }

    @Test func fullPathToSelectedPoint() {
        let g = geometry
        var s = GridSelection(geometry: g)
        #expect(s.stage == .level1)
        #expect(s.currentRect == bounds)
        #expect(s.typedPrefix == "")
        #expect(s.virtualCursor == CGPoint(x: bounds.midX, y: bounds.midY))

        #expect(s.type("w") == .advanced)
        #expect(s.stage == .level2(level1: 1))
        #expect(s.currentRect == g.level1Cells()[1].rect)
        #expect(s.typedPrefix == "w")

        #expect(s.type("u") == .advanced)
        #expect(s.stage == .subgrid(level1: 1, level2: 1))
        let leaf = g.level2Cells(inLevel1: 1)[1]
        #expect(leaf.label == "wu")
        #expect(s.currentRect == leaf.rect)
        #expect(s.typedPrefix == "wu")
        #expect(s.virtualCursor == CGPoint(x: leaf.rect.midX, y: leaf.rect.midY))

        let sub = g.subgridCells(in: leaf.rect)[3] // "s": row 1, column 0
        #expect(s.type("s") == .selected(CGPoint(x: sub.rect.midX, y: sub.rect.midY)))
        // Selecting does not change the stage; the caller resets or finishes.
        #expect(s.stage == .subgrid(level1: 1, level2: 1))
        s.reset()
        #expect(s.stage == .level1 && s.nudge == .zero)
    }

    @Test func keysAreCaseInsensitive() {
        var s = GridSelection(geometry: geometry)
        #expect(s.type("B") == .advanced)
        #expect(s.type("/") == .advanced)
        #expect(s.typedPrefix == "b/")
        if case .selected = s.type("V") {} else { Issue.record("expected .selected") }
    }

    @Test func ignoredKeysChangeNothing() {
        var s = GridSelection(geometry: geometry)
        #expect(s.type("y") == .ignored) // level-2 key at level 1
        #expect(s.type("") == .ignored)
        #expect(s.type("qw") == .ignored)
        #expect(s.type("1") == .ignored)
        #expect(s.stage == .level1)

        _ = s.type("q")
        s.nudge(dx: 2, dy: 2)
        #expect(s.type("q") == .ignored) // level-1 key at level 2
        #expect(s.stage == .level2(level1: 0))
        #expect(approx(s.nudge.dx, 2) && approx(s.nudge.dy, 2))

        _ = s.type("y")
        #expect(s.type("y") == .ignored) // level-2 key at the subgrid stage
        #expect(s.type("a") == .ignored)
        #expect(s.stage == .subgrid(level1: 0, level2: 0))
    }

    @Test func undoAtEachStage() {
        var s = GridSelection(geometry: geometry)
        s.undo()
        #expect(s.stage == .level1)

        _ = s.type("e")
        _ = s.type("k")
        s.nudge(dx: 3, dy: 3)
        #expect(s.nudge != .zero)
        s.undo()
        #expect(s.stage == .level2(level1: 2))
        #expect(s.nudge == .zero)
        #expect(s.typedPrefix == "e")
        s.nudge(dx: -1, dy: 0)
        s.undo()
        #expect(s.stage == .level1)
        #expect(s.nudge == .zero)
        #expect(s.typedPrefix == "")
        s.undo()
        #expect(s.stage == .level1)
        // After undo the path can be typed again.
        #expect(s.type("e") == .advanced)
    }

    @Test func nudgeMovesAndClampsToBounds() {
        let b = CGRect(x: 0, y: 0, width: 1000, height: 800)
        var s = GridSelection(geometry: GridGeometry(spec: GridSpec(), bounds: b))
        s.nudge(dx: 10, dy: -5)
        #expect(s.virtualCursor == CGPoint(x: 510, y: 395))
        s.nudge(dx: 10_000, dy: 10_000)
        #expect(s.virtualCursor == CGPoint(x: 999, y: 799)) // stays on the screen: maxX/maxY - 1
        // The stored nudge is clamped, so moving back works immediately.
        s.nudge(dx: -10, dy: 0)
        #expect(s.virtualCursor == CGPoint(x: 989, y: 799))
        s.nudge(dx: -1e6, dy: -1e6)
        #expect(s.virtualCursor == CGPoint(x: 0, y: 0))

        // Nudge resets when the stage changes.
        #expect(s.type("q") == .advanced)
        #expect(s.nudge == .zero)
        let cell = s.currentRect
        #expect(s.virtualCursor == CGPoint(x: cell.midX, y: cell.midY))
    }

    @Test func nudgeAppliesToSelectedPoint() {
        let b = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let g = GridGeometry(spec: GridSpec(), bounds: b)
        var s = GridSelection(geometry: g)
        _ = s.type("t") // top-right level-1 cell
        _ = s.type("p") // top-right leaf
        s.nudge(dx: 3, dy: 4)
        let leaf = s.currentRect
        let sub = g.subgridCells(in: leaf)[0]
        guard case let .selected(p) = s.type("w") else { Issue.record("expected .selected"); return }
        #expect(approx(p.x, sub.rect.midX + 3) && approx(p.y, sub.rect.midY + 4))

        // Far nudge in the corner leaf: the selected point is clamped to the bounds.
        s.nudge(dx: 500, dy: -500)
        #expect(s.type("r") == .selected(CGPoint(x: b.maxX - 1, y: b.minY)))
    }

    @Test func typedPrefixMatchesLeafLabels() {
        let g = geometry
        var s = GridSelection(geometry: g)
        _ = s.type("z")
        let matching = g.leafCells().filter { $0.label.hasPrefix(s.typedPrefix) }
        #expect(matching.count == 15)
        _ = s.type(",")
        #expect(g.leafCells().filter { $0.label.hasPrefix(s.typedPrefix) }.map(\.label) == ["z,"])
    }
}
