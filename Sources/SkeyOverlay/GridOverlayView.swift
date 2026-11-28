import AppKit
import SkeyCore

// Grid overlay.
//
// Large translucent areas (two-tone cell tints, the highlight fill, the strong dim of the subgrid stage)
// are "backdrop regions". On screen they are layer-backed solid views composited by the window server, so
// a redraw never blends millions of pixels on the CPU; only lines, labels and markers are drawn in
// `GridOverlayView.draw(_:)`. Offscreen snapshots paint the same regions with Core Graphics first.

/// `GridAppearance` as Core Graphics colors, built once per style. Clear colors are nil: that part is not drawn.
struct GridPalette {
    let style: GridAppearance
    let cellColors: [CGColor?]
    let level1Line: CGColor?
    let level1Casing: CGColor?
    let leafLine: CGColor?
    let leafCasing: CGColor?
    let subgridLine: CGColor?
    let subgridCasing: CGColor?
    let subgridDim: CGColor?
    let subgridText: CGColor
    let highlightFill: CGColor?
    let highlightStroke: CGColor?
    let highlightCasing: CGColor?
    let labelText: CGColor
    let accent: CGColor
    let typed: CGColor
    let chip: CGColor?
    let chipBorder: CGColor?
    let shadow: CGColor?
    let cursorCasing: CGColor?
    let cursor: [GridCursorAction: CGColor]
    let dragOrigin: CGColor

    init(_ style: GridAppearance) {
        func visible(_ c: RGBA) -> CGColor? { c.isClear ? nil : c.cgColor }
        func line(_ l: LineAppearance) -> CGColor? { l.width > 0 ? visible(l.color) : nil }
        func casing(_ l: LineAppearance) -> CGColor? { l.casingWidth > 0 ? visible(l.casing) : nil }
        self.style = style
        cellColors = style.cellColors.map(visible)
        level1Line = line(style.level1Line)
        level1Casing = casing(style.level1Line)
        leafLine = line(style.leafLine)
        leafCasing = casing(style.leafLine)
        subgridLine = line(style.subgridLine)
        subgridCasing = casing(style.subgridLine)
        subgridDim = visible(style.subgridDim)
        subgridText = style.subgridText.cgColor
        highlightFill = visible(style.highlightFill)
        highlightStroke = visible(style.highlightStroke)
        highlightCasing = visible(style.highlightCasing)
        labelText = style.label.text.cgColor
        accent = style.label.accent.cgColor
        typed = style.label.typed.cgColor
        chip = visible(style.chip.color)
        chipBorder = visible(style.chip.border)
        shadow = style.label.shadow.isVisible ? style.label.shadow.color.cgColor : nil
        cursorCasing = visible(style.cursor.casing)
        cursor = Dictionary(uniqueKeysWithValues: GridCursorAction.allCases.map { ($0, style.cursor.color(for: $0).cgColor) })
        dragOrigin = style.dragOrigin.cgColor
    }
}

/// Stage-dependent geometry shared by the backdrop and the content drawing. Local (view) coordinates.
struct GridLayout {
    let area: CGRect
    /// Highlighted rect, snapped: the level-1 cell or leaf. In the subgrid stage it is always the leaf, the area
    /// the subgrid cells cover, whatever `state.highlight` is (a held subgrid key sets that to its subcell).
    let highlight: CGRect?
    /// Subgrid stage only: `state.highlight` when it is one of the leaf's subcells (the subgrid key held for a
    /// nudge, `GridSelection.lastSelectedCell`), snapped. It gets a second tint and its own outline inside the leaf.
    let selectedSubcell: CGRect?
    /// `state.subgridCells` is not empty: the selected leaf shows its subgrid.
    let inSubgrid: Bool
    let prefix: String

    init(_ s: GridOverlayState, local: (CGRect) -> CGRect, scale: CGFloat) {
        area = Draw.snap(local(s.bounds), scale: scale)
        let selected = s.highlight.map { Draw.snap(local($0), scale: scale) }
        if let first = s.subgridCells.first {
            let extent = s.subgridCells.dropFirst().reduce(first.rect) { $0.union($1.rect) }
            let leaf = Draw.snap(local(extent), scale: scale)
            highlight = leaf
            selectedSubcell = selected.flatMap { Self.isSubcell($0, of: leaf) ? $0 : nil }
            inSubgrid = true
        } else {
            highlight = selected
            selectedSubcell = nil
            inSubgrid = false
        }
        prefix = s.typedPrefix.lowercased()
    }

    /// `rect` lies inside `leaf` (half a point of slack for rounding) and is smaller than it.
    static func isSubcell(_ rect: CGRect, of leaf: CGRect) -> Bool {
        leaf.insetBy(dx: -0.5, dy: -0.5).contains(rect)
            && (rect.width < leaf.width - 0.5 || rect.height < leaf.height - 0.5)
    }

    /// Solid translucent regions under the grid content, in paint order, faded by `state.backdropOpacity`
    /// (regions it makes fully transparent are left out).
    static func backdropRegions(_ s: GridOverlayState, local: (CGRect) -> CGRect,
                                scale: CGFloat) -> [(rect: CGRect, color: CGColor)] {
        let factor = GridContainerView.clampedBackdrop(s.backdropOpacity)
        guard factor > 0 else { return [] }
        let regions = unfadedBackdropRegions(s, local: local, scale: scale)
        guard factor < 1 else { return regions }
        return regions.map { ($0.rect, $0.color.copy(alpha: $0.color.alpha * factor) ?? $0.color) }
    }

    private static func unfadedBackdropRegions(_ s: GridOverlayState, local: (CGRect) -> CGRect,
                                               scale: CGFloat) -> [(rect: CGRect, color: CGColor)] {
        let layout = GridLayout(s, local: local, scale: scale)
        let palette = GridPalette(s.style)
        if layout.inSubgrid, let leaf = layout.highlight {
            // Strong dim around the selected leaf, light accent inside it.
            let a = layout.area
            var regions: [(CGRect, CGColor)] = []
            if let dim = palette.subgridDim {
                regions = [
                    (CGRect(x: a.minX, y: a.minY, width: a.width, height: max(0, leaf.minY - a.minY)), dim),
                    (CGRect(x: a.minX, y: leaf.maxY, width: a.width, height: max(0, a.maxY - leaf.maxY)), dim),
                    (CGRect(x: a.minX, y: leaf.minY, width: max(0, leaf.minX - a.minX), height: leaf.height), dim),
                    (CGRect(x: leaf.maxX, y: leaf.minY, width: max(0, a.maxX - leaf.maxX), height: leaf.height), dim),
                ]
            }
            if let fill = palette.highlightFill {
                regions.append((leaf, fill))
                // A held subgrid key: its subcell gets a second layer of the accent.
                if let subcell = layout.selectedSubcell { regions.append((subcell, fill)) }
            }
            return regions.filter { $0.0.width > 0 && $0.0.height > 0 }
        }
        var regions: [(CGRect, CGColor)] = []
        let cells = s.level1Cells
        if cells.isEmpty {
            if let tint = palette.cellColors.first ?? nil { regions.append((layout.area, tint)) }
        } else if !palette.cellColors.isEmpty {
            // Column count = cells sharing the first row's minY (cells are row-major).
            let firstY = cells[0].rect.minY
            let columns = max(1, cells.prefix { abs($0.rect.minY - firstY) < 0.5 }.count)
            for cell in cells {
                guard let i = s.style.cellColorIndex(index: cell.index, columns: columns, count: cells.count),
                      let tint = palette.cellColors[i] else { continue }
                regions.append((Draw.snap(local(cell.rect), scale: scale), tint))
            }
        }
        if let h = layout.highlight, let fill = palette.highlightFill { regions.append((h, fill)) }
        return regions
    }
}

/// Draws grid lines, labels, highlight outline, subgrid, virtual cursor and drag marker.
final class GridOverlayView: OverlayContentView {
    var state: GridOverlayState? {
        didSet { if state != oldValue { needsDisplay = true } }
    }

    /// Offscreen snapshots: also paint the backdrop regions and apply `state.opacity` here (on screen the
    /// container's backdrop views and alpha do that).
    var paintsBackdrop = false

    private let labelFonts = GlyphFontCache()
    private let chipSprites = SpriteCache()
    /// Colors of the last drawn style; the chip sprites belong to it.
    private var palette = GridPalette(.skeyDark)

    /// Single-key labels get this share of `ChipAppearance.paddingX` (0.30 of the font size by default, 0.38
    /// for two keys).
    static let singleKeyPadding: CGFloat = 0.30 / 0.38

    override func draw(_ dirtyRect: NSRect) {
        guard let s = state, let ctx = NSGraphicsContext.current?.cgContext else { return }
        if palette.style != s.style {
            palette = GridPalette(s.style)
            chipSprites.removeAll()
        }
        let scale = Draw.deviceScale(ctx)
        let layout = GridLayout(s, local: { self.local($0) }, scale: scale)

        ctx.saveGState()
        ctx.setShouldSmoothFonts(false)
        ctx.interpolationQuality = .none
        if paintsBackdrop {
            ctx.setAlpha(GridContainerView.clampedOpacity(s.opacity))
            ctx.beginTransparencyLayer(in: dirtyRect, auxiliaryInfo: nil)
            for region in GridLayout.backdropRegions(s, local: { self.local($0) }, scale: scale) {
                ctx.setFillColor(region.color)
                ctx.fill(region.rect)
            }
        }

        drawLines(s, layout: layout, ctx: ctx, scale: scale)

        if layout.inSubgrid, let leaf = layout.highlight {
            drawLeafLabels(s, layout: layout, ctx: ctx, scale: scale, dirty: dirtyRect)
            drawSubgrid(s, leaf: leaf, selectedSubcell: layout.selectedSubcell, ctx: ctx, scale: scale, dirty: dirtyRect)
        } else {
            // The cursor sits under the labels: by default it is at a cell center, where a label is,
            // and the label must stay readable. Its arms reach past the label chip.
            if let cursor = s.virtualCursor {
                drawCursor(local(cursor), cellSize: s.leafCells.first?.rect.size, action: s.cursorAction, ctx: ctx)
            }
            drawLeafLabels(s, layout: layout, ctx: ctx, scale: scale, dirty: dirtyRect)
            if let h = layout.highlight { strokeHighlight(h, ctx: ctx) }
        }

        if let origin = s.dragOrigin { drawDragOrigin(local(origin), ctx: ctx) }

        if paintsBackdrop { ctx.endTransparencyLayer() }
        ctx.restoreGState()
    }

    // MARK: - Lines

    /// Level-1 and leaf separators: each line over its casing, faded in the subgrid stage.
    private func drawLines(_ s: GridOverlayState, layout: GridLayout, ctx: CGContext, scale: CGFloat) {
        let style = s.style.lineStyle
        guard style != .none else { return }
        var leafRects = s.leafCells.map { Draw.snap(local($0.rect), scale: scale) }
        // In the subgrid stage the grid recedes and the selected leaf belongs to the subgrid.
        var fade: CGFloat = 1
        if layout.inSubgrid, let leaf = layout.highlight {
            fade = 0.3
            leafRects.removeAll { abs($0.midX - leaf.midX) < 1 && abs($0.midY - leaf.midY) < 1 }
        }
        let level1Rects = s.level1Cells.map { Draw.snap(local($0.rect), scale: scale) }
        let cell = s.leafCells.first?.rect.size
        Self.drawLineSet(leafRects, s.style.leafLine, line: palette.leafLine, casing: palette.leafCasing,
                         style: style, cellSize: cell, fade: fade, ctx: ctx, scale: scale)
        Self.drawLineSet(level1Rects, s.style.level1Line, line: palette.level1Line, casing: palette.level1Casing,
                         style: style, cellSize: s.level1Cells.first?.rect.size, fade: fade, ctx: ctx, scale: scale)
    }

    /// The casing, then the line, of the edges of `rects` in `style`.
    private static func drawLineSet(_ rects: [CGRect], _ spec: LineAppearance, line: CGColor?, casing: CGColor?,
                                    style: GridLineStyle, cellSize: CGSize?, fade: CGFloat, ctx: CGContext,
                                    scale: CGFloat) {
        guard line != nil || casing != nil, !rects.isEmpty else { return }
        switch style {
        case .none:
            return
        case .lines:
            let segments = edgeSegments(rects)
            if let casing {
                fillLines(segments, width: CGFloat(spec.casingWidth), color: casing, fade: fade, ctx: ctx, scale: scale)
            }
            if let line { fillLines(segments, width: CGFloat(spec.width), color: line, fade: fade, ctx: ctx, scale: scale) }
        case .dots, .crosses:
            let points = vertices(rects)
            // Crosses reach an eighth of the cell; dots are a little wider than the line.
            let arm = cellSize.map { Draw.clamp(min($0.width, $0.height) * 0.12, 4, 14) } ?? 6
            let lineWidth = max(CGFloat(spec.width), 1 / scale)
            let extra = max(0, CGFloat(spec.casingWidth) - lineWidth)
            for (color, grow) in [(casing, extra), (line, 0)] {
                guard let color, color != casing || spec.casingWidth > 0 else { continue }
                ctx.setFillColor(color.scaledAlpha(fade))
                if style == .dots {
                    let d = max(2.5, lineWidth * 2.5) + grow
                    let path = CGMutablePath()
                    for p in points { path.addEllipse(in: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)) }
                    ctx.addPath(path)
                    ctx.fillPath()
                } else {
                    let w = Draw.snap(max(lineWidth + grow, 1 / scale), scale: scale)
                    let a = arm + grow / 2
                    for p in points {
                        let x = Draw.snap(p.x - w / 2, scale: scale), y = Draw.snap(p.y - w / 2, scale: scale)
                        ctx.fill(CGRect(x: p.x - a, y: y, width: 2 * a, height: w))
                        ctx.fill(CGRect(x: x, y: p.y - a, width: w, height: a - w / 2))
                        ctx.fill(CGRect(x: x, y: y + w, width: w, height: a - w / 2))
                    }
                }
            }
        }
    }

    /// Every distinct cell corner of `rects` (rounded to half a point).
    static func vertices(_ rects: [CGRect]) -> [CGPoint] {
        var seen = Set<SIMD2<Int>>()
        var points: [CGPoint] = []
        points.reserveCapacity(rects.count + 8)
        for r in rects {
            for p in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY),
                      CGPoint(x: r.maxX, y: r.maxY)] {
                let key = SIMD2(Int((p.x * 2).rounded()), Int((p.y * 2).rounded()))
                if seen.insert(key).inserted { points.append(p) }
            }
        }
        return points
    }

    private struct Segment {
        /// true: vertical line at `position` from `start` to `end` (y); false: horizontal at y = position.
        let vertical: Bool
        let position: CGFloat
        let start: CGFloat
        let end: CGFloat
    }

    /// Each shared edge once: left and top edges of every cell, plus the outer right / bottom edges.
    private static func edgeSegments(_ rects: [CGRect]) -> [Segment] {
        guard let first = rects.first else { return [] }
        let union = rects.dropFirst().reduce(first) { $0.union($1) }
        var segments: [Segment] = []
        segments.reserveCapacity(rects.count * 2 + 8)
        for r in rects {
            segments.append(Segment(vertical: true, position: r.minX, start: r.minY, end: r.maxY))
            segments.append(Segment(vertical: false, position: r.minY, start: r.minX, end: r.maxX))
            if abs(r.maxX - union.maxX) < 0.5 {
                segments.append(Segment(vertical: true, position: r.maxX, start: r.minY, end: r.maxY))
            }
            if abs(r.maxY - union.maxY) < 0.5 {
                segments.append(Segment(vertical: false, position: r.maxY, start: r.minX, end: r.maxX))
            }
        }
        return segments
    }

    /// One plain rect fill per segment, pixel-aligned and at least one device pixel wide (the fast path; a single
    /// multi-rect fill spanning the screen makes Core Graphics rasterize a screen-sized coverage mask). Verticals
    /// stop at the crossing centers and horizontals stop at the verticals, so translucent lines never overlap and
    /// crossings stay even. Width 0 draws nothing.
    private static func fillLines(_ segments: [Segment], width: CGFloat, color: CGColor, fade: CGFloat = 1,
                                  ctx: CGContext, scale: CGFloat) {
        guard !segments.isEmpty, width > 0 else { return }
        let w = max(Draw.snap(width, scale: scale), 1 / scale)
        ctx.setFillColor(color.scaledAlpha(fade))
        for seg in segments {
            let p = Draw.snap(seg.position - w / 2, scale: scale)
            if seg.vertical {
                ctx.fill(CGRect(x: p, y: seg.start, width: w, height: seg.end - seg.start))
            } else {
                let length = seg.end - seg.start - w
                guard length > 0 else { continue }
                ctx.fill(CGRect(x: seg.start + w / 2, y: p, width: length, height: w))
            }
        }
    }

    // MARK: - Labels

    private func drawLeafLabels(_ s: GridOverlayState, layout: GridLayout, ctx: CGContext, scale: CGFloat,
                                dirty: CGRect) {
        guard let sample = s.leafCells.first else { return }
        let size = Self.labelSize(min(sample.rect.width * 0.26, sample.rect.height * CGFloat(s.style.label.heightFraction)),
                                  scale: s.labelScale, cellHeight: sample.rect.height)
        let font = labelFonts.font(s.style.font, size: size)
        let backdrop = GridContainerView.clampedBackdrop(s.backdropOpacity)
        let prefix = layout.prefix
        let prefixCount = prefix.utf16.count
        let skip = layout.inSubgrid ? layout.highlight : nil
        let shadowed = beginLabelShadow(s.style.label.shadow, ctx: ctx, dirty: dirty)
        for cell in s.leafCells {
            let rect = local(cell.rect)
            guard rect.intersects(dirty) else { continue }
            if let skip, abs(rect.midX - skip.midX) < 1, abs(rect.midY - skip.midY) < 1 { continue }
            let key = cell.label.lowercased()
            let matches = prefix.isEmpty || key.hasPrefix(prefix)
            // Dimming is baked into colors and sprite variants: global alpha makes image blits slow.
            let alpha: CGFloat = layout.inSubgrid ? 0.12 : (matches ? 1 : 0.25)
            // Level 1 accents the first key; once it is typed it turns muted and the rest stays bright.
            let accentCount = prefix.isEmpty ? 1 : (matches ? prefixCount : 0)
            let accent = prefix.isEmpty ? palette.accent : palette.typed
            drawChipLabel(cell.label.uppercased(), center: CGPoint(x: rect.midX, y: rect.midY), font: font,
                          text: palette.labelText, accentCount: accentCount, accent: accent, alpha: alpha,
                          backdrop: backdrop, style: s.style, ctx: ctx, scale: scale)
        }
        if shadowed { endLabelShadow(ctx) }
    }

    /// Starts a transparency layer that casts the label shadow, when the style has one: one blur for all labels
    /// instead of one per glyph run. Returns whether it started.
    private func beginLabelShadow(_ shadow: ShadowAppearance, ctx: CGContext, dirty: CGRect) -> Bool {
        guard let color = palette.shadow else { return false }
        ctx.saveGState()
        // Flipped view: positive y is down on screen, as `offsetY` means; CG shadow offsets ignore the CTM.
        ctx.setShadow(offset: CGSize(width: shadow.offsetX, height: -shadow.offsetY), blur: CGFloat(shadow.blur),
                      color: color)
        ctx.beginTransparencyLayer(in: dirty, auxiliaryInfo: nil)
        return true
    }

    private func endLabelShadow(_ ctx: CGContext) {
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Label font size: the automatic size for the cell (`auto`, kept in 10...22) times `GridConfig.labelScale`.
    /// A larger label is kept to 70% of `cellHeight`, so its chip stays inside the cell; 6...44 in any case.
    static func labelSize(_ auto: CGFloat, scale: CGFloat, cellHeight: CGFloat) -> CGFloat {
        let factor = scale.isFinite ? Draw.clamp(scale, 0.5, 2) : 1
        let base = Draw.clamp(auto, 10, 22)
        var size = base * factor
        if factor > 1 { size = max(base, min(size, cellHeight * 0.7)) }
        return Draw.clamp(size.rounded(), 6, 44)
    }

    private func drawSubgrid(_ s: GridOverlayState, leaf: CGRect, selectedSubcell: CGRect?, ctx: CGContext,
                             scale: CGFloat, dirty: CGRect) {
        let rects = s.subgridCells.map { Draw.snap(local($0.rect), scale: scale) }
        ctx.saveGState()
        ctx.clip(to: leaf)
        Self.drawLineSet(rects, s.style.subgridLine, line: palette.subgridLine, casing: palette.subgridCasing,
                         style: s.style.lineStyle, cellSize: s.subgridCells.first?.rect.size, fade: 1, ctx: ctx,
                         scale: scale)
        ctx.restoreGState()

        if let cursor = s.virtualCursor {
            drawCursor(local(cursor), cellSize: s.subgridCells.first?.rect.size, action: s.cursorAction, ctx: ctx)
        }

        // Single-key labels, as large as the subcell allows.
        if let sample = s.subgridCells.first {
            let size = Self.labelSize(min(sample.rect.width * 0.62, sample.rect.height * 0.6), scale: s.labelScale,
                                      cellHeight: sample.rect.height)
            let font = labelFonts.font(s.style.font, size: size)
            let backdrop = GridContainerView.clampedBackdrop(s.backdropOpacity)
            let shadowed = beginLabelShadow(s.style.label.shadow, ctx: ctx, dirty: dirty)
            for cell in s.subgridCells {
                let rect = local(cell.rect)
                drawChipLabel(cell.label.uppercased(), center: CGPoint(x: rect.midX, y: rect.midY), font: font,
                              text: palette.subgridText, accentCount: 0, accent: palette.accent, backdrop: backdrop,
                              style: s.style, ctx: ctx, scale: scale)
            }
            if shadowed { endLabelShadow(ctx) }
        }
        if let selectedSubcell { strokeHighlight(selectedSubcell, inset: 2, width: 1.5, ctx: ctx) }
        strokeHighlight(leaf, ctx: ctx)
    }

    /// Accent outline with a light casing, `inset` inside `rect` (a held subcell gets a thinner one).
    private func strokeHighlight(_ rect: CGRect, inset: CGFloat = 1, width: CGFloat = 2, ctx: CGContext) {
        let path = Draw.roundedRect(rect.insetBy(dx: inset, dy: inset), radius: 3)
        if let casing = palette.highlightCasing {
            ctx.setLineWidth(width + 1.5)
            ctx.setStrokeColor(casing)
            ctx.addPath(path)
            ctx.strokePath()
        }
        if let stroke = palette.highlightStroke {
            ctx.setLineWidth(width)
            ctx.setStrokeColor(stroke)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    /// Label text on a small plate (a cached sprite), centered at `center`. The first `accentCount` glyphs use
    /// `accent`, the rest `text`. `alpha` dims the whole label; `backdrop` (`GridConfig.backdropOpacity`) fades
    /// only the plate, and the text gets an outline as the plate fades, so it stays readable on any content.
    private func drawChipLabel(_ label: String, center: CGPoint, font: GlyphFont, text: CGColor, accentCount: Int,
                               accent: CGColor, alpha: CGFloat = 1, backdrop: CGFloat = 1, style: GridAppearance,
                               ctx: CGContext, scale: CGFloat) {
        let glyphs = font.glyphs(for: label)
        let count = glyphs?.count ?? label.count
        // The plate is laid out on the font's label pitch; the text, at its real width, is centered on it.
        let layoutWidth = glyphs != nil ? font.width(ofCount: count) : font.fallbackWidth(label)
        let textWidth = glyphs.map { font.textWidth($0) } ?? layoutWidth
        let chipStyle = style.chip
        let padXFraction = CGFloat(chipStyle.paddingX) * (count == 1 ? Self.singleKeyPadding : 1)
        let padX = max(chipStyle.paddingX > 0 ? 3 : 0, (font.size * padXFraction).rounded())
        let padY = max(chipStyle.paddingY > 0 ? 3 : 0, (font.size * CGFloat(chipStyle.paddingY)).rounded())
        let height = (font.capHeight + 2 * padY).rounded(.up)
        let width = max((layoutWidth + 2 * padX).rounded(.up), height)
        let origin = CGPoint(x: Draw.snap(center.x - width / 2, scale: scale),
                             y: Draw.snap(center.y - height / 2, scale: scale))
        let chip = CGRect(origin: origin, size: CGSize(width: width, height: height))
        let radius = min(height / 2, font.size * CGFloat(chipStyle.roundness))
        let chipAlpha = alpha * backdrop
        let variant = Int((chipAlpha * 100).rounded())
        if variant > 0, palette.chip != nil || palette.chipBorder != nil {
            let palette = self.palette
            if let sprite = chipSprites.sprite(size: chip.size, margin: 1, scale: scale, variant: variant,
                                               draw: { c, r in
                Self.paintChip(r, radius: radius, alpha: chipAlpha, palette: palette, in: c, scale: scale)
            }) {
                SpriteCache.blit(sprite, at: chip.origin, in: ctx)
            } else {
                Self.paintChip(chip, radius: radius, alpha: chipAlpha, palette: palette, in: ctx, scale: scale)
            }
        }

        let x = chip.minX + (chip.width - textWidth) / 2
        let baseline = Draw.snap(chip.midY + font.capHeight / 2 + font.baselineShift, scale: scale)
        // The outline replaces the contrast the plate gave: none at full backdrop, strongest without a plate.
        let outline = style.label.outline == .auto
            ? Self.textOutline(backdrop: palette.chip == nil ? 0 : backdrop, alpha: alpha, text: style.label.text)
            : nil
        let outlineWidth = max(1, (font.size * 0.11 * scale).rounded() / scale)
        guard let glyphs else {
            if let outline {
                font.drawFallbackOutline(label, at: CGPoint(x: x, y: baseline), color: outline, width: outlineWidth)
            }
            font.drawFallback(label, at: CGPoint(x: x, y: baseline), color: text.scaledAlpha(alpha))
            return
        }
        if let outline {
            ctx.saveGState()
            ctx.setTextDrawingMode(.stroke)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(outlineWidth)
            ctx.setStrokeColor(outline)
            font.draw(glyphs, range: 0..<count, at: CGPoint(x: x, y: baseline), in: ctx)
            ctx.restoreGState()
        }
        let split = min(accentCount, count)
        if split > 0 {
            ctx.setFillColor(accent.scaledAlpha(alpha))
            font.draw(glyphs, range: 0..<split, at: CGPoint(x: x, y: baseline), in: ctx)
        }
        if split < count {
            ctx.setFillColor(text.scaledAlpha(alpha))
            font.draw(glyphs, range: split..<count, at: CGPoint(x: x, y: baseline), in: ctx)
        }
    }

    /// Color of the outline around label text for a plate faded to `backdrop`: dark around light text, light
    /// around dark text. nil when the plate is at full strength (≥ 0.95) or the label is dimmed (`alpha` < 0.5: an
    /// outline makes faint text look hollow).
    static func textOutline(backdrop: CGFloat, alpha: CGFloat, text: RGBA = .white(1)) -> CGColor? {
        let strength = 1 - Draw.clamp(backdrop, 0, 1)
        guard strength > 0.05, alpha >= 0.5 else { return nil }
        let a = min(0.85, 0.3 + strength * 0.6) * alpha
        return text.luminance < 0.35 ? CGColor.white(1, alpha: a) : CGColor.hex(0x05070D, alpha: a)
    }

    private static func paintChip(_ rect: CGRect, radius: CGFloat, alpha: CGFloat, palette: GridPalette,
                                  in ctx: CGContext, scale: CGFloat) {
        ctx.setAlpha(alpha)
        if let fill = palette.chip {
            ctx.setFillColor(fill)
            ctx.addPath(Draw.roundedRect(rect, radius: radius))
            ctx.fillPath()
        }
        if let border = palette.chipBorder {
            ctx.setLineWidth(1 / scale)
            ctx.setStrokeColor(border)
            ctx.addPath(Draw.roundedRect(rect.insetBy(dx: 0.5 / scale, dy: 0.5 / scale), radius: radius))
            ctx.strokePath()
        }
    }

    // MARK: - Markers

    /// Ring + center dot with four short crosshair arms that reach past a label chip (scaled down in
    /// small cells so they stay inside the cell), in the color of the pending `action`. Sizes follow
    /// `GridCursorAppearance.radius` (8 by default).
    private func drawCursor(_ p: CGPoint, cellSize: CGSize?, action: GridCursorAction, ctx: CGContext) {
        let r = CGFloat(state?.style.cursor.radius ?? 8)
        let k = r / 8
        let ring = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
        let reach = cellSize.map { Draw.clamp(min($0.width, $0.height) * 0.42, 13 * k, 22 * k) } ?? 22 * k
        let arms = CGMutablePath()
        for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
            arms.move(to: CGPoint(x: p.x + 11 * k * dx, y: p.y + 11 * k * dy))
            arms.addLine(to: CGPoint(x: p.x + reach * dx, y: p.y + reach * dy))
        }
        let lineWidth = max(1, 2 * k)
        let color = palette.cursor[action] ?? OverlayPalette.blue
        ctx.saveGState()
        ctx.setLineCap(.round)
        if let casing = palette.cursorCasing {
            ctx.setStrokeColor(casing)
            ctx.setLineWidth(lineWidth + 2.5 * k)
            ctx.strokeEllipse(in: ring)
            ctx.addPath(arms)
            ctx.strokePath()
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.strokeEllipse(in: ring)
        ctx.addPath(arms)
        ctx.strokePath()
        let d = 4.5 * k
        let dot = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        if let casing = palette.cursorCasing {
            ctx.setFillColor(casing)
            ctx.fillEllipse(in: dot.insetBy(dx: -k, dy: -k))
        }
        ctx.setFillColor(color)
        ctx.fillEllipse(in: dot)
        ctx.restoreGState()
    }

    private func drawDragOrigin(_ p: CGPoint, ctx: CGContext) {
        let outer = CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: CGColor.white(0, alpha: 0.45))
        ctx.setFillColor(CGColor.white(1))
        ctx.fillEllipse(in: outer)
        ctx.restoreGState()
        ctx.setFillColor(palette.dragOrigin)
        ctx.fillEllipse(in: outer.insetBy(dx: 2.5, dy: 2.5))
        // Small white center so the exact point stays visible.
        ctx.setFillColor(CGColor.white(1))
        ctx.fillEllipse(in: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3))
    }
}

// MARK: - On-screen container

/// A flat, layer-backed solid-color rectangle (composited by the window server, never drawn by the CPU).
final class SolidRegionView: NSView {
    var color: CGColor = .clear {
        didSet { if color != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { return nil }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What the live panel shows for the grid: backdrop region views under a `GridOverlayView`, with the
/// whole group faded to `state.opacity`.
final class GridContainerView: OverlayContentView {
    private var regionViews: [SolidRegionView] = []
    private let content = GridOverlayView(frame: .zero)

    var state: GridOverlayState? {
        didSet {
            guard state != oldValue else { return }
            apply()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.allowsGroupOpacity = true
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    required init?(coder: NSCoder) { return nil }

    static func clampedOpacity(_ value: CGFloat) -> CGFloat {
        Draw.clamp(value.isFinite ? value : 0.9, 0, 1)
    }

    static func clampedBackdrop(_ value: CGFloat) -> CGFloat {
        Draw.clamp(value.isFinite ? value : 1, 0, 1)
    }

    override func screenFrameDidChange() {
        content.screenFrame = screenFrame
        apply()
    }

    private func apply() {
        content.state = state
        guard let state else {
            for v in regionViews { v.isHidden = true }
            return
        }
        alphaValue = Self.clampedOpacity(state.opacity)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let regions = GridLayout.backdropRegions(state, local: { self.local($0) }, scale: scale)
        while regionViews.count < regions.count {
            let v = SolidRegionView(frame: .zero)
            addSubview(v, positioned: .below, relativeTo: content)
            regionViews.append(v)
        }
        for (i, v) in regionViews.enumerated() {
            if i < regions.count {
                v.frame = regions[i].rect
                v.color = regions[i].color
                v.isHidden = false
            } else {
                v.isHidden = true
            }
        }
    }
}
