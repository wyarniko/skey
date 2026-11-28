import AppKit
import SkeyCore

/// Visual parameters of one hint look at one font size. Built once per (appearance, fontSize).
struct HintStyle {
    let appearance: HintAppearance
    let font: GlyphFont
    let paddingX: CGFloat
    let paddingY: CGFloat
    let radius: CGFloat
    let pillHeight: CGFloat
    /// Solid background, or the fill under the shadow when `gradient` is used.
    let background: CGColor
    /// Vertical background gradient, top → bottom (`HintAppearance.backgroundBottom`).
    let gradient: CGGradient?
    /// nil: no border.
    let border: CGColor?
    let text: CGColor
    let typed: CGColor
    /// nil: no shadow.
    let shadowColor: CGColor?
    /// Shadow blur radius and offset (y positive = down), points.
    let shadowBlur: CGFloat
    let shadowOffset: CGSize
    /// Visual extent of the shadow beyond the pill (whole points), for sprites and dirty-rect tests.
    let shadowMargin: CGFloat

    init(appearance: HintAppearance, fontSize: CGFloat) {
        let size = Self.clampedSize(fontSize)
        self.appearance = appearance
        font = GlyphFont(spec: appearance.font, size: size)
        paddingX = (size * 0.34).rounded(.up)          // 4 pt at 12 pt
        paddingY = max(1.5, size * 0.125)              // 1.5 pt at 12 pt
        let roundness = CGFloat(appearance.roundness)
        radius = roundness > 0 ? max(2.5, size * roundness) : 0   // 3.5 pt at 12 pt
        pillHeight = (font.ascent + font.descent + 2 * paddingY).rounded(.up)

        let shadow = appearance.shadow
        shadowColor = shadow.isVisible ? shadow.color.cgColor : nil
        shadowBlur = CGFloat(shadow.blur)
        shadowOffset = CGSize(width: shadow.offsetX, height: shadow.offsetY)
        let reach = shadow.isVisible ? shadowBlur * 2 + max(abs(shadowOffset.width), abs(shadowOffset.height)) : 0
        shadowMargin = max(5, (reach + 0.5).rounded(.up))

        if let bottom = appearance.backgroundBottom {
            background = bottom.cgColor
            gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [appearance.background.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])
        } else {
            background = appearance.background.cgColor
            gradient = nil
        }
        border = appearance.border.isClear ? nil : appearance.border.cgColor
        text = appearance.text.cgColor
        typed = appearance.typed.cgColor
    }

    static func clampedSize(_ fontSize: CGFloat) -> CGFloat {
        Draw.clamp(fontSize.isFinite ? fontSize : 12, 6, 64)
    }

    // Emphasized labels (search mode's focused match): accent pill and an outline around the element, the same in
    // every theme.
    static let emphasizedBackground = OverlayPalette.blue
    static let emphasizedBorder = CGColor.white(1, alpha: 0.85)
    static let emphasizedText = CGColor.white(1)
    static let emphasizedTyped = CGColor.white(1, alpha: 0.55)
    static let outlineColor = OverlayPalette.blue
    static let outlineCasing = CGColor.white(1, alpha: 0.9)
    /// Outline rect around an emphasized label's element (local coordinates). With `bounds` (the view's), it is kept
    /// inside them by half the casing width, so an element at the screen edge (a menu bar item) keeps all four sides.
    static func outlineRect(around anchor: CGRect, within bounds: CGRect? = nil) -> CGRect {
        let rect = anchor.insetBy(dx: -2, dy: -2)
        guard let bounds else { return rect }
        let clipped = rect.intersection(bounds.insetBy(dx: 2.5, dy: 2.5))
        return !clipped.isNull && clipped.width >= 2 && clipped.height >= 2 ? clipped : rect
    }
    /// How far the outline's stroke reaches past `outlineRect`.
    static let outlineMargin: CGFloat = 4

    func textColor(emphasized: Bool) -> CGColor { emphasized ? Self.emphasizedText : text }
    func typedColor(emphasized: Bool) -> CGColor { emphasized ? Self.emphasizedTyped : typed }

    /// Draws the pill of an emphasized label: accent fill, light border, stronger shadow.
    func drawEmphasizedPill(_ rect: CGRect, in ctx: CGContext, scale: CGFloat) {
        let pill = Draw.roundedRect(rect, radius: max(radius, 2.5))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.5 * scale), blur: 3 * scale, color: CGColor.white(0, alpha: 0.5))
        ctx.setFillColor(Self.emphasizedBackground)
        ctx.addPath(pill)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(Self.emphasizedBorder)
        ctx.addPath(Draw.roundedRect(rect.insetBy(dx: 0.75, dy: 0.75), radius: max(0, max(radius, 2.5) - 0.75)))
        ctx.strokePath()
    }

    /// Outline around an emphasized label's element: white casing under an accent line.
    func drawOutline(around anchor: CGRect, within bounds: CGRect? = nil, in ctx: CGContext, scale: CGFloat) {
        let rect = Draw.snap(Self.outlineRect(around: anchor, within: bounds), scale: scale)
        guard rect.width >= 2, rect.height >= 2 else { return }
        let path = Draw.roundedRect(rect, radius: 4)
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineWidth(4.5)
        ctx.setStrokeColor(Self.outlineCasing)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setLineWidth(2.5)
        ctx.setStrokeColor(Self.outlineColor)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Draws one pill (soft shadow, background, 1 px border) filling `rect`, in a y-down context whose
    /// device pixels are `scale` per point.
    func drawPill(_ rect: CGRect, in ctx: CGContext, scale: CGFloat) {
        let hairline = 1 / scale
        let pill = Draw.roundedRect(rect, radius: radius)
        ctx.saveGState()
        if let shadowColor {
            // Shadow parameters are in device space, not affected by the CTM: convert from points (and to y-up).
            ctx.setShadow(offset: CGSize(width: shadowOffset.width * scale, height: -shadowOffset.height * scale),
                          blur: shadowBlur * scale, color: shadowColor)
        }
        ctx.setFillColor(background)
        ctx.addPath(pill)
        ctx.fillPath()
        ctx.restoreGState()
        if let gradient {
            ctx.saveGState()
            ctx.addPath(pill)
            ctx.clip()
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY),
                                   options: [])
            ctx.restoreGState()
        }
        guard let border else { return }
        ctx.setLineWidth(hairline)
        ctx.setStrokeColor(border)
        ctx.addPath(Draw.roundedRect(rect.insetBy(dx: hairline / 2, dy: hairline / 2),
                                     radius: max(0, radius - hairline / 2)))
        ctx.strokePath()
    }
}

/// Draws hint labels. State is CG global; layout is cached in local coordinates.
final class HintOverlayView: OverlayContentView {
    private struct Item {
        /// Lowercased label, for prefix tests against `typed`.
        let key: String
        /// Uppercased label as drawn.
        let display: String
        /// nil → the font lacks a glyph, draw with the attributed-string fallback.
        let glyphs: [CGGlyph]?
        let count: Int
        /// Pill rect, local view coordinates, whole points.
        let rect: CGRect
        /// x of the first glyph inside the pill.
        let textX: CGFloat
        /// Baseline y (caps optically centered).
        let baseline: CGFloat
        /// Index of the label in `state.labels`.
        let source: Int
        /// Search mode's focused match: accent pill, outline around `anchor`, drawn on top.
        let emphasized: Bool
        /// Element frame, local coordinates (outlined when emphasized).
        let anchor: CGRect

        /// Area the item paints (pill with shadow, plus the outline when emphasized).
        func paintRect(margin: CGFloat) -> CGRect {
            let pill = rect.insetBy(dx: -margin, dy: -margin)
            guard emphasized else { return pill }
            let m = HintStyle.outlineMargin
            return pill.union(HintStyle.outlineRect(around: anchor).insetBy(dx: -m, dy: -m))
        }
    }

    private(set) var state: HintOverlayState?
    private var style: HintStyle?
    /// Pre-rendered pills (shadow + background + border). Labels are monospaced and 1-3 characters
    /// long, so a handful of sprites cover every label: 1500 labels are 1500 pixel-aligned blits
    /// instead of 1500 shadowed path fills.
    private let sprites = SpriteCache()
    private var items: [Item] = []
    private var typedKey = ""

    /// Replaces the state. Invalidates only what changed when just the typed prefix changes.
    func update(_ newState: HintOverlayState) {
        let old = state
        state = newState
        let newTyped = newState.typed.lowercased()
        if let old, old.labels == newState.labels, old.resolvedStyle == newState.resolvedStyle,
           old.fontSize == newState.fontSize, old.position == newState.position, style != nil {
            guard newTyped != typedKey else { return }
            let oldTyped = typedKey
            typedKey = newTyped
            let margin = style?.shadowMargin ?? 5
            for item in items {
                let wasVisible = item.key.hasPrefix(oldTyped)
                let isVisible = item.key.hasPrefix(newTyped)
                if wasVisible || isVisible {
                    setNeedsDisplay(item.paintRect(margin: margin))
                }
            }
            return
        }
        typedKey = newTyped
        relayout()
        needsDisplay = true
    }

    func clear() {
        state = nil
        items = []
        needsDisplay = true
    }

    override func screenFrameDidChange() {
        relayout()
        needsDisplay = true
    }

    /// Number of labels currently drawn (matching the typed prefix).
    var visibleCount: Int { items.reduce(0) { $0 + ($1.key.hasPrefix(typedKey) ? 1 : 0) } }

    /// Pill rect of every drawn label with its index in `state.labels`, local coordinates.
    var pillFrames: [(source: Int, rect: CGRect)] { items.map { ($0.source, $0.rect) } }

    private func relayout() {
        guard let state else { items = []; return }
        let appearance = state.resolvedStyle
        if style == nil || style!.appearance != appearance || style!.font.size != HintStyle.clampedSize(state.fontSize) {
            style = HintStyle(appearance: appearance, fontSize: state.fontSize)
            sprites.removeAll()
        }
        guard let style else { return }
        let bounds = localScreenBounds
        let font = style.font
        let n = state.labels.count
        // 1. Preferred pill rect (label position, clamped to the screen) and text metrics of each label.
        var preferred: [CGRect] = []
        var anchors: [CGRect] = []
        var texts: [(display: String, glyphs: [CGGlyph]?, count: Int, width: CGFloat)] = []
        preferred.reserveCapacity(n)
        anchors.reserveCapacity(n)
        texts.reserveCapacity(n)
        for model in state.labels {
            let display = model.label.uppercased()
            let glyphs = font.glyphs(for: display)
            let count = glyphs?.count ?? display.count
            // Pills are laid out on the font's label pitch; the text, at its real width, is centered in them.
            let layoutWidth = glyphs != nil ? font.width(ofCount: count) : font.fallbackWidth(display)
            let textWidth = glyphs.map { font.textWidth($0) } ?? layoutWidth
            let height = style.pillHeight
            // Single characters get a square-ish pill instead of a thin sliver.
            let width = max((layoutWidth + 2 * style.paddingX).rounded(.up), height)
            let anchor = local(model.anchor)
            var origin: CGPoint
            switch state.position {
            case .topLeft:
                origin = CGPoint(x: anchor.minX, y: anchor.minY)
            case .leftCenter:
                origin = CGPoint(x: anchor.minX - width / 2, y: anchor.midY - height / 2)
            case .center:
                origin = CGPoint(x: anchor.midX - width / 2, y: anchor.midY - height / 2)
            }
            let rect = CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: width, height: height)
            preferred.append(Draw.clamp(rect, into: bounds))
            anchors.append(anchor)
            texts.append((display, glyphs, count, textWidth))
        }
        // 2. Move colliding pills apart, keeping each one on its element.
        let layout = HintLabelLayout.resolve(preferred: preferred, anchors: anchors, bounds: bounds)
        // 3. Items. Pills that still overlap go first so the resolved ones draw on top of them; emphasized labels
        //    go last, on top of everything.
        var order = layout.unresolved
        if order.isEmpty {
            order = Array(0..<n)
        } else {
            var isUnresolved = [Bool](repeating: false, count: n)
            for i in order { isUnresolved[i] = true }
            order += (0..<n).filter { !isUnresolved[$0] }
        }
        if state.labels.contains(where: \.emphasized) {
            order = order.filter { !state.labels[$0].emphasized } + order.filter { state.labels[$0].emphasized }
        }
        var result: [Item] = []
        result.reserveCapacity(n)
        for i in order {
            let rect = layout.rects[i]
            let text = texts[i]
            result.append(Item(key: state.labels[i].label.lowercased(), display: text.display, glyphs: text.glyphs,
                               count: text.count, rect: rect, textX: rect.minX + (rect.width - text.width) / 2,
                               baseline: rect.midY + font.capHeight / 2 + font.baselineShift, source: i,
                               emphasized: state.labels[i].emphasized, anchor: anchors[i]))
        }
        items = result
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let style, !items.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = Draw.deviceScale(ctx)
        let margin = style.shadowMargin
        let typed = typedKey
        let typedCount = typed.utf16.count

        // Visible labels touching the area being redrawn, in draw order (later labels on top).
        var drawList: [Int] = []
        drawList.reserveCapacity(items.count)
        for i in items.indices {
            let item = items[i]
            guard item.key.hasPrefix(typed) else { continue }
            let extended = item.paintRect(margin: margin)
            guard extended.intersects(dirtyRect), needsToDraw(extended) else { continue }
            drawList.append(i)
        }
        guard !drawList.isEmpty else { return }

        ctx.saveGState()
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)

        ctx.interpolationQuality = .none

        // Outlines of emphasized labels' elements under every pill, so no label is crossed out by one.
        for i in drawList where items[i].emphasized {
            style.drawOutline(around: items[i].anchor, within: bounds, in: ctx, scale: scale)
        }

        // Each label: pill sprite, then text. Pills the layout could not separate come first, under the rest.
        for i in drawList {
            let item = items[i]
            let emphasized = item.emphasized
            if let sprite = sprites.sprite(size: item.rect.size, margin: margin, scale: scale,
                                           variant: emphasized ? 1 : 0, draw: { c, r in
                if emphasized {
                    style.drawEmphasizedPill(r, in: c, scale: scale)
                } else {
                    style.drawPill(r, in: c, scale: scale)
                }
            }) {
                SpriteCache.blit(sprite, at: item.rect.origin, in: ctx)
            } else if emphasized {
                style.drawEmphasizedPill(item.rect, in: ctx, scale: scale)
            } else {
                style.drawPill(item.rect, in: ctx, scale: scale)
            }

            let baseline = Draw.snap(item.baseline, scale: scale)
            if let glyphs = item.glyphs {
                let split = min(typedCount, item.count)
                if split > 0 {
                    ctx.setFillColor(style.typedColor(emphasized: emphasized))
                    style.font.draw(glyphs, range: 0..<split, at: CGPoint(x: item.textX, y: baseline), in: ctx)
                }
                if split < item.count {
                    ctx.setFillColor(style.textColor(emphasized: emphasized))
                    style.font.draw(glyphs, range: split..<item.count, at: CGPoint(x: item.textX, y: baseline), in: ctx)
                }
            } else {
                drawFallback(item, typedCount: typedCount, style: style, baseline: baseline)
            }
        }
        ctx.restoreGState()
    }

    private func drawFallback(_ item: Item, typedCount: Int, style: HintStyle, baseline: CGFloat) {
        let chars = Array(item.display)
        let split = min(typedCount, chars.count)
        let head = String(chars[0..<split])
        let tail = String(chars[split...])
        var x = item.textX
        if !head.isEmpty {
            style.font.drawFallback(head, at: CGPoint(x: x, y: baseline), color: style.typedColor(emphasized: item.emphasized))
            x += style.font.fallbackWidth(head)
        }
        if !tail.isEmpty {
            style.font.drawFallback(tail, at: CGPoint(x: x, y: baseline), color: style.textColor(emphasized: item.emphasized))
        }
    }
}
