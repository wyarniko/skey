import AppKit

/// Transparent, click-through, never-key panel used for every overlay window (screens, search bar, HUD,
/// cursor indicator).
///
/// Mission Control: a panel is drawn above the overview only with `.stationary` in its collection behavior (any
/// level other than normal defaults to `.transient`, which hides in Mission Control), so every panel has it, and
/// panels stay alive while the overview is open (they are ordered out and in, never re-created, unless the display
/// arrangement changes).
final class OverlayPanel: NSPanel {
    /// Level of the per-screen hint / grid / scroll / window-switcher panels: above menus and the Dock.
    static let contentLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
    /// Level of search mode's query bar: above the hint labels it is shown with, below the HUD.
    static let searchBarLevel = NSWindow.Level(rawValue: contentLevel.rawValue + 1)
    /// Level of the HUD: above the content panels and the search bar, so it stays on top whichever was
    /// ordered in last.
    static let hudLevel = NSWindow.Level(rawValue: contentLevel.rawValue + 2)
    /// Level of free mode's cursor indicator: on top of everything skey draws (it is tiny and sits by the cursor).
    static let indicatorLevel = NSWindow.Level(rawValue: contentLevel.rawValue + 3)

    init(frame: NSRect, level: NSWindow.Level = OverlayPanel.contentLevel) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hasShadow = false
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isExcludedFromWindowsMenu = true
        // Keep the panel exactly where we put it (borderless panels are not constrained, but be explicit).
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Never let AppKit move the panel below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Flipped, transparent container that hosts one overlay content view at a time.
final class OverlayRootView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The panel and content views covering one screen.
final class ScreenOverlay {
    enum Kind { case hints, grid, scroll, windows }

    let displayID: CGDirectDisplayID
    let panel: OverlayPanel
    private let root: OverlayRootView
    /// CG global frame of the screen.
    private(set) var cgFrame: CGRect
    private(set) var cocoaFrame: NSRect

    private(set) lazy var hintView: HintOverlayView = install(HintOverlayView(frame: root.bounds))
    private(set) lazy var gridView: GridContainerView = install(GridContainerView(frame: root.bounds))
    private(set) lazy var scrollView: ScrollOverlayView = install(ScrollOverlayView(frame: root.bounds))
    private(set) lazy var windowView: WindowOverlayView = install(WindowOverlayView(frame: root.bounds))
    private var visibleKind: Kind?

    init(displayID: CGDirectDisplayID, cocoaFrame: NSRect, cgFrame: CGRect) {
        self.displayID = displayID
        self.cocoaFrame = cocoaFrame
        self.cgFrame = cgFrame
        panel = OverlayPanel(frame: cocoaFrame)
        root = OverlayRootView(frame: NSRect(origin: .zero, size: cocoaFrame.size))
        root.autoresizingMask = [.width, .height]
        panel.contentView = root
    }

    private func install<V: OverlayContentView>(_ view: V) -> V {
        view.autoresizingMask = [.width, .height]
        view.screenFrame = cgFrame
        view.isHidden = true
        root.addSubview(view)
        return view
    }

    var isVisible: Bool { panel.isVisible }

    /// Shows only `kind`'s view and puts the panel on screen without activating anything.
    func show(_ kind: Kind) {
        visibleKind = kind
        hintViewIfLoaded?.isHidden = kind != .hints
        gridViewIfLoaded?.isHidden = kind != .grid
        scrollViewIfLoaded?.isHidden = kind != .scroll
        windowViewIfLoaded?.isHidden = kind != .windows
        if !panel.isVisible {
            panel.setFrame(cocoaFrame, display: false)
            panel.displayIfNeeded()
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        guard panel.isVisible || visibleKind != nil else { return }
        panel.orderOut(nil)
        visibleKind = nil
        hintViewIfLoaded?.clear()
        gridViewIfLoaded?.state = nil
        scrollViewIfLoaded?.state = nil
        windowViewIfLoaded?.clear()
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }

    // Lazy views that have been created (so hide() does not create views just to clear them).
    private var hintViewIfLoaded: HintOverlayView? { root.subviews.lazy.compactMap { $0 as? HintOverlayView }.first }
    private var gridViewIfLoaded: GridContainerView? { root.subviews.lazy.compactMap { $0 as? GridContainerView }.first }
    private var scrollViewIfLoaded: ScrollOverlayView? {
        root.subviews.lazy.compactMap { $0 as? ScrollOverlayView }.first
    }
    private var windowViewIfLoaded: WindowOverlayView? {
        root.subviews.lazy.compactMap { $0 as? WindowOverlayView }.first
    }
}

extension NSScreen {
    /// CGDirectDisplayID of this screen (0 when unavailable).
    var skeyOverlayDisplayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
