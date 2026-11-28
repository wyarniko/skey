import AppKit

/// The HUD pill: dark translucent rounded rect with white semibold text.
/// The view is larger than the pill by `margin` on every side so the soft shadow is not clipped.
final class HUDView: NSView {
    static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let paddingX: CGFloat = 12
    static let paddingY: CGFloat = 6
    static let radius: CGFloat = 10
    static let margin: CGFloat = 12
    static let maxTextWidth: CGFloat = 640

    var text: String = "" {
        didSet { if text != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var attributed: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: text, attributes: [
            .font: Self.font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ])
    }

    private var textSize: CGSize {
        let size = attributed.size()
        return CGSize(width: min(size.width, Self.maxTextWidth).rounded(.up), height: size.height.rounded(.up))
    }

    /// Size of the pill itself.
    var pillSize: CGSize {
        let t = textSize
        let height = (Self.font.ascender - Self.font.descender).rounded(.up) + 2 * Self.paddingY
        return CGSize(width: max(t.width + 2 * Self.paddingX, height * 1.6).rounded(.up), height: height)
    }

    /// Size of the whole view (pill plus shadow margin).
    var fittingViewSize: CGSize {
        let p = pillSize
        return CGSize(width: p.width + 2 * Self.margin, height: p.height + 2 * Self.margin)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = Draw.deviceScale(ctx)
        let size = pillSize
        let pill = Draw.snap(CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                    width: size.width, height: size.height), scale: scale)
        let path = Draw.roundedRect(pill, radius: Self.radius)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: CGColor.white(0, alpha: 0.35))
        ctx.setFillColor(CGColor.hex(0x1C1C1E, alpha: 0.86))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setLineWidth(1 / scale)
        ctx.setStrokeColor(CGColor.white(1, alpha: 0.14))
        ctx.addPath(Draw.roundedRect(pill.insetBy(dx: 0.5 / scale, dy: 0.5 / scale), radius: Self.radius))
        ctx.strokePath()

        let t = textSize
        let font = Self.font
        // Center the line box (ascender + descender) vertically.
        let lineHeight = font.ascender - font.descender
        let top = Draw.snap(pill.midY - lineHeight / 2, scale: scale)
        let rect = CGRect(x: pill.midX - t.width / 2, y: top, width: t.width, height: lineHeight + 2)
        attributed.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
