import AppKit
import Testing
import SkeyCore
@testable import SkeyModes
@testable import SkeyOverlay

// Appearance in the overlays: the default look keeps the old colors, styles change what is painted, and the modes
// pass the configured style through. Offscreen only; nothing is shown on screen.

private func sameColor(_ a: CGColor, _ b: CGColor, tolerance: CGFloat = 0.001) -> Bool {
    guard let x = a.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components,
          let y = b.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components,
          x.count == y.count else { return false }
    return zip(x, y).allSatisfy { abs($0 - $1) <= tolerance }
}

/// sRGB components (0 … 1) of the pixel at `point` (view points, y down) of a snapshot of `canvas`.
private func pixel(_ png: Data, at point: CGPoint, canvas: CGSize) throws -> (r: CGFloat, g: CGFloat, b: CGFloat) {
    let rep = try #require(NSBitmapImageRep(data: png))
    let sx = CGFloat(rep.pixelsWide) / canvas.width
    let sy = CGFloat(rep.pixelsHigh) / canvas.height
    let c = try #require(rep.colorAt(x: Int(point.x * sx), y: Int(point.y * sy))?.usingColorSpace(.sRGB))
    return (c.redComponent, c.greenComponent, c.blueComponent)
}

/// Saturated sRGB colors come back a little off from the snapshot's color space (pure red reads about
/// (1, 0.15, 0)), so the default tolerance only tells clearly different colors apart.
private func near(_ p: (r: CGFloat, g: CGFloat, b: CGFloat), _ c: RGBA, tolerance: CGFloat = 0.22) -> Bool {
    abs(p.r - CGFloat(c.r)) <= tolerance && abs(p.g - CGFloat(c.g)) <= tolerance && abs(p.b - CGFloat(c.b)) <= tolerance
}

/// A grid style that paints only what a test turns on: no tints, plates, text, highlight or casing.
private func bareGrid(line: RGBA = .clear, width: Double = 2) -> GridAppearance {
    var g = GridAppearance.skeyDark
    g.cellColors = []
    g.level1Line = LineAppearance(color: line, width: width)
    g.leafLine = LineAppearance(color: line, width: width)
    g.subgridLine = LineAppearance(color: line, width: width)
    g.subgridDim = .clear
    g.highlightFill = .clear
    g.highlightStroke = .clear
    g.highlightCasing = .clear
    g.chip = ChipAppearance(color: .clear)
    g.label = GridLabelAppearance(text: .clear, accent: .clear, typed: .clear, outline: .none)
    return g
}

@Suite("Appearance: grid regions")
struct AppearanceGridRegionTests {
    let geometry = GridGeometry(spec: GridSpec(), bounds: CGRect(x: 0, y: 0, width: 1500, height: 900))

    private func state(_ style: GridAppearance, backdrop: CGFloat = 1) -> GridOverlayState {
        GridOverlayState(bounds: geometry.bounds, level1Cells: geometry.level1Cells(), leafCells: geometry.leafCells(),
                         backdropOpacity: backdrop, style: style)
    }

    private func regions(_ s: GridOverlayState) -> [(rect: CGRect, color: CGColor)] {
        GridLayout.backdropRegions(s, local: { $0 }, scale: 2)
    }

    @Test func defaultLookKeepsTheOldTwoTones() {
        let r = regions(state(.skeyDark))
        #expect(r.count == 15)
        let toneA = CGColor.hex(0x0B1020, alpha: 0.20), toneB = CGColor.white(1, alpha: 0.06)
        // 5 × 3 level-1 cells, checkerboard: row 0 = A B A B A, row 1 = B A B A B.
        #expect(sameColor(r[0].color, toneA) && sameColor(r[1].color, toneB) && sameColor(r[5].color, toneB))
        #expect(sameColor(r[6].color, toneA))
    }

    @Test func cyclePatternUsesBlocksInReadingOrder() {
        var style = bareGrid()
        style.cellColors = [RGBA(1, 0, 0, 0.5), RGBA(0, 1, 0, 0.5), RGBA(0, 0, 1, 0.5)]
        style.cellPattern = .cycle
        style.cellBlockSize = 2
        let colors = regions(state(style)).map(\.color)
        let red = style.cellColors[0].cgColor, green = style.cellColors[1].cgColor, blue = style.cellColors[2].cgColor
        let expected = [red, red, green, green, blue, blue, red]
        #expect(colors.count == 15)
        #expect(zip(colors, expected).allSatisfy { sameColor($0, $1) })
    }

    @Test func backdropOpacityStillScalesStyleColors() {
        var style = bareGrid()
        style.cellColors = [RGBA(1, 0, 0, 0.8)]
        let half = regions(state(style, backdrop: 0.5))
        #expect(half.allSatisfy { abs($0.color.alpha - 0.4) < 0.002 })
    }

    @Test func clearColorsAddNoRegions() {
        var s = state(bareGrid())
        s.highlight = geometry.level1Cells()[3].rect
        #expect(regions(s).isEmpty)
    }
}

@Suite("Appearance: grid snapshot")
@MainActor
struct AppearanceGridSnapshotTests {
    let geometry = GridGeometry(spec: GridSpec(), bounds: CGRect(x: 0, y: 0, width: 750, height: 450))
    let red = RGBA(1, 0, 0)
    let white = RGBA(1, 1, 1)

    private func png(_ style: GridAppearance, cursor: CGPoint? = nil, action: GridCursorAction = .primary) throws -> Data {
        let s = GridOverlayState(bounds: geometry.bounds, level1Cells: geometry.level1Cells(),
                                 leafCells: geometry.leafCells(), virtualCursor: cursor, opacity: 1, style: style,
                                 cursorAction: action)
        return try #require(OverlaySnapshot.png(grid: s, screenFrame: geometry.bounds, background: .white))
    }

    /// A point on the first level-1 vertical line, halfway between two leaf rows (no vertex there).
    private var onLine: CGPoint {
        let cells = geometry.level1Cells()
        let leaf = geometry.leafCells()[0].rect
        return CGPoint(x: cells[1].rect.minX, y: leaf.midY)
    }

    /// The top-left corner of the second level-1 cell (a vertex of the grid).
    private var vertex: CGPoint { geometry.level1Cells()[1].rect.origin }

    @Test func lineStylesPaintLinesDotsOrNothing() throws {
        var style = bareGrid(line: red)
        let size = geometry.bounds.size
        let lines = try png(style)
        #expect(near(try pixel(lines, at: onLine, canvas: size), red))

        style.lineStyle = .none
        let none = try png(style)
        #expect(near(try pixel(none, at: onLine, canvas: size), white))

        style.lineStyle = .dots
        let dots = try png(style)
        #expect(near(try pixel(dots, at: onLine, canvas: size), white))
        // A grid corner inside the area (the outer edge's corners are cut by the canvas).
        let corner = CGPoint(x: vertex.x, y: geometry.level1Cells()[1].rect.maxY)
        #expect(near(try pixel(dots, at: corner, canvas: size), red))

        style.lineStyle = .crosses
        let crosses = try png(style)
        #expect(near(try pixel(crosses, at: CGPoint(x: corner.x, y: corner.y + 3), canvas: size), red))
        #expect(near(try pixel(crosses, at: onLine, canvas: size), white))
    }

    @Test func zeroWidthHidesThatLevel() throws {
        var style = bareGrid(line: red)
        style.level1Line.width = 0
        style.leafLine.width = 0
        #expect(near(try pixel(try png(style), at: onLine, canvas: geometry.bounds.size), white))
    }

    @Test func cursorTakesTheColorOfThePendingAction() throws {
        var style = bareGrid()
        style.cursor = GridCursorAppearance(radius: 8, casing: .clear, primary: RGBA(1, 0, 0), rightButton: RGBA(0, 0.8, 0),
                                            move: RGBA(0, 0, 1), drag: RGBA(1, 0.5, 0), other: RGBA(0.5, 0, 0.5))
        let leaf = geometry.leafCells()[7].rect
        let p = CGPoint(x: leaf.midX, y: leaf.midY)
        for action in GridCursorAction.allCases {
            let shot = try png(style, cursor: p, action: action)
            // On the ring, right of the center.
            let ring = try pixel(shot, at: CGPoint(x: p.x + 8, y: p.y), canvas: geometry.bounds.size)
            #expect(near(ring, style.cursor.color(for: action)), "\(action)")
        }
    }

    @Test func cursorRadiusScalesTheRing() throws {
        var style = bareGrid()
        style.cursor = GridCursorAppearance(radius: 16, casing: .clear, primary: RGBA(1, 0, 0), rightButton: .clear,
                                            move: .clear, drag: .clear, other: .clear)
        let leaf = geometry.leafCells()[7].rect
        let p = CGPoint(x: leaf.midX, y: leaf.midY)
        let shot = try png(style, cursor: p)
        #expect(near(try pixel(shot, at: CGPoint(x: p.x + 16, y: p.y), canvas: geometry.bounds.size), red))
        #expect(near(try pixel(shot, at: CGPoint(x: p.x + 8, y: p.y + 6), canvas: geometry.bounds.size), white))
    }

    @Test func everyPresetRenders() throws {
        for preset in AppearancePreset.allCases {
            let s = GridOverlayState(bounds: geometry.bounds, level1Cells: geometry.level1Cells(),
                                     leafCells: geometry.leafCells(), typedPrefix: "q",
                                     virtualCursor: CGPoint(x: 40, y: 40), style: AppearanceConfig.preset(preset).grid)
            #expect(OverlaySnapshot.png(grid: s, screenFrame: geometry.bounds, background: .white) != nil, "\(preset)")
        }
    }

    @Test func outlineTurnsLightAroundDarkText() throws {
        let dark = try #require(GridOverlayView.textOutline(backdrop: 0, alpha: 1, text: RGBA(0.05, 0.05, 0.05)))
        let light = try #require(GridOverlayView.textOutline(backdrop: 0, alpha: 1, text: .white(1)))
        #expect((dark.components?.first ?? 0) > 0.9)
        #expect((light.components?.first ?? 1) < 0.1)
    }
}

@Suite("Appearance: hint labels and indicator")
@MainActor
struct AppearanceHintIndicatorTests {
    @Test func pillUsesTheStyleBackground() throws {
        let screen = CGRect(x: 0, y: 0, width: 300, height: 120)
        var style = HintAppearance.theme(.dark)
        style.background = RGBA(1, 0, 0)
        style.shadow = .none
        let state = HintOverlayState(labels: [HintLabelModel(label: "sa", anchor: CGRect(x: 100, y: 50, width: 60, height: 20))],
                                     position: .center, style: style)
        let pill = try #require(OverlaySnapshot.hintPillFrames(state, screenFrame: screen).first ?? nil)
        let shot = try #require(OverlaySnapshot.png(hints: state, screenFrame: screen, background: .white))
        #expect(near(try pixel(shot, at: CGPoint(x: pill.minX + 2, y: pill.midY), canvas: screen.size), RGBA(1, 0, 0)))
    }

    @Test func noStyleMeansTheTheme() {
        let state = HintOverlayState(labels: [], theme: .classic)
        #expect(state.resolvedStyle == .theme(.classic))
    }

    @Test func indicatorUsesItsSizeAndColor() throws {
        let look = FreeIndicatorAppearance(size: 20, offsetX: 30, offsetY: 30, casing: .clear, normal: RGBA(0, 0.8, 0),
                                           buttonDown: .white(0), scrolling: .white(0))
        #expect(CursorIndicatorLayout.viewSize(for: look).width > CursorIndicatorLayout.viewSize.width)
        #expect(CursorIndicatorLayout.viewSize(for: .skeyDefault) == CGSize(width: 34, height: 34))
        let cursor = CGPoint(x: 100, y: 100)
        let screen = CGRect(x: 60, y: 60, width: 160, height: 160)
        let shot = try #require(OverlaySnapshot.png(cursorIndicator: CursorIndicatorState(cursor: cursor, appearance: look),
                                                    screenFrame: screen, drawBackground: { b in
            NSColor.white.setFill()
            b.fill()
        }))
        let center = CursorIndicatorLayout.center(cursor: cursor, screen: screen, appearance: look)
        // 8 pt from the center: inside the 20 pt dot.
        let inside = CGPoint(x: center.x - screen.minX + 8, y: center.y - screen.minY)
        #expect(near(try pixel(shot, at: inside, canvas: screen.size), RGBA(0, 0.8, 0)))
    }
}

@Suite("Appearance: fonts")
@MainActor
struct AppearanceFontTests {
    @Test func installedFamilyAtTheRequestedWeight() {
        let bold = GlyphFont.resolve(FontSpec(family: "Menlo", weight: 700), size: 14)
        #expect(!bold.isFallback)
        #expect(bold.font.familyName == "Menlo")
        #expect(bold.font.fontDescriptor.symbolicTraits.contains(.bold))
        let regular = GlyphFont.resolve(FontSpec(family: "Menlo", weight: 400), size: 14)
        #expect(!regular.font.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test func missingFamilyFallsBackToSFMono() {
        let r = GlyphFont.resolve(FontSpec(family: "No Such Font 4242", weight: 700), size: 14)
        #expect(r.isFallback)
        #expect(r.font.isFixedPitch || r.font.fontDescriptor.symbolicTraits.contains(.monoSpace))
        #expect(!GlyphFont.isAvailable("No Such Font 4242"))
        #expect(GlyphFont.isAvailable("Menlo") && GlyphFont.isAvailable(FontSpec.system))
    }

    @Test func italicUsesTheFaceOrASlant() {
        let menlo = GlyphFont.resolve(FontSpec(family: "Menlo", weight: 400, italic: true), size: 14)
        #expect(menlo.font.fontDescriptor.symbolicTraits.contains(.italic))
        // SF Mono has italics on current systems; either way a font comes back and is not the upright one.
        let mono = GlyphFont.resolve(FontSpec(italic: true), size: 14).font
        let upright = GlyphFont.resolve(FontSpec(), size: 14).font
        #expect(mono != upright)
    }

    @Test func weightsMapToAppKit() {
        #expect(GlyphFont.weight(100) == .ultraLight)
        #expect(GlyphFont.weight(400) == .regular)
        #expect(GlyphFont.weight(700) == .bold)
        #expect(GlyphFont.weight(900) == .black)
    }

    @Test func proportionalFontsLayOutOnTheWidestLabelCharacter() throws {
        let font = GlyphFont(spec: FontSpec(family: FontSpec.system, weight: 400), size: 20)
        let i = try #require(font.glyphs(for: "I"))
        let w = try #require(font.glyphs(for: "W"))
        #expect(font.textWidth(i) < font.textWidth(w))
        #expect(font.textWidth(w) <= font.advance + 0.01)
        #expect(font.width(ofCount: 2) == 2 * font.advance)

        let mono = GlyphFont(spec: FontSpec(), size: 20)
        let glyphs = try #require(mono.glyphs(for: "IW"))
        #expect(abs(mono.textWidth(glyphs) - mono.width(ofCount: 2)) < 0.001)
    }

    @Test func yOffsetShiftsTheBaseline() {
        #expect(GlyphFont(spec: FontSpec(yOffset: 0.1), size: 20).baselineShift == 2)
        #expect(GlyphFont(spec: FontSpec(), size: 20).baselineShift == 0)
    }
}

@MainActor
@Suite struct AppearanceModeTests {
    @Test func gridModePassesTheStyle() throws {
        let h = GridHarness { config in config.appearance = .preset(.pastel) }
        h.mode.activate()
        #expect(try #require(h.overlay.lastGrid).style == .pastel)
    }

    @Test func hintModePassesTheStyle() throws {
        let h = HintHarness { config in config.appearance = .preset(.highContrast) }
        h.mode.activate()
        #expect(try #require(h.overlay.hints.last).style == .highContrast)
    }

    @Test func oldConfigKeepsItsHintTheme() throws {
        let h = HintHarness { config in config.appearance = .legacy(hintTheme: .light) }
        h.mode.activate()
        #expect(try #require(h.overlay.hints.last).resolvedStyle == .theme(.light))
    }
}
