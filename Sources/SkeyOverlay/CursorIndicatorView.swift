import AppKit
import SkeyCore

/// Where free mode's cursor indicator goes. Pure geometry in CG global coordinates.
///
/// The indicator's center sits `offset` below-right of the cursor hotspot, clear of the arrow (whose body extends
/// about 13 × 21 pt below-right of its tip at the default pointer size; the offset grows with the Accessibility
/// pointer size). Near the right or bottom edge of the cursor's screen, where it would be cut off, it moves to the
/// left of / above the hotspot instead (`flippedOffset`), where the arrow never is.
enum CursorIndicatorLayout {
    /// Size of the indicator view at the default look: the largest shape plus its casing and shadow.
    static let viewSize = viewSize(for: .skeyDefault)
    static let offset = offset(for: .skeyDefault)
    static let flippedOffset = flippedOffset(for: .skeyDefault)
    /// Half the extent of the largest shape (the scrolling capsule is 24 pt tall), for the edge test.
    static let extent = extent(for: .skeyDefault)

    /// Square view that holds the scrolling capsule (2.4 × the dot) with its casing and shadow: 34 pt for the
    /// default 10 pt dot.
    static func viewSize(for a: FreeIndicatorAppearance) -> CGSize {
        let side = max(34, (CGFloat(a.size) * 2.4 + 10).rounded(.up))
        return CGSize(width: side, height: side)
    }

    static func offset(for a: FreeIndicatorAppearance) -> CGVector { CGVector(dx: a.offsetX, dy: a.offsetY) }

    static func extent(for a: FreeIndicatorAppearance) -> CGFloat { CGFloat(a.size) * 1.2 }

    /// Left of / above the hotspot, clear of it by a point.
    static func flippedOffset(for a: FreeIndicatorAppearance) -> CGVector {
        let d = -(1 + extent(for: a))
        return CGVector(dx: d, dy: d)
    }

    /// Center of the indicator for a cursor at `cursor` on a screen with CG frame `screen` (nil = no edge test).
    /// `cursorScale` is the system pointer size (1 = default, see `systemCursorScale`).
    static func center(cursor: CGPoint, screen: CGRect?, cursorScale: CGFloat = 1,
                       appearance: FreeIndicatorAppearance = .skeyDefault) -> CGPoint {
        let s = cursorScale.isFinite ? Draw.clamp(cursorScale, 1, 4) : 1
        let offset = offset(for: appearance), flipped = flippedOffset(for: appearance), extent = extent(for: appearance)
        var x = cursor.x + offset.dx * s
        var y = cursor.y + offset.dy * s
        if let screen, screen.width > 0, screen.height > 0 {
            if x + extent > screen.maxX { x = cursor.x + flipped.dx }
            if y + extent > screen.maxY { y = cursor.y + flipped.dy }
        }
        return CGPoint(x: x, y: y)
    }

    /// Frame of the indicator view (CG global, whole points) for a cursor at `cursor`.
    static func frame(cursor: CGPoint, screen: CGRect?, cursorScale: CGFloat = 1,
                      appearance: FreeIndicatorAppearance = .skeyDefault) -> CGRect {
        let c = center(cursor: cursor, screen: screen, cursorScale: cursorScale, appearance: appearance)
        let size = viewSize(for: appearance)
        return CGRect(x: (c.x - size.width / 2).rounded(), y: (c.y - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }

    /// The Accessibility pointer size (`com.apple.universalaccess` `mouseDriverCursorSize`, 1 … 4; 1 when unset).
    /// A preferences read (an XPC round trip to cfprefsd), not free: never on the event tap's path; the overlay
    /// reads it through `CursorScaleCache`. Any thread.
    static func systemCursorScale() -> CGFloat {
        let value = CFPreferencesCopyAppValue("mouseDriverCursorSize" as CFString, "com.apple.universalaccess" as CFString)
        guard let number = value as? NSNumber else { return 1 }
        let size = number.doubleValue
        return size.isFinite ? Draw.clamp(CGFloat(size), 1, 4) : 1
    }
}

/// The system pointer size, cached for the cursor indicator. The indicator first appears inside the event tap's
/// callback (free mode's activation), where a preferences read must not run, so the overlay places it with `value`
/// and calls `refresh()` off that path (`OverlayManager`: at launch, on display changes, whenever an app is
/// activated and whenever the indicator hides). Main thread only; the read itself runs on a utility queue.
final class CursorScaleCache {
    /// The last value read, clamped to 1 … 4; 1 (the default pointer size) until the first read lands.
    private(set) var value: CGFloat = 1
    private let read: @Sendable () -> CGFloat
    private let queue = DispatchQueue(label: "dev.skey.overlay.cursor-scale", qos: .utility)
    /// A read is queued or running.
    private var reading = false
    /// `refresh()` was called while a read was running: read once more after it.
    private var readAgain = false
    private var waiters: [() -> Void] = []

    init(read: @escaping @Sendable () -> CGFloat = { CursorIndicatorLayout.systemCursorScale() }) {
        self.read = read
    }

    /// Reads the pointer size on the utility queue and stores it on the main thread; returns at once. Calls made
    /// while a read is running fold into one more read after it. `completion` runs on the main thread once `value`
    /// holds a read that started after this call.
    func refresh(completion: (() -> Void)? = nil) {
        assert(Thread.isMainThread, "CursorScaleCache is main-thread only")
        if let completion { waiters.append(completion) }
        if reading {
            readAgain = true
            return
        }
        reading = true
        let read = self.read
        queue.async { [weak self] in
            let scale = read()
            DispatchQueue.main.async {
                guard let self else { return }
                self.value = scale.isFinite ? Draw.clamp(scale, 1, 4) : 1
                self.reading = false
                if self.readAgain {
                    self.readAgain = false
                    self.refresh()
                    return
                }
                let done = self.waiters
                self.waiters = []
                for waiter in done { waiter() }
            }
        }
    }
}

/// Draws the indicator shape centered in its bounds, sized and colored by `look` (a 10 pt dot by default):
/// - `.normal`: a dot with a casing;
/// - `.buttonDown`: a larger dot with a light center (a button is held: drag);
/// - `.scrolling`: a capsule with up / down chevrons.
final class CursorIndicatorView: NSView {
    var style: CursorIndicatorState.Style = .normal {
        didSet { if style != oldValue { needsDisplay = true } }
    }

    /// Size and colors (not `NSView.appearance`).
    var look: FreeIndicatorAppearance = .skeyDefault {
        didSet { if look != oldValue { needsDisplay = true } }
    }

    private static let shadow = CGColor.white(0, alpha: 0.45)
    /// The light center and chevrons when the casing is clear.
    private static let light = CGColor.white(1, alpha: 0.95)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = Draw.deviceScale(ctx)
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let a = look
        let size = CGFloat(a.size)
        let casing = a.casing.isClear ? nil : a.casing.cgColor
        switch style {
        case .normal:
            drawDot(center: c, radius: size / 2, color: a.normal.cgColor, casing: casing, ctx: ctx, scale: scale)
        case .buttonDown:
            drawDot(center: c, radius: size * 0.7, color: a.buttonDown.cgColor, casing: casing, ctx: ctx, scale: scale)
            let d = size * 0.45
            ctx.setFillColor(casing ?? Self.light)
            ctx.fillEllipse(in: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
        case .scrolling:
            drawScrollCapsule(center: c, size: size, color: a.scrolling.cgColor, casing: casing, ctx: ctx, scale: scale)
        }
    }

    /// A shadowed dot of `radius` in `color`, on a casing 2 pt wider when there is one.
    private func drawDot(center c: CGPoint, radius inner: CGFloat, color: CGColor, casing: CGColor?, ctx: CGContext,
                         scale: CGFloat) {
        let outer = inner + 2
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 3 * scale, color: Self.shadow)
        if let casing {
            ctx.setFillColor(casing)
            ctx.fillEllipse(in: CGRect(x: c.x - outer, y: c.y - outer, width: 2 * outer, height: 2 * outer))
            ctx.restoreGState()
        }
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: c.x - inner, y: c.y - inner, width: 2 * inner, height: 2 * inner))
        if casing == nil { ctx.restoreGState() }
    }

    private func drawScrollCapsule(center c: CGPoint, size: CGFloat, color: CGColor, casing: CGColor?, ctx: CGContext,
                                   scale: CGFloat) {
        let k = size / 10
        let outer = CGRect(x: c.x - 7.5 * k, y: c.y - 12 * k, width: 15 * k, height: 24 * k)
        let inner = outer.insetBy(dx: 2, dy: 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 3 * scale, color: Self.shadow)
        if let casing {
            ctx.setFillColor(casing)
            ctx.addPath(Draw.roundedRect(outer, radius: outer.width / 2))
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.setFillColor(color)
        ctx.addPath(Draw.roundedRect(inner, radius: inner.width / 2))
        ctx.fillPath()
        if casing == nil { ctx.restoreGState() }
        // Chevrons: ^ in the upper half, v in the lower half.
        let chevrons = CGMutablePath()
        chevrons.move(to: CGPoint(x: c.x - 3 * k, y: c.y - 3 * k))
        chevrons.addLine(to: CGPoint(x: c.x, y: c.y - 6 * k))
        chevrons.addLine(to: CGPoint(x: c.x + 3 * k, y: c.y - 3 * k))
        chevrons.move(to: CGPoint(x: c.x - 3 * k, y: c.y + 3 * k))
        chevrons.addLine(to: CGPoint(x: c.x, y: c.y + 6 * k))
        chevrons.addLine(to: CGPoint(x: c.x + 3 * k, y: c.y + 3 * k))
        ctx.setStrokeColor(casing ?? Self.light)
        ctx.setLineWidth(1.6 * k)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(chevrons)
        ctx.strokePath()
    }
}
