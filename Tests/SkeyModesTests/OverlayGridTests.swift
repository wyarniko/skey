import AppKit
import Testing
import SkeyCore
@testable import SkeyOverlay

// Grid overlay layout at the subgrid stage, with and without the subgrid key held (held-key nudges: grid mode then
// passes the selected subcell as `highlight`). Pure layout plus an offscreen snapshot; nothing is shown on screen.

/// The states grid mode builds at the subgrid stage on a default grid: before the subgrid key, and with it held.
struct GridSubgridFixture {
    let bounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let geometry: GridGeometry
    let leaf: CGRect
    let subcells: [GridCell]
    /// The subgrid key held: subcell 0 (top left).
    let held: CGRect

    init() {
        geometry = GridGeometry(spec: GridSpec(), bounds: bounds)
        leaf = geometry.level2Cells(inLevel1: 6)[7].rect
        subcells = geometry.subgridCells(in: leaf)
        held = subcells[0].rect
    }

    /// GridMode.redraw at `.subgrid`: highlight = the leaf, cursor at its center.
    var beforeKey: GridOverlayState {
        GridOverlayState(bounds: bounds, level1Cells: geometry.level1Cells(), leafCells: geometry.leafCells(),
                         subgridCells: subcells, highlight: leaf, typedPrefix: "sk",
                         virtualCursor: CGPoint(x: leaf.midX, y: leaf.midY))
    }

    /// The subgrid key held: highlight = `GridSelection.lastSelectedCell` (the subcell), cursor at its point.
    var keyHeld: GridOverlayState {
        var s = beforeKey
        s.highlight = held
        s.virtualCursor = CGPoint(x: held.midX, y: held.midY)
        return s
    }
}

@Suite("Grid overlay subgrid stage")
struct GridOverlaySubgridTests {
    let stage = GridSubgridFixture()
    let scale: CGFloat = 2

    func layout(_ s: GridOverlayState) -> GridLayout { GridLayout(s, local: { $0 }, scale: scale) }
    func regions(_ s: GridOverlayState) -> [(rect: CGRect, color: CGColor)] {
        GridLayout.backdropRegions(s, local: { $0 }, scale: scale)
    }

    @Test func heldSubgridKeyKeepsTheLeafSelected() {
        let before = layout(stage.beforeKey)
        let held = layout(stage.keyHeld)
        #expect(before.inSubgrid && held.inSubgrid)
        #expect(before.highlight == Draw.snap(stage.leaf, scale: scale))
        #expect(held.highlight == before.highlight)
        #expect(before.selectedSubcell == nil)
        #expect(held.selectedSubcell == Draw.snap(stage.held, scale: scale))
    }

    @Test func heldSubgridKeyDimsOnlyOutsideTheLeaf() throws {
        let leaf = Draw.snap(stage.leaf, scale: scale)
        let held = regions(stage.keyHeld)
        // Nothing dims the leaf: its other subcells stay visible around the held one.
        let dims = held.filter { $0.color == CGColor.hex(0x05070D, alpha: 0.62) }
        #expect(dims.count == 4)
        #expect(dims.allSatisfy { $0.rect.intersection(leaf.insetBy(dx: 0.5, dy: 0.5)).isNull })
        // The same regions as before the key, plus a second accent layer on the held subcell.
        let before = regions(stage.beforeKey)
        #expect(held.count == before.count + 1)
        for (a, b) in zip(before, held) {
            #expect(a.rect == b.rect)
            #expect(a.color == b.color)
        }
        let last = try #require(held.last)
        #expect(last.rect == Draw.snap(stage.held, scale: scale))
        #expect(last.color == CGColor.hex(0x0A84FF, alpha: 0.14))
        #expect(held.contains { $0.rect == leaf && $0.color == CGColor.hex(0x0A84FF, alpha: 0.14) })
    }

    @Test func otherStagesUseTheHighlightAsGiven() {
        // Level 2 (or a leaf key held with `actionLevel` .level2): no subgrid, the highlight is drawn as is.
        var s = stage.beforeKey
        s.subgridCells = []
        s.highlight = stage.held
        let l = layout(s)
        #expect(!l.inSubgrid)
        #expect(l.highlight == Draw.snap(stage.held, scale: scale))
        #expect(l.selectedSubcell == nil)
        // A highlight outside the leaf is no subcell: the leaf alone is selected.
        var stray = stage.beforeKey
        stray.highlight = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(layout(stray).selectedSubcell == nil)
        #expect(layout(stray).highlight == Draw.snap(stage.leaf, scale: scale))
    }

    @Test func subcellTest() {
        let leaf = CGRect(x: 100, y: 100, width: 60, height: 90)
        #expect(GridLayout.isSubcell(CGRect(x: 100, y: 100, width: 20, height: 30), of: leaf))
        #expect(GridLayout.isSubcell(CGRect(x: 140, y: 160, width: 20.2, height: 30.3), of: leaf))
        #expect(!GridLayout.isSubcell(leaf, of: leaf))
        #expect(!GridLayout.isSubcell(CGRect(x: 90, y: 100, width: 20, height: 30), of: leaf))
    }
}

@Suite("Grid overlay subgrid snapshot")
@MainActor
struct GridOverlaySubgridSnapshotTests {
    let stage = GridSubgridFixture()

    /// sRGB brightness (0 … 1) of the pixel at `point` (view points, y down).
    private func brightness(_ rep: NSBitmapImageRep, at point: CGPoint, canvas: CGSize) -> CGFloat? {
        let sx = CGFloat(rep.pixelsWide) / canvas.width
        let sy = CGFloat(rep.pixelsHigh) / canvas.height
        guard let c = rep.colorAt(x: Int(point.x * sx), y: Int(point.y * sy))?.usingColorSpace(.sRGB) else { return nil }
        return (c.redComponent + c.greenComponent + c.blueComponent) / 3
    }

    @Test func heldSubgridKeyLeavesTheOtherSubcellsUndimmed() throws {
        let screen = stage.bounds
        let before = try #require(OverlaySnapshot.png(grid: stage.beforeKey, screenFrame: screen, background: .white))
        let held = try #require(OverlaySnapshot.png(grid: stage.keyHeld, screenFrame: screen, background: .white))
        let beforeRep = try #require(NSBitmapImageRep(data: before))
        let heldRep = try #require(NSBitmapImageRep(data: held))
        // Bottom-right subcell, just below its top edge line: no label chip, no cursor, no grid line there.
        let other = stage.subcells[8].rect
        let inLeaf = CGPoint(x: other.midX, y: other.minY + 4)
        let outside = CGPoint(x: stage.leaf.maxX + 12, y: stage.leaf.midY + 3)
        let b = try #require(brightness(beforeRep, at: inLeaf, canvas: screen.size))
        let h = try #require(brightness(heldRep, at: inLeaf, canvas: screen.size))
        let dimmed = try #require(brightness(heldRep, at: outside, canvas: screen.size))
        #expect(b > 0.8)
        #expect(abs(h - b) < 0.02)
        #expect(dimmed < 0.6)
        // The held subcell carries a second accent layer: bluer, so darker on white, than its neighbors.
        let heldInside = try #require(brightness(heldRep, at: CGPoint(x: stage.held.midX, y: stage.held.minY + 5),
                                                 canvas: screen.size))
        #expect(heldInside < h)
        #expect(heldInside > 0.6)
    }
}
