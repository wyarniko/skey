import AppKit
import SkeyCore

// Window switcher overlay: one card per window (a big letter key cap, optionally the app icon, app name and window
// title under it) centered on the window's label anchor, plus a thin outline of the window frame.

/// Metrics of window switcher cards at one letter size. Everything scales with `fontSize / 18` (the default).
struct WindowLabelStyle {
    /// Point size of the label letters, clamped to 10…48.
    let fontSize: CGFloat
    let scale: CGFloat
    let letterFont: NSFont
    let nameFont: NSFont
    let titleFont: NSFont
    let keycapHeight: CGFloat
    let keycapPaddingX: CGFloat
    let keycapRadius: CGFloat
    /// Padding inside the card with titles.
    let cardPadding: CGFloat
    /// Padding around the key cap of a card without titles.
    let compactPadding: CGFloat
    let cardRadius: CGFloat
    /// Space between the key cap and the name row.
    let rowGap: CGFloat
    /// Space between the name row and the title.
    let titleGap: CGFloat
    /// App icon next to the name (cards with titles).
    let iconSize: CGFloat
    /// App icon next to the key cap (cards without titles).
    let compactIconSize: CGFloat
    let iconGap: CGFloat
    /// Name and title are truncated (tail) to this width.
    let maxTextWidth: CGFloat
    let nameLineHeight: CGFloat
    let titleLineHeight: CGFloat
    /// Visual extent of the card shadow (points), for dirty-rect tests.
    let shadowMargin: CGFloat

    static let defaultFontSize: CGFloat = 18

    init(fontSize: CGFloat) {
        let size = Draw.clamp(fontSize.isFinite ? fontSize : Self.defaultFontSize, 10, 48)
        self.fontSize = size
        let s = size / Self.defaultFontSize
        scale = s
        letterFont = NSFont.systemFont(ofSize: size, weight: .bold)
        nameFont = NSFont.systemFont(ofSize: (13 * s).rounded(), weight: .semibold)
        titleFont = NSFont.systemFont(ofSize: (12 * s).rounded(), weight: .regular)
        keycapHeight = (size * 1.7).rounded()
        keycapPaddingX = (size * 0.5).rounded()
        keycapRadius = (size * 0.38).rounded()
        cardPadding = (9 * s).rounded()
        compactPadding = (5 * s).rounded()
        cardRadius = (12 * s).rounded()
        rowGap = (7 * s).rounded()
        titleGap = (2 * s).rounded()
        iconSize = (18 * s).rounded()
        compactIconSize = (keycapHeight * 0.82).rounded()
        iconGap = (6 * s).rounded()
        maxTextWidth = (250 * s).rounded()
        nameLineHeight = Self.lineHeight(nameFont)
        titleLineHeight = Self.lineHeight(titleFont)
        shadowMargin = (14 * s).rounded(.up)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        (font.ascender - font.descender + font.leading).rounded(.up)
    }
}

/// Where the parts of one card go, relative to the card's top-left corner. Pure geometry from measured widths.
struct WindowCardGeometry: Equatable {
    var size: CGSize
    var keycap: CGRect
    var icon: CGRect?
    /// Text box of the app name (one line), nil when there is none.
    var name: CGRect?
    /// Text box of the window title (one line), nil when there is none.
    var title: CGRect?

    /// - Parameters:
    ///   - letterWidth: Width of the label letters in `style.letterFont`.
    ///   - nameWidth / titleWidth: Measured widths (0 = no such text); capped at `style.maxTextWidth`.
    ///   - hasIcon: Whether an app icon is drawn.
    ///   - showTitles: Card with app name and title rows under the key cap; else a compact card (icon + key cap).
    static func make(letterWidth: CGFloat, nameWidth: CGFloat, titleWidth: CGFloat, hasIcon: Bool,
                     showTitles: Bool, style: WindowLabelStyle) -> WindowCardGeometry {
        let capHeight = style.keycapHeight
        let capWidth = max((letterWidth + 2 * style.keycapPaddingX).rounded(.up), capHeight)
        let nameW = min(max(0, nameWidth), style.maxTextWidth).rounded(.up)
        let titleW = min(max(0, titleWidth), style.maxTextWidth).rounded(.up)
        let hasName = showTitles && nameW > 0
        let hasTitle = showTitles && titleW > 0

        guard hasName || hasTitle else {
            // Compact: [icon] [key cap], or just the key cap.
            let pad = style.compactPadding
            let iconSide = style.compactIconSize
            var x = pad
            var icon: CGRect?
            if hasIcon {
                icon = CGRect(x: x, y: pad + (capHeight - iconSide) / 2, width: iconSide, height: iconSide)
                x += iconSide + style.iconGap
            }
            let keycap = CGRect(x: x, y: pad, width: capWidth, height: capHeight)
            return WindowCardGeometry(size: CGSize(width: keycap.maxX + pad, height: capHeight + 2 * pad),
                                      keycap: keycap, icon: icon, name: nil, title: nil)
        }

        let pad = style.cardPadding
        let rowIcon = hasIcon && hasName
        let nameRowWidth = hasName ? (rowIcon ? style.iconSize + style.iconGap : 0) + nameW : 0
        let contentWidth = max(capWidth, nameRowWidth, titleW)
        let width = contentWidth + 2 * pad
        var y = pad
        let keycap = CGRect(x: ((width - capWidth) / 2).rounded(), y: y, width: capWidth, height: capHeight)
        y = keycap.maxY
        var icon: CGRect?
        var name: CGRect?
        if hasName {
            y += style.rowGap
            let rowHeight = max(style.iconSize, style.nameLineHeight)
            var x = ((width - nameRowWidth) / 2).rounded()
            if rowIcon {
                icon = CGRect(x: x, y: y + (rowHeight - style.iconSize) / 2, width: style.iconSize, height: style.iconSize)
                x += style.iconSize + style.iconGap
            }
            name = CGRect(x: x, y: y + ((rowHeight - style.nameLineHeight) / 2).rounded(), width: nameW,
                          height: style.nameLineHeight)
            y += rowHeight
        }
        var title: CGRect?
        if hasTitle {
            y += hasName ? style.titleGap : style.rowGap
            title = CGRect(x: ((width - titleW) / 2).rounded(), y: y, width: titleW, height: style.titleLineHeight)
            y += style.titleLineHeight
        }
        return WindowCardGeometry(size: CGSize(width: width, height: (y + pad).rounded(.up)), keycap: keycap,
                                  icon: icon, name: name, title: title)
    }
}

/// Collision pass for window switcher cards: pure geometry in one screen's local, flipped (y-down) coordinates.
///
/// Cards are placed in input order (front to back, so the frontmost windows keep their spot). A card that keeps
/// `gap` from every card placed before it stays where it is. Otherwise it moves to the nearest free spot on a
/// lattice around its preferred rect (steps of a quarter card width and half a card height, up to `maxSteps` in
/// each direction) that lies inside `bounds`, preferring spots whose center is still on its own window frame.
/// A card with no free spot keeps its preferred rect. Deterministic.
enum WindowLabelLayout {
    static let defaultGap: CGFloat = 6
    static let maxSteps = 6

    /// - Parameters:
    ///   - preferred: Preferred card rects (centered on the anchors, clamped into `bounds`), front to back.
    ///   - frames: The window frame of each card, same order and coordinates.
    /// - Returns: Final card rects, in input order.
    static func resolve(preferred: [CGRect], frames: [CGRect], bounds: CGRect, gap: CGFloat = defaultGap) -> [CGRect] {
        guard preferred.count > 1 else { return preferred }
        let g = gap.isFinite ? max(0, gap) : defaultGap
        var placed: [CGRect] = []
        placed.reserveCapacity(preferred.count)

        func collides(_ r: CGRect) -> Bool {
            placed.contains { r.minX - g < $0.maxX && $0.minX < r.maxX + g && r.minY - g < $0.maxY && $0.minY < r.maxY + g }
        }

        for (i, r) in preferred.enumerated() {
            let usable = r.minX.isFinite && r.minY.isFinite && r.width.isFinite && r.height.isFinite
            if !usable || !collides(r) {
                placed.append(r)
            } else {
                placed.append(relocate(r, frame: i < frames.count ? frames[i] : r, bounds: bounds, gap: g,
                                       collides: collides))
            }
        }
        return placed
    }

    private static func relocate(_ r: CGRect, frame: CGRect, bounds: CGRect, gap: CGFloat,
                                 collides: (CGRect) -> Bool) -> CGRect {
        let stepX = max(8, ((r.width + gap) / 4).rounded())
        let stepY = max(8, ((r.height + gap) / 2).rounded())
        var best: (rank: Int, cost: CGFloat, rect: CGRect)?
        for j in -maxSteps...maxSteps {
            for k in -maxSteps...maxSteps where j != 0 || k != 0 {
                let candidate = Draw.clamp(r.offsetBy(dx: CGFloat(k) * stepX, dy: CGFloat(j) * stepY), into: bounds)
                guard !collides(candidate) else { continue }
                let center = CGPoint(x: candidate.midX, y: candidate.midY)
                let rank = frame.contains(center) ? 0 : 1
                let dx = candidate.midX - r.midX, dy = candidate.midY - r.midY
                let cost = (dx * dx + dy * dy).squareRoot()
                if let b = best, (b.rank, b.cost) <= (rank, cost) { continue }
                best = (rank, cost, candidate)
            }
        }
        return best?.rect ?? r
    }
}

/// Which part of a window's outline is drawn: the window frame minus the frames of the windows in front of it, so an
/// outline never crosses a window that covers it. Pure geometry.
enum WindowOutlineClip {
    /// Most rects a clip region may have; past it the outline is drawn unclipped.
    static let maxPieces = 256

    /// Rects (union) of `bounds` not covered by any of `fronts`; nil when the region would need more than
    /// `maxPieces` rects (draw unclipped). Empty when everything is covered.
    static func visibleRegion(bounds: CGRect, fronts: [CGRect]) -> [CGRect]? {
        var pieces = [bounds]
        for front in fronts where front.width > 0 && front.height > 0 {
            var next: [CGRect] = []
            for piece in pieces { next.append(contentsOf: subtract(front, from: piece)) }
            pieces = next
            if pieces.count > maxPieces { return nil }
            if pieces.isEmpty { break }
        }
        return pieces
    }

    /// `a` minus `b` as up to four disjoint rects (bands above and below, then left and right of the overlap).
    static func subtract(_ b: CGRect, from a: CGRect) -> [CGRect] {
        let i = a.intersection(b)
        guard !i.isNull, i.width > 0, i.height > 0 else { return [a] }
        var out: [CGRect] = []
        if i.minY > a.minY { out.append(CGRect(x: a.minX, y: a.minY, width: a.width, height: i.minY - a.minY)) }
        if i.maxY < a.maxY { out.append(CGRect(x: a.minX, y: i.maxY, width: a.width, height: a.maxY - i.maxY)) }
        if i.minX > a.minX { out.append(CGRect(x: a.minX, y: i.minY, width: i.minX - a.minX, height: i.height)) }
        if i.maxX < a.maxX { out.append(CGRect(x: i.maxX, y: i.minY, width: a.maxX - i.maxX, height: i.height)) }
        return out
    }
}

/// Colors of window switcher cards and outlines (one dark style that reads on light and dark desktops).
private enum WindowColors {
    static let card = CGColor.hex(0x232326, alpha: 0.94)
    static let coveredCard = CGColor.hex(0x3A3A3C, alpha: 0.86)
    static let cardBorder = CGColor.white(1, alpha: 0.24)
    static let coveredCardBorder = CGColor.white(1, alpha: 0.14)
    static let shadow = CGColor.white(0, alpha: 0.45)
    static let keycap = OverlayPalette.blue
    static let coveredKeycap = CGColor.hex(0x636366)
    static let keycapBorder = CGColor.white(1, alpha: 0.28)
    static let letter = NSColor.white
    static let typedLetter = NSColor(white: 1, alpha: 0.42)
    static let name = NSColor(white: 1, alpha: 0.95)
    static let coveredName = NSColor(white: 1, alpha: 0.72)
    static let title = NSColor(white: 1, alpha: 0.62)
    static let coveredTitle = NSColor(white: 1, alpha: 0.46)
    static let outline = OverlayPalette.blue.copy(alpha: 0.9) ?? OverlayPalette.blue
    static let outlineShadow = CGColor.white(0, alpha: 0.35)
    static let coveredOutline = CGColor.white(1, alpha: 0.55)
    static let coveredOutlineCasing = CGColor.white(0, alpha: 0.22)
}

/// App icons by pid (`NSRunningApplication.icon`), main thread only. Pid 0 or an app that quit has none.
final class AppIconCache {
    static let shared = AppIconCache()
    private var icons: [Int32: NSImage?] = [:]

    func icon(for pid: Int32) -> NSImage? {
        guard pid > 0 else { return nil }
        if let cached = icons[pid] { return cached }
        if icons.count > 128 { icons.removeAll() }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        icons[pid] = icon
        return icon
    }
}

/// Draws window switcher cards and window outlines for one screen. State is CG global; layout is cached in local
/// coordinates.
final class WindowOverlayView: OverlayContentView {
    private struct Card {
        /// Index in `state.items`.
        let source: Int
        /// Lowercased label, for prefix tests against `typed`.
        let key: String
        /// Uppercased label as drawn.
        let letters: String
        let name: String
        let title: String
        let covered: Bool
        let icon: NSImage?
        let geometry: WindowCardGeometry
        /// Card rect, local view coordinates, whole points.
        var rect: CGRect
    }

    private(set) var state: WindowOverlayState?
    /// Indices of `state.items` whose card this screen draws.
    private var labelIndices: [Int] = []
    private var style: WindowLabelStyle?
    private var cards: [Card] = []
    private var typedKey = ""

    /// Replaces the state. `labelIndices` are the items whose card is drawn on this screen (outlines are drawn for
    /// every item whose frame intersects it). A change of the typed prefix alone keeps the layout.
    func update(_ newState: WindowOverlayState, labelIndices newIndices: [Int]) {
        let old = state
        state = newState
        typedKey = newState.typed.lowercased()
        if let old, old.items == newState.items, old.fontSize == newState.fontSize,
           old.showTitles == newState.showTitles, newIndices == labelIndices, style != nil {
            if old.typed != newState.typed { needsDisplay = true }
            return
        }
        labelIndices = newIndices
        relayout()
        needsDisplay = true
    }

    func clear() {
        state = nil
        labelIndices = []
        cards = []
        needsDisplay = true
    }

    override func screenFrameDidChange() {
        relayout()
        needsDisplay = true
    }

    /// Card rect of every card on this screen with its index in `state.items`, local coordinates.
    var cardFrames: [(source: Int, rect: CGRect)] { cards.map { ($0.source, $0.rect) } }

    /// Number of cards currently drawn (matching the typed prefix).
    var visibleCount: Int { cards.reduce(0) { $0 + ($1.key.hasPrefix(typedKey) ? 1 : 0) } }

    private func relayout() {
        guard let state else { cards = []; return }
        let fontSize = CGFloat(state.fontSize)
        if style == nil || style!.fontSize != Draw.clamp(fontSize.isFinite ? fontSize : 18, 10, 48) {
            style = WindowLabelStyle(fontSize: fontSize)
        }
        guard let style else { return }
        let bounds = localScreenBounds.insetBy(dx: 6, dy: 6)
        var result: [Card] = []
        var preferred: [CGRect] = []
        var frames: [CGRect] = []
        for index in labelIndices where state.items.indices.contains(index) {
            let item = state.items[index]
            let letters = item.label.uppercased()
            let (name, title) = Self.textLines(appName: item.appName, title: item.title)
            let icon = AppIconCache.shared.icon(for: item.pid)
            let letterWidth = NSAttributedString(string: letters, attributes: [.font: style.letterFont]).size().width
            let nameWidth = name.isEmpty ? 0 : NSAttributedString(string: name, attributes: [.font: style.nameFont]).size().width
            let titleWidth = title.isEmpty ? 0
                : NSAttributedString(string: title, attributes: [.font: style.titleFont]).size().width
            let geometry = WindowCardGeometry.make(letterWidth: letterWidth, nameWidth: nameWidth, titleWidth: titleWidth,
                                                   hasIcon: icon != nil, showTitles: state.showTitles, style: style)
            let anchor = local(item.anchor)
            let rect = CGRect(x: (anchor.x - geometry.size.width / 2).rounded(),
                              y: (anchor.y - geometry.size.height / 2).rounded(),
                              width: geometry.size.width, height: geometry.size.height)
            preferred.append(Draw.clamp(rect, into: bounds))
            frames.append(local(item.frame))
            result.append(Card(source: index, key: item.label.lowercased(), letters: letters, name: name, title: title,
                               covered: item.covered, icon: icon, geometry: geometry, rect: rect))
        }
        let resolved = WindowLabelLayout.resolve(preferred: preferred, frames: frames, bounds: bounds)
        for i in result.indices { result[i].rect = resolved[i] }
        cards = result
    }

    /// The name and title lines of a card. A title that is the app name or starts with it as a whole word
    /// ("Desktop 1" of app "Desktop", Mission Control's desktop tiles; "Mail — Inbox") replaces the name and leaves
    /// no title line. A title that only starts with the same letters ("Archive.org" in Arc) keeps both lines.
    static func textLines(appName: String, title: String) -> (name: String, title: String) {
        let name = singleLine(appName, limit: 60)
        let title = singleLine(title, limit: 80)
        if !name.isEmpty, !title.isEmpty, startsWithWord(title, name) { return (title, "") }
        return (name, title)
    }

    /// `text` starts with `word` (case-insensitively), followed by its end or by a character that is neither a
    /// letter nor a digit.
    static func startsWithWord(_ text: String, _ word: String) -> Bool {
        guard let range = text.range(of: word, options: [.anchored, .caseInsensitive]) else { return false }
        guard let next = text[range.upperBound...].first else { return true }
        return !(next.isLetter || next.isNumber)
    }

    /// One line of at most `limit` characters (newlines and tabs become spaces, runs of spaces collapse).
    static func singleLine(_ text: String, limit: Int) -> String {
        var out = ""
        var lastWasSpace = false
        for ch in text {
            let isSpace = ch.isWhitespace || ch.isNewline
            if isSpace {
                if !lastWasSpace, !out.isEmpty { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(ch)
                lastWasSpace = false
            }
            if out.count > limit { break }
        }
        if out.hasSuffix(" ") { out.removeLast() }
        if out.count > limit { out = String(out.prefix(limit - 1)) + "…" }
        return out
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state, let style, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = Draw.deviceScale(ctx)
        let typed = typedKey
        let screen = localScreenBounds

        // Outlines, back to front (the frontmost window's outline ends up on top), covered ones first. A window's
        // outline is clipped to the part no window in front of it covers (items are front to back); a covered
        // window's outline is drawn whole, dashed, as the only hint where it is.
        let visibleItems = state.items.indices.filter { state.items[$0].label.lowercased().hasPrefix(typed) }
        let outlined = visibleItems.reversed().filter { local(state.items[$0].frame).intersects(screen) }
        for pass in [true, false] {
            for i in outlined where state.items[i].covered == pass {
                let frame = local(state.items[i].frame)
                var clip: [CGRect]?
                if !pass {
                    let area = frame.insetBy(dx: -4, dy: -4).intersection(screen.insetBy(dx: -4, dy: -4))
                    let fronts = state.items[..<i].map { local($0.frame) }.filter { $0.intersects(area) }
                    clip = fronts.isEmpty ? nil : WindowOutlineClip.visibleRegion(bounds: area, fronts: fronts)
                    if let clip, clip.isEmpty { continue }
                }
                strokeOutline(frame, covered: pass, clip: clip, ctx: ctx, scale: scale)
            }
        }

        // Cards, back to front.
        for card in cards.reversed() where card.key.hasPrefix(typed) {
            guard card.rect.insetBy(dx: -style.shadowMargin, dy: -style.shadowMargin).intersects(dirtyRect) else { continue }
            drawCard(card, typedCount: typed.utf16.count, style: style, ctx: ctx, scale: scale)
        }
    }

    private func strokeOutline(_ frame: CGRect, covered: Bool, clip: [CGRect]?, ctx: CGContext, scale: CGFloat) {
        let rect = Draw.snap(frame, scale: scale).insetBy(dx: 1, dy: 1)
        guard rect.width > 4, rect.height > 4 else { return }
        let path = Draw.roundedRect(rect, radius: 10)
        ctx.saveGState()
        if let clip { ctx.clip(to: clip) }
        if covered {
            ctx.setLineWidth(3)
            ctx.setStrokeColor(WindowColors.coveredOutlineCasing)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.setLineWidth(1.25)
            ctx.setStrokeColor(WindowColors.coveredOutline)
        } else {
            ctx.setShadow(offset: .zero, blur: 3 * scale, color: WindowColors.outlineShadow)
            ctx.setLineWidth(2)
            ctx.setStrokeColor(WindowColors.outline)
        }
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawCard(_ card: Card, typedCount: Int, style: WindowLabelStyle, ctx: CGContext, scale: CGFloat) {
        let rect = Draw.snap(card.rect, scale: scale)
        let g = card.geometry
        let origin = rect.origin
        func place(_ r: CGRect) -> CGRect { r.offsetBy(dx: origin.x, dy: origin.y) }

        // Card: soft shadow, fill, hairline border.
        let cardPath = Draw.roundedRect(rect, radius: style.cardRadius)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3 * scale), blur: 10 * scale, color: WindowColors.shadow)
        ctx.setFillColor(card.covered ? WindowColors.coveredCard : WindowColors.card)
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.restoreGState()
        let hairline = 1 / scale
        ctx.setLineWidth(hairline)
        ctx.setStrokeColor(card.covered ? WindowColors.coveredCardBorder : WindowColors.cardBorder)
        ctx.addPath(Draw.roundedRect(rect.insetBy(dx: hairline / 2, dy: hairline / 2), radius: style.cardRadius))
        ctx.strokePath()

        // Key cap with the letters; the typed prefix is dimmed like on hint labels.
        let cap = place(g.keycap)
        ctx.setFillColor(card.covered ? WindowColors.coveredKeycap : WindowColors.keycap)
        ctx.addPath(Draw.roundedRect(cap, radius: style.keycapRadius))
        ctx.fillPath()
        ctx.setStrokeColor(WindowColors.keycapBorder)
        ctx.addPath(Draw.roundedRect(cap.insetBy(dx: hairline / 2, dy: hairline / 2), radius: style.keycapRadius))
        ctx.strokePath()
        let letters = NSMutableAttributedString(string: card.letters, attributes: [
            .font: style.letterFont, .foregroundColor: WindowColors.letter,
        ])
        let split = min(typedCount, (card.letters as NSString).length)
        if split > 0 {
            letters.addAttribute(.foregroundColor, value: WindowColors.typedLetter, range: NSRange(location: 0, length: split))
        }
        let letterWidth = letters.size().width
        let baseline = Draw.snap(cap.midY + style.letterFont.capHeight / 2, scale: scale)
        letters.draw(at: CGPoint(x: cap.midX - letterWidth / 2, y: baseline - style.letterFont.ascender))

        if let icon = card.icon, let iconRect = g.icon {
            icon.draw(in: place(iconRect), from: .zero, operation: .sourceOver, fraction: card.covered ? 0.75 : 1,
                      respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        }
        if let nameRect = g.name {
            drawLine(card.name, in: place(nameRect), font: style.nameFont,
                     color: card.covered ? WindowColors.coveredName : WindowColors.name)
        }
        if let titleRect = g.title {
            drawLine(card.title, in: place(titleRect), font: style.titleFont,
                     color: card.covered ? WindowColors.coveredTitle : WindowColors.title)
        }
    }

    /// One line of text in `rect` (its top-left is the top of the line box), truncated at the tail.
    private func drawLine(_ text: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .left
        let s = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ])
        // A little extra width so measuring and drawing round the same way (no spurious ellipsis).
        let box = CGRect(x: rect.minX, y: rect.minY, width: rect.width + 1, height: rect.height + 2)
        s.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
