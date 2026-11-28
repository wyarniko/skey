import AppKit
import ApplicationServices
import Carbon
import Foundation
import SkeyCore
import SkeyPlatform

/// Handles `scan`, `scroll-areas`, `search`, `windows`, `mc`, `focused` and `layouts`. Returns false for other
/// commands. Read-only: no events are posted and no AX actions or attribute writes happen beyond what scans do.
/// Must keep the main run loop spinning (RunLoop.main.run(until:)) while waiting for async completions.
///
///   scan [--bundle <id> | --pid <pid>] [--limit N] [--no-menubar] [--search-text] [--display N]
///        [--timeout S] [--max N] [--no-chromium] [--gecko] [--no-titles] [--repeat K] [--check-cancel]
///        [--ignore-occlusion]
///   --ignore-occlusion also walks windows that other apps' windows cover (diagnostics only). --gecko sets AXEnhancedUserInterface on Firefox / Zen (Gecko) apps (left on, as skey does until it
///   quits). --no-titles skips the AXValue / help title fallback, as hint mode does. --search-text also
///   collects the search fields (search mode) and prints them; --display N keeps only targets on display N
///   (`ScanOptions.displayFilter`, 0 = main display), --filter x,y,w,h on any rect (CG global).
///   scroll-areas [--bundle <id> | --pid <pid>] [--timeout S] [--repeat K]
///   search <query> [--bundle <id> | --pid <pid>] [--limit N] [--display N | --filter x,y,w,h] [--no-chromium]
///        [--timeout S]
///        ranked matches (`SearchIndex`), the query read in the other enabled layouts included
///   windows [--repeat K]                 `WindowCatalog.listVisibleWindows` with label anchors and timing
///   mc [--delay N] [--repeat K]          waits N seconds (open Mission Control by hand), dumps the overview
///   focused [--delay N]                  focused element role, text input or not, focused window frame
///   layouts                              ASCII-capable layout, translated default keys, enabled layouts
///   prewarm [--bundle <id> | --pid <pid>] reads the focused window down to its web areas, as skey does when
///                                        the app becomes frontmost
func runAXCommand(_ command: String, _ args: [String]) -> Bool {
    let commands = ["scan", "scroll-areas", "search", "windows", "mc", "focused", "layouts", "prewarm"]
    guard commands.contains(command) else { return false }
    let options: ProbeOptions
    do {
        options = try ProbeOptions(args, allowsQuery: command == "search")
    } catch {
        print("error: \(error)")
        exit(2)
    }
    if command != "layouts", !AXIsProcessTrusted() {
        print("warning: this process is not Accessibility-trusted; AX reads will find nothing.")
    }
    switch command {
    case "windows":
        runWindows(options)
        return true
    case "mc":
        runMissionControl(options)
        return true
    case "focused":
        runFocused(options)
        return true
    case "layouts":
        runLayouts()
        return true
    default:
        break
    }
    guard let app = options.resolveApp() else {
        print("error: no such running application (\(options.appDescription))")
        exit(1)
    }
    print("app: \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "no bundle id")), pid \(app.processIdentifier)")
    switch command {
    case "scan": runScan(pid: app.processIdentifier, options)
    case "search": runSearch(pid: app.processIdentifier, options)
    case "prewarm": runPrewarm(app)
    default: runScrollAreas(pid: app.processIdentifier, options)
    }
    return true
}

/// The read-only part of hint prewarming: walks the focused window down to its web areas, as skey does when
/// the app becomes frontmost (switching the web tree on is left to `scan`).
private func runPrewarm(_ app: NSRunningApplication) {
    let chromium = AccessibilityScanner.isChromiumApp(app.bundleURL)
    let started = Date()
    guard let r = AccessibilityScanner.touchWebTree(pid: app.processIdentifier) else {
        print("no focused window")
        return
    }
    print(String(format: "chromium: %@, %d reads, %d web areas, %.1f ms", chromium ? "yes" : "no", r.reads,
                 r.webAreas, Date().timeIntervalSince(started) * 1000))
}

private struct ProbeError: Error, CustomStringConvertible {
    let description: String
}

private struct ProbeOptions {
    var bundle: String?
    var pid: pid_t?
    var limit = 40
    var includeMenuBar = true
    var timeout: TimeInterval?
    var maxElements: Int?
    var chromium = true
    var gecko = false
    var resolveTitles = true
    var repeatCount = 1
    var checkCancel = false
    var ignoreOcclusion = false
    var searchText = false
    var display: Int?
    var filterRect: CGRect?
    var delay: TimeInterval = 0
    var query: String?

    init(_ args: [String], allowsQuery: Bool = false) throws {
        var it = args.makeIterator()
        func value(_ flag: String) throws -> String {
            guard let v = it.next() else { throw ProbeError(description: "\(flag) needs a value") }
            return v
        }
        while let arg = it.next() {
            switch arg {
            case "--bundle": bundle = try value(arg)
            case "--pid":
                guard let p = Int32(try value(arg)) else { throw ProbeError(description: "bad --pid") }
                pid = p
            case "--limit":
                guard let n = Int(try value(arg)), n >= 0 else { throw ProbeError(description: "bad --limit") }
                limit = n
            case "--no-menubar": includeMenuBar = false
            case "--timeout":
                guard let t = Double(try value(arg)), t > 0 else { throw ProbeError(description: "bad --timeout") }
                timeout = t
            case "--max":
                guard let n = Int(try value(arg)), n > 0 else { throw ProbeError(description: "bad --max") }
                maxElements = n
            case "--no-chromium": chromium = false
            case "--gecko": gecko = true
            case "--no-titles": resolveTitles = false
            case "--check-cancel": checkCancel = true
            case "--ignore-occlusion": ignoreOcclusion = true
            case "--repeat":
                guard let n = Int(try value(arg)), n > 0 else { throw ProbeError(description: "bad --repeat") }
                repeatCount = n
            case "--search-text": searchText = true
            case "--display":
                guard let n = Int(try value(arg)), n >= 0 else { throw ProbeError(description: "bad --display") }
                display = n
            case "--filter":
                let parts = try value(arg).split(separator: ",").compactMap { Double($0) }
                guard parts.count == 4, parts[2] > 0, parts[3] > 0 else {
                    throw ProbeError(description: "bad --filter (x,y,w,h in CG global points)")
                }
                filterRect = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
            case "--delay":
                guard let t = Double(try value(arg)), t >= 0 else { throw ProbeError(description: "bad --delay") }
                delay = t
            default:
                if allowsQuery, query == nil, !arg.hasPrefix("--") {
                    query = arg
                } else {
                    throw ProbeError(description: "unknown argument \(arg)")
                }
            }
        }
        if allowsQuery, query == nil { throw ProbeError(description: "search needs a query") }
    }

    /// `--filter` rect, else the CG frame of display `display` (NSScreen order, 0 = main), else nil.
    func displayFilter() throws -> CGRect? {
        if let filterRect { return filterRect }
        guard let display else { return nil }
        let frames = cgScreenFrames()
        guard display < frames.count else {
            throw ProbeError(description: "no display \(display) (\(frames.count) connected)")
        }
        return frames[display]
    }

    var appDescription: String {
        if let bundle { return "bundle \(bundle)" }
        if let pid { return "pid \(pid)" }
        return "frontmost"
    }

    func resolveApp() -> NSRunningApplication? {
        if let bundle { return NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first }
        if let pid { return NSRunningApplication(processIdentifier: pid) }
        return NSWorkspace.shared.frontmostApplication
    }
}

/// Spins the main run loop until `isDone` or the timeout; returns false on timeout.
private func waitOnMainRunLoop(timeout: TimeInterval, _ isDone: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !isDone() {
        if Date() >= end { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    return true
}

private func runScan(pid: pid_t, _ options: ProbeOptions) {
    var scanOptions = ScanOptions(includeMenuBar: options.includeMenuBar,
                                  enableChromiumAccessibility: options.chromium)
    if let t = options.timeout { scanOptions.timeout = t }
    if let m = options.maxElements { scanOptions.maxElements = m }
    scanOptions.enableGeckoAccessibility = options.gecko
    scanOptions.resolveTitles = options.resolveTitles
    scanOptions.ignoreOtherAppWindows = options.ignoreOcclusion
    scanOptions.collectSearchText = options.searchText
    do {
        scanOptions.displayFilter = try options.displayFilter()
    } catch {
        print("error: \(error)")
        exit(2)
    }
    if let filter = scanOptions.displayFilter { print("display filter: " + rect(filter)) }

    let scanner = AccessibilityScanner()
    if options.checkCancel { checkCancellation(scanner, pid: pid, scanOptions) }
    var targets: [UIElementTarget] = []
    for run in 1...options.repeatCount {
        var result: [UIElementTarget]?
        let started = Date()
        scanner.scanApplication(pid: pid, options: scanOptions) { result = $0 }
        guard waitOnMainRunLoop(timeout: scanOptions.timeout + 10, { result != nil }) else {
            print("error: scan completion did not arrive")
            exit(1)
        }
        let wall = Date().timeIntervalSince(started)
        targets = result ?? []
        let s = scanner.lastScanStats
        print(String(format: "scan %d: %d targets, %d nodes, %.1f ms (wall %.1f ms)%@%@", run, s.targets,
                     s.visitedNodes, s.duration * 1000, wall * 1000,
                     s.timedOut ? ", TIMED OUT" : "", s.hitElementCap ? ", HIT ELEMENT CAP" : ""))
        if scanOptions.displayFilter != nil { print("  display filter dropped \(s.filteredOut) targets") }
        if options.searchText {
            print(String(format: "  search text: %.1f ms extra, %d reads%@", s.searchTextDuration * 1000,
                         s.searchTextReads, s.searchTextIncomplete ? ", BUDGET EXHAUSTED (rest keep names only)" : ""))
        }
    }

    var histogram: [String: Int] = [:]
    for t in targets { histogram[t.role, default: 0] += 1 }
    let roles = histogram.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
    print("roles: " + roles.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    let untitled = targets.filter { $0.title == nil }.count
    let textInputs = targets.filter(\.isTextInput).count
    print("untitled: \(untitled), text inputs: \(textInputs)")
    printQuality(targets)
    if options.searchText { printSearchTextSummary(targets) }

    if options.limit > 0, !targets.isEmpty {
        print("first \(min(options.limit, targets.count)) targets (CG global):")
        for (i, t) in targets.prefix(options.limit).enumerated() {
            let role = t.role + (t.subrole.map { "/\($0)" } ?? "")
            let title = t.title.map { "\"\($0.count > 48 ? String($0.prefix(47)) + "…" : $0)\"" } ?? "-"
            var line = String(format: "%4d  ", i + 1) + pad(role, 34) + " " + pad(title, 52) + " " + rect(t.frame)
            if t.visibleFrame != t.frame { line += "  visible " + rect(t.visibleFrame) }
            if t.isTextInput { line += "  [text]" }
            print(line)
            if options.searchText { print("        search: " + describe(t.searchText)) }
        }
    }
}

private func printSearchTextSummary(_ targets: [UIElementTarget]) {
    let none = targets.filter { $0.searchText.isEmpty }.count
    let named = targets.filter { $0.searchText.contains { $0.weight == 1.0 } }.count
    let secondary = targets.filter { $0.searchText.contains { $0.weight == 0.5 } }.count
    let placeholder = targets.filter { $0.searchText.contains { $0.weight == 0.6 } }.count
    let help = targets.filter { $0.searchText.contains { $0.weight == 0.4 } }.count
    print("search text: \(named) with a name, \(none) without any field; secondary cells \(secondary), "
          + "placeholder \(placeholder), help \(help)")
    var noText: [String: Int] = [:]
    for t in targets where t.searchText.isEmpty { noText[t.role, default: 0] += 1 }
    if !noText.isEmpty {
        print("  no search text: " + noText.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }
            .joined(separator: ", "))
    }
}

/// `name "Save"  0.5 "Today"  ph "Search"  help "…"`.
private func describe(_ fields: [SearchField]) -> String {
    if fields.isEmpty { return "-" }
    return fields.map { f -> String in
        let kind: String
        switch f.weight {
        case 1.0: kind = "name"
        case 0.6: kind = "ph"
        case 0.4: kind = "help"
        default: kind = String(format: "%.1f", f.weight)
        }
        let text = f.text.count > 40 ? String(f.text.prefix(39)) + "…" : f.text
        return "\(kind) \"\(text)\""
    }.joined(separator: "  ")
}

/// Sanity checks on the result: click points off every screen, and near-duplicate pairs (visible frames
/// overlapping > 90 %, which the scanner should have merged).
private func printQuality(_ targets: [UIElementTarget]) {
    let screens = NSScreen.screens
    let primaryHeight = screens.first?.frame.maxY ?? 0
    let cgScreens = screens.map {
        CGRect(x: $0.frame.minX, y: primaryHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
    }
    let offscreen = targets.filter { t in !cgScreens.contains { $0.contains(t.clickPoint) } }.count
    var duplicates = 0
    for i in targets.indices {
        for j in targets.indices where j > i {
            let a = targets[i].visibleFrame, b = targets[j].visibleFrame
            let inter = a.intersection(b)
            guard !inter.isNull else { continue }
            let larger = max(a.width * a.height, b.width * b.height)
            if larger > 0, inter.width * inter.height / larger > 0.9 { duplicates += 1 }
        }
    }
    let tiny = targets.filter { $0.visibleFrame.width < 4 || $0.visibleFrame.height < 4 }.count
    print("quality: off-screen click points \(offscreen), near-duplicate pairs \(duplicates), tiny \(tiny)")
}

/// Verifies the completion contract: a newer scan cancels older ones (only the last completes, exactly
/// once), and cancel() suppresses the completion.
private func checkCancellation(_ scanner: AccessibilityScanner, pid: pid_t, _ scanOptions: ScanOptions) {
    var calls = [0, 0, 0]
    for i in 0..<3 {
        scanner.scanApplication(pid: pid, options: scanOptions) { _ in
            precondition(Thread.isMainThread, "completion off the main thread")
            calls[i] += 1
        }
    }
    _ = waitOnMainRunLoop(timeout: scanOptions.timeout + 3) { false }
    print("check-cancel: back-to-back scans completed \(calls) times (expected [0, 0, 1])")

    var cancelledCalls = 0
    scanner.scanApplication(pid: pid, options: scanOptions) { _ in cancelledCalls += 1 }
    scanner.cancel()
    _ = waitOnMainRunLoop(timeout: scanOptions.timeout + 2) { false }
    print("check-cancel: cancelled scan completed \(cancelledCalls) times (expected 0)")
    let ok = calls == [0, 0, 1] && cancelledCalls == 0
    print("check-cancel: \(ok ? "OK" : "FAILED")")
    if !ok { exit(1) }
}

private func runScrollAreas(pid: pid_t, _ options: ProbeOptions) {
    let finder = ScrollAreaFinder()
    let timeout = options.timeout ?? 0.5
    var areas: [ScrollArea] = []
    for run in 1...options.repeatCount {
        var result: [ScrollArea]?
        let started = Date()
        finder.findScrollAreas(pid: pid, timeout: timeout) { result = $0 }
        guard waitOnMainRunLoop(timeout: timeout + 10, { result != nil }) else {
            print("error: scroll-areas completion did not arrive")
            exit(1)
        }
        areas = result ?? []
        print(String(format: "run %d: %d scroll areas in %.1f ms", run, areas.count,
                     Date().timeIntervalSince(started) * 1000))
    }
    for (i, area) in areas.enumerated() {
        var role = "-"
        if let element = area.element {
            var value: AnyObject?
            if AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &value) == .success, let r = value as? String {
                role = r
            }
        }
        let center = String(format: "center %.0f,%.0f", area.center.x, area.center.y)
        print(String(format: "%4d  ", i + 1) + pad(role, 16) + " " + pad(rect(area.frame), 26) + " " + center)
    }
}

private func rect(_ r: CGRect) -> String {
    String(format: "%.0f,%.0f %.0fx%.0f", r.minX, r.minY, r.width, r.height)
}

private func pad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
}

/// Display frames in CG global coordinates (NSScreen order, 0 = main display).
private func cgScreenFrames() -> [CGRect] {
    let screens = NSScreen.screens
    let primaryHeight = screens.first?.frame.maxY ?? 0
    return screens.map {
        CGRect(x: $0.frame.minX, y: primaryHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
    }
}

private func ms(_ seconds: TimeInterval) -> String {
    String(format: "%.1f ms", seconds * 1000)
}

// MARK: - search

/// Scans like search mode (search text on, no title fallback), ranks the targets for the query read as typed
/// (weight 1.0) and, from 2 characters on, as the same keys typed in the other enabled layouts (0.9).
private func runSearch(pid: pid_t, _ options: ProbeOptions) {
    let query = options.query ?? ""
    var scanOptions = ScanOptions(HintsConfig())
    scanOptions.collectSearchText = true
    scanOptions.enableChromiumAccessibility = options.chromium
    scanOptions.enableGeckoAccessibility = options.gecko
    if let t = options.timeout { scanOptions.timeout = t }
    do {
        scanOptions.displayFilter = try options.displayFilter()
    } catch {
        print("error: \(error)")
        exit(2)
    }
    let scanner = AccessibilityScanner()
    var result: [UIElementTarget]?
    let started = Date()
    scanner.scanApplication(pid: pid, options: scanOptions) { result = $0 }
    guard waitOnMainRunLoop(timeout: scanOptions.timeout + 10, { result != nil }) else {
        print("error: scan completion did not arrive")
        exit(1)
    }
    let s = scanner.lastScanStats
    print(String(format: "scan: %d targets in %.1f ms (wall %.1f ms), search text %.1f ms / %d reads%@",
                 s.targets, s.duration * 1000, Date().timeIntervalSince(started) * 1000,
                 s.searchTextDuration * 1000, s.searchTextReads, s.searchTextIncomplete ? " (budget exhausted)" : ""))

    // Reading order, as hint and search mode sort: rows of 8 pt, then left to right.
    let targets = (result ?? []).sorted { a, b in
        let ra = Int((a.visibleFrame.minY / 8).rounded(.down)), rb = Int((b.visibleFrame.minY / 8).rounded(.down))
        return ra != rb ? ra < rb : a.visibleFrame.minX < b.visibleFrame.minX
    }

    var queries = [SearchQuery(text: query, weight: 1.0)]
    if query.count >= 2 {
        let layouts = ProbeLayouts()
        if let strokes = layouts.strokes(for: query) {
            var texts = KeyboardLayouts.shared.alternativeTexts(for: strokes)
            // The query may come from a layout other than the current one (a Latin query while Russian is
            // selected): the current layout's reading of the same keys is an alternative too.
            if let current = layouts.currentText(for: strokes) { texts.insert(current, at: 0) }
            for text in texts where text != query && !queries.contains(where: { $0.text == text }) {
                queries.append(SearchQuery(text: text, weight: 0.9))
            }
        } else {
            print("note: the query has characters no enabled layout types; no alternative readings")
        }
    }
    print("queries: " + queries.map { String(format: "\"%@\" ×%.1f", $0.text, $0.weight) }.joined(separator: ", "))

    let indexStart = Date()
    let index = SearchIndex(entries: targets.map(\.searchText))
    let built = Date().timeIntervalSince(indexStart)
    let rankStart = Date()
    let ranked = index.rank(queries: queries, limit: Int.max)
    let rankTime = Date().timeIntervalSince(rankStart)
    let maxResults = SearchConfig().maxResults
    print("index \(ms(built)), rank \(ms(rankTime)): \(ranked.count) matches"
          + (ranked.count > maxResults ? " (search mode labels the first \(maxResults))" : ""))
    for (n, i) in ranked.prefix(options.limit).enumerated() {
        let t = targets[i]
        let role = t.role + (t.subrole.map { "/\($0)" } ?? "")
        print(String(format: "%4d  ", n + 1) + pad(role, 30) + " " + pad(rect(t.visibleFrame), 22) + " "
              + describe(t.searchText))
    }
}

// MARK: - windows

private func runWindows(_ options: ProbeOptions) {
    var windows: [WindowInfo] = []
    for run in 1...options.repeatCount {
        let start = Date()
        windows = WindowCatalog.listVisibleWindows()
        print("run \(run): \(windows.count) windows in \(ms(Date().timeIntervalSince(start)))")
    }
    let screens = cgScreenFrames()
    let anchorStart = Date()
    let anchors = WindowLabelPlacement.anchors(frames: windows.map(\.frame), screens: screens)
    print("anchors in \(ms(Date().timeIntervalSince(anchorStart))); displays: "
          + screens.map(rect).joined(separator: ", "))
    for (w, anchor) in zip(windows, anchors) {
        let app = "\(w.appName) [\(w.pid)]"
        let title = w.title.isEmpty ? "-" : "\"\(w.title.count > 40 ? String(w.title.prefix(39)) + "…" : w.title)\""
        let point = String(format: "anchor %.0f,%.0f", anchor.point.x, anchor.point.y)
            + (anchor.covered ? " covered" : "")
        print(String(format: "%3d  #%-6u ", w.order, w.windowID) + pad(app, 28) + " " + pad(title, 44) + " "
              + pad(rect(w.frame), 22) + " " + point)
    }
    // Diagnostics the switcher relies on (read-only).
    if let main = screens.first {
        let owner = WindowCatalog.topmostWindowOwner(in: main)
        print("topmost window owner on display 0: \(owner.map { "pid \($0)" } ?? "none")")
    }
    if let front = NSWorkspace.shared.frontmostApplication {
        let on = screens.enumerated().filter { WindowCatalog.hasWindow(of: front.processIdentifier, in: $0.element) }
        print("frontmost \(front.localizedName ?? "?") has windows on displays \(on.map(\.offset))")
    }
}

// MARK: - mc

private func runMissionControl(_ options: ProbeOptions) {
    if options.delay > 0 {
        print(String(format: "waiting %.1f s: open Mission Control by hand now…", options.delay))
        _ = waitOnMainRunLoop(timeout: options.delay) { false }
    }
    var snapshot: [MissionControlTarget]?
    var times: [TimeInterval] = []
    for _ in 1...options.repeatCount {
        let start = Date()
        snapshot = MissionControl.snapshot()
        times.append(Date().timeIntervalSince(start))
    }
    let took = times.last ?? 0
    if times.count > 1 {
        let rest = times.dropFirst().sorted()
        print("snapshot times: first \(ms(times[0])), then median \(ms(rest[rest.count / 2])), max \(ms(rest.last ?? 0))")
    }
    guard let targets = snapshot else {
        print("Mission Control is not open (snapshot in \(ms(took)))")
        return
    }
    print("Mission Control: \(targets.count) targets (snapshot in \(ms(took)))")
    printMissionControl(targets)
    var settled: [MissionControlTarget]??
    let settleStart = Date()
    MissionControl.settledSnapshot { settled = .some($0) }
    _ = waitOnMainRunLoop(timeout: 3) { settled != nil }
    if let settled {
        let state = settled.map { "\($0.count) targets" } ?? "closed"
        print("settled after \(ms(Date().timeIntervalSince(settleStart))): \(state)")
        if let s = settled { printMissionControl(s) }
    }
}

private func printMissionControl(_ targets: [MissionControlTarget]) {
    for (i, t) in targets.enumerated() {
        let kind = t.kind == .window ? "window" : "desktop"
        print(String(format: "%4d  ", i + 1) + pad(kind, 8) + " " + pad("\"\(t.title)\"", 44) + " " + rect(t.frame))
    }
}

// MARK: - focused

private func runFocused(_ options: ProbeOptions) {
    if options.delay > 0 { _ = waitOnMainRunLoop(timeout: options.delay) { false } }
    let start = Date()
    let info = FocusedElement.info()
    let infoTime = Date().timeIntervalSince(start)
    guard let info else {
        print("no focused application (\(ms(infoTime)))")
        return
    }
    let app = NSRunningApplication(processIdentifier: info.pid)
    print("app: \(app?.localizedName ?? "?") (\(app?.bundleIdentifier ?? "no bundle id")), pid \(info.pid)")
    print("element: \(info.role ?? "none")\(info.subrole.map { "/\($0)" } ?? "")")
    print("text input: \(info.isTextInput ? "yes" : "no")")
    print("focused window: \(info.windowFrame.map(rect) ?? "unknown")")
    print("info in \(ms(infoTime))")
    var t = Date()
    let isText = FocusedElement.isTextInputFocused()
    let textTime = Date().timeIntervalSince(t)
    t = Date()
    let frame = FocusedElement.focusedWindowFrame()
    let frameTime = Date().timeIntervalSince(t)
    print("isTextInputFocused() = \(isText) in \(ms(textTime)); "
          + "focusedWindowFrame() = \(frame.map(rect) ?? "nil") in \(ms(frameTime))")
}

// MARK: - layouts

private func runLayouts() {
    let translator = KeyTranslator.shared
    let layouts = ProbeLayouts()
    print("ASCII-capable layout: \(translator.layoutName)"
          + (layouts.asciiCapable.map { " (TIS: \($0.name), \($0.id))" } ?? "")
          + (translator.isUsingFallbackLayout ? " [no layout data, US-ANSI fallback]" : ""))
    print("current input source: " + (layouts.current.map { "\($0.name) (\($0.id))" } ?? "unknown"))

    let defaults = SkeyConfig()
    let translated = LayoutTranslation.translatingDefaults(defaults, using: { translator.character(for: $0) })
    let changes = LayoutTranslation.wouldChange(defaults, using: { translator.character(for: $0) })
    print("translated defaults (\(changes ? "differ from" : "same as") the built-in ones):")
    func row(_ name: String, _ value: String, _ original: String) {
        print("  " + pad(name, 18) + " " + pad(value, 28) + (value == original ? "" : "  (default \(original))"))
    }
    row("hints.alphabet", translated.hints.alphabet, defaults.hints.alphabet)
    row("grid.level1", translated.grid.spec.level1.keys, defaults.grid.spec.level1.keys)
    row("grid.level2", translated.grid.spec.level2.keys, defaults.grid.spec.level2.keys)
    row("grid.subgrid", translated.grid.spec.subgrid.keys, defaults.grid.spec.subgrid.keys)
    row("windows.alphabet", translated.windows.alphabet, defaults.windows.alphabet)
    let free: [(String, KeyPath<FreeKeys, [String]>)] = [
        ("up", \.up), ("down", \.down), ("left", \.left), ("right", \.right), ("leftButton", \.leftButton),
        ("rightButton", \.rightButton), ("middleButton", \.middleButton), ("backButton", \.backButton),
        ("forwardButton", \.forwardButton), ("scrollUp", \.scrollUp), ("scrollDown", \.scrollDown),
        ("scrollLeft", \.scrollLeft), ("scrollRight", \.scrollRight), ("fast", \.fast), ("slow", \.slow),
    ]
    for (name, path) in free {
        row("free." + name, translated.free.keys[keyPath: path].joined(separator: ","),
            defaults.free.keys[keyPath: path].joined(separator: ","))
    }

    print("enabled keyboard layouts:")
    for layout in layouts.enabled {
        var flags: [String] = []
        if layout.id == layouts.current?.id { flags.append("current") }
        if layout.asciiCapable { flags.append("ASCII-capable") }
        if layout.layoutData == nil { flags.append("no uchr data") }
        print("  " + pad(layout.name, 24) + " " + pad(layout.id, 44) + " " + flags.joined(separator: ", "))
    }
    // The keys of "ghbdtn" on an ANSI keyboard: "привет" in Russian.
    let sample: [UInt16] = [0x05, 0x04, 0x0B, 0x02, 0x11, 0x2D]
    let strokes = sample.map { KeyboardLayouts.Stroke(keyCode: $0, modifiers: []) }
    print("keys g h b d t n read in the other layouts: "
          + KeyboardLayouts.shared.alternativeTexts(for: strokes).map { "\"\($0)\"" }.joined(separator: ", "))
}

/// Enabled keyboard layouts through Text Input Sources, for the `layouts` and `search` commands (read-only).
private struct ProbeLayouts {
    struct Layout {
        let id: String
        let name: String
        let asciiCapable: Bool
        let layoutData: Data?
    }

    let enabled: [Layout]
    let current: Layout?
    let asciiCapable: Layout?

    init() {
        let filter = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
                      kTISPropertyInputSourceIsSelectCapable as String: true] as CFDictionary
        let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        enabled = list.compactMap(Self.layout)
        current = TISCopyCurrentKeyboardLayoutInputSource().flatMap { Self.layout($0.takeRetainedValue()) }
        asciiCapable = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().flatMap {
            Self.layout($0.takeRetainedValue())
        }
    }

    private static func layout(_ source: TISInputSource) -> Layout? {
        guard let id = string(source, kTISPropertyInputSourceID) else { return nil }
        var data: Data?
        if let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        }
        var ascii = false
        if let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) {
            ascii = CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue())
        }
        return Layout(id: id, name: string(source, kTISPropertyLocalizedName) ?? id, asciiCapable: ascii,
                      layoutData: data)
    }

    private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    /// Carbon modifier key state (`modifiers >> 8`): none, shift, option, shift + option.
    private static let modifierStates: [(UInt32, Modifiers)] = [(0, []), (0x02, [.shift]), (0x08, [.option]),
                                                               (0x0A, [.shift, .option])]

    /// Key strokes that type `text`: per character the key with the fewest modifiers in the current layout, then
    /// the ASCII-capable one, then the other enabled layouts (so "d" is the plain D key, not ⌥ + a Russian key
    /// that also types "d"); nil when a character is on no key.
    func strokes(for text: String) -> [KeyboardLayouts.Stroke]? {
        var order: [Layout] = []
        for l in [current, asciiCapable].compactMap({ $0 }) + enabled where !order.contains(where: { $0.id == l.id }) {
            order.append(l)
        }
        var strokes: [KeyboardLayouts.Stroke] = []
        for ch in text {
            var found: KeyboardLayouts.Stroke?
            search: for (state, modifiers) in Self.modifierStates {
                for layout in order {
                    guard let data = layout.layoutData else { continue }
                    for code in UInt16(0)..<UInt16(0x80) where Self.translate(data, code, state) == String(ch) {
                        found = KeyboardLayouts.Stroke(keyCode: code, modifiers: modifiers)
                        break search
                    }
                }
            }
            guard let stroke = found else { return nil }
            strokes.append(stroke)
        }
        return strokes
    }

    /// The strokes typed in the current layout, nil when it has no layout data.
    func currentText(for strokes: [KeyboardLayouts.Stroke]) -> String? {
        guard let data = current?.layoutData else { return nil }
        var out = ""
        for s in strokes {
            let state = (s.modifiers.contains(.shift) ? UInt32(0x02) : 0) | (s.modifiers.contains(.option) ? 0x08 : 0)
            guard let ch = Self.translate(data, s.keyCode, state) else { return nil }
            out += ch
        }
        return out
    }

    private static func translate(_ data: Data, _ keyCode: UInt16, _ modifierState: UInt32) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var dead: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), modifierState,
                                        UInt32(LMGetKbdType()), OptionBits(1 << kUCKeyTranslateNoDeadKeysBit),
                                        &dead, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let s = String(utf16CodeUnits: chars, count: min(length, chars.count))
            return s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) ? s : nil
        }
    }
}
