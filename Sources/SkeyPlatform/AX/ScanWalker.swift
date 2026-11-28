import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore

/// One scan of one application. Runs synchronously on the scanner's background queue.
///
/// Traversal is an explicit-stack DFS (no recursion, so deep web trees cannot overflow a secondary
/// thread's stack). Every node costs one round trip (`AXUIElementCopyMultipleAttributeValues`); the
/// main levers for speed are pruning subtrees outside the clip rect, AXVisibleRows for big tables, not
/// descending into leaf-like controls, and capped numbers of AXPress action lookups (native and web).
final class ScanWalker {
    struct Flags: OptionSet {
        let rawValue: UInt8
        /// Inside an AXWebArea. Chromium lists AXPress only on elements with a click action there (links,
        /// buttons and elements with a click handler); Gecko lists it on nearly everything.
        static let inWeb = Flags(rawValue: 1 << 0)
        /// Inside a native menu (context menu or a menu bar item's menu).
        static let inMenu = Flags(rawValue: 1 << 1)
        /// Below a row that became a target: cells, texts and images are covered by the row.
        static let inRowTarget = Flags(rawValue: 1 << 2)
        /// This node is not a target itself (menu bar items when includeMenuBar is off); not inherited.
        static let noTarget = Flags(rawValue: 1 << 3)
        /// Below a web button or link target: generic elements there are parts of that control, not
        /// targets of their own, so their AXPress is not looked up.
        static let inWebControl = Flags(rawValue: 1 << 4)
    }

    struct Item {
        var element: AXUIElement
        /// Attributes already read (window children, menu bar items).
        var node: AXNode?
        var clip: CGRect
        /// Visible frame of the nearest clickable ancestor (dedup reference).
        var ancestorTarget: CGRect?
        var flags: Flags
        var depth: Int
        /// Levels below a row target (0 = not inside one).
        var rowDepth: Int
        var parentRole: String
        /// Index into `occluderSets`.
        var occluders: Int
    }

    /// A target before its title is final.
    private struct Found {
        let element: AXUIElement
        let role: String
        let subrole: String?
        var title: String?
        let frame: CGRect
        let visibleFrame: CGRect
        /// AXTitle and AXDescription as the walk read them (`title` may be replaced by `fillMissingTitles`).
        let axTitle: String?
        let axDescription: String?
        /// AXChildren from the walk batch; kept only with `collectSearchText` (child-text fallback).
        let children: [AXUIElement]
        /// A generic web element (group, image, cell) that became a target through AXPress only.
        var webPress = false
        var searchText: [SearchField] = []
    }

    // Tunables
    private static let maxDepth = 120
    /// A target's visible frame must be at least this wide and tall (points) to get a label.
    private static let minTargetSide: CGFloat = 4
    private static let maxActionLookups = 250
    /// AXPress lookups for generic elements inside web areas (one round trip each, ~0.05 ms in Chromium).
    private static let maxWebActionLookups = 800
    /// A press-only web target that holds this many other targets is a container (a tab strip, a list
    /// with a click handler), not a control: it is dropped and its contents keep their labels.
    static let containerTargetCount = 2
    private static let maxLazyTitleReads = 200
    private static let maxChromiumRetries = 8
    private static let chromiumRetryDelay: TimeInterval = 0.15
    /// Other apps' windows at or above this level (menu bar, status items, pop-up menus, overlays) are
    /// not counted as hiding the scanned app's windows.
    private static let menuBarLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
    private static let popUpMenuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))

    /// Always clickable (when enabled and visible).
    private static let clickableRoles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXComboBox",
        "AXTextField", "AXTextArea", "AXSlider", "AXIncrementor", "AXDisclosureTriangle", "AXMenuItem",
        "AXMenuBarItem", "AXColorWell", "AXDockItem",
    ]
    /// Clickable only when they expose AXPress (outside web areas, capped lookups).
    private static let pressCandidateRoles: Set<String> = ["AXImage", "AXCell", "AXGroup", "AXStaticText"]
    /// The same inside Chromium web areas (divs and spans with a click handler are AXGroup there; text runs
    /// never carry the action, so AXStaticText is not looked up). Rows: `isClickable`.
    private static let webPressCandidateRoles: Set<String> = ["AXImage", "AXCell", "AXGroup"]
    /// Covered by an enclosing row target.
    private static let rowCoveredRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXStaticText", "AXImage", "AXCell", "AXGroup",
    ]
    /// Containers whose frame clips their descendants.
    private static let clippingRoles: Set<String> = ["AXScrollArea", "AXWebArea", "AXWindow", "AXSheet", "AXPopover"]
    /// Roles whose subtree may extend outside the parent clip (shown in their own layer).
    private static let ownLayerRoles: Set<String> = ["AXPopover", "AXMenu"]
    /// Containers that can hold thousands of rows; prefer AXVisibleRows / AXVisibleChildren.
    private static let bigContainerRoles: Set<String> = ["AXTable", "AXOutline", "AXList", "AXBrowser"]
    /// Children of these are never targets of their own (or are closed menus / text internals).
    private static let leafRoles: Set<String> = [
        "AXStaticText", "AXImage", "AXScrollBar", "AXValueIndicator", "AXIncrementor", "AXSlider",
        "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXTextField", "AXCheckBox", "AXDisclosureTriangle",
        "AXColorWell", "AXProgressIndicator", "AXBusyIndicator", "AXLevelIndicator", "AXRelevanceIndicator",
        "AXSplitter", "AXGrowArea", "AXColumn", "AXDockItem", "AXHandle", "AXRuler", "AXRulerMarker",
        "AXMenuBarItem", "AXMenuItem",
    ]

    private let pid: pid_t
    private let options: ScanOptions
    private let screens: ScreenSpace
    private let bundleURL: URL?
    private let allowGecko: Bool
    private let isCancelled: () -> Bool
    /// Gecko exposes AXPress on nearly every node of its browser chrome too (not only inside web areas),
    /// so in Gecko apps AXPress says nothing about clickability anywhere.
    private let pressIsMeaningless: Bool
    /// Chrome, Edge, Arc, Electron apps: they build the web tree lazily, also when no attribute switches it on.
    private let isChromium: Bool

    private let start: TimeInterval
    private let deadline: TimeInterval
    private let maxElements: Int

    private(set) var stats = ScanStats()
    private(set) var cancelled = false

    // Per pass
    private var found: [Found] = []
    private var stopped = false
    private var tick = 0
    private var actionLookups = 0
    private var webActionLookups = 0
    private var occluderSets: [[CGRect]] = [[]]
    private var webAreas = 0
    private var emptyWebArea = false
    /// Windows whose content was walked (none: the app has no on-screen window, nothing to wait for).
    private var windowsWalked = 0
    private var menuMode = false
    /// Area of the window being walked: an AXPress element covering half of it is a container.
    private var layerArea: CGFloat = .greatestFiniteMagnitude
    /// Per scan: whether a pid is a regular app (see `otherAppOccluders`).
    private var regularApps: [pid_t: Bool] = [:]

    init(pid: pid_t, options: ScanOptions, screens: ScreenSpace, bundleURL: URL?, allowGecko: Bool,
         isCancelled: @escaping () -> Bool) {
        self.pid = pid
        self.options = options
        self.screens = screens
        self.bundleURL = bundleURL
        self.allowGecko = allowGecko
        self.isCancelled = isCancelled
        pressIsMeaningless = WebAccessibility.isGecko(bundleURL)
        isChromium = WebAccessibility.isChromium(bundleURL)
        start = axNow()
        let budget = options.timeout.isFinite && options.timeout > 0 ? options.timeout : 1.0
        deadline = start + max(0.05, budget)
        maxElements = max(1, options.maxElements)
    }

    func run() -> [UIElementTarget] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXRead.messagingTimeout)

        WebAccessibility.disableIfNotAllowed(app: app, pid: pid, allowManual: options.enableChromiumAccessibility,
                                             allowGecko: allowGecko)
        var justEnabled = false
        if options.enableChromiumAccessibility {
            justEnabled = WebAccessibility.enableIfNeeded(app: app, pid: pid, bundleURL: bundleURL,
                                                          allowGecko: allowGecko)
        }

        scanPass(app)
        var best = found
        var retries = 0
        // A Chromium/Electron app builds its web tree asynchronously after AXManualAccessibility is set:
        // the first pass sees no web area, or an empty one. Chrome rejects the attribute and builds the tree
        // on the first Accessibility queries instead (also after it dropped an unused one), so a Chromium
        // window without a web area is waited for too. Look again until the time budget is nearly spent.
        while !cancelled, !menuMode, windowsWalked > 0,
              Self.shouldWaitForWebTree(justEnabled: justEnabled, isChromium: isChromium, webAreas: webAreas,
                                        emptyWebArea: emptyWebArea),
              retries < Self.maxChromiumRetries, deadline - axNow() > Self.chromiumRetryDelay + 0.1 {
            retries += 1
            if !sleep(Self.chromiumRetryDelay) { break }
            stats.timedOut = false
            stats.hitElementCap = false
            scanPass(app)
            if found.count >= best.count { best = found }
        }
        if cancelled { return [] }

        found = Self.droppingContainers(best)
        if retries > 0 {
            Log.ax.debug("scan pid \(self.pid): waited for the web tree, \(retries) extra passes")
        }
        if let filter = options.displayFilter {
            let before = found.count
            found = found.filter { Self.passesDisplayFilter($0.visibleFrame, filter) }
            stats.filteredOut = before - found.count
        }
        if options.resolveTitles { fillMissingTitles() }
        var kept = dedupe(found)
        if options.collectSearchText { collectSearchText(&kept) }
        if cancelled || isCancelled() { cancelled = true; return [] }
        let targets = kept.map(makeTarget)
        stats.targets = targets.count
        stats.duration = axNow() - start
        return targets
    }

    /// `ScanOptions.displayFilter`: a target is kept when its visible frame shares an area with the filter rect
    /// (menu bar items count like any target).
    static func passesDisplayFilter(_ visibleFrame: CGRect, _ filter: CGRect?) -> Bool {
        guard let filter else { return true }
        return RectMath.overlaps(visibleFrame, filter)
    }

    /// Whether a pass that saw `webAreas` web areas (one of them empty: `emptyWebArea`) should be repeated
    /// because the app is still building its web tree.
    static func shouldWaitForWebTree(justEnabled: Bool, isChromium: Bool, webAreas: Int, emptyWebArea: Bool) -> Bool {
        if justEnabled { return webAreas == 0 || emptyWebArea }
        // Not just switched on: an empty web area is a blank page, not a tree in the making.
        return isChromium && webAreas == 0
    }

    /// Indices of press-only web targets (`isPressOnly`) that hold at least `containerTargetCount` other
    /// targets: centers inside the candidate's frame, smaller than it. Those are containers with a click
    /// handler (a tab strip, a whole list), not controls.
    static func containerIndices(frames: [CGRect], isPressOnly: [Bool]) -> Set<Int> {
        var result = Set<Int>()
        for i in frames.indices where isPressOnly[i] {
            let outer = frames[i]
            let area = RectMath.area(outer)
            var held = 0
            for j in frames.indices where j != i {
                let inner = frames[j]
                guard RectMath.area(inner) < area, outer.contains(CGPoint(x: inner.midX, y: inner.midY)) else { continue }
                held += 1
                if held >= containerTargetCount { break }
            }
            if held >= containerTargetCount { result.insert(i) }
        }
        return result
    }

    private static func droppingContainers(_ items: [Found]) -> [Found] {
        guard items.contains(where: \.webPress) else { return items }
        let drop = containerIndices(frames: items.map(\.visibleFrame), isPressOnly: items.map(\.webPress))
        if drop.isEmpty { return items }
        return items.indices.filter { !drop.contains($0) }.map { items[$0] }
    }

    // MARK: - Passes

    private func resetPass() {
        found.removeAll(keepingCapacity: true)
        stopped = false
        actionLookups = 0
        webActionLookups = 0
        occluderSets = [[]]
        webAreas = 0
        emptyWebArea = false
        windowsWalked = 0
        menuMode = false
    }

    private func scanPass(_ app: AXUIElement) {
        resetPass()
        let appNames = [AXName.children, AXName.windows, AXName.focusedWindow, AXName.menuBar] as CFArray
        guard let v = AXRead.values(app, appNames, count: 4) else { return }
        stats.visitedNodes += 1
        let appChildren = AXRead.elements(v[0])
        let windows = AXRead.elements(v[1])
        let focused = AXRead.element(v[2])
        let menuBar = AXRead.element(v[3])

        // Open context menus are AXMenu children of the application element.
        var openMenus: [AXUIElement] = []
        for child in appChildren {
            if windows.contains(where: { CFEqual($0, child) }) { continue }
            if let menuBar, CFEqual(menuBar, child) { continue }
            if let focused, CFEqual(focused, child) { continue }
            stats.visitedNodes += 1
            if AXRead.string(AXRead.attribute(child, AXName.role)) == AXName.menu { openMenus.append(child) }
        }

        // Menu bar items (read even without includeMenuBar: a selected item means its menu is open).
        var barItems: [(AXUIElement, AXNode)] = []
        if let menuBar {
            for item in AXRead.elements(AXRead.attribute(menuBar, AXName.children)) {
                guard let node = AXRead.node(item, includeSelected: true) else { continue }
                stats.visitedNodes += 1
                barItems.append((item, node))
            }
        }
        let barMenuOpen = barItems.contains { $0.1.selected == true }

        // On-screen windows of every app, front to back (Spaces, z-order, other apps' windows in front).
        let server = WindowServer.onScreenWindows()
        // An open pop-up button or menu button menu is a child of its control, not of the application.
        if openMenus.isEmpty, !barMenuOpen, let server, let menu = openPopUpMenu(app, server) {
            openMenus.append(menu)
        }

        let barRoots: [Item] = barItems.map { element, node in
            Item(element: element, node: node, clip: screens.bounds, ancestorTarget: nil,
                 flags: options.includeMenuBar ? [.inMenu] : [.inMenu, .noTarget],
                 depth: 1, rowDepth: 0, parentRole: "AXMenuBar", occluders: 0)
        }

        if !openMenus.isEmpty || barMenuOpen {
            // While a menu tracks, nothing else in the app is clickable.
            menuMode = true
            layerArea = .greatestFiniteMagnitude
            let menuRoots = openMenus.map {
                Item(element: $0, node: nil, clip: screens.bounds, ancestorTarget: nil, flags: [.inMenu],
                     depth: 1, rowDepth: 0, parentRole: "AXApplication", occluders: 0)
            }
            walk(menuRoots + barRoots)
            return
        }

        scanWindows(windows: windows, focused: focused, server: server)
        layerArea = .greatestFiniteMagnitude
        if options.includeMenuBar, !stopped { walk(barRoots) }
    }

    private struct Window {
        let element: AXUIElement
        let node: AXNode
        let frame: CGRect
        let zKey: Int
        let isFocused: Bool
    }

    private func scanWindows(windows: [AXUIElement], focused: AXUIElement?, server: [ServerWindow]?) {
        // AXWindows lists the current Space's windows only; AXFocusedWindow can be a window on another
        // Space. It is matched last, so it cannot take the server frame of an on-screen window.
        var list = windows
        if let focused, !list.contains(where: { CFEqual($0, focused) }) { list.append(focused) }
        if list.isEmpty { return }

        // The window server knows which windows are really on screen (current Space, not hidden, not
        // transparent) and their z-order across apps: an AX window it does not list is skipped, the
        // focused one too. zKey is the window's index in the server list (front to back).
        let ownServer = (server ?? []).enumerated().filter { $0.element.pid == pid && $0.element.alpha > 0 }
        let ownFrames = ownServer.map(\.element.frame)
        var candidates: [(element: AXUIElement, node: AXNode, frame: CGRect, isFocused: Bool, match: Int?)] = []
        var claimed = Set<Int>()
        for element in list {
            if stopIfNeeded() { return }
            guard let node = AXRead.window(element) else { continue }
            stats.visitedNodes += 1
            guard node.role == AXName.window || node.role == AXName.popover, node.minimized != true,
                  let frame = node.frame, screens.intersects(frame) else { continue }
            let isFocused = focused.map { CFEqual($0, element) } ?? false
            let match = WindowServer.match(frame, in: ownFrames, excluding: claimed)
            if let match { claimed.insert(match) }
            candidates.append((element, node, frame, isFocused, match))
        }
        // The focused window's AX frame can lag behind its server frame (moving, resizing).
        if let i = candidates.firstIndex(where: { $0.isFocused && $0.match == nil }) {
            candidates[i].match = WindowServer.looseMatch(candidates[i].frame, in: ownFrames, excluding: claimed)
        }

        var accepted: [Window] = []
        for (axIndex, c) in candidates.enumerated() {
            let zKey: Int
            if let m = c.match {
                zKey = ownServer[m].offset
            } else if server != nil {
                continue  // other Space, hidden, desktop
            } else {
                zKey = c.isFocused ? -1 : 10_000 + axIndex
            }
            accepted.append(Window(element: c.element, node: c.node, frame: c.frame, zKey: zKey, isFocused: c.isFocused))
        }
        // An app-modal panel or alert: no other window of the app takes clicks while it runs.
        if let modal = accepted.first(where: { $0.isFocused && $0.node.modal == true }) { accepted = [modal] }

        // Focused window first (it gets the element budget), then front to back.
        let ordered = accepted.sorted { a, b in
            if a.isFocused != b.isFocused { return a.isFocused }
            return a.zKey < b.zKey
        }
        for window in ordered {
            if stopIfNeeded() { return }
            var inFront = accepted.filter { $0.zKey < window.zKey }.map(\.frame)
            if let server, !options.ignoreOtherAppWindows {
                inFront += otherAppOccluders(server, before: window.zKey, of: window.frame)
            }
            occluderSets.append(inFront)
            let occluderIndex = occluderSets.count - 1
            if inFront.contains(where: { $0.contains(window.frame) }) { continue }
            // Windows on other displays than the filter are skipped (they still hide windows behind them).
            if !Self.passesDisplayFilter(window.frame, options.displayFilter) { continue }
            let clip = window.frame.intersection(screens.bounds)
            if clip.isNull || clip.isEmpty { continue }

            // Read the direct children eagerly: if a sheet is attached, only the sheet is interactive.
            var roots: [Item] = []
            for child in window.node.children {
                if stopIfNeeded() { return }
                guard let node = AXRead.node(child) else { continue }
                stats.visitedNodes += 1
                roots.append(Item(element: child, node: node, clip: clip, ancestorTarget: nil, flags: [],
                                  depth: 1, rowDepth: 0, parentRole: AXName.window, occluders: occluderIndex))
            }
            if roots.contains(where: { $0.node?.role == AXName.sheet }) {
                roots = roots.filter { $0.node?.role == AXName.sheet }
            }
            layerArea = RectMath.area(clip)
            windowsWalked += 1
            walk(roots)
        }
    }

    /// Frames of other apps' windows in front of the window at `index` in the server list that cover
    /// part of `frame`: normal, floating and modal-panel levels (below the menu bar), not transparent,
    /// owned by a regular app. Not counted: windows of extensions, view services and agents (System
    /// Settings panes, remote views, AutoFill, input indicators, skey's own overlay and HUD), which draw
    /// into or next to the host app's windows, and windows covering a whole display (click-through
    /// dimmers and overlay utilities would otherwise hide every element).
    private func otherAppOccluders(_ server: [ServerWindow], before index: Int, of frame: CGRect) -> [CGRect] {
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        var frames: [CGRect] = []
        for w in server.prefix(max(0, index)) {
            guard w.pid != pid, w.pid != ownProcess, w.layer >= 0, w.layer < Self.menuBarLevel, w.alpha > 0.05,
                  w.frame.intersects(frame),
                  !screens.frames.contains(where: { w.frame.insetBy(dx: -1, dy: -1).contains($0) }),
                  isRegularApp(w.pid) else { continue }
            frames.append(w.frame)
        }
        return frames
    }

    private func isRegularApp(_ pid: pid_t) -> Bool {
        if let known = regularApps[pid] { return known }
        // NSRunningApplication is thread-safe (properties are read atomically).
        let regular = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
        regularApps[pid] = regular
        return regular
    }

    /// The AXMenu of a pop-up or menu button menu that is open in the app. The window server shows it
    /// as a window of the app at the pop-up menu level: hit-test its center and climb to the outermost
    /// AXMenu (a submenu's parent menu item is selected, so the walk still reaches the submenu).
    private func openPopUpMenu(_ app: AXUIElement, _ server: [ServerWindow]) -> AXUIElement? {
        let menuWindows = server.filter { $0.pid == pid && $0.layer == Self.popUpMenuLevel && $0.alpha > 0 }
        for window in menuWindows.prefix(2) {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(window.frame.midX), Float(window.frame.midY), &hit)
                    == .success, var element = hit else { continue }
            var elementPid: pid_t = 0
            guard AXUIElementGetPid(element, &elementPid) == .success, elementPid == pid else { continue }
            var menu: AXUIElement?
            for _ in 0..<8 {
                guard let v = AXRead.values(element, [AXName.role, AXName.parent] as CFArray, count: 2) else { break }
                stats.visitedNodes += 1
                let role = AXRead.string(v[0])
                if role == AXName.menu {
                    menu = element
                } else if menu != nil, role != AXName.menuItem {
                    break  // left the menu hierarchy (the pop-up button, menu bar item or application)
                }
                guard let parent = AXRead.element(v[1]) else { break }
                element = parent
            }
            if let menu { return menu }
        }
        return nil
    }

    // MARK: - Traversal

    private func walk(_ roots: [Item]) {
        var stack = Array(roots.reversed())
        while let item = stack.popLast() {
            if stopIfNeeded() { return }
            let node: AXNode
            if let pre = item.node {
                node = pre
            } else {
                guard let read = AXRead.node(item.element, includeSelected: item.flags.contains(.inMenu)) else { continue }
                stats.visitedNodes += 1
                node = read
            }
            visit(item, node, &stack)
        }
    }

    private func visit(_ item: Item, _ node: AXNode, _ stack: inout [Item]) {
        let role = node.role
        let ownLayer = Self.ownLayerRoles.contains(role)
        let parentClip = ownLayer ? screens.bounds : item.clip

        // Prune: a node with a real frame outside the clip (or off every screen, or hidden behind a
        // window in front) takes its whole subtree with it. Nodes without a frame are descended into.
        // Chromium reports elements scrolled out of their scroller as 1 pt slivers at the scroller's
        // edge (clipped bounds) instead of their real position, so in web content a sliver is pruned too.
        var visible: CGRect?
        if let frame = node.frame {
            if item.flags.contains(.inWeb), frame.width < 2 || frame.height < 2 { return }
            let v = frame.intersection(parentClip)
            if v.isNull || v.width < 1 || v.height < 1 { return }
            if !screens.intersects(v) { return }
            if occluderSets[item.occluders].contains(where: { $0.contains(v) }) { return }
            visible = v
        }

        var flags = item.flags.subtracting(.noTarget)
        var clip = parentClip
        if role == AXName.webArea {
            flags.insert(.inWeb)
            webAreas += 1
            if node.children.isEmpty { emptyWebArea = true }
        }
        if Self.clippingRoles.contains(role), let frame = node.frame {
            clip = clip.intersection(frame)
            if clip.isNull || clip.isEmpty { return }
        }

        var ancestor = item.ancestorTarget
        var childRowDepth = item.rowDepth > 0 ? item.rowDepth + 1 : 0
        if let v = visible, !item.flags.contains(.noTarget), node.enabled != false,
           isClickable(role: role, node: node, item: item, frame: v),
           let vis = screens.clip(v), vis.width >= Self.minTargetSide, vis.height >= Self.minTargetSide,
           !occluderSets[item.occluders].contains(where: { $0.contains(CGPoint(x: vis.midX, y: vis.midY)) }) {
            if let a = ancestor, RectMath.overlap(vis, a) > 0.9 {
                // Same thing as the clickable ancestor (a link wrapping a button): keep the ancestor.
            } else {
                let inWeb = flags.contains(.inWeb)
                let webPress = inWeb && Self.webPressCandidateRoles.contains(role)
                found.append(Found(element: item.element, role: role, subrole: node.subrole,
                                   title: node.title ?? node.detail, frame: node.frame ?? vis, visibleFrame: vis,
                                   axTitle: node.title, axDescription: node.detail,
                                   children: options.collectSearchText ? node.children : [],
                                   webPress: webPress))
                if inWeb, Self.clickableRoles.contains(role) { flags.insert(.inWebControl) }
                // A div with a click handler around a button or link of the same size: the walk keeps going
                // so the control (role, title) replaces the div in `dedupe`.
                if !webPress { ancestor = vis }
                if role == AXName.row {
                    flags.insert(.inRowTarget)
                    childRowDepth = 1
                }
            }
        }

        // Children
        if item.depth >= Self.maxDepth { return }
        if item.rowDepth >= 2 { return }  // row > cell > control is deep enough
        guard shouldDescend(role: role, node: node, flags: flags) else { return }
        var children = node.children
        if !flags.contains(.inWeb), Self.bigContainerRoles.contains(role),
           let visibleChildren = visibleChildren(of: item.element) {
            children = visibleChildren
        }
        if children.isEmpty { return }
        stack.reserveCapacity(stack.count + children.count)
        for child in children.reversed() {
            stack.append(Item(element: child, node: nil, clip: clip, ancestorTarget: ancestor, flags: flags,
                              depth: item.depth + 1, rowDepth: childRowDepth, parentRole: role,
                              occluders: item.occluders))
        }
    }

    private func isClickable(role: String, node: AXNode, item: Item, frame: CGRect) -> Bool {
        let flags = item.flags
        if flags.contains(.inMenu) {
            if role == AXName.menuBarItem { return true }
            // Separators are untitled, short menu items.
            guard role == AXName.menuItem else { return false }
            return node.title != nil || node.detail != nil || frame.height > 12
        }
        if flags.contains(.inRowTarget), Self.rowCoveredRoles.contains(role) { return false }
        if role == AXName.row {
            // Native table / outline / list rows. In web content tree items (rows of an outline), and in
            // Chromium rows with a click handler: rows of plain HTML tables are not clickable.
            if !flags.contains(.inWeb) || item.parentRole == AXName.outline { return true }
            return webPressLookup(item, frame)
        }
        if Self.clickableRoles.contains(role) { return true }
        if flags.contains(.inWeb) {
            guard Self.webPressCandidateRoles.contains(role) else { return false }
            return webPressLookup(item, frame)
        }
        if Self.pressCandidateRoles.contains(role), !pressIsMeaningless,
           actionLookups < Self.maxActionLookups, frame.width >= 4, frame.height >= 4,
           RectMath.area(frame) < layerArea * 0.5 {
            actionLookups += 1
            return AXRead.hasPressAction(item.element)
        }
        return false
    }

    /// AXPress of a generic web element: Chromium lists it only for elements with a click action. Not in
    /// Gecko (listed everywhere), not below a web button or link, not for elements covering half the window.
    private func webPressLookup(_ item: Item, _ frame: CGRect) -> Bool {
        guard !pressIsMeaningless, !item.flags.contains(.inWebControl),
              webActionLookups < Self.maxWebActionLookups, frame.width >= 4, frame.height >= 4,
              RectMath.area(frame) < layerArea * 0.5 else { return false }
        webActionLookups += 1
        return AXRead.hasPressAction(item.element)
    }

    private func shouldDescend(role: String, node: AXNode, flags: Flags) -> Bool {
        if flags.contains(.inMenu) {
            // A menu bar item's or menu item's AXMenu is open only while the item is selected.
            if role == AXName.menuBarItem || role == AXName.menuItem { return node.selected == true }
            return true
        }
        switch role {
        case AXName.button, AXName.textArea:
            // Native buttons / text views hold nothing clickable; web ones can (cards, rich text links).
            return flags.contains(.inWeb)
        case AXName.radioButton:
            return node.subrole == AXName.tabButton  // tabs can contain close buttons
        case AXName.menu:
            // A native AXMenu outside a tracking menu is closed (popup button menus); web menus
            // (role=menu) are only in the tree while shown.
            return flags.contains(.inWeb)
        default:
            return !Self.leafRoles.contains(role)
        }
    }

    /// AXVisibleRows (tables, outlines) or AXVisibleChildren (lists, browsers), plus the table header.
    private func visibleChildren(of element: AXUIElement) -> [AXUIElement]? {
        let names = [AXName.visibleRows, AXName.visibleChildren, AXName.header] as CFArray
        guard let v = AXRead.values(element, names, count: 3) else { return nil }
        let rows: [AXUIElement]
        if v[0] != nil {
            rows = AXRead.elements(v[0])
        } else if v[1] != nil {
            rows = AXRead.elements(v[1])
        } else {
            return nil
        }
        if let header = AXRead.element(v[2]) { return rows + [header] }
        return rows
    }

    // MARK: - Budget

    /// Checks the element cap, the time budget and cancellation. Returns true when the scan must stop.
    private func stopIfNeeded() -> Bool {
        if stopped { return true }
        if found.count >= maxElements {
            stats.hitElementCap = true
            stopped = true
            return true
        }
        if axNow() >= deadline {
            stats.timedOut = true
            stopped = true
            return true
        }
        tick &+= 1
        if tick & 7 == 0, isCancelled() {
            cancelled = true
            stopped = true
            return true
        }
        return false
    }

    /// Sleeps in small slices; returns false when cancelled meanwhile.
    private func sleep(_ seconds: TimeInterval) -> Bool {
        let end = axNow() + seconds
        while axNow() < end {
            if isCancelled() { cancelled = true; return false }
            Thread.sleep(forTimeInterval: min(0.02, max(0, end - axNow())))
        }
        return true
    }

    // MARK: - Finishing

    /// AXValue (strings only), placeholder or help for targets without title and description. One extra
    /// round trip each, so capped and only while there is time left.
    private func fillMissingTitles() {
        var reads = 0
        let softDeadline = start + (deadline - start) * 0.75
        for i in found.indices where found[i].title == nil {
            let role = found[i].role
            if role == AXName.row || role == "AXCell" || role == "AXImage" { continue }
            if reads >= Self.maxLazyTitleReads || axNow() >= softDeadline || isCancelled() { break }
            reads += 1
            let secure = found[i].subrole == AXName.secureTextField
            let skipValue = secure || role == AXName.textArea  // never read passwords or whole documents
            let names = (skipValue ? [AXName.placeholder, AXName.help]
                                   : [AXName.value, AXName.placeholder, AXName.help]) as CFArray
            guard let v = AXRead.values(found[i].element, names, count: skipValue ? 2 : 3) else { continue }
            found[i].title = v.lazy.compactMap { AXRead.text($0) }.first
        }
    }

    /// Drops targets whose visible frame nearly equals an earlier target's (> 90 % overlap), e.g. a table
    /// header button exposed both by the table and by its scroll area; a press-only web element gives way
    /// to a later control of the same size (the button inside a clickable div). Spatial buckets keep it
    /// linear.
    private func dedupe(_ items: [Found]) -> [Found] {
        let cell: CGFloat = 32
        var kept: [Found] = []
        kept.reserveCapacity(items.count)
        var buckets: [Int64: [Int]] = [:]
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
        for item in items {
            let cx = Int((item.visibleFrame.midX / cell).rounded(.down))
            let cy = Int((item.visibleFrame.midY / cell).rounded(.down))
            var duplicate = false
            search: for dx in -1...1 {
                for dy in -1...1 {
                    for index in buckets[key(cx + dx, cy + dy)] ?? [] {
                        if RectMath.overlap(kept[index].visibleFrame, item.visibleFrame) > 0.9 {
                            if kept[index].webPress, !item.webPress { kept[index] = item }
                            duplicate = true
                            break search
                        }
                    }
                }
            }
            if duplicate { continue }
            buckets[key(cx, cy), default: []].append(kept.count)
            kept.append(item)
        }
        return kept
    }

    /// `ScanOptions.collectSearchText`: names, title elements, values, child text, placeholder and help, within
    /// the collector's limits (docs/ARCHITECTURE.md, "Search text").
    private func collectSearchText(_ items: inout [Found]) {
        let inputs = items.map {
            SearchTextCollector.Input(element: $0.element, role: $0.role, subrole: $0.subrole, title: $0.axTitle,
                                      detail: $0.axDescription, children: $0.children)
        }
        var collector = SearchTextCollector()
        collector.isCancelled = isCancelled
        let result = collector.collect(inputs)
        for i in items.indices { items[i].searchText = result.fields[i] }
        stats.searchTextDuration = result.duration
        stats.searchTextReads = result.reads
        stats.searchTextIncomplete = result.budgetExhausted
    }

    private func makeTarget(_ f: Found) -> UIElementTarget {
        let isTextInput = f.role == AXName.textField || f.role == AXName.textArea || f.role == AXName.comboBox
            || f.subrole == AXName.searchField
        return UIElementTarget(element: f.element, role: f.role, subrole: f.subrole, title: f.title,
                               frame: f.frame, visibleFrame: f.visibleFrame, isTextInput: isTextInput,
                               searchText: f.searchText)
    }
}
