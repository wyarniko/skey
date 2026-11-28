import AppKit
import SkeyCore
import SkeyPlatform

/// Owns the transparent, click-through overlay panels (one per NSScreen, created lazily, rebuilt when
/// the display arrangement changes, see `onScreensChanged`), the search bar panel, a small HUD panel and the
/// cursor indicator panel.
///
/// Panels: borderless non-activating NSPanel, `isOpaque = false`, clear background, `ignoresMouseEvents = true`,
/// `hasShadow = false`, level above menus and the Dock (CGWindowLevelForKey(.assistiveTechHighWindow); the search
/// bar one level higher, the HUD two and the cursor indicator three, so labels never cover them),
/// collectionBehavior [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle] (`.stationary` keeps
/// them drawn above Mission Control), never key or main window, so the frontmost app keeps focus. Panels live as
/// long as the display arrangement does: hiding orders them out, it never closes them. Content views are flipped
/// (y down) and draw with Core Graphics in `draw(_:)` for speed (1000+ labels must render in < 16 ms).
///
/// Showing a new state replaces the previous one; only one of hints / grid / scroll / windows is visible at a
/// time. The search bar and the cursor indicator are independent of them. Main thread only.
public final class OverlayManager {
    public static let shared = OverlayManager()

    private enum Content {
        case hints(HintOverlayState)
        case grid(GridOverlayState)
        case scroll(ScrollOverlayState)
        case windows(WindowOverlayState)
    }

    /// One screen of the display arrangement.
    private struct ScreenLayout: Equatable {
        var displayID: CGDirectDisplayID
        var cocoaFrame: NSRect
        var cgFrame: CGRect
    }

    /// What is currently shown (re-applied after a display change when nobody handles `onScreensChanged`).
    private var content: Content?
    private var screens: [CGDirectDisplayID: ScreenOverlay] = [:]
    private var screenObserver: NSObjectProtocol?
    /// NSWorkspace app activations: refresh `cursorScale` (System Settings, where the pointer size changes, was left).
    private var activationObserver: NSObjectProtocol?
    /// Display arrangement as of the last screen-parameters notification (or creation).
    private var knownLayout: [ScreenLayout]

    /// Called on the main thread after the display arrangement changed: a screen was added, removed, moved
    /// or resized (Dock and menu bar changes don't count). By then the overlay has dropped what it showed
    /// and hidden the HUD, the search bar and the cursor indicator, because the CG global coordinates it was
    /// given may no longer match the screens, so the active mode should end, or re-target and show itself again.
    /// When nil, the overlay shows its last state (content, search bar, HUD, cursor indicator) again on the new
    /// screens instead.
    public var onScreensChanged: (() -> Void)?

    private var hudPanel: OverlayPanel?
    private var hudView: HUDView?
    private var hudText: String?
    private var hudScreenPoint: CGPoint?
    private var hudFade: DispatchWorkItem?
    /// Bumped by every show / flash / hide so a stale fade never hides a newer HUD.
    private var hudGeneration = 0

    private var searchPanel: OverlayPanel?
    private var searchView: SearchBarView?
    /// The search bar's state while it is shown.
    private var searchBar: SearchBarState?
    /// Where the bar sits while it is shown (reset to top when it is hidden).
    private var searchPlacement: SearchBarLayout.Placement = .top

    private var indicatorPanel: OverlayPanel?
    private var indicatorView: CursorIndicatorView?
    /// The cursor indicator's state while it is shown.
    private var indicatorState: CursorIndicatorState?
    /// System pointer size, cached: showing the indicator never reads preferences (it runs inside the event tap).
    private let cursorScale = CursorScaleCache()

    /// Distance of the HUD pill's bottom edge above the bottom of the visible frame.
    static let hudBottomOffset: CGFloat = 70

    public init() {
        knownLayout = Self.screenLayout()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.screenParametersChanged()
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.cursorScale.refresh()
        }
        // The first read, on the main queue whichever thread first touched `shared`.
        DispatchQueue.main.async { [weak self] in self?.cursorScale.refresh() }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    /// Labels are distributed to the screens their anchors intersect.
    public func showHints(_ state: HintOverlayState) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        content = .hints(state)
        let overlays = currentScreens()
        let frames = overlays.map(\.cgFrame)
        var buckets = [[HintLabelModel]](repeating: [], count: overlays.count)
        for label in state.labels {
            if let i = OverlayLayout.screenIndex(for: label, position: state.position, frames: frames) {
                buckets[i].append(label)
            }
        }
        for (i, overlay) in overlays.enumerated() {
            guard !buckets[i].isEmpty else { overlay.hide(); continue }
            var perScreen = state
            perScreen.labels = buckets[i]
            overlay.hintView.update(perScreen)
            overlay.show(.hints)
        }
        if searchBar != nil { layoutSearchBar() }
    }

    /// Draws on the screen that contains `state.bounds`' center.
    public func showGrid(_ state: GridOverlayState) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        content = .grid(state)
        let overlays = currentScreens()
        let target = OverlayLayout.bestScreenIndex(for: state.bounds, frames: overlays.map(\.cgFrame))
        for (i, overlay) in overlays.enumerated() {
            if i == target {
                overlay.gridView.state = state
                overlay.show(.grid)
            } else {
                overlay.hide()
            }
        }
    }

    /// Rounded border around the active area, thinner borders + number badges on the others.
    public func showScroll(_ state: ScrollOverlayState) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        content = .scroll(state)
        for overlay in currentScreens() {
            let frame = overlay.cgFrame
            if state.areas.contains(where: { $0.intersects(frame) }) {
                overlay.scrollView.state = state
                overlay.show(.scroll)
            } else {
                overlay.hide()
            }
        }
    }

    /// Window switcher labels: one large label per window plus a thin outline of its frame. Replaces hints /
    /// grid / scroll like they replace each other.
    ///
    /// Each card is drawn on the screen containing its anchor (else the one its frame overlaps most; a window on no
    /// screen gets no card), centered on the anchor, kept inside that screen and moved apart from the cards of
    /// windows in front of it when they would overlap. Outlines are drawn on every screen the frame intersects.
    /// Items not matching `typed` are hidden, card and outline.
    public func showWindows(_ state: WindowOverlayState) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        content = .windows(state)
        let overlays = currentScreens()
        let frames = overlays.map(\.cgFrame)
        let buckets = OverlayLayout.windowBuckets(state, frames: frames)
        for (i, overlay) in overlays.enumerated() {
            guard OverlayLayout.screenShowsWindows(state, frame: frames[i], labelIndices: buckets[i]) else {
                overlay.hide()
                continue
            }
            overlay.windowView.update(state, labelIndices: buckets[i])
            overlay.show(.windows)
        }
    }

    /// Search mode's query bar. Coexists with hint labels (it is its own panel, below the HUD's level).
    ///
    /// Drawn on the screen containing `state.screenPoint` (else the screen with the mouse), centered near the top
    /// of its visible frame; while visible hint labels would be under it there, it moves to the lower part of that
    /// screen (`SearchBarLayout`). Click-through like every overlay panel; it never takes keyboard focus (search
    /// mode gets its keys from the event tap).
    public func showSearchBar(_ state: SearchBarState) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        if searchBar == nil || searchPanel?.isVisible != true { searchPlacement = .top }
        searchBar = state
        layoutSearchBar()
    }

    public func hideSearchBar() {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        searchPanel?.orderOut(nil)
        searchView?.state = nil
        searchBar = nil
        searchPlacement = .top
    }

    /// Free mode's dot near the cursor (its own tiny panel; cheap to call every frame).
    ///
    /// The dot sits below-right of the cursor (farther with a larger Accessibility pointer size), or left of / above
    /// it near the right / bottom edge of the cursor's screen (`CursorIndicatorLayout`). A call with the state already
    /// shown does nothing; a new position only moves the panel, a new style redraws it. The pointer size is cached
    /// (`CursorScaleCache`, refreshed at launch, on display changes, on app activations and when the indicator
    /// hides), so this never reads preferences: it runs inside the event tap when free mode activates.
    public func showCursorIndicator(_ state: CursorIndicatorState) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        guard state.cursor.x.isFinite, state.cursor.y.isFinite else { return }
        let (panel, view) = indicatorPanelAndView()
        if state == indicatorState, panel.isVisible { return }
        indicatorState = state
        view.style = state.style
        view.look = state.appearance
        let screen = knownLayout.lazy.map(\.cgFrame).first { $0.insetBy(dx: -1, dy: -1).contains(state.cursor) }
        let frame = CursorIndicatorLayout.frame(cursor: state.cursor, screen: screen, cursorScale: cursorScale.value,
                                                appearance: state.appearance)
        let origin = NSPoint(x: frame.minX, y: primaryHeight - frame.maxY)
        if panel.frame.size != frame.size {
            // A different dot size (Appearance): the panel grows or shrinks with it.
            panel.setFrame(NSRect(origin: origin, size: frame.size), display: false)
            view.frame = NSRect(origin: .zero, size: frame.size)
        } else if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
        }
        if view.needsDisplay { panel.displayIfNeeded() }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    public func hideCursorIndicator() {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        let wasShown = indicatorState != nil
        indicatorPanel?.orderOut(nil)
        indicatorState = nil
        // Picks up a pointer size changed meanwhile, for the next time the indicator appears.
        if wasShown { cursorScale.refresh() }
    }

    /// Small rounded pill with `text` (mode name, current action, "Scanning…", "Chain").
    /// Placed bottom-center of the screen with the mouse, or of the screen containing `screenPoint`.
    /// Does not auto-hide; call `hideHUD()`.
    public func showHUD(_ text: String, screenPoint: CGPoint? = nil) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        cancelHUDFade()
        presentHUD(text, screenPoint: screenPoint)
    }

    /// Like `showHUD` but fades out after `duration` seconds. `screenPoint` picks the screen like in `showHUD`.
    public func flashHUD(_ text: String, duration: TimeInterval = 1.0, screenPoint: CGPoint? = nil) {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        cancelHUDFade()
        presentHUD(text, screenPoint: screenPoint)
        let generation = hudGeneration
        let work = DispatchWorkItem { [weak self] in
            self?.fadeOutHUD(generation: generation)
        }
        hudFade = work
        let delay = duration.isFinite ? max(0, duration) : 1.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func hideHUD() {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        cancelHUDFade()
        hudPanel?.orderOut(nil)
        hudText = nil
        hudScreenPoint = nil
    }

    /// Hides hints / grid / scroll / window overlays, the search bar, the cursor indicator and the HUD.
    public func hideAll() {
        assert(Thread.isMainThread, "OverlayManager is main-thread only")
        content = nil
        for overlay in screens.values { overlay.hide() }
        hideSearchBar()
        hideCursorIndicator()
        hideHUD()
    }

    // MARK: - Screens

    /// Overlays for the current screens in NSScreen order, creating or updating panels as needed.
    private func currentScreens() -> [ScreenOverlay] {
        var seen = Set<CGDirectDisplayID>()
        var result: [ScreenOverlay] = []
        for screen in NSScreen.screens {
            let id = screen.skeyOverlayDisplayID
            guard seen.insert(id).inserted else { continue }
            let cocoaFrame = screen.frame
            let cgFrame = ScreenGeometry.cgFrame(of: screen)
            if let existing = screens[id], existing.cocoaFrame == cocoaFrame, existing.cgFrame == cgFrame {
                result.append(existing)
                continue
            }
            screens[id]?.close()
            let overlay = ScreenOverlay(displayID: id, cocoaFrame: cocoaFrame, cgFrame: cgFrame)
            screens[id] = overlay
            result.append(overlay)
        }
        for (id, overlay) in screens where !seen.contains(id) {
            overlay.close()
            screens[id] = nil
        }
        return result
    }

    /// The current display arrangement, in NSScreen order.
    private static func screenLayout() -> [ScreenLayout] {
        var seen = Set<CGDirectDisplayID>()
        return NSScreen.screens.compactMap { screen in
            let id = screen.skeyOverlayDisplayID
            guard seen.insert(id).inserted else { return nil }
            return ScreenLayout(displayID: id, cocoaFrame: screen.frame, cgFrame: ScreenGeometry.cgFrame(of: screen))
        }
    }

    private func screenParametersChanged() {
        cursorScale.refresh()
        let layout = Self.screenLayout()
        guard layout != knownLayout else {
            // Only visible frames changed (Dock, menu bar): the panels still cover their screens, but the
            // search bar and the HUD are placed in the visible frame.
            if searchBar != nil { layoutSearchBar() }
            if let hudText, let hudPanel, hudPanel.isVisible {
                presentHUD(hudText, screenPoint: hudScreenPoint)
            }
            return
        }
        knownLayout = layout
        for overlay in screens.values { overlay.close() }
        screens.removeAll()
        guard let onScreensChanged else {
            if let content {
                switch content {
                case .hints(let state): showHints(state)
                case .grid(let state): showGrid(state)
                case .scroll(let state): showScroll(state)
                case .windows(let state): showWindows(state)
                }
            }
            if searchBar != nil { layoutSearchBar() }
            if let indicatorState {
                self.indicatorState = nil // force a re-placement on the new screens
                showCursorIndicator(indicatorState)
            }
            if let hudText, let hudPanel, hudPanel.isVisible {
                presentHUD(hudText, screenPoint: hudScreenPoint)
            }
            return
        }
        // The stored state is in coordinates of the old arrangement: drop it rather than show it at
        // positions that may now be on another screen, or on none.
        content = nil
        hideSearchBar()
        hideCursorIndicator()
        hideHUD()
        onScreensChanged()
    }

    /// Height of the primary display (CG ↔ Cocoa conversion) from the cached arrangement.
    private var primaryHeight: CGFloat {
        if let primary = knownLayout.first, primary.cocoaFrame.origin == .zero { return primary.cocoaFrame.height }
        return ScreenGeometry.primaryHeight
    }

    // MARK: - Search bar

    /// Places the search bar for `searchBar` (screen, top / bottom spot) and puts it on screen.
    private func layoutSearchBar() {
        guard let state = searchBar else { return }
        let screen = state.screenPoint.flatMap { ScreenGeometry.screen(containing: $0) } ?? ScreenGeometry.screenWithMouse()
        let visible = ScreenGeometry.cgVisibleFrame(of: screen)
        let size = SearchBarLayout.barSize(visible: visible)
        guard size.width >= 1 else { return }
        if case .hints(let hints)? = content {
            let avoided = SearchBarLayout.avoidedAnchors(hints, in: visible)
            searchPlacement = SearchBarLayout.placement(barSize: size, visible: visible, avoiding: avoided.anchors,
                                                        focused: avoided.focused, current: searchPlacement)
        }
        let bar = SearchBarLayout.barRect(size: size, visible: visible, placement: searchPlacement)
        let margin = SearchBarView.margin
        let frame = ScreenGeometry.cocoaRect(fromCG: bar.insetBy(dx: -margin, dy: -margin))

        let panel: OverlayPanel
        let view: SearchBarView
        if let p = searchPanel, let v = searchView {
            panel = p
            view = v
        } else {
            panel = OverlayPanel(frame: frame, level: OverlayPanel.searchBarLevel)
            view = SearchBarView(frame: NSRect(origin: .zero, size: frame.size))
            panel.contentView = view
            searchPanel = panel
            searchView = view
        }
        view.state = state
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if view.frame.size != frame.size { view.frame = NSRect(origin: .zero, size: frame.size) }
        panel.displayIfNeeded()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    // MARK: - Cursor indicator

    private func indicatorPanelAndView() -> (OverlayPanel, CursorIndicatorView) {
        if let panel = indicatorPanel, let view = indicatorView { return (panel, view) }
        let size = CursorIndicatorLayout.viewSize
        let panel = OverlayPanel(frame: NSRect(origin: .zero, size: size), level: OverlayPanel.indicatorLevel)
        let view = CursorIndicatorView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = view
        indicatorPanel = panel
        indicatorView = view
        return (panel, view)
    }

    // MARK: - HUD

    private func presentHUD(_ text: String, screenPoint: CGPoint?) {
        let panel: OverlayPanel
        let view: HUDView
        if let p = hudPanel, let v = hudView {
            panel = p
            view = v
        } else {
            panel = OverlayPanel(frame: NSRect(x: 0, y: 0, width: 100, height: 40), level: OverlayPanel.hudLevel)
            view = HUDView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
            panel.contentView = view
            hudPanel = panel
            hudView = view
        }
        view.text = text
        hudText = text
        hudScreenPoint = screenPoint

        let screen = screenPoint.flatMap { ScreenGeometry.screen(containing: $0) } ?? ScreenGeometry.screenWithMouse()
        let visible = screen.visibleFrame
        let size = view.fittingViewSize
        let origin = NSPoint(x: (visible.midX - size.width / 2).rounded(),
                             y: (visible.minY + Self.hudBottomOffset - HUDView.margin).rounded())
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        view.frame = NSRect(origin: .zero, size: size)
        view.needsDisplay = true
        panel.alphaValue = 1
        panel.displayIfNeeded()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func cancelHUDFade() {
        hudGeneration &+= 1
        hudFade?.cancel()
        hudFade = nil
        if let panel = hudPanel, panel.alphaValue < 1 {
            // Supersede a running fade-out animation.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = 1
            }
            panel.alphaValue = 1
        }
    }

    private func fadeOutHUD(generation: Int) {
        guard generation == hudGeneration, let panel = hudPanel, panel.isVisible else { return }
        hudFade = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, generation == self.hudGeneration else { return }
            panel.orderOut(nil)
            panel.alphaValue = 1
            self.hudText = nil
            self.hudScreenPoint = nil
        })
    }
}

/// Pure placement helpers shared by the live panels and the offscreen snapshots.
enum OverlayLayout {
    /// The point of `anchor` a label is attached to for `position`.
    static func anchorPoint(_ anchor: CGRect, position: LabelPosition) -> CGPoint {
        switch position {
        case .topLeft: return CGPoint(x: anchor.minX, y: anchor.minY)
        case .leftCenter: return CGPoint(x: anchor.minX, y: anchor.midY)
        case .center: return CGPoint(x: anchor.midX, y: anchor.midY)
        }
    }

    /// Each label goes to exactly one screen: the one containing its anchor point, else the one its anchor
    /// overlaps most, else none (anchor off every screen).
    static func screenIndex(for label: HintLabelModel, position: LabelPosition, frames: [CGRect]) -> Int? {
        let point = anchorPoint(label.anchor, position: position)
        if let i = frames.firstIndex(where: { $0.contains(point) }) { return i }
        return largestOverlap(label.anchor, frames: frames)
    }

    /// Screen that draws a window switcher card: the one containing its anchor, else the one its window frame
    /// overlaps most, else none (window on no screen).
    static func screenIndex(forWindow item: WindowLabelModel, frames: [CGRect]) -> Int? {
        if let i = frames.firstIndex(where: { $0.contains(item.anchor) }) { return i }
        return largestOverlap(item.frame, frames: frames)
    }

    /// For each screen frame, the indices of `state.items` whose card it draws (all items, typed prefix or not:
    /// the view hides non-matching ones, so typing does not move cards between screens).
    static func windowBuckets(_ state: WindowOverlayState, frames: [CGRect]) -> [[Int]] {
        var buckets = [[Int]](repeating: [], count: frames.count)
        for (i, item) in state.items.enumerated() {
            if let s = screenIndex(forWindow: item, frames: frames) { buckets[s].append(i) }
        }
        return buckets
    }

    /// Whether a screen with frame `frame` has anything to draw for `state`: a card or an outline of an item
    /// matching the typed prefix.
    static func screenShowsWindows(_ state: WindowOverlayState, frame: CGRect, labelIndices: [Int]) -> Bool {
        let typed = state.typed.lowercased()
        func matches(_ item: WindowLabelModel) -> Bool { item.label.lowercased().hasPrefix(typed) }
        if labelIndices.contains(where: { state.items.indices.contains($0) && matches(state.items[$0]) }) { return true }
        return state.items.contains { matches($0) && $0.frame.intersects(frame) }
    }

    /// Screen containing the center of `rect`, else the one it overlaps most.
    static func bestScreenIndex(for rect: CGRect, frames: [CGRect]) -> Int? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if let i = frames.firstIndex(where: { $0.contains(center) }) { return i }
        return largestOverlap(rect, frames: frames)
    }

    private static func largestOverlap(_ rect: CGRect, frames: [CGRect]) -> Int? {
        var best: Int?
        var bestArea: CGFloat = 0
        for (i, frame) in frames.enumerated() {
            let r = frame.intersection(rect)
            guard !r.isNull else { continue }
            // Zero-size anchors (points) still count when they touch the frame.
            let area = max(r.width * r.height, 1e-6)
            if area > bestArea {
                bestArea = area
                best = i
            }
        }
        return best
    }
}
