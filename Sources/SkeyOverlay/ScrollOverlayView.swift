import AppKit
import SkeyCore

/// Draws scroll-area frames: the active one with a solid blue border, the others dashed, plus number badges.
final class ScrollOverlayView: OverlayContentView {
    var state: ScrollOverlayState? {
        didSet { if state != oldValue { needsDisplay = true } }
    }

    private static let badgeFont = NSFont.systemFont(ofSize: 12, weight: .bold)
    private static let inactiveStroke = CGColor.hex(0x8E8E93, alpha: 0.95)
    private static let inactiveCasing = CGColor.white(1, alpha: 0.55)
    private static let inactiveBadge = CGColor.hex(0x636366, alpha: 0.95)

    override func draw(_ dirtyRect: NSRect) {
        guard let s = state, !s.areas.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = Draw.deviceScale(ctx)
        let active = s.areas.indices.contains(s.activeIndex) ? s.activeIndex : -1

        ctx.saveGState()
        // Inactive areas first so the active frame is on top where frames overlap.
        for (i, area) in s.areas.enumerated() where i != active {
            let r = Draw.snap(local(area), scale: scale).insetBy(dx: 1, dy: 1)
            guard r.width > 2, r.height > 2 else { continue }
            let path = Draw.roundedRect(r, radius: 6)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setLineWidth(3)
            ctx.setStrokeColor(Self.inactiveCasing)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.setLineWidth(1.5)
            ctx.setStrokeColor(Self.inactiveStroke)
            ctx.addPath(path)
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
        if active >= 0 {
            let r = Draw.snap(local(s.areas[active]), scale: scale).insetBy(dx: 1.5, dy: 1.5)
            if r.width > 3, r.height > 3 {
                let path = Draw.roundedRect(r, radius: 6)
                ctx.setFillColor(OverlayPalette.blueFill)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 4, color: CGColor.white(0, alpha: 0.35))
                ctx.setLineWidth(3)
                ctx.setStrokeColor(OverlayPalette.blue)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        if s.showNumbers {
            var placed: [CGRect] = []
            for (i, area) in s.areas.enumerated() where i < 99 {
                let rect = drawBadge(number: i + 1, area: local(area), avoiding: placed, isActive: i == active,
                                     ctx: ctx, scale: scale)
                placed.append(rect)
            }
        }
        ctx.restoreGState()
    }

    /// Draws the badge at the area's top-left, shifted right past badges already placed (nested areas
    /// often share a corner). Returns the badge rect.
    @discardableResult
    private func drawBadge(number: Int, area: CGRect, avoiding placed: [CGRect], isActive: Bool,
                           ctx: CGContext, scale: CGFloat) -> CGRect {
        let text = NSAttributedString(string: "\(number)", attributes: [
            .font: Self.badgeFont,
            .foregroundColor: NSColor.white,
        ])
        let textSize = text.size()
        let diameter: CGFloat = 22
        let width = max(diameter, (textSize.width + 12).rounded(.up))
        let screen = localScreenBounds.insetBy(dx: 4, dy: 4)
        var rect = Draw.clamp(CGRect(x: area.minX + 8, y: area.minY + 8, width: width, height: diameter), into: screen)
        var attempts = 0
        while attempts < 20, let hit = placed.first(where: { $0.insetBy(dx: -3, dy: -3).intersects(rect) }) {
            rect.origin.x = hit.maxX + 6
            if rect.maxX > screen.maxX {
                rect.origin.x = max(screen.minX, area.minX + 8)
                rect.origin.y = hit.maxY + 6
            }
            rect = Draw.clamp(rect, into: screen)
            attempts += 1
        }
        rect = Draw.snap(rect, scale: scale)
        let path = Draw.roundedRect(rect, radius: diameter / 2)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: CGColor.white(0, alpha: 0.4))
        ctx.setFillColor(isActive ? OverlayPalette.blue : Self.inactiveBadge)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(CGColor.white(1, alpha: 0.9))
        ctx.addPath(Draw.roundedRect(rect.insetBy(dx: 0.75, dy: 0.75), radius: diameter / 2 - 0.75))
        ctx.strokePath()

        let font = Self.badgeFont
        // Optically center the digits: baseline at middle + half the cap height.
        let baseline = Draw.snap(rect.midY + font.capHeight / 2, scale: scale)
        text.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: baseline - font.ascender))
        return rect
    }
}
