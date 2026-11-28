import AppKit
import Foundation
import QuartzCore
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Handles `render-hints`, `render-grid`, `render-scroll`, `render-hud`, `render-windows`, `render-search`,
/// `render-free`. Returns false for other commands.
///
///   (render-hints, render-grid, render-search, render-free: [--preset skeyDark|skeyLight|pastel|highContrast]
///    or [--appearance <file.json>] (an `appearance` object) or --user-config renders that look)
///   render-hints <out.png> [--theme dark|light|classic] [--typed s] [--position topLeft|leftCenter|center]
///                [--font-size 12] [--bg light|dark] [--width W --height H] [--count N] [--bench]
///                [--bundle <id>]
///   render-grid <out.png> [--typed q|qy|qya] [--nudge dx,dy] [--width W --height H] [--bg light|dark] [--drag]
///               [--opacity 0.9] [--backdrop 0..1] [--label-scale 0.5..2] [--user-config] [--bench]
///               [--cursor-action primary|rightButton|move|drag|other]
///               (--user-config takes the layout and look from ~/Library/Application Support/skey/config.json;
///               --opacity, --backdrop and --label-scale override it)
///               (a third key renders that subgrid key held, as grid mode shows a pending held-key nudge; `--nudge`
///               moves its point by that many nudge steps, cell size / `grid.nudgesPerCell`)
///   render-scroll <out.png> [--active i] [--bg light|dark] [--width W --height H] [--no-numbers]
///   render-hud <out.png> <text> [--bg light|dark]
///   render-windows <out.png> [--live | --mc] [--typed s] [--font-size 18] [--no-titles] [--count N]
///                  [--bg light|dark] [--width W --height H]
///   render-search <out.png> [--query q] [--pending s] [--focused i] [--note text] [--typed s] [--max N]
///                 [--theme dark|light|classic] [--font-size 12] [--position …] [--bg light|dark]
///                 [--width W --height H] [--bundle <id> [--no-chromium]]
///   render-free <out.png> [--bg light|dark]
///
/// Everything renders offscreen (no windows are shown, no events are posted). `--live` only reads (window list,
/// AX attributes). `--bundle` scans like skey does, which turns on Chromium / Electron accessibility (an AX
/// attribute write) for such apps; add `--no-chromium` (render-search) for a scan that only reads.
func runRenderCommand(_ command: String, _ args: [String]) -> Bool {
    guard command.hasPrefix("render-") else { return false }
    let options = RenderOptions(args)
    guard let out = options.positional.first else {
        print("usage: skey-probe \(command) <out.png> [options]")
        exit(2)
    }
    let ok: Bool
    switch command {
    case "render-hints": ok = renderHints(out: out, options)
    case "render-grid": ok = renderGrid(out: out, options)
    case "render-scroll": ok = renderScroll(out: out, options)
    case "render-hud":
        let text = options.positional.dropFirst().joined(separator: " ")
        ok = renderHUD(out: out, text: text.isEmpty ? "Hints" : text, options)
    case "render-windows": ok = renderWindows(out: out, options)
    case "render-search": ok = renderSearch(out: out, options)
    case "render-free": ok = renderFree(out: out, options)
    default:
        print("unknown render command: \(command)")
        exit(2)
    }
    if !ok { exit(1) }
    return true
}

// MARK: - Commands

private func renderHints(out: String, _ options: RenderOptions) -> Bool {
    let theme = HintTheme(rawValue: options.value("--theme") ?? "dark") ?? .dark
    let position = LabelPosition(rawValue: options.value("--position") ?? "leftCenter") ?? .leftCenter
    let fontSize = CGFloat(Double(options.value("--font-size") ?? "") ?? 12)
    let typed = options.value("--typed") ?? ""
    let alphabet = HintsConfig().normalizedAlphabet

    let screenFrame: CGRect
    let anchors: [CGRect]
    let drawBackground: (CGRect) -> Void
    if let bundle = options.value("--bundle") {
        guard let scanned = scanTargets(bundleID: bundle) else { return false }
        screenFrame = CGDisplayBounds(CGMainDisplayID())
        anchors = scanned
        let origin = screenFrame.origin
        drawBackground = { bounds in
            drawCheckerboard(bounds, dark: options.darkBackground)
            NSColor.systemPink.withAlphaComponent(0.55).setStroke()
            for a in scanned {
                let path = NSBezierPath(rect: a.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0.5, dy: 0.5))
                path.lineWidth = 1
                path.stroke()
            }
        }
    } else if let countText = options.value("--count"), let count = Int(countText), count > 0 {
        let size = options.canvasSize()
        screenFrame = CGRect(origin: .zero, size: size)
        let page = DensePage(size: size, count: count, dark: options.darkBackground)
        anchors = page.targets
        drawBackground = { _ in page.draw() }
    } else {
        let size = options.canvasSize()
        screenFrame = CGRect(origin: .zero, size: size)
        let app = FakeApp(size: size, dark: options.darkBackground)
        anchors = app.targets
        drawBackground = { _ in app.draw() }
    }

    // Reading order like HintMode: rows of 8 pt by minY, then minX.
    let sorted = anchors.sorted { a, b in
        let ra = Int((a.minY / 8).rounded(.down)), rb = Int((b.minY / 8).rounded(.down))
        return ra != rb ? ra < rb : a.minX < b.minX
    }
    let labels = LabelGenerator.labels(count: sorted.count, alphabet: alphabet)
    let models = zip(labels, sorted).map { HintLabelModel(label: $0, anchor: $1) }
    let state = HintOverlayState(labels: models, typed: typed, theme: theme, fontSize: fontSize, position: position,
                                 style: options.appearance()?.hints)

    if options.flag("--bench") {
        let t = OverlaySnapshot.measureHintsDraw(state, screenFrame: screenFrame, iterations: 20)
        print(String(format: "draw %d labels: %.2f ms (avg of 20, offscreen)", models.count, t * 1000))
        let layoutStart = CACurrentMediaTime()
        for _ in 0..<20 { _ = OverlaySnapshot.hintPillFrames(state, screenFrame: screenFrame) }
        print(String(format: "layout %d labels: %.2f ms (avg of 20, incl. collision pass)", models.count,
                     (CACurrentMediaTime() - layoutStart) / 20 * 1000))
    }
    checkHintLayout(models, frames: OverlaySnapshot.hintPillFrames(state, screenFrame: screenFrame), typed: typed)
    let start = CACurrentMediaTime()
    let data = OverlaySnapshot.png(hints: state, screenFrame: screenFrame, drawBackground: drawBackground)
    let visible = models.filter { $0.label.hasPrefix(typed.lowercased()) }.count
    return write(data, to: out, note: "\(models.count) labels, \(visible) visible, theme \(theme.rawValue)",
                 start: start)
}

private func renderGrid(out: String, _ options: RenderOptions) -> Bool {
    let size = options.canvasSize()
    let bounds = CGRect(origin: .zero, size: size)
    var grid = GridConfig()
    if options.flag("--user-config") {
        guard let config = options.userConfig() else { return false }
        grid = config.grid
    }
    let style = options.appearance()?.grid ?? .skeyDark
    var action = GridCursorAction.primary
    if let name = options.value("--cursor-action") {
        guard let a = GridCursorAction(rawValue: name) else {
            print("unknown cursor action '\(name)' (\(GridCursorAction.allCases.map(\.rawValue).joined(separator: ", ")))")
            return false
        }
        action = a
    }
    let spec = grid.spec(forDisplayName: nil, isPortrait: size.height > size.width)
    let geometry = GridGeometry(spec: spec, bounds: bounds)
    let level1 = geometry.level1Cells()
    let leaves = geometry.leafCells()
    let typed = (options.value("--typed") ?? "").lowercased()
    let opacity = CGFloat(Double(options.value("--opacity") ?? "") ?? grid.opacity)
    let backdrop = CGFloat(Double(options.value("--backdrop") ?? "") ?? grid.backdropOpacity)
    let labelScale = CGFloat(Double(options.value("--label-scale") ?? "") ?? grid.labelScale)

    var state = GridOverlayState(bounds: bounds, level1Cells: level1, leafCells: leaves, opacity: opacity,
                                 backdropOpacity: backdrop, labelScale: labelScale, style: style, cursorAction: action)
    let keys = typed.map(String.init)
    if let k1 = keys.first {
        guard let i1 = geometry.level1Index(forKey: k1), level1.indices.contains(i1) else {
            print("'\(k1)' is not a level-1 key")
            return false
        }
        state.highlight = level1[i1].rect
        state.typedPrefix = k1
        state.virtualCursor = CGPoint(x: level1[i1].rect.midX, y: level1[i1].rect.midY)
        if keys.count >= 2 {
            let cells = geometry.level2Cells(inLevel1: i1)
            guard let i2 = geometry.level2Index(forKey: keys[1]), cells.indices.contains(i2) else {
                print("'\(keys[1])' is not a level-2 key")
                return false
            }
            let leaf = cells[i2].rect
            state.highlight = leaf
            state.typedPrefix = k1 + keys[1]
            state.subgridCells = geometry.subgridCells(in: leaf)
            state.virtualCursor = CGPoint(x: leaf.midX, y: leaf.midY)
            if keys.count >= 3 {
                // The subgrid key is held (GridMode: highlight = the selected subcell, cursor = its nudged point).
                guard let i3 = geometry.subgridIndex(forKey: keys[2]), state.subgridCells.indices.contains(i3) else {
                    print("'\(keys[2])' is not a subgrid key")
                    return false
                }
                let cell = state.subgridCells[i3].rect
                let steps = options.value("--nudge").map(parseVector) ?? .zero
                let n = CGFloat(max(1, grid.nudgesPerCell))
                let x = min(max(cell.midX + steps.dx * cell.width / n, bounds.minX), bounds.maxX - 1)
                let y = min(max(cell.midY + steps.dy * cell.height / n, bounds.minY), bounds.maxY - 1)
                state.highlight = cell
                state.virtualCursor = CGPoint(x: x, y: y)
            }
        }
    }
    if options.flag("--drag") {
        state.dragOrigin = CGPoint(x: size.width * 0.23, y: size.height * 0.31)
    }
    if options.flag("--bench") {
        let live = OverlaySnapshot.measureGridDraw(state, screenFrame: bounds, iterations: 20)
        let full = OverlaySnapshot.measureGridDraw(state, screenFrame: bounds, iterations: 5, paintsBackdrop: true)
        print(String(format: "draw grid (%d leaves): %.2f ms live-panel CPU draw, %.2f ms with CG backdrop (offscreen)",
                     leaves.count, live * 1000, full * 1000))
    }
    let app = FakeApp(size: size, dark: options.darkBackground)
    let start = CACurrentMediaTime()
    let data = OverlaySnapshot.png(grid: state, screenFrame: bounds, drawBackground: { _ in app.draw() })
    let stage = keys.isEmpty ? "level 1" : (keys.count == 1 ? "level 2" : (keys.count == 2 ? "subgrid" : "subgrid key held"))
    return write(data, to: out, note: "\(leaves.count) leaves, stage \(stage)", start: start)
}

private func renderScroll(out: String, _ options: RenderOptions) -> Bool {
    let size = options.canvasSize()
    let bounds = CGRect(origin: .zero, size: size)
    let app = FakeApp(size: size, dark: options.darkBackground)
    let areas = app.scrollAreas
    let active = min(max(0, Int(options.value("--active") ?? "") ?? 0), areas.count - 1)
    let state = ScrollOverlayState(areas: areas, activeIndex: active,
                                   showNumbers: !options.flag("--no-numbers") && areas.count > 1)
    let start = CACurrentMediaTime()
    let data = OverlaySnapshot.png(scroll: state, screenFrame: bounds, drawBackground: { _ in app.draw() })
    return write(data, to: out, note: "\(areas.count) areas, active \(active + 1)", start: start)
}

private func renderHUD(out: String, text: String, _ options: RenderOptions) -> Bool {
    let dark = options.darkBackground
    let start = CACurrentMediaTime()
    let data = OverlaySnapshot.png(hud: text, drawBackground: { bounds in
        if dark {
            NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1).setFill()
            bounds.fill()
        } else {
            NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1).setFill()
            bounds.fill()
            NSColor.white.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 6, yRadius: 6).fill()
        }
    })
    return write(data, to: out, note: "\"\(text)\"", start: start)
}

// MARK: - Window switcher, search, free mode

private func renderWindows(out: String, _ options: RenderOptions) -> Bool {
    let fontSize = CGFloat(Double(options.value("--font-size") ?? "") ?? WindowsConfig().fontSize)
    let typed = options.value("--typed") ?? ""
    let showTitles = !options.flag("--no-titles")
    let alphabet = WindowsConfig().normalizedAlphabet

    let screenFrame: CGRect
    var items: [WindowLabelModel]
    let drawBackground: (CGRect) -> Void
    var source: String
    if options.flag("--live") {
        // Read-only: CGWindowList + AX attribute reads. The canvas is the main display.
        screenFrame = CGDisplayBounds(CGMainDisplayID())
        let start = CACurrentMediaTime()
        let windows = WindowCatalog.listVisibleWindows()
        let listMs = (CACurrentMediaTime() - start) * 1000
        let screens = NSScreen.screens.map { ScreenGeometry.cgFrame(of: $0) }
        let anchors = WindowLabelPlacement.anchors(frames: windows.map(\.frame), screens: screens)
        let labels = LabelGenerator.labels(count: windows.count, alphabet: alphabet)
        items = windows.indices.map { i in
            let w = windows[i]
            let anchor = i < anchors.count ? anchors[i] : WindowAnchor(point: CGPoint(x: w.frame.midX, y: w.frame.midY),
                                                                       covered: false)
            return WindowLabelModel(label: labels[i], frame: w.frame, anchor: anchor.point, covered: anchor.covered,
                                    appName: w.appName, title: w.title, pid: w.pid)
        }
        print(String(format: "listed %d windows in %.1f ms", windows.count, listMs))
        if windows.isEmpty { print("note: WindowCatalog returned no windows") }
        let origin = screenFrame.origin
        let frames = items.map(\.frame)
        let names = items.map(\.appName)
        drawBackground = { bounds in
            drawCheckerboard(bounds, dark: options.darkBackground)
            // Without Screen Recording we cannot show window contents: draw their frames, back to front.
            for i in frames.indices.reversed() {
                let r = frames[i].offsetBy(dx: -origin.x, dy: -origin.y)
                let fill = options.darkBackground ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.98, alpha: 1)
                let stroke = options.darkBackground ? NSColor(white: 0.35, alpha: 1) : NSColor(white: 0.75, alpha: 1)
                fill.setFill()
                let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
                path.fill()
                stroke.setStroke()
                path.lineWidth = 1
                path.stroke()
                (names[i] as NSString).draw(at: CGPoint(x: r.minX + 12, y: r.minY + 8), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: options.darkBackground ? NSColor(white: 0.7, alpha: 1) : NSColor(white: 0.4, alpha: 1),
                ])
            }
        }
        source = "live"
    } else if options.flag("--mc") {
        let size = options.canvasSize()
        screenFrame = CGRect(origin: .zero, size: size)
        let overview = FakeMissionControl(size: size, dark: options.darkBackground)
        // Thumbnails first (front to back as listed), then desktops left to right; anchor = center.
        let all = overview.thumbnails + overview.desktops
        let labels = LabelGenerator.labels(count: all.count, alphabet: alphabet)
        items = all.indices.map { i in
            let t = all[i]
            return WindowLabelModel(label: labels[i], frame: t.frame, anchor: CGPoint(x: t.frame.midX, y: t.frame.midY),
                                    appName: t.appName, title: t.title, pid: t.pid)
        }
        drawBackground = { _ in overview.draw() }
        source = "Mission Control (synthetic)"
    } else {
        let size = options.canvasSize()
        screenFrame = CGRect(origin: .zero, size: size)
        let count = Int(options.value("--count") ?? "").map { max(1, min($0, 400)) }
        let desktop = FakeDesktop(size: size, dark: options.darkBackground, count: count)
        let anchors = WindowLabelPlacement.anchors(frames: desktop.windows.map(\.frame), screens: [screenFrame])
        let labels = LabelGenerator.labels(count: desktop.windows.count, alphabet: alphabet)
        items = desktop.windows.indices.map { i in
            let w = desktop.windows[i]
            let anchor = i < anchors.count ? anchors[i] : WindowAnchor(point: CGPoint(x: w.frame.midX, y: w.frame.midY),
                                                                       covered: false)
            return WindowLabelModel(label: labels[i], frame: w.frame, anchor: anchor.point, covered: anchor.covered,
                                    appName: w.appName, title: w.title, pid: w.pid)
        }
        drawBackground = { _ in desktop.draw() }
        source = "synthetic"
    }

    let state = WindowOverlayState(items: items, typed: typed, fontSize: fontSize, showTitles: showTitles)
    for item in items.prefix(40) {
        print(String(format: "  %@  %@%@ — %@  frame %@  anchor %.0f,%.0f", item.label.uppercased(),
                     item.covered ? "(covered) " : "", item.appName, item.title.isEmpty ? "(no title)" : item.title,
                     rectText(item.frame), item.anchor.x, item.anchor.y))
    }
    if items.count > 40 { print("  … \(items.count - 40) more") }
    checkWindowLayout(state, frames: OverlaySnapshot.windowCardFrames(state, screenFrame: screenFrame),
                      screenFrame: screenFrame)
    let start = CACurrentMediaTime()
    let data = OverlaySnapshot.png(windows: state, screenFrame: screenFrame, drawBackground: drawBackground)
    let covered = items.filter(\.covered).count
    return write(data, to: out, note: "\(items.count) windows (\(covered) covered), \(source)", start: start)
}

/// Prints overlapping card pairs, cards outside the screen and cards whose center is off their own window.
private func checkWindowLayout(_ state: WindowOverlayState, frames: [CGRect?], screenFrame: CGRect) {
    let placed = state.items.indices.filter { frames[$0] != nil }
    var overlapping = 0, outside = 0, offWindow = 0
    var offenders: [String] = []
    func name(_ i: Int) -> String { state.items[i].label.uppercased() }
    for (k, i) in placed.enumerated() {
        let a = frames[i]!
        for j in placed[(k + 1)...] where frames[j]!.intersects(a) {
            overlapping += 1
            if offenders.count < 10 { offenders.append("overlap \(name(i)) \(rectText(a)) / \(name(j)) \(rectText(frames[j]!))") }
        }
        if !screenFrame.contains(a) {
            outside += 1
            if offenders.count < 10 { offenders.append("outside \(name(i)) \(rectText(a))") }
        }
        if !state.items[i].frame.contains(CGPoint(x: a.midX, y: a.midY)) { offWindow += 1 }
    }
    print("layout check: \(placed.count) cards, \(overlapping) overlapping pairs, \(outside) outside the screen, "
        + "\(offWindow) centered off their window")
    for line in offenders { print("  " + line) }
}

private func renderSearch(out: String, _ options: RenderOptions) -> Bool {
    let theme = HintTheme(rawValue: options.value("--theme") ?? "dark") ?? .dark
    let position = LabelPosition(rawValue: options.value("--position") ?? "leftCenter") ?? .leftCenter
    let fontSize = CGFloat(Double(options.value("--font-size") ?? "") ?? 12)
    let query = options.value("--query") ?? "sha"
    let pending = options.value("--pending") ?? ""
    let typed = options.value("--typed") ?? ""
    let maxResults = max(1, Int(options.value("--max") ?? "") ?? SearchConfig().maxResults)
    let alphabet = HintsConfig().normalizedAlphabet

    let screenFrame: CGRect
    var anchors: [CGRect]
    var entries: [[SearchField]]
    let drawBackground: (CGRect) -> Void
    if let bundle = options.value("--bundle") {
        var scan = ScanOptions(HintsConfig())
        scan.collectSearchText = true
        // --no-chromium: do not set AXManualAccessibility (the only attribute a scan writes).
        if options.flag("--no-chromium") { scan.enableChromiumAccessibility = false }
        let start = CACurrentMediaTime()
        guard let targets = scanElements(bundleID: bundle, options: scan) else { return false }
        print(String(format: "scan with search text: %.0f ms", (CACurrentMediaTime() - start) * 1000))
        let sorted = targets.sorted { readingOrder($0.visibleFrame, $1.visibleFrame) }
        screenFrame = CGDisplayBounds(CGMainDisplayID())
        anchors = sorted.map(\.visibleFrame)
        entries = sorted.map(\.searchText)
        let withText = entries.filter { !$0.isEmpty }.count
        print("\(withText) of \(entries.count) targets have search text")
        let origin = screenFrame.origin
        let frames = anchors
        drawBackground = { bounds in
            drawCheckerboard(bounds, dark: options.darkBackground)
            NSColor.systemPink.withAlphaComponent(0.45).setStroke()
            for a in frames {
                let path = NSBezierPath(rect: a.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0.5, dy: 0.5))
                path.lineWidth = 1
                path.stroke()
            }
        }
    } else {
        let size = options.canvasSize()
        screenFrame = CGRect(origin: .zero, size: size)
        let app = FakeApp(size: size, dark: options.darkBackground)
        let order = app.targets.indices.sorted { readingOrder(app.targets[$0], app.targets[$1]) }
        anchors = order.map { app.targets[$0] }
        let texts = app.searchTexts
        entries = order.map { texts[$0] }
        drawBackground = { _ in app.draw() }
    }

    let index = SearchIndex(entries: entries)
    let start = CACurrentMediaTime()
    let matches = query.isEmpty ? [] : index.rank(queries: [SearchQuery(text: query)], limit: Int.max)
    let rankMs = (CACurrentMediaTime() - start) * 1000
    let labeled = Array(matches.prefix(maxResults))
    let focused = labeled.isEmpty ? nil : min(max(0, Int(options.value("--focused") ?? "") ?? 0), labeled.count - 1)
    let labels = LabelGenerator.labels(count: labeled.count, alphabet: alphabet)
    let models = labeled.indices.map { k in
        HintLabelModel(label: labels[k], anchor: anchors[labeled[k]], emphasized: k == focused)
    }
    print(String(format: "query \"%@\": %d matches (%.2f ms), %d labeled", query, matches.count, rankMs, labeled.count))
    if !query.isEmpty && matches.isEmpty && !entries.isEmpty {
        print("note: SearchIndex returned no matches")
    }
    for (k, i) in labeled.enumerated().prefix(20) {
        let text = entries[i].map { "\($0.text) (\($0.weight))" }.joined(separator: ", ")
        print("  \(labels[k].uppercased())\(k == focused ? " *" : "  ") \(text)  \(rectText(anchors[i]))")
    }

    let hints = HintOverlayState(labels: models, typed: typed, theme: theme, fontSize: fontSize, position: position,
                                 style: options.appearance()?.hints)
    let bar = SearchBarState(query: query, matchCount: matches.count, focusedIndex: focused,
                             note: options.value("--note"), pending: pending)
    if let frame = OverlaySnapshot.searchBarFrame(bar, hints: hints, screenFrame: screenFrame) {
        let under = models.filter { $0.anchor.intersects(frame) }.count
        print("search bar at \(rectText(frame)), \(under) labeled elements under it")
    }
    let renderStart = CACurrentMediaTime()
    let data = OverlaySnapshot.png(search: bar, hints: hints, screenFrame: screenFrame, drawBackground: drawBackground)
    return write(data, to: out, note: "\(labeled.count) labels, query \"\(query)\"", start: renderStart)
}

/// Reading order like HintMode: rows of 8 pt by minY, then minX.
private func readingOrder(_ a: CGRect, _ b: CGRect) -> Bool {
    let ra = Int((a.minY / 8).rounded(.down)), rb = Int((b.minY / 8).rounded(.down))
    return ra != rb ? ra < rb : a.minX < b.minX
}

/// A strip of free mode's cursor indicator styles (each on a small tile with the arrow cursor), the edge-flipped
/// placement and the HUD variant, with captions.
private func renderFree(out: String, _ options: RenderOptions) -> Bool {
    let dark = options.darkBackground
    let tile = CGSize(width: 112, height: 96)
    let background = dark ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 1)
                          : NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1)
    let tileFill = dark ? NSColor(srgbRed: 0.20, green: 0.20, blue: 0.23, alpha: 1) : NSColor.white
    let caption = dark ? NSColor(white: 0.75, alpha: 1) : NSColor(white: 0.35, alpha: 1)
    func tileBackground(_ bounds: CGRect) {
        tileFill.setFill()
        bounds.fill()
        // A few text-like lines so contrast against content can be judged.
        (dark ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.85, alpha: 1)).setFill()
        for i in 0..<4 {
            NSBezierPath(roundedRect: CGRect(x: 10, y: 14 + CGFloat(i) * 20, width: bounds.width - 20 - CGFloat(i * 9),
                                             height: 6), xRadius: 3, yRadius: 3).fill()
        }
    }

    let look = options.appearance()?.freeIndicator ?? .skeyDefault
    var tiles: [(image: Data?, size: CGSize, caption: String)] = []
    let styles: [(CursorIndicatorState.Style, String)] = [(.normal, "normal"), (.buttonDown, "button down"),
                                                         (.scrolling, "scrolling")]
    let start = CACurrentMediaTime()
    for (style, name) in styles {
        let state = CursorIndicatorState(cursor: CGPoint(x: 1030, y: 524), style: style, appearance: look)
        let frame = CGRect(x: 1000, y: 500, width: tile.width, height: tile.height)
        tiles.append((OverlaySnapshot.png(cursorIndicator: state, screenFrame: frame, drawBackground: tileBackground),
                      tile, name))
    }
    // Near the bottom-right corner of a screen the indicator moves above-left of the cursor.
    let edgeFrame = CGRect(x: 0, y: 0, width: tile.width, height: tile.height)
    let edge = CursorIndicatorState(cursor: CGPoint(x: tile.width - 14, y: tile.height - 22), style: .normal,
                                    appearance: look)
    tiles.append((OverlaySnapshot.png(cursorIndicator: edge, screenFrame: edgeFrame, drawBackground: tileBackground),
                  tile, "screen corner"))
    tiles.append((OverlaySnapshot.png(cursorIndicator: CursorIndicatorState(cursor: CGPoint(x: 30, y: 24), appearance: look),
                                      background: tileFill), CGSize(width: 80, height: 76), "default canvas"))
    let hud = OverlaySnapshot.png(hud: "Free mode", drawBackground: { bounds in
        tileFill.setFill()
        bounds.fill()
    })
    let hudSize = hud.flatMap { NSBitmapImageRep(data: $0) }.map { CGSize(width: $0.size.width, height: $0.size.height) }
        ?? CGSize(width: 140, height: 76)
    tiles.append((hud, hudSize, "HUD (indicator .hud)"))

    // Compose: tiles left to right, captions under them.
    let gap: CGFloat = 16, captionHeight: CGFloat = 22
    let height = (tiles.map(\.size.height).max() ?? tile.height) + captionHeight + 2 * gap
    let width = tiles.reduce(gap) { $0 + $1.size.width + gap }
    let scale: CGFloat = 2
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
        print("render failed")
        return false
    }
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    background.setFill()
    CGRect(x: 0, y: 0, width: width, height: height).fill()
    var x = gap
    for t in tiles {
        // Cocoa context: origin bottom-left.
        let rect = CGRect(x: x, y: height - gap - t.size.height, width: t.size.width, height: t.size.height)
        if let data = t.image, let image = NSImage(data: data) {
            image.size = t.size
            image.draw(in: rect)
        }
        let text = NSAttributedString(string: t.caption, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: caption,
        ])
        let w = text.size().width
        text.draw(at: CGPoint(x: rect.midX - w / 2, y: gap - 2))
        x += t.size.width + gap
    }
    NSGraphicsContext.restoreGraphicsState()
    let failed = tiles.filter { $0.image == nil }.map(\.caption)
    if !failed.isEmpty { print("tiles that failed to render: \(failed.joined(separator: ", "))") }
    return write(rep.representation(using: .png, properties: [:]), to: out,
                 note: "\(tiles.count) tiles, \(dark ? "dark" : "light")", start: start)
}

// MARK: - Synthetic desktop and Mission Control

/// Running Apple apps (name, pid) to give synthetic windows real names and icons; generic names when there are
/// fewer than `count`. Third-party apps are left out so renders do not reveal what is installed.
private func sampleApps(_ count: Int) -> [(name: String, pid: Int32)] {
    let running = NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy == .regular && $0.localizedName != nil && $0.processIdentifier != getpid()
            && ($0.bundleIdentifier ?? "").hasPrefix("com.apple.") }
        .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        .map { (name: $0.localizedName ?? "App", pid: $0.processIdentifier) }
    let generic = ["Notes", "Terminal", "Safari", "Finder", "Mail", "Calendar", "Preview", "Music"]
    return (0..<count).map { i in
        i < running.count ? running[i] : (name: generic[i % generic.count], pid: 0)
    }
}

private let sampleTitles = [
    "Project Notes — skey v0.2", "zsh — 120×40", "GitHub · Pull request #42: Window switcher",
    "Downloads", "Inbox — 3 unread", "Untitled", "Quarterly roadmap.pdf",
    "A window title that is much too long to fit on one card without being truncated at the end",
    "", "Settings", "Design review", "Release checklist",
]

/// Overlapping app windows on a desktop, front to back, drawn with simple window chrome.
private struct FakeDesktop {
    struct Window {
        var frame: CGRect
        var appName: String
        var title: String
        var pid: Int32
        var tint: NSColor
    }

    let size: CGSize
    let dark: Bool
    private(set) var windows: [Window] = []

    init(size: CGSize, dark: Bool, count: Int?) {
        self.size = size
        self.dark = dark
        let W = size.width, H = size.height
        let tints: [NSColor] = [.systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemTeal, .systemPink,
                                .systemIndigo, .systemYellow]
        if let count, count > 6 {
            // A cascade of many small windows (two-letter labels, crowded cards).
            let apps = sampleApps(count)
            let w = max(180, W * 0.22), h = max(120, H * 0.2)
            let columns = max(1, Int((W - 80) / (w * 0.55)))
            for i in 0..<count {
                let c = i % columns, r = (i / columns) % max(1, Int((H - 100) / (h * 0.5)))
                let frame = CGRect(x: 30 + CGFloat(c) * w * 0.55 + CGFloat(r % 2) * 20, y: 40 + CGFloat(r) * h * 0.5,
                                   width: w, height: h).integral
                windows.append(Window(frame: frame, appName: apps[i].name, title: sampleTitles[i % sampleTitles.count],
                                      pid: apps[i].pid, tint: tints[i % tints.count]))
            }
            return
        }
        let apps = sampleApps(6)
        let frames = [
            CGRect(x: W * 0.10, y: H * 0.16, width: W * 0.40, height: H * 0.46), // front
            CGRect(x: W * 0.34, y: H * 0.30, width: W * 0.34, height: H * 0.40), // partly under 0
            CGRect(x: W * 0.05, y: H * 0.08, width: W * 0.62, height: H * 0.76), // big, behind 0 and 1
            CGRect(x: W * 0.14, y: H * 0.20, width: W * 0.30, height: H * 0.36), // fully behind 0
            CGRect(x: W * 0.70, y: H * 0.07, width: W * 0.26, height: H * 0.50), // right
            CGRect(x: W * 0.58, y: H * 0.62, width: W * 0.34, height: H * 0.30), // bottom right, partly under 4
        ]
        let titles = [sampleTitles[0], sampleTitles[1], sampleTitles[2], sampleTitles[3], sampleTitles[7], sampleTitles[8]]
        for i in frames.indices.prefix(count ?? frames.count) {
            windows.append(Window(frame: frames[i].integral, appName: apps[i].name, title: titles[i], pid: apps[i].pid,
                                  tint: tints[i % tints.count]))
        }
    }

    func draw() {
        let all = CGRect(origin: .zero, size: size)
        let top = dark ? NSColor(srgbRed: 0.10, green: 0.12, blue: 0.19, alpha: 1)
                       : NSColor(srgbRed: 0.62, green: 0.74, blue: 0.88, alpha: 1)
        let bottom = dark ? NSColor(srgbRed: 0.20, green: 0.13, blue: 0.22, alpha: 1)
                          : NSColor(srgbRed: 0.88, green: 0.80, blue: 0.90, alpha: 1)
        NSGradient(starting: top, ending: bottom)?.draw(in: all, angle: 90)
        (dark ? NSColor(white: 0, alpha: 0.45) : NSColor(white: 1, alpha: 0.7)).setFill()
        CGRect(x: 0, y: 0, width: size.width, height: 24).fill()
        for w in windows.reversed() { drawWindow(w) }
    }

    private func drawWindow(_ w: Window) {
        let r = w.frame
        let body = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.985, alpha: 1)
        let bar = dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        let line = dark ? NSColor(white: 0.30, alpha: 1) : NSColor(white: 0.82, alpha: 1)
        let text = dark ? NSColor(white: 0.85, alpha: 1) : NSColor(white: 0.25, alpha: 1)
        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        body.setFill()
        NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
        NSGraphicsContext.current?.restoreGraphicsState()
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).addClip()
        bar.setFill()
        CGRect(x: r.minX, y: r.minY, width: r.width, height: 30).fill()
        line.setFill()
        CGRect(x: r.minX, y: r.minY + 30, width: r.width, height: 1).fill()
        // Content: an accent header and text lines.
        w.tint.withAlphaComponent(dark ? 0.35 : 0.18).setFill()
        CGRect(x: r.minX, y: r.minY + 31, width: r.width, height: min(48, r.height * 0.18)).fill()
        line.setFill()
        var y = r.minY + 31 + min(48, r.height * 0.18) + 16
        var k = 0
        while y + 8 < r.maxY - 10 {
            let width = (r.width - 40) * [0.9, 0.7, 0.82, 0.55][k % 4]
            NSBezierPath(roundedRect: CGRect(x: r.minX + 20, y: y, width: width, height: 7), xRadius: 3.5, yRadius: 3.5).fill()
            y += 18
            k += 1
        }
        NSGraphicsContext.current?.restoreGraphicsState()
        let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen]
        for i in 0..<3 {
            colors[i].setFill()
            NSBezierPath(ovalIn: CGRect(x: r.minX + 12 + CGFloat(i) * 20, y: r.minY + 9, width: 12, height: 12)).fill()
        }
        let title = w.title.isEmpty ? w.appName : w.title
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                    .foregroundColor: text]
        let s = NSAttributedString(string: title, attributes: attrs)
        let tw = min(s.size().width, r.width - 170)
        s.draw(with: CGRect(x: r.midX - tw / 2, y: r.minY + 7, width: tw, height: 18),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// A Mission Control overview: Spaces Bar with desktop tiles at the top, window thumbnails below.
private struct FakeMissionControl {
    struct Thumb {
        var frame: CGRect
        var appName: String
        var title: String
        var pid: Int32
    }

    let size: CGSize
    let dark: Bool
    private(set) var thumbnails: [Thumb] = []
    private(set) var desktops: [Thumb] = []

    init(size: CGSize, dark: Bool) {
        self.size = size
        self.dark = dark
        let W = size.width, H = size.height
        // Spaces Bar: three desktop tiles.
        let tileW = min(170, W * 0.11), tileH = tileW * H / W
        let barX = W / 2 - (3 * tileW + 2 * 24) / 2
        for i in 0..<3 {
            desktops.append(Thumb(frame: CGRect(x: barX + CGFloat(i) * (tileW + 24), y: 34, width: tileW, height: tileH).integral,
                                  appName: "Desktop", title: "Desktop \(i + 1)", pid: 0))
        }
        // Thumbnails: a 3 × 2 arrangement of different sizes.
        let apps = sampleApps(7)
        let top = 34 + tileH + 60
        let area = CGRect(x: W * 0.06, y: top, width: W * 0.88, height: H - top - 50)
        let cells: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (0.00, 0.00, 0.30, 0.42), (0.35, 0.04, 0.28, 0.36), (0.69, 0.00, 0.31, 0.46),
            (0.02, 0.54, 0.26, 0.40), (0.34, 0.50, 0.34, 0.46), (0.73, 0.56, 0.24, 0.36),
            (0.29, 0.30, 0.10, 0.14),
        ]
        for (i, c) in cells.enumerated() {
            let frame = CGRect(x: area.minX + c.0 * area.width, y: area.minY + c.1 * area.height,
                               width: c.2 * area.width, height: c.3 * area.height).integral
            thumbnails.append(Thumb(frame: frame, appName: apps[i].name, title: sampleTitles[i % sampleTitles.count],
                                    pid: apps[i].pid))
        }
    }

    func draw() {
        let all = CGRect(origin: .zero, size: size)
        NSGradient(starting: dark ? NSColor(srgbRed: 0.08, green: 0.09, blue: 0.13, alpha: 1)
                                  : NSColor(srgbRed: 0.30, green: 0.36, blue: 0.46, alpha: 1),
                   ending: dark ? NSColor(srgbRed: 0.14, green: 0.10, blue: 0.16, alpha: 1)
                                : NSColor(srgbRed: 0.42, green: 0.38, blue: 0.48, alpha: 1))?.draw(in: all, angle: 90)
        NSColor(white: 0, alpha: 0.25).setFill()
        CGRect(x: 0, y: 0, width: size.width, height: (desktops.first?.frame.maxY ?? 100) + 30).fill()
        for d in desktops {
            NSColor(srgbRed: 0.45, green: 0.58, blue: 0.80, alpha: 1).setFill()
            NSBezierPath(roundedRect: d.frame, xRadius: 6, yRadius: 6).fill()
            let s = NSAttributedString(string: d.title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                                                                     .foregroundColor: NSColor.white])
            s.draw(at: CGPoint(x: d.frame.midX - s.size().width / 2, y: d.frame.maxY + 4))
        }
        for t in thumbnails.reversed() {
            NSGraphicsContext.current?.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 16
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
            shadow.set()
            (dark ? NSColor(white: 0.18, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
            NSBezierPath(roundedRect: t.frame, xRadius: 8, yRadius: 8).fill()
            NSGraphicsContext.current?.restoreGraphicsState()
            (dark ? NSColor(white: 0.26, alpha: 1) : NSColor(white: 0.90, alpha: 1)).setFill()
            CGRect(x: t.frame.minX, y: t.frame.minY + 8, width: t.frame.width, height: 14).fill()
        }
    }
}

// MARK: - Helpers

private func write(_ data: Data?, to path: String, note: String, start: CFTimeInterval) -> Bool {
    guard let data else {
        print("render failed")
        return false
    }
    let url = URL(fileURLWithPath: path)
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    } catch {
        print("cannot write \(path): \(error.localizedDescription)")
        return false
    }
    let rep = NSBitmapImageRep(data: data)
    let ms = (CACurrentMediaTime() - start) * 1000
    print(String(format: "wrote %@ (%d×%d px, %@, %.0f ms incl. PNG encoding)",
                 path, rep?.pixelsWide ?? 0, rep?.pixelsHigh ?? 0, note, ms))
    return true
}

/// Prints how readable the laid-out pills are: overlapping pairs (all labels, and the ones matching `typed`),
/// pairs closer than the layout gap (2 pt side by side; stacked pills may touch), pills not touching their element, and
/// pills whose center is nearer to another element (one that doesn't contain the label's own element) than to
/// their own, or lies inside a smaller element than their own. Lists the first few offenders.
private func checkHintLayout(_ models: [HintLabelModel], frames: [CGRect?], typed: String) {
    let typed = typed.lowercased()
    let placed = models.indices.filter { frames[$0] != nil }.sorted { frames[$0]!.minX < frames[$1]!.minX }
    var overlapping = 0, overlappingVisible = 0, close = 0
    var offenders: [String] = []
    func name(_ i: Int) -> String { models[i].label.uppercased() }
    for (k, i) in placed.enumerated() {
        let a = frames[i]!
        for j in placed[(k + 1)...] {
            let b = frames[j]!
            if b.minX >= a.maxX + 2 { break }
            guard b.minY < a.maxY, a.minY < b.maxY else { continue }
            close += 1
            guard b.minX < a.maxX, b.minY < a.maxY, a.minY < b.maxY else { continue }
            overlapping += 1
            if models[i].label.hasPrefix(typed) && models[j].label.hasPrefix(typed) { overlappingVisible += 1 }
            if offenders.count < 12 { offenders.append("overlap \(name(i)) \(rectText(a)) / \(name(j)) \(rectText(b))") }
        }
    }
    func distance2(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }
    func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.minX <= inner.minX && outer.minY <= inner.minY && outer.maxX >= inner.maxX && outer.maxY >= inner.maxY
    }
    var detached = 0, ambiguous = 0
    for i in placed {
        let pill = frames[i]!, own = models[i].anchor
        if !pill.insetBy(dx: -3, dy: -3).intersects(own) {
            detached += 1
            if offenders.count < 12 { offenders.append("detached \(name(i)) \(rectText(pill)) from \(rectText(own))") }
        }
        let c = CGPoint(x: pill.midX, y: pill.midY)
        let d0 = distance2(c, own)
        let rival = models.indices.first { j in
            guard j != i, !contains(models[j].anchor, own) else { return false }
            let other = models[j].anchor, d = distance2(c, other)
            let inside = other.minX < c.x && c.x < other.maxX && other.minY < c.y && c.y < other.maxY
            return d < d0 - 0.01 || (d0 == 0 && inside && other.width * other.height < own.width * own.height)
        }
        if let j = rival {
            ambiguous += 1
            if offenders.count < 12 {
                offenders.append("ambiguous \(name(i)) \(rectText(pill)) of \(rectText(own)) nearer \(name(j)) \(rectText(models[j].anchor))")
            }
        }
    }
    print("layout check: \(placed.count) pills, \(overlapping) overlapping pairs (\(overlappingVisible) visible), "
        + "\(close) pairs closer than the gap, \(detached) detached, \(ambiguous) ambiguous")
    for line in offenders { print("  " + line) }
}

private func rectText(_ r: CGRect) -> String {
    String(format: "%.0f,%.0f %.0fx%.0f", r.minX, r.minY, r.width, r.height)
}

/// Live AX scan of a running app (read-only). Returns visible frames, or nil on failure.
private func scanTargets(bundleID: String) -> [CGRect]? {
    scanElements(bundleID: bundleID, options: ScanOptions(HintsConfig()))?.map(\.visibleFrame)
}

/// Live AX scan of a running app (read-only) with `options`. Returns the targets, or nil on failure.
private func scanElements(bundleID: String, options: ScanOptions) -> [UIElementTarget]? {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
        print("no running app with bundle id \(bundleID)")
        return nil
    }
    let scanner = AccessibilityScanner()
    var result: [UIElementTarget]?
    scanner.scanApplication(pid: app.processIdentifier, options: options) { targets in
        result = targets
    }
    let deadline = Date().addingTimeInterval(10)
    while result == nil && Date() < deadline {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    guard let targets = result else {
        scanner.cancel()
        print("scan timed out")
        return nil
    }
    print("scanned \(targets.count) targets from \(bundleID)")
    return targets
}

private func drawCheckerboard(_ bounds: CGRect, dark: Bool) {
    let a = dark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.93, alpha: 1)
    let b = dark ? NSColor(white: 0.18, alpha: 1) : NSColor(white: 0.86, alpha: 1)
    a.setFill()
    bounds.fill()
    b.setFill()
    let step: CGFloat = 24
    var y: CGFloat = 0
    var row = 0
    while y < bounds.maxY {
        var x: CGFloat = row % 2 == 0 ? 0 : step
        while x < bounds.maxX {
            CGRect(x: x, y: y, width: step, height: step).fill()
            x += step * 2
        }
        y += step
        row += 1
    }
}

/// Minimal option parser: `--name value` pairs, `--flag` switches, and positional arguments.
/// "dx,dy" (numbers) as a vector; zero for anything else.
private func parseVector(_ text: String) -> CGVector {
    let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 2, let dx = parts[0], let dy = parts[1], dx.isFinite, dy.isFinite else { return .zero }
    return CGVector(dx: dx, dy: dy)
}

private struct RenderOptions {
    private static let valued: Set<String> = [
        "--theme", "--typed", "--position", "--font-size", "--bg", "--width", "--height", "--count",
        "--bundle", "--active", "--opacity", "--query", "--pending", "--focused", "--note", "--max", "--nudge",
        "--backdrop", "--label-scale", "--preset", "--appearance", "--cursor-action",
    ]
    var positional: [String] = []
    private var values: [String: String] = [:]
    private var flags: Set<String> = []

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let a = args[i]
            if Self.valued.contains(a), i + 1 < args.count {
                values[a] = args[i + 1]
                i += 2
            } else if a.hasPrefix("--"), a.count > 2 {
                flags.insert(a)
                i += 1
            } else {
                positional.append(a)
                i += 1
            }
        }
    }

    func value(_ name: String) -> String? { values[name] }

    /// The look to render: `--appearance <file.json>` (an `appearance` object), `--preset <name>`, or with
    /// `--user-config` the one in ~/Library/Application Support/skey/config.json; nil = skey's default look (and
    /// `--theme` for labels). Prints why and exits on a bad value.
    func appearance() -> AppearanceConfig? {
        if let path = values["--appearance"] {
            guard let data = FileManager.default.contents(atPath: path),
                  let style = try? JSONDecoder().decode(AppearanceConfig.self, from: data) else {
                print("could not read an appearance object from \(path)")
                exit(1)
            }
            return style
        }
        if let name = values["--preset"] {
            guard let preset = AppearancePreset(rawValue: name) else {
                print("unknown preset '\(name)' (\(AppearancePreset.allCases.map(\.rawValue).joined(separator: ", ")))")
                exit(1)
            }
            return .preset(preset)
        }
        if flags.contains("--user-config") { return userConfig()?.appearance }
        return nil
    }

    /// The user's skey config, or nil (with a message) when it cannot be read.
    func userConfig() -> SkeyConfig? {
        let url = ConfigStore.defaultURL
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(SkeyConfig.self, from: data) else {
            print("could not read \(url.path)")
            return nil
        }
        return config
    }
    func flag(_ name: String) -> Bool { flags.contains(name) }
    var darkBackground: Bool { (values["--bg"] ?? "light") == "dark" }

    /// --width/--height, else the primary display size in points.
    func canvasSize() -> CGSize {
        let display = CGDisplayBounds(CGMainDisplayID()).size
        let fallback = display.width >= 100 && display.height >= 100 ? display : CGSize(width: 1512, height: 982)
        let w = Double(values["--width"] ?? "").map { CGFloat($0) } ?? fallback.width
        let h = Double(values["--height"] ?? "").map { CGFloat($0) } ?? fallback.height
        return CGSize(width: max(200, min(w, 8192)), height: max(200, min(h, 8192)))
    }
}

// MARK: - Synthetic app window

/// A fake, realistic-looking app window (menu bar, toolbar, sidebar, tabs, cards, form) drawn with AppKit,
/// plus the frames of its clickable elements and scroll areas. Top-left origin, y down.
private struct FakeApp {
    enum Kind {
        case menuTitle(String, bold: Bool)
        case statusIcon(Int)
        case traffic(NSColor)
        case toolbarIcon(String)
        case searchField
        case sidebarItem(String, selected: Bool)
        case tab(String, selected: Bool)
        case link(String)
        case button(String, primary: Bool)
        case textField(String)
        case checkbox(String)
        case footerLink(String)
    }

    struct Element {
        var rect: CGRect
        var kind: Kind
    }

    struct Palette {
        let desktopTop, desktopBottom, menuBar, window, toolbar, sidebar, content, card, cardBorder: NSColor
        let text, secondary, separator, accent, buttonFill, buttonBorder, selection, field: NSColor

        static let light = Palette(
            desktopTop: .init(srgbRed: 0.73, green: 0.80, blue: 0.90, alpha: 1),
            desktopBottom: .init(srgbRed: 0.90, green: 0.85, blue: 0.93, alpha: 1),
            menuBar: .init(white: 1, alpha: 0.72), window: .init(white: 0.925, alpha: 1),
            toolbar: .init(white: 0.965, alpha: 1), sidebar: .init(srgbRed: 0.91, green: 0.91, blue: 0.925, alpha: 1),
            content: .white, card: .init(white: 0.985, alpha: 1), cardBorder: .init(white: 0.86, alpha: 1),
            text: .init(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1),
            secondary: .init(srgbRed: 0.43, green: 0.43, blue: 0.45, alpha: 1),
            separator: .init(white: 0.83, alpha: 1), accent: .init(srgbRed: 0, green: 0.48, blue: 1, alpha: 1),
            buttonFill: .white, buttonBorder: .init(white: 0.78, alpha: 1),
            selection: .init(srgbRed: 0, green: 0.48, blue: 1, alpha: 0.16), field: .white)

        static let dark = Palette(
            desktopTop: .init(srgbRed: 0.10, green: 0.12, blue: 0.19, alpha: 1),
            desktopBottom: .init(srgbRed: 0.19, green: 0.13, blue: 0.22, alpha: 1),
            menuBar: .init(white: 0.0, alpha: 0.45), window: .init(white: 0.17, alpha: 1),
            toolbar: .init(white: 0.20, alpha: 1), sidebar: .init(white: 0.155, alpha: 1),
            content: .init(white: 0.12, alpha: 1), card: .init(white: 0.155, alpha: 1),
            cardBorder: .init(white: 0.25, alpha: 1),
            text: .init(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1),
            secondary: .init(srgbRed: 0.60, green: 0.60, blue: 0.62, alpha: 1),
            separator: .init(white: 0.24, alpha: 1), accent: .init(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1),
            buttonFill: .init(white: 0.28, alpha: 1), buttonBorder: .init(white: 0.34, alpha: 1),
            selection: .init(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 0.30), field: .init(white: 0.20, alpha: 1))
    }

    let size: CGSize
    let palette: Palette
    private(set) var elements: [Element] = []
    private(set) var window = CGRect.zero
    private(set) var toolbar = CGRect.zero
    private(set) var sidebar = CGRect.zero
    private(set) var content = CGRect.zero
    private(set) var cards: [CGRect] = []
    private(set) var cardsArea = CGRect.zero
    private(set) var form = CGRect.zero

    var targets: [CGRect] { elements.map(\.rect) }

    /// What search mode would read from each element (names, placeholders, help), like `UIElementTarget.searchText`.
    var searchTexts: [[SearchField]] {
        elements.map { e in
            switch e.kind {
            case .menuTitle(let title, _): return [.name(title == "\u{F8FF}" ? "Apple" : title)]
            case .statusIcon(let i): return [.name(["Control Center", "Battery", "Wi\u{2011}Fi"][i % 3])]
            case .traffic(let color):
                return [.name(color == .systemRed ? "Close" : color == .systemYellow ? "Minimize" : "Zoom")]
            case .toolbarIcon(let name):
                let names = ["sidebar": "Toggle Sidebar", "back": "Back", "forward": "Forward", "share": "Share",
                             "new": "New Note"]
                return [.name(names[name] ?? name), .help("Toolbar item")]
            case .searchField: return [.placeholder("Search")]
            case .sidebarItem(let title, _), .tab(let title, _), .link(let title), .button(let title, _),
                 .checkbox(let title), .footerLink(let title):
                return [.name(title)]
            case .textField(let placeholder): return [.placeholder(placeholder)]
            }
        }
    }

    /// Content (largest), cards list, sidebar.
    var scrollAreas: [CGRect] {
        [CGRect(x: content.minX, y: content.minY + 56, width: content.width, height: content.height - 56),
         cardsArea.insetBy(dx: -6, dy: -6),
         CGRect(x: sidebar.minX, y: sidebar.minY + 8, width: sidebar.width, height: sidebar.height - 16)]
    }

    init(size: CGSize, dark: Bool) {
        self.size = size
        palette = dark ? .dark : .light
        layout()
    }

    private static func textWidth(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width.rounded(.up)
    }

    private mutating func add(_ rect: CGRect, _ kind: Kind) { elements.append(Element(rect: rect, kind: kind)) }

    private mutating func layout() {
        let W = size.width, H = size.height
        // Menu bar.
        var x: CGFloat = 10
        for (i, title) in ["\u{F8FF}", "Notes", "File", "Edit", "Format", "View", "Window", "Help"].enumerated() {
            let w = Self.textWidth(title, size: 13, weight: i == 1 ? .bold : .regular) + 20
            add(CGRect(x: x, y: 2, width: w, height: 20), .menuTitle(title, bold: i == 1))
            x += w
        }
        for i in 0..<3 {
            add(CGRect(x: W - 150 - CGFloat(i) * 32, y: 2, width: 28, height: 20), .statusIcon(i))
        }

        window = CGRect(x: 70, y: 46, width: W - 140, height: H - 86).integral
        toolbar = CGRect(x: window.minX, y: window.minY, width: window.width, height: 52)
        let sidebarWidth = min(230, window.width * 0.22).rounded()
        sidebar = CGRect(x: window.minX, y: toolbar.maxY, width: sidebarWidth, height: window.maxY - toolbar.maxY)
        content = CGRect(x: sidebar.maxX, y: toolbar.maxY, width: window.maxX - sidebar.maxX,
                         height: window.maxY - toolbar.maxY)

        // Toolbar.
        let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen]
        for i in 0..<3 {
            add(CGRect(x: window.minX + 14 + CGFloat(i) * 20, y: toolbar.midY - 6, width: 12, height: 12),
                .traffic(colors[i]))
        }
        add(CGRect(x: window.minX + 86, y: toolbar.midY - 14, width: 30, height: 28), .toolbarIcon("sidebar"))
        add(CGRect(x: content.minX + 12, y: toolbar.midY - 14, width: 30, height: 28), .toolbarIcon("back"))
        add(CGRect(x: content.minX + 44, y: toolbar.midY - 14, width: 30, height: 28), .toolbarIcon("forward"))
        let search = CGRect(x: window.maxX - 232, y: toolbar.midY - 14, width: 220, height: 28)
        add(search, .searchField)
        add(CGRect(x: search.minX - 42, y: toolbar.midY - 14, width: 30, height: 28), .toolbarIcon("share"))
        add(CGRect(x: search.minX - 76, y: toolbar.midY - 14, width: 30, height: 28), .toolbarIcon("new"))

        // Sidebar.
        let items = ["Inbox", "Today", "Upcoming", "Projects", "Design", "Engineering", "Marketing",
                     "Archive", "Shared", "Trash"]
        var y = sidebar.minY + 36
        for (i, title) in items.enumerated() where y + 26 < sidebar.maxY - 8 {
            add(CGRect(x: sidebar.minX + 10, y: y, width: sidebar.width - 20, height: 26),
                .sidebarItem(title, selected: i == 3))
            y += 30
        }

        // Tabs.
        x = content.minX + 24
        for (i, title) in ["Overview", "Activity", "Files", "Settings"].enumerated() {
            let w = Self.textWidth(title, size: 13, weight: .medium) + 28
            add(CGRect(x: x, y: content.minY + 14, width: w, height: 28), .tab(title, selected: i == 0))
            x += w + 6
        }

        // Form and footer at the bottom of the content.
        let footerY = content.maxY - 30
        form = CGRect(x: content.minX + 24, y: footerY - 70, width: content.width - 48, height: 60)
        let fieldW = min(220, (form.width - 300) / 2).rounded()
        add(CGRect(x: form.minX + 14, y: form.midY - 13, width: fieldW, height: 26), .textField("Name"))
        add(CGRect(x: form.minX + 26 + fieldW, y: form.midY - 13, width: fieldW, height: 26), .textField("Email"))
        add(CGRect(x: form.minX + 40 + 2 * fieldW, y: form.midY - 8, width: 16, height: 16), .checkbox("Subscribe"))
        add(CGRect(x: form.maxX - 186, y: form.midY - 13, width: 80, height: 26), .button("Cancel", primary: false))
        add(CGRect(x: form.maxX - 94, y: form.midY - 13, width: 80, height: 26), .button("Save", primary: true))
        x = content.maxX - 24
        for title in ["Terms", "Privacy", "Help"] {
            let w = Self.textWidth(title, size: 12)
            x -= w
            add(CGRect(x: x, y: footerY + 6, width: w, height: 16), .footerLink(title))
            x -= 18
        }

        // Cards between tabs and form.
        cardsArea = CGRect(x: content.minX + 24, y: content.minY + 60, width: content.width - 48,
                           height: form.minY - 16 - (content.minY + 60))
        let rows = cardsArea.height > 3 * 120 ? 3 : 2
        let gap: CGFloat = 16
        let cardW = ((cardsArea.width - gap) / 2).rounded(.down)
        let cardH = ((cardsArea.height - gap * CGFloat(rows - 1)) / CGFloat(rows)).rounded(.down)
        let titles = ["Quarterly roadmap", "Design review notes", "Release checklist", "Hiring plan",
                      "Customer interviews", "Budget 2027"]
        for r in 0..<rows {
            for c in 0..<2 {
                let card = CGRect(x: cardsArea.minX + CGFloat(c) * (cardW + gap),
                                  y: cardsArea.minY + CGFloat(r) * (cardH + gap), width: cardW, height: cardH)
                cards.append(card)
                let title = titles[(r * 2 + c) % titles.count]
                add(CGRect(x: card.minX + 16, y: card.minY + 14, width: Self.textWidth(title, size: 15, weight: .semibold),
                           height: 20), .link(title))
                add(CGRect(x: card.minX + 16, y: card.maxY - 40, width: 68, height: 26), .button("Open", primary: false))
                add(CGRect(x: card.minX + 92, y: card.maxY - 40, width: 68, height: 26), .button("Share", primary: false))
            }
        }
    }

    // MARK: Drawing

    private func text(_ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        (s as NSString).draw(at: p, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                     .foregroundColor: color])
    }

    private func centered(_ s: String, in r: CGRect, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                    .foregroundColor: color]
        let sz = (s as NSString).size(withAttributes: attrs)
        (s as NSString).draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: attrs)
    }

    private func roundRect(_ r: CGRect, _ radius: CGFloat, fill: NSColor?, stroke: NSColor? = nil) {
        let p = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if let fill { fill.setFill(); p.fill() }
        if let stroke {
            stroke.setStroke()
            let s = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            s.lineWidth = 1
            s.stroke()
        }
    }

    func draw() {
        let p = palette
        let all = CGRect(origin: .zero, size: size)
        NSGradient(starting: p.desktopTop, ending: p.desktopBottom)?.draw(in: all, angle: 90)
        p.menuBar.setFill()
        CGRect(x: 0, y: 0, width: size.width, height: 24).fill()
        text("Thu 5 Nov  14:32", at: CGPoint(x: size.width - 112, y: 4), size: 13, color: p.text)

        // Window with shadow.
        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 30
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        roundRect(window, 10, fill: p.window)
        NSGraphicsContext.current?.restoreGraphicsState()
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(roundedRect: window, xRadius: 10, yRadius: 10).addClip()
        p.toolbar.setFill(); toolbar.fill()
        p.sidebar.setFill(); sidebar.fill()
        p.content.setFill(); content.fill()
        p.separator.setFill()
        CGRect(x: window.minX, y: toolbar.maxY - 1, width: window.width, height: 1).fill()
        CGRect(x: sidebar.maxX - 1, y: sidebar.minY, width: 1, height: sidebar.height).fill()
        NSGraphicsContext.current?.restoreGraphicsState()
        text("Project Notes", at: CGPoint(x: content.minX + 90, y: toolbar.midY - 10), size: 15, weight: .bold,
             color: p.text)
        text("LIBRARY", at: CGPoint(x: sidebar.minX + 18, y: sidebar.minY + 14), size: 11, weight: .semibold,
             color: p.secondary)

        // Cards and form panels.
        for card in cards {
            roundRect(card, 10, fill: p.card, stroke: p.cardBorder)
            for line in 0..<4 {
                let w = card.width * [0.82, 0.74, 0.88, 0.56][line] - 32
                let r = CGRect(x: card.minX + 16, y: card.minY + 46 + CGFloat(line) * 16, width: w, height: 7)
                guard r.maxY < card.maxY - 48 else { break }
                roundRect(r, 3.5, fill: p.secondary.withAlphaComponent(0.22))
            }
        }
        roundRect(form, 10, fill: p.card, stroke: p.cardBorder)
        p.separator.setFill()
        CGRect(x: content.minX, y: content.maxY - 30, width: content.width, height: 1).fill()
        text("12 items · Last synced 2 min ago", at: CGPoint(x: content.minX + 24, y: content.maxY - 24),
             size: 12, color: p.secondary)

        for e in elements { drawElement(e) }
    }

    private func drawElement(_ e: Element) {
        let p = palette
        let r = e.rect
        switch e.kind {
        case .menuTitle(let title, let bold):
            centered(title, in: r, size: 13, weight: bold ? .bold : .regular, color: p.text)
        case .statusIcon(let i):
            p.text.withAlphaComponent(0.85).setFill()
            let c = CGPoint(x: r.midX, y: r.midY)
            switch i {
            case 0: NSBezierPath(ovalIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)).fill()
            case 1: roundRect(CGRect(x: c.x - 9, y: c.y - 5, width: 18, height: 10), 2.5, fill: p.text.withAlphaComponent(0.85))
            default:
                let tri = NSBezierPath()
                tri.move(to: CGPoint(x: c.x - 7, y: c.y + 5))
                tri.line(to: CGPoint(x: c.x + 7, y: c.y + 5))
                tri.line(to: CGPoint(x: c.x, y: c.y - 6))
                tri.close()
                tri.fill()
            }
        case .traffic(let color):
            color.setFill()
            NSBezierPath(ovalIn: r).fill()
        case .toolbarIcon(let name):
            let glyph = ["sidebar": "▤", "back": "‹", "forward": "›", "share": "⇪", "new": "+"][name] ?? "•"
            centered(glyph, in: r, size: name == "back" || name == "forward" ? 22 : 16, weight: .medium,
                     color: p.secondary)
        case .searchField:
            roundRect(r, 7, fill: p.field, stroke: p.buttonBorder)
            text("⌕  Search", at: CGPoint(x: r.minX + 10, y: r.midY - 8), size: 13, color: p.secondary)
        case .sidebarItem(let title, let selected):
            if selected { roundRect(r, 6, fill: p.selection) }
            roundRect(CGRect(x: r.minX + 8, y: r.midY - 7, width: 14, height: 14), 3.5,
                      fill: (selected ? p.accent : p.secondary).withAlphaComponent(0.8))
            text(title, at: CGPoint(x: r.minX + 30, y: r.midY - 8), size: 13, color: p.text)
        case .tab(let title, let selected):
            if selected { roundRect(r, 7, fill: p.selection) }
            centered(title, in: r, size: 13, weight: .medium, color: selected ? p.accent : p.secondary)
        case .link(let title):
            text(title, at: CGPoint(x: r.minX, y: r.minY), size: 15, weight: .semibold, color: p.accent)
        case .button(let title, let primary):
            roundRect(r, 6, fill: primary ? p.accent : p.buttonFill, stroke: primary ? nil : p.buttonBorder)
            centered(title, in: r, size: 13, weight: .medium, color: primary ? .white : p.text)
        case .textField(let placeholder):
            roundRect(r, 5, fill: p.field, stroke: p.buttonBorder)
            text(placeholder, at: CGPoint(x: r.minX + 8, y: r.midY - 8), size: 13, color: p.secondary)
        case .checkbox(let title):
            roundRect(r, 4, fill: p.accent)
            centered("✓", in: r, size: 11, weight: .bold, color: .white)
            text(title, at: CGPoint(x: r.maxX + 6, y: r.midY - 8), size: 13, color: p.text)
        case .footerLink(let title):
            text(title, at: CGPoint(x: r.minX, y: r.minY), size: 12, color: p.accent)
        }
    }
}

/// A dense web-page-like layout with `count` small links, for density and performance checks.
private struct DensePage {
    let size: CGSize
    let targets: [CGRect]
    let dark: Bool

    init(size: CGSize, count: Int, dark: Bool) {
        self.size = size
        self.dark = dark
        let columns = max(1, Int((Double(count) * Double(size.width) / Double(size.height)).squareRoot().rounded()))
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        let cellW = size.width / CGFloat(columns)
        let cellH = size.height / CGFloat(max(1, rows))
        var rects: [CGRect] = []
        rects.reserveCapacity(count)
        for i in 0..<count {
            let r = i / columns, c = i % columns
            let w = cellW * (0.55 + 0.35 * CGFloat((i * 7919) % 10) / 10)
            rects.append(CGRect(x: CGFloat(c) * cellW + 6, y: CGFloat(r) * cellH + (cellH - min(16, cellH * 0.7)) / 2,
                                width: max(8, w - 12), height: min(16, cellH * 0.7)).integral)
        }
        targets = rects
    }

    func draw() {
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
        CGRect(origin: .zero, size: size).fill()
        let link = dark ? NSColor(srgbRed: 0.35, green: 0.62, blue: 1, alpha: 0.55)
                        : NSColor(srgbRed: 0, green: 0.4, blue: 0.9, alpha: 0.35)
        link.setFill()
        for r in targets {
            NSBezierPath(roundedRect: r.insetBy(dx: 0, dy: r.height * 0.3), xRadius: 2, yRadius: 2).fill()
        }
    }
}
