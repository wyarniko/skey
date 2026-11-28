import AppKit
import QuartzCore
import SkeyCore

/// Offscreen rendering of the overlay content views (same drawing code as the live panels),
/// used by skey-probe to verify visuals without showing windows.
public enum OverlaySnapshot {
    /// Renders `state` as it would appear on a screen whose CG global frame is `screenFrame`.
    /// `background` is drawn first (e.g. a checkerboard or screenshot) so contrast can be judged.
    public static func png(hints state: HintOverlayState, screenFrame: CGRect, background: NSColor = .windowBackgroundColor) -> Data? {
        png(hints: state, screenFrame: screenFrame, drawBackground: fill(background))
    }

    public static func png(grid state: GridOverlayState, screenFrame: CGRect, background: NSColor = .windowBackgroundColor) -> Data? {
        png(grid: state, screenFrame: screenFrame, drawBackground: fill(background))
    }

    public static func png(scroll state: ScrollOverlayState, screenFrame: CGRect, background: NSColor = .windowBackgroundColor) -> Data? {
        png(scroll: state, screenFrame: screenFrame, drawBackground: fill(background))
    }

    /// Window switcher cards and outlines as they would appear on a screen whose CG global frame is `screenFrame`
    /// (cards of windows anchored on other screens are left out, as `OverlayManager.showWindows` does).
    public static func png(windows state: WindowOverlayState, screenFrame: CGRect,
                           background: NSColor = .windowBackgroundColor) -> Data? {
        png(windows: state, screenFrame: screenFrame, drawBackground: fill(background))
    }

    /// The search bar plus hint labels on a screen-sized canvas. The bar is placed like on screen (near the top of
    /// the visible frame, moved down when labels would be under it); the visible frame is `screenFrame` below a
    /// 24 pt menu bar. `bar.screenPoint` is ignored (the canvas is one screen).
    public static func png(search bar: SearchBarState, hints: HintOverlayState, screenFrame: CGRect,
                           background: NSColor = .windowBackgroundColor) -> Data? {
        png(search: bar, hints: hints, screenFrame: screenFrame, drawBackground: fill(background))
    }

    /// The cursor indicator on a small canvas around `state.cursor`, with the arrow cursor drawn at the cursor
    /// position so the offset can be judged.
    public static func png(cursorIndicator state: CursorIndicatorState, background: NSColor = .windowBackgroundColor) -> Data? {
        let frame = CGRect(x: state.cursor.x - 24, y: state.cursor.y - 20, width: 80, height: 76)
        return png(cursorIndicator: state, screenFrame: frame, drawBackground: fill(background))
    }

    public static func png(hud text: String, background: NSColor = .windowBackgroundColor) -> Data? {
        png(hud: text, drawBackground: fill(background))
    }

    // MARK: - Custom backgrounds

    /// Like `png(hints:screenFrame:background:)`, but the background is drawn by `drawBackground`, which is
    /// called with the canvas bounds (origin zero, size = `screenFrame.size`) while a flipped (y-down)
    /// AppKit graphics context is current. Lets callers paint a fake app window under the overlay.
    public static func png(hints state: HintOverlayState, screenFrame: CGRect,
                           drawBackground: @escaping (CGRect) -> Void) -> Data? {
        prepare()
        guard let view = makeHintView(state, screenFrame: screenFrame) else { return nil }
        return render(view, canvasSize: screenFrame.size, drawBackground: drawBackground)
    }

    public static func png(grid state: GridOverlayState, screenFrame: CGRect,
                           drawBackground: @escaping (CGRect) -> Void) -> Data? {
        prepare()
        guard isUsable(screenFrame) else { return nil }
        let view = GridOverlayView(frame: CGRect(origin: .zero, size: screenFrame.size))
        view.screenFrame = screenFrame
        view.paintsBackdrop = true
        view.state = state
        return render(view, canvasSize: screenFrame.size, drawBackground: drawBackground)
    }

    public static func png(scroll state: ScrollOverlayState, screenFrame: CGRect,
                           drawBackground: @escaping (CGRect) -> Void) -> Data? {
        prepare()
        guard isUsable(screenFrame) else { return nil }
        let view = ScrollOverlayView(frame: CGRect(origin: .zero, size: screenFrame.size))
        view.screenFrame = screenFrame
        view.state = state
        return render(view, canvasSize: screenFrame.size, drawBackground: drawBackground)
    }

    /// Like `png(windows:screenFrame:background:)` with a custom background (see `png(hints:screenFrame:drawBackground:)`).
    public static func png(windows state: WindowOverlayState, screenFrame: CGRect,
                           drawBackground: @escaping (CGRect) -> Void) -> Data? {
        prepare()
        guard let view = makeWindowView(state, screenFrame: screenFrame) else { return nil }
        return render(view, canvasSize: screenFrame.size, drawBackground: drawBackground)
    }

    /// Like `png(search:hints:screenFrame:background:)` with a custom background. `visibleFrame` (CG global) is where
    /// the bar is placed; nil = `screenFrame` below a 24 pt menu bar.
    public static func png(search bar: SearchBarState, hints: HintOverlayState, screenFrame: CGRect,
                           visibleFrame: CGRect? = nil, drawBackground: @escaping (CGRect) -> Void) -> Data? {
        prepare()
        guard let hintView = makeHintView(hints, screenFrame: screenFrame) else { return nil }
        let visible = visibleFrame ?? defaultVisibleFrame(screenFrame)
        let barRect = searchBarRect(bar, hints: hints, visible: visible)
        let host = SnapshotHostView(frame: CGRect(origin: .zero, size: screenFrame.size))
        host.drawBackground = drawBackground
        hintView.frame = host.bounds
        host.addSubview(hintView)
        if let barRect {
            let margin = SearchBarView.margin
            let barView = SearchBarView(frame: barRect.insetBy(dx: -margin, dy: -margin)
                .offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY))
            barView.state = bar
            host.addSubview(barView)
        }
        return render(host)
    }

    /// Where `png(search:hints:screenFrame:…)` puts the bar's pill (CG global, shadow margin excluded); nil when the
    /// visible frame is too small for one. For layout checks from skey-probe.
    public static func searchBarFrame(_ bar: SearchBarState, hints: HintOverlayState, screenFrame: CGRect,
                                      visibleFrame: CGRect? = nil) -> CGRect? {
        searchBarRect(bar, hints: hints, visible: visibleFrame ?? defaultVisibleFrame(screenFrame))
    }

    /// The cursor indicator as the live panel places it on a screen whose CG global frame is `screenFrame` (it
    /// moves to the other side of the cursor near the right / bottom edge), on a canvas of that size, with the
    /// arrow cursor drawn at `state.cursor`.
    public static func png(cursorIndicator state: CursorIndicatorState, screenFrame: CGRect,
                           drawBackground: @escaping (CGRect) -> Void) -> Data? {
        prepare()
        guard isUsable(screenFrame), state.cursor.x.isFinite, state.cursor.y.isFinite else { return nil }
        let frame = CursorIndicatorLayout.frame(cursor: state.cursor, screen: screenFrame, appearance: state.appearance)
        let host = SnapshotHostView(frame: CGRect(origin: .zero, size: screenFrame.size))
        let cursor = CGPoint(x: state.cursor.x - screenFrame.minX, y: state.cursor.y - screenFrame.minY)
        host.drawBackground = { bounds in
            drawBackground(bounds)
            drawArrowCursor(at: cursor)
        }
        let view = CursorIndicatorView(frame: frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY))
        view.style = state.style
        view.look = state.appearance
        host.addSubview(view)
        return render(host)
    }

    /// Card frames of `state.items` as laid out on a screen whose CG global frame is `screenFrame` (after the
    /// collision pass), CG global, indexed like `state.items`; nil for items whose card that screen does not draw
    /// (anchored on another screen, or hidden by the typed prefix). For layout checks from skey-probe.
    public static func windowCardFrames(_ state: WindowOverlayState, screenFrame: CGRect) -> [CGRect?] {
        prepare()
        var frames = [CGRect?](repeating: nil, count: state.items.count)
        guard let view = makeWindowView(state, screenFrame: screenFrame) else { return frames }
        let typed = state.typed.lowercased()
        for (source, rect) in view.cardFrames where state.items[source].label.lowercased().hasPrefix(typed) {
            frames[source] = rect.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        }
        return frames
    }

    /// The HUD pill centered on a small canvas (pill + shadow margin + 16 pt on each side).
    public static func png(hud text: String, drawBackground: @escaping (CGRect) -> Void) -> Data? {
        prepare()
        let view = HUDView(frame: .zero)
        view.text = text
        let size = view.fittingViewSize
        let canvas = CGSize(width: size.width + 32, height: size.height + 32)
        view.frame = CGRect(x: 16, y: 16, width: size.width, height: size.height)
        return render(view, canvasSize: canvas, contentFrame: view.frame, drawBackground: drawBackground)
    }

    /// Pill frames of `state.labels` as laid out on a screen whose CG global frame is `screenFrame` (after the
    /// collision pass), CG global, indexed like `state.labels`; nil for labels not drawn on that screen.
    /// For layout checks from skey-probe.
    public static func hintPillFrames(_ state: HintOverlayState, screenFrame: CGRect) -> [CGRect?] {
        prepare()
        var frames = [CGRect?](repeating: nil, count: state.labels.count)
        guard isUsable(screenFrame) else { return frames }
        let shown = onScreenIndices(state, screenFrame: screenFrame)
        guard let view = makeHintView(state, screenFrame: screenFrame) else { return frames }
        for (source, rect) in view.pillFrames where shown.indices.contains(source) {
            frames[shown[source]] = rect.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        }
        return frames
    }

    /// Average time to draw `state` once on a `screenFrame`-sized canvas, in seconds (overlay only, no
    /// background, no PNG encoding). For performance checks from skey-probe.
    public static func measureHintsDraw(_ state: HintOverlayState, screenFrame: CGRect, iterations: Int = 10) -> TimeInterval {
        prepare()
        guard let view = makeHintView(state, screenFrame: screenFrame),
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: rep) // warm up caches
        let n = max(1, iterations)
        let start = CACurrentMediaTime()
        for _ in 0..<n { view.cacheDisplay(in: view.bounds, to: rep) }
        return (CACurrentMediaTime() - start) / Double(n)
    }

    /// Average time to draw the grid once on a `screenFrame`-sized canvas, in seconds (overlay only).
    /// `paintsBackdrop` false measures what a live panel's CPU draw does (tints and dims are composited
    /// layers there); true includes the CG backdrop and opacity layer of the snapshot path.
    public static func measureGridDraw(_ state: GridOverlayState, screenFrame: CGRect, iterations: Int = 10,
                                       paintsBackdrop: Bool = false) -> TimeInterval {
        prepare()
        guard isUsable(screenFrame) else { return 0 }
        let view = GridOverlayView(frame: CGRect(origin: .zero, size: screenFrame.size))
        view.screenFrame = screenFrame
        view.paintsBackdrop = paintsBackdrop
        view.state = state
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: rep)
        let n = max(1, iterations)
        let start = CACurrentMediaTime()
        for _ in 0..<n { view.cacheDisplay(in: view.bounds, to: rep) }
        return (CACurrentMediaTime() - start) / Double(n)
    }

    // MARK: - Internals

    private static func fill(_ color: NSColor) -> (CGRect) -> Void {
        { rect in
            color.setFill()
            rect.fill()
        }
    }

    private static func isUsable(_ frame: CGRect) -> Bool {
        frame.width >= 1 && frame.height >= 1 && frame.width <= 16384 && frame.height <= 16384
            && frame.width.isFinite && frame.height.isFinite
    }

    private static func makeWindowView(_ state: WindowOverlayState, screenFrame: CGRect) -> WindowOverlayView? {
        guard isUsable(screenFrame) else { return nil }
        let view = WindowOverlayView(frame: CGRect(origin: .zero, size: screenFrame.size))
        view.screenFrame = screenFrame
        view.update(state, labelIndices: OverlayLayout.windowBuckets(state, frames: [screenFrame])[0])
        return view
    }

    private static func defaultVisibleFrame(_ screenFrame: CGRect) -> CGRect {
        let menuBar = min(24, screenFrame.height / 4)
        return CGRect(x: screenFrame.minX, y: screenFrame.minY + menuBar, width: screenFrame.width,
                      height: screenFrame.height - menuBar)
    }

    private static func searchBarRect(_ bar: SearchBarState, hints: HintOverlayState, visible: CGRect) -> CGRect? {
        let size = SearchBarLayout.barSize(visible: visible)
        guard size.width >= 1, visible.height >= size.height else { return nil }
        let avoided = SearchBarLayout.avoidedAnchors(hints, in: visible)
        let placement = SearchBarLayout.placement(barSize: size, visible: visible, avoiding: avoided.anchors,
                                                  focused: avoided.focused, current: .top)
        return SearchBarLayout.barRect(size: size, visible: visible, placement: placement)
    }

    /// The system arrow cursor with its hotspot at `point` (flipped context of the snapshot host).
    static func drawArrowCursor(at point: CGPoint) {
        let cursor = NSCursor.arrow
        let image = cursor.image
        let hotSpot = cursor.hotSpot // from the image's top-left
        let rect = CGRect(x: point.x - hotSpot.x, y: point.y - hotSpot.y, width: image.size.width,
                          height: image.size.height)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func makeHintView(_ state: HintOverlayState, screenFrame: CGRect) -> HintOverlayView? {
        guard isUsable(screenFrame) else { return nil }
        let view = HintOverlayView(frame: CGRect(origin: .zero, size: screenFrame.size))
        view.screenFrame = screenFrame
        var onScreen = state
        onScreen.labels = onScreenIndices(state, screenFrame: screenFrame).map { state.labels[$0] }
        view.update(onScreen)
        return view
    }

    /// Indices of the labels a screen with CG global frame `screenFrame` draws (as OverlayManager buckets them).
    private static func onScreenIndices(_ state: HintOverlayState, screenFrame: CGRect) -> [Int] {
        state.labels.indices.filter {
            OverlayLayout.screenIndex(for: state.labels[$0], position: state.position, frames: [screenFrame]) != nil
        }
    }

    /// AppKit drawing needs the shared application object to exist (skey-probe has no NSApplication run loop).
    static func prepare() {
        assert(Thread.isMainThread, "OverlaySnapshot renders on the main thread")
        _ = NSApplication.shared
    }

    private static func render(_ content: NSView, canvasSize: CGSize, contentFrame: CGRect? = nil,
                               drawBackground: @escaping (CGRect) -> Void) -> Data? {
        let host = SnapshotHostView(frame: CGRect(origin: .zero, size: canvasSize))
        host.drawBackground = drawBackground
        content.frame = contentFrame ?? host.bounds
        host.addSubview(content)
        return render(host)
    }

    /// Renders a host view whose subviews are already in place.
    private static func render(_ host: SnapshotHostView) -> Data? {
        bitmap(host)?.representation(using: .png, properties: [:])
    }

    /// The host view and its subviews drawn into a bitmap at the main screen's scale.
    static func bitmap(_ host: SnapshotHostView) -> NSBitmapImageRep? {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }
}

/// Flipped canvas that paints the snapshot background before its overlay subview draws.
final class SnapshotHostView: NSView {
    var drawBackground: ((CGRect) -> Void)?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.saveGraphicsState()
        drawBackground?(bounds)
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}
