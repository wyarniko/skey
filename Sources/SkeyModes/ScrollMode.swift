import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Vim-key scrolling of the frontmost app's scroll areas. Behavior specified in docs/ARCHITECTURE.md
/// ("Scroll mode", "Mission Control").
public final class ScrollMode: Mode {
    public let kind: ModeKind = .scroll
    public var finish: () -> Void = {}
    public var switchMode: (ModeKind) -> Void = { _ in }

    /// The services the mode uses; `system` in the app, recorders in tests.
    struct Environment {
        var pointer: ScrollPointer
        var overlay: ScrollOverlayDrawing
        /// `ScrollAreaFinder.findScrollAreas` for the frontmost app (completion on main, exactly once).
        var findAreas: (_ completion: @escaping ([ScrollArea]) -> Void) -> Void
        /// Whether a key is physically down. A held direction whose key is up without a key-up event (lost while
        /// the tap was disabled by a timeout) stops.
        var isKeyDown: (UInt16) -> Bool
        /// Started for the whole session: the overview opening ends the mode.
        var missionControlWatch: ModeMissionControlWatch

        static func system(finder: ScrollAreaFinder, mouse: MouseController, overlay: OverlayManager) -> Environment {
            Environment(
                pointer: mouse,
                overlay: overlay,
                findAreas: { completion in finder.findScrollAreas(completion: completion) },
                isKeyDown: { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) },
                missionControlWatch: .system()
            )
        }
    }

    private enum Phase {
        case idle
        /// Waiting for ScrollAreaFinder; key events are buffered.
        case finding
        case active
    }

    /// One half-page animation in flight.
    private struct Animation {
        var step: CGVector
        var remaining: Int
        var carry: CGVector = .zero
    }

    private let configStore: ConfigStore
    private let env: Environment

    private var isActive = false
    private var phase: Phase = .idle
    /// Bumped on activation and deactivation; the finder result of an old session is dropped.
    private var token = 0
    private var config = ScrollConfig()
    private var parser = ScrollKeyParser()
    private var buffered: [KeyEvent] = []

    private var areas: [ScrollArea] = []
    private var activeIndex = 0
    private var savedCursor: CGPoint?
    private var movedCursor = false

    // Continuous scrolling.
    /// Held directions, each with the key code of the key down that started it (lost key ups, `releaseLostKeys`).
    private var held: [ScrollDirection: UInt16] = [:]
    private var shiftHeld = false
    private var timer: Timer?
    private var lastTick: TimeInterval = 0
    private var carry: CGVector = .zero

    // Half-page animations.
    private var animations: [Animation] = []
    private var animationTimer: Timer?

    private static let tickInterval: TimeInterval = 1.0 / 60.0
    /// A stalled main thread must not turn into one huge jump.
    private static let maxTickDelta: TimeInterval = 0.1
    private static let halfPageSteps = 10
    private static let halfPageStepInterval: TimeInterval = 0.012 // 10 steps ≈ 120 ms
    private static let edgeBurstCount = 20
    private static let edgeBurstDistance: CGFloat = 5000

    public convenience init(configStore: ConfigStore, finder: ScrollAreaFinder = ScrollAreaFinder(),
                            mouse: MouseController = .shared, overlay: OverlayManager = .shared) {
        self.init(configStore: configStore, environment: .system(finder: finder, mouse: mouse, overlay: overlay))
    }

    init(configStore: ConfigStore, environment: Environment) {
        self.configStore = configStore
        self.env = environment
    }

    deinit {
        timer?.invalidate()
        animationTimer?.invalidate()
    }

    /// The continuous-scroll timer is running (tests).
    var isScrolling: Bool { timer != nil }

    public func activate() {
        if isActive { deactivate() }
        config = configStore.config.scroll
        parser = ScrollKeyParser()
        buffered = []
        areas = []
        activeIndex = 0
        held = [:]
        shiftHeld = false
        carry = .zero
        movedCursor = false
        isActive = true
        token &+= 1
        phase = .finding
        savedCursor = env.pointer.cursorLocation
        // The frames (the panels are `.stationary`) would stay drawn over the overview, and held keys would keep
        // posting scroll events into it; there is nothing to scroll in Mission Control.
        env.missionControlWatch.start { [weak self] in self?.missionControlOpened() }

        let t = token
        env.findAreas { [weak self] found in
            guard let self, self.isActive, self.token == t, self.phase == .finding else { return }
            self.areasFound(found)
        }
    }

    public func deactivate() {
        guard isActive else { return }
        isActive = false
        token &+= 1
        phase = .idle
        env.missionControlWatch.stop()
        stopTimer()
        stopAnimations()
        held.removeAll()
        buffered.removeAll()
        if config.restoreCursorOnExit, movedCursor, let savedCursor {
            env.pointer.move(to: savedCursor)
        }
        movedCursor = false
        areas = []
        env.overlay.hideAll()
    }

    public func handle(_ event: KeyEvent) -> KeyDisposition {
        guard isActive else { return .pass }
        // Dash is read live from every event, modifier events included.
        shiftHeld = event.modifiers.contains(.shift)
        if event.isModifierKey { return .pass }

        switch phase {
        case .idle:
            return .pass
        case .finding:
            if event.isDown && event.special == .escape {
                end()
                return .consume
            }
            buffered.append(event)
            return event.isDown ? .consume : .pass
        case .active:
            process(event)
            return event.isDown ? .consume : .pass
        }
    }

    // MARK: - Areas

    private func areasFound(_ found: [ScrollArea]) {
        guard !found.isEmpty else {
            end(flash: "Nothing to scroll")
            return
        }
        areas = found
        let cursor = savedCursor ?? env.pointer.cursorLocation
        let containing = found.indices.filter { found[$0].frame.contains(cursor) }
        activeIndex = containing.min { Self.area(found[$0].frame) < Self.area(found[$1].frame) } ?? 0
        phase = .active
        moveCursorIfConfigured()
        redraw()

        let pending = buffered
        buffered.removeAll()
        for event in pending {
            guard isActive, phase == .active else { break }
            process(event)
        }
    }

    private func selectArea(_ index: Int) {
        guard areas.indices.contains(index) else { return }
        activeIndex = index
        moveCursorIfConfigured()
        redraw()
    }

    private func moveCursorIfConfigured() {
        guard config.moveCursorToArea, areas.indices.contains(activeIndex) else { return }
        env.pointer.move(to: areas[activeIndex].center)
        movedCursor = true
    }

    private func redraw() {
        guard isActive, areas.indices.contains(activeIndex) else { return }
        env.overlay.showScroll(ScrollOverlayState(areas: areas.map { $0.frame }, activeIndex: activeIndex,
                                                  showNumbers: areas.count > 1))
        env.overlay.showHUD("Scroll", screenPoint: areas[activeIndex].center)
    }

    private static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    // MARK: - Keys

    private func process(_ event: KeyEvent) {
        // The parser always sees the event (keeps its "g" state right); arrow keys are mapped here like hjkl.
        var intents = parser.process(event)
        if let dir = Self.arrowDirection(event.special) {
            intents = event.isRepeat ? [] : [event.isDown ? .start(dir) : .stop(dir)]
        }
        for intent in intents {
            guard isActive, phase == .active else { return }
            apply(intent, keyCode: event.keyCode)
        }
    }

    /// - keyCode: the key of the event that produced `intent` (remembered for a started direction).
    private func apply(_ intent: ScrollIntent, keyCode: UInt16) {
        let count = areas.count
        switch intent {
        case .start(let dir):
            held[dir] = keyCode
            startTimerIfNeeded()
        case .stop(let dir):
            held.removeValue(forKey: dir)
            if held.isEmpty { stopTimer() }
        case .halfPage(let dir):
            startHalfPage(dir)
        case .edge(let dir):
            let v = vector(dir) * Self.edgeBurstDistance
            for _ in 0..<Self.edgeBurstCount { env.pointer.scroll(dx: v.dx, dy: v.dy) }
        case .nextArea:
            if count > 0 { selectArea((activeIndex + 1) % count) }
        case .previousArea:
            if count > 0 { selectArea((activeIndex - 1 + count) % count) }
        case .selectArea(let index):
            selectArea(index)
        case .exit:
            end()
        }
    }

    private static func arrowDirection(_ special: SpecialKey?) -> ScrollDirection? {
        switch special {
        case .arrowUp: return .up
        case .arrowDown: return .down
        case .arrowLeft: return .left
        case .arrowRight: return .right
        default: return nil
        }
    }

    /// Unit vector in `MouseController.scroll` convention (dy > 0 reveals content below), honoring `invert`.
    private func vector(_ dir: ScrollDirection) -> CGVector {
        let s: CGFloat = config.invert ? -1 : 1
        switch dir {
        case .up: return CGVector(dx: 0, dy: -s)
        case .down: return CGVector(dx: 0, dy: s)
        case .left: return CGVector(dx: -s, dy: 0)
        case .right: return CGVector(dx: s, dy: 0)
        }
    }

    // MARK: - Continuous scrolling

    private func startTimerIfNeeded() {
        guard timer == nil, !held.isEmpty else { return }
        carry = .zero
        // First step right away so a short tap still scrolls. Its key can already be up at the HID level while its
        // key-up event is still queued, so the key check starts with the timer's ticks.
        lastTick = ProcessInfo.processInfo.systemUptime - Self.tickInterval
        tick(checkingKeys: false)
        let t = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        carry = .zero
    }

    private func tick(checkingKeys: Bool = true) {
        if isActive && checkingKeys { releaseLostKeys() }
        guard isActive, !held.isEmpty else {
            stopTimer()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(max(0, now - lastTick), Self.maxTickDelta)
        lastTick = now
        let speed = CGFloat(config.speed * (shiftHeld ? config.dashMultiplier : 1))
        var direction = CGVector.zero
        for dir in held.keys { direction = direction + vector(dir) }
        emit(direction * (speed * CGFloat(dt)), carry: &carry)
    }

    /// Lost key ups: the tap was disabled by a timeout (or keys bypassed it) while a held key went up, so its key-up
    /// event never reaches the mode. A held direction whose key `env.isKeyDown` reports up stops, as if that event
    /// had arrived (the timer stops with the last one).
    private func releaseLostKeys() {
        for (dir, keyCode) in held where !env.isKeyDown(keyCode) {
            Log.modes.debug("Scroll mode: key \(keyCode) is up without a key-up event; stopping that direction")
            held.removeValue(forKey: dir)
        }
    }

    /// Posts whole pixels and carries the fractional rest into the next event.
    private func emit(_ delta: CGVector, carry: inout CGVector) {
        let x = delta.dx + carry.dx
        let y = delta.dy + carry.dy
        let ix = x.rounded(.towardZero)
        let iy = y.rounded(.towardZero)
        carry = CGVector(dx: x - ix, dy: y - iy)
        if ix != 0 || iy != 0 { env.pointer.scroll(dx: ix, dy: iy) }
    }

    // MARK: - Half page

    private func startHalfPage(_ dir: ScrollDirection) {
        guard areas.indices.contains(activeIndex) else { return }
        let frame = areas[activeIndex].frame
        let length = (dir == .up || dir == .down) ? frame.height : frame.width
        let total = vector(dir) * (length * CGFloat(config.halfPageFraction))
        let steps = Self.halfPageSteps
        var animation = Animation(step: total * (1 / CGFloat(steps)), remaining: steps)
        // First step right away, the remaining ones over ~120 ms.
        emit(animation.step, carry: &animation.carry)
        animation.remaining -= 1
        if animation.remaining > 0 { animations.append(animation) }
        guard animationTimer == nil, !animations.isEmpty else { return }
        let t = Timer(timeInterval: Self.halfPageStepInterval, repeats: true) { [weak self] _ in
            self?.animationTick()
        }
        RunLoop.main.add(t, forMode: .common)
        animationTimer = t
    }

    private func animationTick() {
        guard isActive else {
            stopAnimations()
            return
        }
        for i in animations.indices {
            var a = animations[i]
            // Whole pixels per event, fractional rest carried (total is exact to within 1 px).
            emit(a.step, carry: &a.carry)
            a.remaining -= 1
            animations[i] = a
        }
        animations.removeAll { $0.remaining <= 0 }
        if animations.isEmpty {
            animationTimer?.invalidate()
            animationTimer = nil
        }
    }

    private func stopAnimations() {
        animationTimer?.invalidate()
        animationTimer = nil
        animations.removeAll()
    }

    // MARK: - Ending

    /// The overview opened while the mode was active: end it. The window switcher takes over only through
    /// `windows.autoActivateInMissionControl`, which the app handles.
    private func missionControlOpened() {
        guard isActive else { return }
        Log.modes.info("Scroll mode: Mission Control opened, ending")
        end()
    }

    private func end(flash text: String? = nil) {
        deactivate()
        finish()
        if let text { env.overlay.flashHUD(text, duration: 1.0, screenPoint: nil) }
    }
}

private func + (a: CGVector, b: CGVector) -> CGVector { CGVector(dx: a.dx + b.dx, dy: a.dy + b.dy) }
private func * (v: CGVector, s: CGFloat) -> CGVector { CGVector(dx: v.dx * s, dy: v.dy * s) }
