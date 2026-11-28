import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// Free mode: held keys move the cursor smoothly, button keys press and hold mouse buttons,
/// wheel keys scroll. Behavior in docs/ARCHITECTURE.md ("Free mode").
///
/// The logic lives in `FreeController` (pure); this class owns the clocks and applies its effects through
/// `MouseController` and `OverlayManager`. Main thread.
public final class FreeMode: Mode {
    public let kind: ModeKind = .free
    public var finish: () -> Void = {}
    public var switchMode: (ModeKind) -> Void = { _ in }

    private let configStore: ConfigStore
    private let mouse: MouseController
    private let overlay: OverlayManager

    private var isActive = false
    /// Bumped on activation and deactivation; async work of an old session is dropped.
    private var token = 0
    /// Bumped by every button press and every text-input check started; only the newest check may end the mode.
    private var focusCheckToken = 0

    private var config = FreeConfig()
    /// `AppearanceConfig.freeIndicator`, read at activation.
    private var indicatorLook = FreeIndicatorAppearance.skeyDefault
    private var playSounds = false
    private var keymap = FreeKeymap(FreeKeys())
    private var engine = FreeController(motion: FreeMotion(config: FreeConfig()),
                                        settings: FreeSettings(FreeConfig(), doubleClickInterval: 0.5),
                                        cursor: .zero, now: 0)
    /// Screen frames (CG global), refreshed when the display arrangement changes.
    private var screens: [CGRect] = []

    private var frameTimer: Timer?
    private var idleTimer: Timer?
    private var activity: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var lastIndicator: CursorIndicatorState?
    /// The "Free mode" HUD is showing, on `hudScreen` (re-shown when the cursor moves to another screen).
    private var hudShown = false
    private var hudScreen: CGRect?

    private static let focusQueue = DispatchQueue(label: "dev.skey.free.focus", qos: .userInitiated)
    /// `free.exitOnTextInput`: focus reads at the left button's press and after its release (on `focusQueue`).
    private lazy var textInputCheck = FreeTextInputCheck<AXUIElement>(probe: .accessibility,
                                                                      queue: FreeMode.focusQueue,
                                                                      delay: FreeTiming.textInputCheckDelay)

    /// Held while active: no App Nap and precise timers for the 120 Hz frames. Idle system sleep stays allowed
    /// (`free.idleTimeout` 0 keeps the mode on for good; the key presses that drive it count as user activity).
    static let activityOptions: ProcessInfo.ActivityOptions = [.userInitiatedAllowingIdleSystemSleep,
                                                               .latencyCritical]

    public init(configStore: ConfigStore, mouse: MouseController = .shared, overlay: OverlayManager = .shared) {
        self.configStore = configStore
        self.mouse = mouse
        self.overlay = overlay
    }

    deinit {
        frameTimer?.invalidate()
        idleTimer?.invalidate()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
    }

    public func activate() {
        if isActive { deactivate() }
        let snapshot = configStore.config
        config = snapshot.free
        indicatorLook = snapshot.appearance.freeIndicator
        playSounds = snapshot.general.playSounds
        keymap = FreeKeymap(config.keys)
        let problems = keymap.problems
        if !problems.isEmpty {
            Log.modes.warning("Free mode key bindings with problems: \(problems.joined(separator: ", "), privacy: .public)")
        }
        isActive = true
        token &+= 1
        focusCheckToken &+= 1
        lastIndicator = nil
        hudShown = false
        hudScreen = nil
        screens = Self.screenFrames()

        let cursor = mouse.cursorLocation
        engine = FreeController(motion: FreeMotion(config: config),
                                settings: FreeSettings(config, doubleClickInterval: NSEvent.doubleClickInterval),
                                cursor: cursor, now: CACurrentMediaTime())
        beginActivity()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.screens = Self.screenFrames()
        }
        updateIndicators(cursor: cursor)
        startIdleTimer()
    }

    public func deactivate() {
        guard isActive else { return }
        isActive = false
        token &+= 1
        focusCheckToken &+= 1
        frameTimer?.invalidate()
        frameTimer = nil
        idleTimer?.invalidate()
        idleTimer = nil
        if engine.heldButton != nil || mouse.isButtonDown {
            // Where the dot shows the cursor, not the reported location, which trails it by up to a frame.
            mouse.mouseUp(at: engine.releasePoint(cursor: mouse.cursorLocation), button: engine.heldButton ?? .left)
        }
        engine.forgetButton()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        endActivity()
        lastIndicator = nil
        hudShown = false
        hudScreen = nil
        overlay.hideCursorIndicator()
        overlay.hideAll()
    }

    public func handle(_ event: KeyEvent) -> KeyDisposition {
        guard isActive else { return .pass }
        if event.isModifierKey { return .pass }
        let now = CACurrentMediaTime()
        let cursor = mouse.cursorLocation

        guard event.isDown else {
            // Key ups always release what the key held, whatever modifiers are down now. The interceptor
            // swallows the key ups of consumed key downs by itself.
            let result = engine.keyUp(event.keyCode, now: now, cursor: cursor)
            apply(result.effects)
            stateChanged(cursor: engine.position)
            return .pass
        }

        let result = engine.keyDown(event, action: keymap.action(for: event), now: now, cursor: cursor,
                                    screens: screens)
        switch result.route {
        case .exit:
            end() // deactivate releases a held button first
            return .consume
        case .pass:
            return .pass
        case .press:
            focusCheckToken &+= 1
        case .ignore, .hold, .jump:
            break
        }
        apply(result.effects)
        stateChanged(cursor: engine.position)
        return .consume
    }

    // MARK: - Effects

    private func apply(_ effects: [FreeEffect]) {
        for effect in effects {
            switch effect {
            case .move(let point):
                mouse.move(to: point)
            case .mouseDown(let point, let button, let count, let modifiers):
                if config.exitOnTextInput { textInputCheck.buttonDown(button) } // focus before the click lands
                mouse.mouseDown(at: point, button: button, clickCount: count, modifiers: modifiers)
                if playSounds { ModeSounds.click() }
            case .mouseUp(let point, let button):
                if mouse.isButtonDown { mouse.mouseUp(at: point, button: button) }
                scheduleTextInputCheck(button: button, at: point)
            case .scroll(let dx, let dy):
                mouse.scroll(dx: dx, dy: dy)
            }
        }
    }

    /// `free.exitOnTextInput`: 150 ms after the left-button key's release, `FreeTextInputCheck` asks (off the main
    /// thread) whether the click put focus into a text input; if so, and no button is held again, free mode ends so
    /// typing reaches the field. Other buttons are not checked.
    private func scheduleTextInputCheck(button: MouseButton, at point: CGPoint) {
        guard config.exitOnTextInput, button == .left else { return }
        focusCheckToken &+= 1
        let session = token
        let check = focusCheckToken
        textInputCheck.buttonUp(button, at: point) { [weak self] focusedTextInput in
            guard focusedTextInput, let self, self.isActive, self.token == session, self.focusCheckToken == check,
                  self.engine.heldButton == nil else { return }
            Log.modes.debug("Free mode: the click focused a text input")
            self.end(flash: "Text field: free mode off")
        }
    }

    // MARK: - Activity

    /// Activation runs inside the event tap callback, and beginning an activity can message the system: the next
    /// main-queue turn does it.
    private func beginActivity() {
        let session = token
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive, self.token == session, self.activity == nil else { return }
            self.activity = ProcessInfo.processInfo.beginActivity(options: Self.activityOptions,
                                                                  reason: "skey free mode moves the cursor")
        }
    }

    private func endActivity() {
        guard let activity else { return }
        self.activity = nil
        DispatchQueue.main.async { ProcessInfo.processInfo.endActivity(activity) }
    }

    // MARK: - Clocks

    /// After a key event: run frames while something moves, else the housekeeping timer; redraw indicators.
    private func stateChanged(cursor: CGPoint) {
        guard isActive else { return }
        if engine.needsFrames {
            startFrames()
        } else {
            stopFrames()
            updateIndicators(cursor: cursor)
        }
    }

    private func startFrames() {
        guard frameTimer == nil else { return }
        idleTimer?.invalidate()
        idleTimer = nil
        engine.framesStarted(now: CACurrentMediaTime())
        let timer = Timer(timeInterval: FreeTiming.frameInterval, repeats: true) { [weak self] _ in
            self?.frameTick()
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
        frameTick() // first step right away, so a quick tap still moves
    }

    private func stopFrames() {
        if let frameTimer {
            frameTimer.invalidate()
            self.frameTimer = nil
            engine.framesStopped()
        }
        startIdleTimer()
    }

    private func frameTick() {
        guard isActive else {
            frameTimer?.invalidate()
            frameTimer = nil
            return
        }
        let now = CACurrentMediaTime()
        let cursor = mouse.cursorLocation
        var effects = engine.releaseLostKeys(now: now, cursor: cursor, isKeyDown: Self.isKeyDown)
        effects += engine.frame(now: now, cursor: cursor, screens: screens)
        apply(effects)
        guard isActive else { return }
        updateIndicators(cursor: engine.position)
        if !engine.needsFrames { stopFrames() }
    }

    private func startIdleTimer() {
        guard isActive, idleTimer == nil, frameTimer == nil else { return }
        let timer = Timer(timeInterval: FreeTiming.idleInterval, repeats: true) { [weak self] _ in
            self?.idleTick()
        }
        timer.tolerance = FreeTiming.idleInterval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    /// 20 Hz while nothing moves: lost key ups, the idle timeout, and the indicator following the real mouse.
    private func idleTick() {
        guard isActive else {
            idleTimer?.invalidate()
            idleTimer = nil
            return
        }
        let now = CACurrentMediaTime()
        let cursor = mouse.cursorLocation
        apply(engine.releaseLostKeys(now: now, cursor: cursor, isKeyDown: Self.isKeyDown))
        guard isActive else { return }
        engine.sync(cursor)
        if engine.idleExpired(now: now) {
            end(flash: "Free mode off")
            return
        }
        updateIndicators(cursor: cursor)
    }

    // MARK: - Indicators

    private func updateIndicators(cursor: CGPoint) {
        guard isActive else { return }
        switch config.indicator {
        case .dot, .both:
            let state = CursorIndicatorState(cursor: cursor, style: engine.indicatorStyle, appearance: indicatorLook)
            if state != lastIndicator {
                lastIndicator = state
                overlay.showCursorIndicator(state)
            }
        case .hud, .none:
            break
        }
        switch config.indicator {
        case .hud, .both:
            let screen = FreeGeometry.screen(for: cursor, screens: screens)
            if !hudShown || screen != hudScreen {
                hudShown = true
                hudScreen = screen
                overlay.showHUD("Free mode", screenPoint: cursor)
            }
        case .dot, .none:
            break
        }
    }

    // MARK: - Helpers

    private static func screenFrames() -> [CGRect] {
        NSScreen.screens.map { ScreenGeometry.cgFrame(of: $0) }
    }

    /// HID key state: false once the key is physically up, even when the tap missed its key up.
    private static func isKeyDown(_ keyCode: UInt16) -> Bool {
        CGEventSource.keyState(.hidSystemState, key: CGKeyCode(keyCode))
    }

    private func end(flash text: String? = nil) {
        deactivate()
        finish()
        if let text { overlay.flashHUD(text) }
    }
}

extension FreeMode: AppSwitchTolerant {
    /// Free mode's own clicks activate other apps; that must not end it.
    var toleratesAppSwitch: Bool { true }
}
