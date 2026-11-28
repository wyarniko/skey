import AppKit
import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Homerow-style search: type text, the matching clickable elements of the frontmost app get labels, Return
/// clicks the focused one. Behavior in docs/ARCHITECTURE.md ("Search mode", "Search text").
///
/// The query, labels and focus live in `SearchSession` (pure); this class scans, ranks off the main thread, draws
/// and clicks. Main thread.
public final class SearchMode: Mode {
    public let kind: ModeKind = .search
    public var finish: () -> Void = {}
    public var switchMode: (ModeKind) -> Void = { _ in }

    /// The system services search mode uses; tests pass fakes (no scan, no panels, no posted events).
    struct Environment {
        var pointer: ModePointer
        var overlay: SearchOverlayDrawing
        var scanner: HintTargetScanning
        /// An app is frontmost (`FrontmostApp.current`).
        var hasFrontmostApp: () -> Bool
        /// `HintScanPlan.prepare` with search text and the Mission Control check (completion on main, exactly once).
        var prepare: (_ hints: HintsConfig, _ completion: @escaping (HintScanPlan.Preparation) -> Void) -> Void
        /// The frontmost app's focused window frame (AX), read off the main thread; completion on main.
        var focusedWindowFrame: (_ completion: @escaping (CGRect?) -> Void) -> Void
        /// `index.rank(queries:limit: Int.max)` off the main thread (it can take milliseconds on a big index, and
        /// the event tap must not wait for it); completion on main.
        var rank: (_ index: SearchIndex, _ queries: [SearchQuery], _ completion: @escaping ([Int]) -> Void) -> Void
        /// Typing in the current keyboard layout (`KeyboardLayouts.TypingSession`).
        var makeTyping: () -> SearchTyping
        /// The strokes read in the other enabled layouts (`KeyboardLayouts.alternativeTexts`).
        var alternatives: ([KeyboardLayouts.Stroke]) -> [String]
        /// Notices Mission Control opening over the bar and labels.
        var missionControlWatch: ModeMissionControlWatch
        var playSound: (ModeSound) -> Void

        static func system(scanner: AccessibilityScanner, mouse: MouseController,
                           overlay: OverlayManager) -> Environment {
            Environment(
                pointer: mouse,
                overlay: overlay,
                scanner: scanner,
                hasFrontmostApp: { FrontmostApp.current != nil },
                prepare: { hints, completion in
                    HintScanPlan.prepare(hints: hints, collectSearchText: true, checkMissionControl: true,
                                         completion: completion)
                },
                focusedWindowFrame: { completion in
                    SearchMode.prepareQueue.async {
                        let frame = FocusedElement.focusedWindowFrame()
                        DispatchQueue.main.async { completion(frame) }
                    }
                },
                rank: { index, queries, completion in
                    SearchMode.rankQueue.async {
                        let ranked = index.rank(queries: queries, limit: Int.max)
                        DispatchQueue.main.async { completion(ranked) }
                    }
                },
                makeTyping: { KeyboardLayouts.TypingSession() },
                alternatives: { KeyboardLayouts.shared.alternativeTexts(for: $0) },
                missionControlWatch: .system(),
                playSound: ModeSounds.play
            )
        }
    }

    private enum Phase {
        case idle
        /// Off the event tap: `HintScanPlan.prepare` (Mission Control check, window queries) and the bar's screen
        /// (AX) on background queues. Keys go to the session already; the bar appears when this is done (a few
        /// milliseconds).
        case preparing
        /// Scan in flight: query edits show at once, other keys are queued by the session.
        case scanning
        case showing
    }

    private let configStore: ConfigStore
    private let env: Environment

    private var isActive = false
    private var phase: Phase = .idle
    /// Bumped on activation and deactivation; a scan result of an old session is dropped.
    private var token = 0

    private var hints = HintsConfig()
    /// `AppearanceConfig.hints`, read at activation.
    private var hintStyle = HintAppearance.theme(.dark)
    private var playSounds = false
    private var afterClick: CursorAfterClick = .stay
    private var session: SearchSession?
    /// Targets in reading order (indices of the session's matches point here).
    private var targets: [UIElementTarget] = []
    /// The targets' search index, built once per scan.
    private var index: SearchIndex?
    /// A ranking runs on `env.rank`; newer requests wait for it (only the newest query is ranked next).
    private var rankInFlight = false
    /// The bar's screen (CG global point), nil = the screen with the mouse.
    private var barPoint: CGPoint?
    private var scanningHUDVisible = false
    private var scanningHUDWork: DispatchWorkItem?

    private static let scanningHUDDelay: TimeInterval = 0.15
    private static let placeholder = "Type to search"
    /// The focused-window read that picks the bar's screen runs here, never in the event tap callback.
    private static let prepareQueue = DispatchQueue(label: "dev.skey.search.prepare", qos: .userInteractive)
    /// Rankings run here, never in the event tap callback.
    private static let rankQueue = DispatchQueue(label: "dev.skey.search.rank", qos: .userInteractive)

    public convenience init(configStore: ConfigStore, scanner: AccessibilityScanner = AccessibilityScanner(),
                            mouse: MouseController = .shared, overlay: OverlayManager = .shared) {
        self.init(configStore: configStore, environment: .system(scanner: scanner, mouse: mouse, overlay: overlay))
    }

    init(configStore: ConfigStore, environment: Environment) {
        self.configStore = configStore
        self.env = environment
    }

    public func activate() {
        if isActive { deactivate() }
        let snapshot = configStore.config
        hints = snapshot.hints
        hintStyle = snapshot.appearance.hints
        playSounds = snapshot.general.playSounds
        afterClick = snapshot.general.afterClick
        targets = []
        index = nil
        rankInFlight = false
        barPoint = nil
        scanningHUDVisible = false
        isActive = true
        token &+= 1

        guard env.hasFrontmostApp() else {
            end(flash: "No active app")
            return
        }
        session = SearchSession(alphabet: hints.normalizedAlphabet, maxResults: snapshot.search.maxResults,
                                autoClickSingleMatch: snapshot.search.autoClickSingleMatch,
                                typing: env.makeTyping(), alternatives: env.alternatives)
        phase = .preparing
        scheduleScanningHUD()

        let t = token
        env.prepare(hints) { [weak self] result in
            guard let self, self.isActive, self.token == t, self.phase == .preparing else { return }
            switch result {
            case .missionControl:
                // Scanning the frontmost app makes no sense over the overview; the window switcher labels it.
                Log.modes.info("Search: Mission Control is showing, handing over to the window switcher")
                self.switchMode(.windows)
            case .noActiveApp:
                self.end(flash: "No active app")
            case .plan(let plan):
                self.locateBar(for: plan)
            }
        }
    }

    public func deactivate() {
        guard isActive else { return }
        isActive = false
        token &+= 1
        if phase == .scanning { env.scanner.cancel() }
        phase = .idle
        scanningHUDWork?.cancel()
        scanningHUDWork = nil
        scanningHUDVisible = false
        env.missionControlWatch.stop()
        session?.reset()
        session = nil
        targets = []
        index = nil
        rankInFlight = false
        env.overlay.hideSearchBar()
        env.overlay.hideAll()
    }

    /// Runs inside the event tap callback: the session edits the query (cheap) and leaves the ranking to
    /// `runRanking`, which runs it off the main thread; keys that need its result wait in the session, in order.
    public func handle(_ event: KeyEvent) -> KeyDisposition {
        guard isActive else { return .pass }
        // Modifier changes and key ups never matter here (the interceptor consumes the key ups of consumed
        // key downs on its own).
        if event.isModifierKey || !event.isDown { return .pass }
        guard var session else { return .consume }
        let outcome = session.handle(event)
        self.session = session
        apply(outcome)
        runRanking()
        return .consume
    }

    // MARK: - Scanning

    /// Labels limited to one display put the bar there; otherwise the focused window (AX, read off the main
    /// thread) picks its screen.
    private func locateBar(for plan: HintScanPlan) {
        if let filter = plan.options.displayFilter, !filter.isNull, !filter.isEmpty {
            planned(plan, focusedWindow: nil)
            return
        }
        let t = token
        env.focusedWindowFrame { [weak self] window in
            guard let self, self.isActive, self.token == t, self.phase == .preparing else { return }
            self.planned(plan, focusedWindow: window)
        }
    }

    private func planned(_ plan: HintScanPlan, focusedWindow: CGRect?) {
        barPoint = Self.barScreenPoint(filter: plan.options.displayFilter, focusedWindow: focusedWindow)
        phase = .scanning
        redraw()
        if scanningHUDVisible { env.overlay.showHUD("Scanning…", screenPoint: barPoint) }
        watchForMissionControl()
        startScan(plan)
    }

    /// The bar and labels are drawn above Mission Control (the panels are `.stationary`): when the overview opens
    /// over them (trackpad swipe, F3, a hot corner), the window switcher takes over and labels the overview.
    private func watchForMissionControl() {
        let t = token
        env.missionControlWatch.start { [weak self] in
            guard let self, self.isActive, self.token == t,
                  self.phase == .scanning || self.phase == .showing else { return }
            Log.modes.info("Search: Mission Control opened, handing over to the window switcher")
            self.switchMode(.windows)
        }
    }

    private func scheduleScanningHUD() {
        let t = token
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.token == t,
                  self.phase == .preparing || self.phase == .scanning else { return }
            self.scanningHUDVisible = true
            self.env.overlay.showHUD("Scanning…", screenPoint: self.barPoint)
        }
        scanningHUDWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanningHUDDelay, execute: work)
    }

    private func startScan(_ plan: HintScanPlan) {
        let t = token
        env.scanner.scanApplication(pid: plan.pid, options: plan.options) { [weak self] found in
            guard let self, self.isActive, self.token == t, self.phase == .scanning else { return }
            self.scanFinished(found)
        }
    }

    private func scanFinished(_ found: [UIElementTarget]) {
        scanningHUDWork?.cancel()
        scanningHUDWork = nil
        if scanningHUDVisible {
            scanningHUDVisible = false
            env.overlay.hideHUD()
        }
        guard !found.isEmpty else {
            end(flash: "No clickable elements")
            return
        }
        let ordered = SearchReadingOrder.order(found.map(\.visibleFrame)).map { found[$0] }
        targets = ordered
        index = SearchIndex(entries: ordered.map { SearchReadingOrder.fields(searchText: $0.searchText,
                                                                               title: $0.title) })
        Log.modes.debug("Search: \(ordered.count) targets")
        phase = .showing
        guard var session else { return }
        session.beginRanking()
        self.session = session
        runRanking()
    }

    // MARK: - Ranking

    /// Hands the session's newest ranking request to `env.rank`, one at a time: while one runs, newer query edits
    /// replace each other in the session and only the newest is ranked next. The result goes back to the session
    /// on main (stale ones change nothing), which then replays the keys that waited for it.
    private func runRanking() {
        guard isActive, !rankInFlight, let index, var session, let request = session.takeRankRequest() else { return }
        self.session = session
        rankInFlight = true
        let t = token
        env.rank(index, request.queries) { [weak self] ranked in
            guard let self, self.isActive, self.token == t else { return }
            self.rankInFlight = false
            guard var session = self.session else { return }
            let outcome = session.rankingFinished(generation: request.generation, matches: ranked)
            self.session = session
            self.apply(outcome)
            // A key that waited for this result and found nothing to click: the sound above, and the new matches.
            if outcome == .noMatch { self.redraw() }
            self.runRanking()
        }
    }

    // MARK: - Outcomes

    private func apply(_ outcome: SearchSession.Outcome) {
        switch outcome {
        case .none:
            break
        case .redraw:
            redraw()
        case .noMatch:
            if playSounds { env.playSound(.noMatch) }
        case .exit:
            end()
        case .perform(let target, let action, let modifiers):
            perform(target, action: action, modifiers: modifiers)
        }
    }

    /// Ends the mode first (labels and bar gone before the click), then acts. No chain: search is one-shot.
    private func perform(_ index: Int, action: PointerAction, modifiers: Modifiers) {
        guard targets.indices.contains(index) else { return }
        let target = targets[index]
        let point = target.clickPoint
        let pointer = env.pointer
        end()
        switch action.kind {
        case .click:
            let origin = pointer.cursorLocation
            pointer.click(at: point, button: action.button, count: action.clickCount, modifiers: modifiers)
            if playSounds { env.playSound(.click) }
            AfterClick.apply(afterClick, origin: origin, clickPoint: point, targetRole: target.role, mouse: pointer)
        case .move, .drag:
            pointer.move(to: point)
        }
    }

    // MARK: - UI

    private func redraw() {
        guard isActive, phase == .scanning || phase == .showing, let session else { return }
        env.overlay.showSearchBar(SearchBarState(query: session.query.text, placeholder: Self.placeholder,
                                             matchCount: session.matches.count, focusedIndex: session.focused,
                                             note: nil, screenPoint: barPoint,
                                             pending: session.pendingDeadKey ?? ""))
        let labels = session.labeledMatches.compactMap { match -> HintLabelModel? in
            guard targets.indices.contains(match.target) else { return nil }
            return HintLabelModel(label: match.label, anchor: targets[match.target].visibleFrame,
                                  emphasized: match.focused)
        }
        env.overlay.showHints(HintOverlayState(labels: labels, typed: session.labelMatcher.typed, theme: hints.theme,
                                               fontSize: CGFloat(hints.fontSize), position: hints.position,
                                               style: hintStyle))
    }

    /// The bar goes where the labels are: the display filter's screen when `hints.displays` restricts the labels
    /// to one display, else the screen of the frontmost app's focused window, else (nil) the screen with the mouse.
    static func barScreenPoint(filter: CGRect?, focusedWindow: CGRect?) -> CGPoint? {
        if let filter, !filter.isNull, !filter.isEmpty {
            return CGPoint(x: filter.midX, y: filter.midY)
        }
        if let window = focusedWindow, !window.isNull, !window.isEmpty {
            return CGPoint(x: window.midX, y: window.midY)
        }
        return nil
    }

    // MARK: - Ending

    /// Tears down first, then asks the coordinator to exit, then shows the optional message.
    private func end(flash text: String? = nil) {
        deactivate()
        finish()
        if let text { env.overlay.flashHUD(text, duration: 1.0, screenPoint: nil) }
    }
}

/// Overlay operations of search mode (`ModeOverlayDrawing` plus the search bar, same semantics as `OverlayManager`).
protocol SearchOverlayDrawing: ModeOverlayDrawing {
    func showSearchBar(_ state: SearchBarState)
    func hideSearchBar()
}

extension OverlayManager: SearchOverlayDrawing {}
