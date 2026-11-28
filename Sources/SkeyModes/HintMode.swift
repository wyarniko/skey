import AppKit
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Homerow/Vimium-style labels on clickable elements. Behavior specified in docs/ARCHITECTURE.md
/// ("Hint mode", "Label displays", "Mode handover", "Cursor after a click", "Mission Control").
public final class HintMode: Mode {
    public let kind: ModeKind = .hints
    public var finish: () -> Void = {}
    public var switchMode: (ModeKind) -> Void = { _ in }

    /// The services the mode uses; `system` in the app, recorders in tests.
    struct Environment {
        var pointer: ModePointer
        var overlay: ModeOverlayDrawing
        var scanner: HintTargetScanning
        /// `HintScanPlan.prepare`: picks the process and the scan options (completion on main, exactly once).
        var prepare: (_ hints: HintsConfig, _ checkMissionControl: Bool,
                      _ completion: @escaping (HintScanPlan.Preparation) -> Void) -> Void
        var playSound: (ModeSound) -> Void
        /// Started for the whole session: the overview opening over the labels hands over to the window switcher.
        var missionControlWatch: ModeMissionControlWatch

        static func system(scanner: AccessibilityScanner, mouse: MouseController,
                           overlay: OverlayManager) -> Environment {
            Environment(
                pointer: mouse,
                overlay: overlay,
                scanner: scanner,
                prepare: { hints, checkMissionControl, completion in
                    HintScanPlan.prepare(hints: hints, checkMissionControl: checkMissionControl,
                                         completion: completion)
                },
                playSound: ModeSounds.play,
                missionControlWatch: .system()
            )
        }
    }

    private enum Phase {
        case idle
        /// Scan plan or scan in flight; characters and Backspace are buffered.
        case scanning
        /// Labels shown, typing goes to the matcher.
        case showing
        /// Chain click done, waiting `chainDelay` before rescanning; typing is buffered.
        case waitingForRescan
    }

    /// What a key down does while the mode is active (`action(for:alphabet:)`).
    enum KeyAction: Equatable {
        case exit
        case nextAction
        case previousAction
        case toggleChain
        /// Backspace or a hint-alphabet character: goes to the label matcher (buffered while scanning).
        case type
        /// `/` (not in the alphabet): hand over to search mode.
        case openSearch
        /// Consumed, ignored.
        case ignore
    }

    private let configStore: ConfigStore
    private let env: Environment

    private var isActive = false
    private var phase: Phase = .idle
    /// Bumped on activation, deactivation and every scan; async callbacks compare it to drop stale work.
    private var token = 0

    private var config = HintsConfig()
    /// `AppearanceConfig.hints`, read at activation.
    private var style = HintAppearance.theme(.dark)
    private var playSounds = false
    private var afterClick: CursorAfterClick = .stay
    /// `general.holdKeys` at activation (right ⌘ held on the last label letter right-clicks, ...).
    private var holdKeys = HoldKeys()
    private var alphabet = ""
    private var alphabetSet: Set<String> = []

    private var cycle = ActionCycle.hints
    private var chain = false
    private var matcher = LabelMatcher(labels: [])
    private var targets: [UIElementTarget] = []
    private var labelModels: [HintLabelModel] = []
    private var buffered: [KeyEvent] = []
    private var scanningHUDVisible = false
    private var scanningHUDWork: DispatchWorkItem?
    private var rescanWork: DispatchWorkItem?
    /// The current labels belong to an app that is not frontmost (`HintScanPlan.scansOtherApp`).
    private var labelsBelongToOtherApp = false
    /// A chain click on such an app is waiting for its relabel: the app switch it causes must not end the mode.
    private var chainClickActivatesApp = false

    private static let scanningHUDDelay: TimeInterval = 0.15
    private static let rowBucket: CGFloat = 8
    private static let clickModifiers: Modifiers = [.command, .shift, .option, .control]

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
        config = snapshot.hints
        style = snapshot.appearance.hints
        playSounds = snapshot.general.playSounds
        afterClick = snapshot.general.afterClick
        holdKeys = snapshot.general.holdKeys
        alphabet = config.normalizedAlphabet
        alphabetSet = Set(alphabet.map { String($0) })
        cycle = .hints
        chain = config.chainByDefault
        matcher = LabelMatcher(labels: [])
        targets = []
        labelModels = []
        buffered = []
        scanningHUDVisible = false
        labelsBelongToOtherApp = false
        chainClickActivatesApp = false
        isActive = true
        token &+= 1
        // Mission Control opening later (trackpad swipe, hot corner, Dock) would leave the labels drawn over the
        // overview (the panels are `.stationary`), and typing a label would click a stale point inside it.
        env.missionControlWatch.start { [weak self] in self?.missionControlOpened() }
        // The frontmost app and Mission Control are checked by the scan plan (off the event tap's callback).
        startScan(checkMissionControl: true)
    }

    public func deactivate() {
        guard isActive else { return }
        isActive = false
        token &+= 1
        env.missionControlWatch.stop()
        if phase == .scanning { env.scanner.cancel() }
        phase = .idle
        scanningHUDWork?.cancel()
        scanningHUDWork = nil
        rescanWork?.cancel()
        rescanWork = nil
        scanningHUDVisible = false
        chainClickActivatesApp = false
        buffered.removeAll()
        targets = []
        labelModels = []
        matcher = LabelMatcher(labels: [])
        env.overlay.hideAll()
    }

    public func handle(_ event: KeyEvent) -> KeyDisposition {
        guard isActive else { return .pass }
        // Modifier changes and key ups never matter here (the interceptor consumes the key ups of
        // consumed key downs on its own).
        if event.isModifierKey || !event.isDown { return .pass }

        switch Self.action(for: event, alphabet: alphabetSet) {
        case .exit:
            end()
        case .nextAction, .previousAction:
            if event.modifiers.contains(.shift) { cycle.previous() } else { cycle.next() }
            updateHUD(flash: cycle.current.displayName)
        case .toggleChain:
            chain.toggle()
            updateHUD(chainNote: chain ? "Chain on" : "Chain off")
        case .type:
            typeOrBuffer(event)
        case .openSearch:
            handOver(to: .search)
        case .ignore:
            break
        }
        return .consume
    }

    /// Key routing (key downs only). Tab / Return act once per press (repeats are ignored); Backspace repeats.
    /// `/` opens search when it is not a label character: either the key's base character (`KeyEvent.character`,
    /// ASCII-capable layout) or the text it types in the current layout (`KeyEvent.text`, e.g. ⇧: on AZERTY) is
    /// "/", with no ⌘ or ⌃ held.
    static func action(for event: KeyEvent, alphabet: Set<String>) -> KeyAction {
        switch event.special {
        case .escape:
            return .exit
        case .tab:
            if event.isRepeat { return .ignore }
            return event.modifiers.contains(.shift) ? .previousAction : .nextAction
        case .returnKey:
            return event.isRepeat ? .ignore : .toggleChain
        case .backspace:
            return .type
        default:
            guard !event.isRepeat else { return .ignore }
            if let c = event.character, alphabet.contains(c) { return .type }
            if opensSearch(event, alphabet: alphabet) { return .openSearch }
            return .ignore
        }
    }

    static func opensSearch(_ event: KeyEvent, alphabet: Set<String>) -> Bool {
        guard !alphabet.contains("/"), event.modifiers.isDisjoint(with: [.command, .control]) else { return false }
        return event.character == "/" || event.text == "/"
    }

    // MARK: - Scanning

    private func startScan(checkMissionControl: Bool) {
        phase = .scanning
        token &+= 1
        let t = token
        scanningHUDVisible = false
        scanningHUDWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.token == t, self.phase == .scanning else { return }
            self.scanningHUDVisible = true
            self.updateHUD()
        }
        scanningHUDWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanningHUDDelay, execute: work)
        updateHUD()

        env.prepare(config, checkMissionControl) { [weak self] preparation in
            guard let self, self.isActive, self.token == t, self.phase == .scanning else { return }
            switch preparation {
            case .missionControl:
                // Scanning the frontmost app makes no sense over the overview; the window switcher labels it.
                Log.modes.info("Hint mode: Mission Control is showing, handing over to the window switcher")
                self.handOver(to: .windows)
            case .noActiveApp:
                self.end(flash: "No active app")
            case .plan(let plan):
                self.scan(plan, token: t)
            }
        }
    }

    private func scan(_ plan: HintScanPlan, token t: Int) {
        env.scanner.scanApplication(pid: plan.pid, options: plan.options) { [weak self] found in
            guard let self, self.isActive, self.token == t, self.phase == .scanning else { return }
            self.labelsBelongToOtherApp = plan.scansOtherApp
            self.scanFinished(found)
        }
    }

    private func scanFinished(_ found: [UIElementTarget]) {
        scanningHUDWork?.cancel()
        scanningHUDWork = nil
        scanningHUDVisible = false
        chainClickActivatesApp = false
        guard !found.isEmpty else {
            end(flash: "No clickable elements")
            return
        }
        targets = Self.sortedInReadingOrder(found)
        let labels = LabelGenerator.labels(count: targets.count, alphabet: alphabet)
        matcher = LabelMatcher(labels: labels)
        labelModels = zip(labels, targets).map { HintLabelModel(label: $0.0, anchor: $0.1.visibleFrame) }
        phase = .showing
        updateHUD()
        redraw()
        replayBuffered()
    }

    /// Rows: visibleFrame.minY bucketed by 8 pt, then minX (ties: minY, then scan order).
    static func sortedInReadingOrder(_ targets: [UIElementTarget]) -> [UIElementTarget] {
        let keyed = targets.enumerated().map { (offset, t) -> (row: Int, x: CGFloat, y: CGFloat, i: Int) in
            let y = t.visibleFrame.minY
            let row = y.isFinite ? Int((y / rowBucket).rounded(.down)) : Int.max
            return (row, t.visibleFrame.minX, y, offset)
        }
        let order = keyed.sorted { a, b in
            if a.row != b.row { return a.row < b.row }
            if a.x != b.x { return a.x < b.x }
            if a.y != b.y { return a.y < b.y }
            return a.i < b.i
        }
        return order.map { targets[$0.i] }
    }

    // MARK: - Typing

    private func typeOrBuffer(_ event: KeyEvent) {
        switch phase {
        case .showing: type(event)
        case .scanning, .waitingForRescan: buffered.append(event)
        case .idle: break
        }
    }

    /// Replays keys typed while scanning. Stops when the mode ends or a chain click starts another wait
    /// (the rest stays buffered for the next scan).
    private func replayBuffered() {
        while isActive && phase == .showing && !buffered.isEmpty {
            type(buffered.removeFirst())
        }
    }

    private func type(_ event: KeyEvent) {
        if event.special == .backspace {
            guard !matcher.typed.isEmpty else { return }
            matcher.backspace()
            redraw()
            return
        }
        guard let c = event.character else { return }
        switch matcher.type(c) {
        case .partial:
            redraw()
        case .matched(let index):
            perform(index, modifiers: event.modifiers, heldKeys: event.heldModifierKeys)
        case .noMatch:
            if playSounds { env.playSound(.noMatch) }
        }
    }

    // MARK: - Performing

    /// Hold keys held on the last letter (`heldKeys`) change the action and are not passed to the click.
    private func perform(_ index: Int, modifiers: Modifiers, heldKeys: Set<UInt16>) {
        guard targets.indices.contains(index) else { return }
        let target = targets[index]
        var action = cycle.current
        var mods = modifiers.intersection(Self.clickModifiers)
        if !holdKeys.isEmpty {
            let resolved = holdKeys.resolve(action, held: heldKeys, allowDrag: false)
            action = resolved.action
            mods.subtract(resolved.consumed)
        }
        let point = target.clickPoint
        let continueChain = chain && action.kind == .click && !target.isTextInput

        if continueChain {
            phase = .waitingForRescan
            chainClickActivatesApp = labelsBelongToOtherApp
            matcher = LabelMatcher(labels: [])
            targets = []
            labelModels = []
            env.overlay.hideAll() // hides the labels (and the HUD, re-shown right after)
            updateHUD()
        } else {
            end() // hide the labels before clicking
        }

        switch action.kind {
        case .click:
            let origin = env.pointer.cursorLocation
            env.pointer.click(at: point, button: action.button, count: action.clickCount, modifiers: mods)
            if playSounds { env.playSound(.click) }
            AfterClick.apply(afterClick, origin: origin, clickPoint: point, targetRole: target.role,
                             mouse: env.pointer)
        case .move, .drag:
            env.pointer.move(to: point)
        }

        if continueChain && isActive { scheduleRescan() }
    }

    private func scheduleRescan() {
        rescanWork?.cancel()
        let t = token
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.token == t, self.phase == .waitingForRescan else { return }
            self.rescanWork = nil
            self.startScan(checkMissionControl: false)
        }
        rescanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, config.chainDelay), execute: work)
    }

    // MARK: - UI

    private func redraw() {
        guard isActive, phase == .showing else { return }
        env.overlay.showHints(HintOverlayState(labels: labelModels, typed: matcher.typed, theme: config.theme,
                                               fontSize: CGFloat(config.fontSize), position: config.position,
                                               style: style))
    }

    /// HUD is visible only while scanning (after 150 ms) or when the action is not the default or chain is on.
    /// - chainNote: replaces "Chain" when chain is on ("Chain on"); when chain is off it is appended to other
    ///   parts or flashed alone ("Chain off").
    /// - flash: flashed when nothing else would be shown (e.g. cycling back to "Left click").
    private func updateHUD(chainNote: String? = nil, flash: String? = nil) {
        guard isActive else { return }
        var parts: [String] = []
        if phase == .scanning && scanningHUDVisible { parts.append("Scanning…") }
        if cycle.index != 0 { parts.append(cycle.current.displayName) }
        if chain {
            parts.append(chainNote ?? "Chain")
        } else if let chainNote, !parts.isEmpty {
            parts.append(chainNote)
        }
        if parts.isEmpty {
            if let text = flash ?? chainNote {
                env.overlay.flashHUD(text, duration: 1.0, screenPoint: nil)
            } else {
                env.overlay.hideHUD()
            }
        } else {
            env.overlay.showHUD(parts.joined(separator: " · "), screenPoint: nil)
        }
    }

    // MARK: - Ending

    /// The overview opened while the mode was active (any phase, chain waits included): hand over to the window
    /// switcher, like an activation while Mission Control is showing.
    private func missionControlOpened() {
        guard isActive else { return }
        Log.modes.info("Hint mode: Mission Control opened, handing over to the window switcher")
        handOver(to: .windows)
    }

    /// Tears down first (so the overlay is gone before a click and `finish` finds nothing left to do),
    /// then asks the coordinator to exit, then shows the optional message (after hideAll, so it survives).
    private func end(flash text: String? = nil) {
        deactivate()
        finish()
        if let text { env.overlay.flashHUD(text, duration: 1.0, screenPoint: nil) }
    }

    /// `Mode.switchMode`: the coordinator deactivates this mode (hiding its overlay) and activates `kind`; nothing
    /// here touches the overlay afterwards. When nobody took over (no coordinator), the mode just ends.
    private func handOver(to kind: ModeKind) {
        switchMode(kind)
        if isActive { end() }
    }
}

extension HintMode: AppSwitchTolerant {
    /// A chain click on an app that was not frontmost (`.withCursor` labeled the topmost window's owner) activates
    /// that app; the chain continues with the relabel instead of ending.
    var toleratesAppSwitch: Bool {
        isActive && chainClickActivatesApp
    }
}
