import AppKit
import SkeyCore

/// Placement of search mode's query bar on its screen. Pure geometry in CG global coordinates.
///
/// The bar is centered horizontally on the screen's visible frame, `topFraction` of its height below the top.
/// When visible hint labels would sit under it, it moves to the lower part of the screen (`bottomFraction` above
/// the bottom, at least `minBottomClearance`, which keeps it clear of the HUD), and it stays where it is unless
/// the other spot is better: see `placement`.
enum SearchBarLayout {
    enum Placement: Equatable, Sendable {
        case top
        case bottom

        var other: Placement { self == .top ? .bottom : .top }
    }

    static let height: CGFloat = 48
    static let maxWidth: CGFloat = 680
    static let minWidth: CGFloat = 280
    /// Least distance between the bar and the sides of the visible frame.
    static let sideMargin: CGFloat = 32
    static let topFraction: CGFloat = 0.14
    static let bottomFraction: CGFloat = 0.12
    /// The HUD pill sits `OverlayManager.hudBottomOffset` (70 pt) above the bottom: keep the bar above it.
    static let minBottomClearance: CGFloat = 120
    /// Label anchors closer than this to the bar count as covered (their pills stick out of the anchor).
    static let labelClearance: CGFloat = 10

    /// Bar size on a screen whose visible frame is `visible`.
    static func barSize(visible: CGRect) -> CGSize {
        let available = visible.width - 2 * sideMargin
        let width = max(min(maxWidth, available), min(minWidth, max(visible.width - 16, 0)))
        return CGSize(width: max(0, width.rounded()), height: height)
    }

    static func barRect(size: CGSize, visible: CGRect, placement: Placement) -> CGRect {
        let x = (visible.midX - size.width / 2).rounded()
        let y: CGFloat
        switch placement {
        case .top:
            y = visible.minY + (visible.height * topFraction).rounded()
        case .bottom:
            y = visible.maxY - max(minBottomClearance, (visible.height * bottomFraction).rounded()) - size.height
        }
        // Tiny screens: never above the visible frame's top.
        return CGRect(x: x, y: max(visible.minY, y).rounded(), width: size.width, height: size.height)
    }

    /// Where the bar goes, given the anchors of the visible labels on its screen. Stays at `current` unless the
    /// other spot is clear of labels while `current` covers some, or `current` covers the focused label and the
    /// other spot does not.
    static func placement(barSize: CGSize, visible: CGRect, avoiding anchors: [CGRect], focused: CGRect?,
                          current: Placement) -> Placement {
        func covers(_ rect: CGRect, _ placement: Placement) -> Bool {
            rect.insetBy(dx: -labelClearance, dy: -labelClearance)
                .intersects(barRect(size: barSize, visible: visible, placement: placement))
        }
        let here = anchors.contains { covers($0, current) }
        guard here else { return current }
        let other = current.other
        if !anchors.contains(where: { covers($0, other) }) { return other }
        if let focused, covers(focused, current), !covers(focused, other) { return other }
        return current
    }

    /// The anchors of `hints`' labels that are drawn (matching the typed prefix) and intersect `visible`, and the
    /// emphasized one among them.
    static func avoidedAnchors(_ hints: HintOverlayState, in visible: CGRect) -> (anchors: [CGRect], focused: CGRect?) {
        let typed = hints.typed.lowercased()
        var anchors: [CGRect] = []
        var focused: CGRect?
        for label in hints.labels where label.anchor.intersects(visible) && label.label.lowercased().hasPrefix(typed) {
            anchors.append(label.anchor)
            if label.emphasized { focused = label.anchor }
        }
        return (anchors, focused)
    }
}

/// Text shown in the query bar besides the query itself.
enum SearchBarText {
    /// Right-hand counter: "3 of 12" (focused position of all matches), "12 matches", "1 match", "No matches";
    /// nil while nothing has been typed (or only spaces).
    static func counter(query: String, matchCount: Int, focusedIndex: Int?) -> String? {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let count = max(0, matchCount)
        guard count > 0 else { return "No matches" }
        if let focused = focusedIndex, focused >= 0, focused < count {
            return "\(focused + 1) of \(count)"
        }
        return count == 1 ? "1 match" : "\(count) matches"
    }
}

/// Draws the query bar: a dark translucent pill with a magnifier, the query (or placeholder) with a caret, the
/// match counter and an optional note chip. The view is larger than the pill by `margin` on every side so the
/// shadow is not clipped.
final class SearchBarView: NSView {
    static let margin: CGFloat = 24
    static let radius: CGFloat = 14
    static let paddingX: CGFloat = 18
    static let queryFont = NSFont.systemFont(ofSize: 20, weight: .regular)
    static let counterFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    static let noteFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    /// Opaque: labels' elements under a translucent bar would show through the query text.
    private static let fill = CGColor.hex(0x252527)
    private static let border = CGColor.white(1, alpha: 0.26)
    private static let shadow = CGColor.white(0, alpha: 0.42)
    private static let queryColor = NSColor.white
    private static let pendingColor = NSColor(white: 1, alpha: 0.45)
    private static let placeholderColor = NSColor(white: 1, alpha: 0.38)
    private static let iconColor = NSColor(white: 1, alpha: 0.55)
    private static let counterColor = NSColor(white: 1, alpha: 0.60)
    private static let noMatchColor = NSColor(srgbRed: 1, green: 0.42, blue: 0.38, alpha: 0.95)
    private static let caret = OverlayPalette.blue
    private static let noteFill = CGColor.hex(0x0A84FF, alpha: 0.30)
    private static let noteBorder = CGColor.hex(0x0A84FF, alpha: 0.65)
    private static let noteText = NSColor(srgbRed: 0.78, green: 0.88, blue: 1, alpha: 1)

    var state: SearchBarState? {
        didSet { if state != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static let magnifier: NSImage? = {
        guard let image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        return image.withSymbolConfiguration(config) ?? image
    }()

    override func draw(_ dirtyRect: NSRect) {
        guard let state, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = Draw.deviceScale(ctx)
        let pill = Draw.snap(bounds.insetBy(dx: Self.margin, dy: Self.margin), scale: scale)
        guard pill.width > 40, pill.height > 20 else { return }
        let path = Draw.roundedRect(pill, radius: Self.radius)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 16 * scale, color: Self.shadow)
        ctx.setFillColor(Self.fill)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
        let hairline = 1 / scale
        ctx.setLineWidth(hairline)
        ctx.setStrokeColor(Self.border)
        ctx.addPath(Draw.roundedRect(pill.insetBy(dx: hairline / 2, dy: hairline / 2), radius: Self.radius))
        ctx.strokePath()

        // Magnifier.
        var textMinX = pill.minX + Self.paddingX
        if let icon = Self.magnifier {
            let size = icon.size
            let rect = CGRect(x: textMinX, y: (pill.midY - size.height / 2).rounded(), width: size.width,
                              height: size.height)
            drawTinted(icon, in: rect, color: Self.iconColor)
            textMinX = rect.maxX + 10
        }

        // Right side, right to left: note chip, counter.
        var textMaxX = pill.maxX - Self.paddingX
        if let note = state.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            let text = NSAttributedString(string: note, attributes: [.font: Self.noteFont, .foregroundColor: Self.noteText])
            let size = text.size()
            let width = min((size.width + 16).rounded(.up), pill.width * 0.35)
            let chip = Draw.snap(CGRect(x: textMaxX - width, y: pill.midY - 11, width: width, height: 22), scale: scale)
            ctx.setFillColor(Self.noteFill)
            ctx.addPath(Draw.roundedRect(chip, radius: 6))
            ctx.fillPath()
            ctx.setStrokeColor(Self.noteBorder)
            ctx.addPath(Draw.roundedRect(chip.insetBy(dx: hairline / 2, dy: hairline / 2), radius: 6))
            ctx.strokePath()
            drawLine(text, in: chip.insetBy(dx: 8, dy: 0), font: Self.noteFont, scale: scale)
            textMaxX = chip.minX - 12
        }
        if let counter = SearchBarText.counter(query: state.query, matchCount: state.matchCount,
                                               focusedIndex: state.focusedIndex) {
            let color = state.matchCount > 0 ? Self.counterColor : Self.noMatchColor
            let text = NSAttributedString(string: counter, attributes: [.font: Self.counterFont, .foregroundColor: color])
            let width = text.size().width.rounded(.up)
            let rect = CGRect(x: textMaxX - width, y: pill.minY, width: width, height: pill.height)
            drawLine(text, in: rect, font: Self.counterFont, scale: scale)
            textMaxX = rect.minX - 14
        }

        // Query (or placeholder) and caret.
        let area = CGRect(x: textMinX, y: pill.minY, width: max(0, textMaxX - textMinX), height: pill.height)
        guard area.width > 8 else { return }
        let font = Self.queryFont
        let typed = NSMutableAttributedString()
        if !state.query.isEmpty {
            typed.append(NSAttributedString(string: state.query, attributes: [
                .font: font, .foregroundColor: Self.queryColor,
            ]))
        }
        if !state.pending.isEmpty {
            typed.append(NSAttributedString(string: state.pending, attributes: [
                .font: font, .foregroundColor: Self.pendingColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Self.pendingColor,
            ]))
        }
        let baseline = Draw.snap(area.midY + (font.capHeight / 2).rounded(), scale: scale)
        var caretX = area.minX
        if typed.length == 0 {
            let placeholder = NSAttributedString(string: state.placeholder, attributes: [
                .font: font, .foregroundColor: Self.placeholderColor,
            ])
            ctx.saveGState()
            ctx.clip(to: area)
            placeholder.draw(at: CGPoint(x: area.minX + 4, y: baseline - font.ascender))
            ctx.restoreGState()
        } else {
            let width = Self.typographicWidth(typed)
            // Longer than the field: keep the end (where typing happens) visible, fade out the cut-off start.
            let overflows = width > area.width - 4
            let x = overflows ? area.maxX - 4 - width : area.minX
            ctx.saveGState()
            ctx.clip(to: area)
            typed.draw(at: CGPoint(x: x, y: baseline - font.ascender))
            if overflows, let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                                colors: [Self.fill, Self.fill.copy(alpha: 0) ?? Self.fill] as CFArray,
                                                locations: [0, 1]) {
                ctx.drawLinearGradient(fade, start: CGPoint(x: area.minX, y: 0), end: CGPoint(x: area.minX + 28, y: 0),
                                       options: [])
            }
            ctx.restoreGState()
            caretX = min(x + width + 1, area.maxX - 3)
        }
        let caretHeight = (font.ascender - font.descender).rounded()
        ctx.setFillColor(Self.caret)
        ctx.fill(Draw.snap(CGRect(x: caretX, y: (area.midY - caretHeight / 2).rounded(), width: 2, height: caretHeight),
                           scale: scale))
    }

    /// Width including trailing spaces (typed spaces must move the caret).
    static func typographicWidth(_ text: NSAttributedString) -> CGFloat {
        let line = CTLineCreateWithAttributedString(text)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)).rounded(.up)
    }

    /// One line vertically centered in `rect`, truncated at the tail.
    private func drawLine(_ text: NSAttributedString, in rect: CGRect, font: NSFont, scale: CGFloat) {
        let baseline = Draw.snap(rect.midY + (font.capHeight / 2).rounded(), scale: scale)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let s = NSMutableAttributedString(attributedString: text)
        s.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: s.length))
        let lineHeight = font.ascender - font.descender
        s.draw(with: CGRect(x: rect.minX, y: baseline - font.ascender, width: rect.width + 1, height: lineHeight + 2),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Draws a template image filled with `color`.
    private func drawTinted(_ image: NSImage, in rect: CGRect, color: NSColor) {
        let tinted = NSImage(size: image.size, flipped: false) { bounds in
            image.draw(in: bounds)
            color.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
