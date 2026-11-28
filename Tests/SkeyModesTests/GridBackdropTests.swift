import AppKit
import Testing
import SkeyCore
@testable import SkeyModes
@testable import SkeyOverlay

// Grid backdrop opacity and label size (GridConfig.backdropOpacity / labelScale): config decoding, what the overlay
// fades and sizes, and that grid mode passes both through. Offscreen only; nothing is shown on screen.

@Suite("Grid backdrop config")
struct GridBackdropConfigTests {
    private func grid(_ json: String) throws -> GridConfig {
        try JSONDecoder().decode(SkeyConfig.self, from: Data(json.utf8)).grid
    }

    @Test func defaultsKeepTheFullLook() throws {
        #expect(GridConfig().backdropOpacity == 1)
        #expect(GridConfig().labelScale == 1)
        let old = try grid(#"{"grid": {"opacity": 0.8}}"#)
        #expect(old.backdropOpacity == 1 && old.labelScale == 1)
    }

    @Test func valuesRoundTripAndOutOfRangeIsClamped() throws {
        var config = SkeyConfig()
        config.grid.backdropOpacity = 0.35
        config.grid.labelScale = 0.8
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(SkeyConfig.self, from: data) == config)

        let high = try grid(#"{"grid": {"backdropOpacity": 3, "labelScale": 9}}"#)
        #expect(high.backdropOpacity == 1 && high.labelScale == 2)
        let low = try grid(#"{"grid": {"backdropOpacity": -1, "labelScale": 0.1}}"#)
        #expect(low.backdropOpacity == 0 && low.labelScale == 0.5)
        let wrong = try grid(#"{"grid": {"backdropOpacity": "half", "labelScale": null, "opacity": 0.7}}"#)
        #expect(wrong.backdropOpacity == 1 && wrong.labelScale == 1 && wrong.opacity == 0.7)
    }
}

@Suite("Grid backdrop overlay")
struct GridBackdropOverlayTests {
    let stage = GridSubgridFixture()
    let scale: CGFloat = 2

    private func regions(_ s: GridOverlayState) -> [(rect: CGRect, color: CGColor)] {
        GridLayout.backdropRegions(s, local: { $0 }, scale: scale)
    }

    private func state(backdrop: CGFloat, subgrid: Bool) -> GridOverlayState {
        var s = stage.beforeKey
        s.backdropOpacity = backdrop
        if !subgrid {
            s.subgridCells = []
            s.highlight = nil
        }
        return s
    }

    @Test func backdropOpacityScalesEveryRegion() {
        for subgrid in [true, false] {
            let full = regions(state(backdrop: 1, subgrid: subgrid))
            let half = regions(state(backdrop: 0.5, subgrid: subgrid))
            #expect(!full.isEmpty)
            #expect(full.count == half.count)
            for (f, h) in zip(full, half) {
                #expect(f.rect == h.rect)
                #expect(abs(h.color.alpha - f.color.alpha * 0.5) < 0.001)
            }
            #expect(regions(state(backdrop: 0, subgrid: subgrid)).isEmpty)
        }
        // A broken value draws the full look.
        #expect(regions(state(backdrop: .nan, subgrid: true)).map(\.color.alpha)
            == regions(state(backdrop: 1, subgrid: true)).map(\.color.alpha))
    }

    @Test func labelSizeFollowsTheScale() {
        // Automatic size kept in 10...22, then scaled.
        #expect(GridOverlayView.labelSize(20, scale: 1, cellHeight: 48) == 20)
        #expect(GridOverlayView.labelSize(30, scale: 1, cellHeight: 80) == 22)
        #expect(GridOverlayView.labelSize(6, scale: 1, cellHeight: 16) == 10)
        #expect(GridOverlayView.labelSize(20, scale: 0.8, cellHeight: 48) == 16)
        #expect(GridOverlayView.labelSize(9.6, scale: 0.5, cellHeight: 16) == 6)
        // Larger labels stay inside the cell (70% of its height), never below the automatic size.
        #expect(GridOverlayView.labelSize(20, scale: 1.5, cellHeight: 48) == 30)
        #expect(GridOverlayView.labelSize(9.6, scale: 1.5, cellHeight: 16) == 11)
        #expect(GridOverlayView.labelSize(9.6, scale: 2, cellHeight: 10) == 10)
        #expect(GridOverlayView.labelSize(20, scale: .nan, cellHeight: 48) == 20)
    }

    @Test func textOutlineOnlyWhenTheChipFades() throws {
        #expect(GridOverlayView.textOutline(backdrop: 1, alpha: 1) == nil)
        #expect(GridOverlayView.textOutline(backdrop: 0.97, alpha: 1) == nil)
        let faint = try #require(GridOverlayView.textOutline(backdrop: 0.6, alpha: 1))
        let none = try #require(GridOverlayView.textOutline(backdrop: 0, alpha: 1))
        #expect(none.alpha > faint.alpha)
        #expect(none.alpha <= 0.85 + 0.001)
        // Dimmed labels (the other leaves at the subgrid stage, non-matching labels) get none.
        #expect(GridOverlayView.textOutline(backdrop: 0, alpha: 0.25) == nil)
    }
}

@Suite("Grid backdrop snapshot")
@MainActor
struct GridBackdropSnapshotTests {
    let stage = GridSubgridFixture()

    private func brightness(_ png: Data, at point: CGPoint, canvas: CGSize) throws -> CGFloat {
        let rep = try #require(NSBitmapImageRep(data: png))
        let sx = CGFloat(rep.pixelsWide) / canvas.width
        let sy = CGFloat(rep.pixelsHigh) / canvas.height
        let c = try #require(rep.colorAt(x: Int(point.x * sx), y: Int(point.y * sy))?.usingColorSpace(.sRGB))
        return (c.redComponent + c.greenComponent + c.blueComponent) / 3
    }

    @Test func lowBackdropShowsTheScreenAroundTheLeafAndUnderTheLabels() throws {
        let screen = stage.bounds
        var full = stage.beforeKey
        full.opacity = 1
        var clear = full
        clear.backdropOpacity = 0
        let fullPNG = try #require(OverlaySnapshot.png(grid: full, screenFrame: screen, background: .white))
        let clearPNG = try #require(OverlaySnapshot.png(grid: clear, screenFrame: screen, background: .white))
        // Outside the leaf: dimmed at full backdrop, the white screen without one.
        let outside = CGPoint(x: stage.leaf.maxX + 12, y: stage.leaf.midY + 3)
        #expect(try brightness(fullPNG, at: outside, canvas: screen.size) < 0.6)
        #expect(try brightness(clearPNG, at: outside, canvas: screen.size) > 0.97)
        // A subcell label's chip beside its glyph: a dark chip at full backdrop, the screen without one.
        // Subcell 2 (top right): away from the cursor marker at the leaf center.
        let cell = stage.subcells[2].rect
        let chipCorner = CGPoint(x: cell.midX - 7, y: cell.midY)
        #expect(try brightness(fullPNG, at: chipCorner, canvas: screen.size) < 0.4)
        #expect(try brightness(clearPNG, at: chipCorner, canvas: screen.size) > 0.9)
    }
}

@MainActor
@Suite struct GridModeBackdropTests {
    @Test func gridModePassesBackdropAndLabelScale() throws {
        let h = GridHarness { config in
            config.grid.backdropOpacity = 0.35
            config.grid.labelScale = 0.8
        }
        h.mode.activate()
        let shown = try #require(h.overlay.lastGrid)
        #expect(abs(shown.backdropOpacity - 0.35) < 0.0001)
        #expect(abs(shown.labelScale - 0.8) < 0.0001)
    }
}
