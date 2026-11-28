import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation
import SkeyCore

/// Global keyboard event tap.
///
/// - Taps keyDown, keyUp and flagsChanged at the session level (`.cgSessionEventTap`, `.headInsertEventTap`,
///   `.defaultTap` so events can be swallowed). The tap's run loop source is added to the **main** run loop,
///   so `handler` runs on the main thread.
/// - Converts each CGEvent to `SkeyCore.KeyEvent` (character via `KeyTranslator`, modifiers from the event
///   flags, isRepeat from kCGKeyboardEventAutorepeat, `text` for key downs from the current input source via
///   `KeyboardLayouts`, `capsLock` from the alpha-shift flag). `timestamp` is the time the event happened (the
///   CGEvent's own timestamp, in seconds on the `ProcessInfo.systemUptime` clock), not the time the callback
///   ran, and never goes backwards; when the event carries no usable time it is the delivery time.
///   For flagsChanged it derives `phase` from whether the modifier belonging to `keyCode` is now set (caps
///   lock: toggle state ignored, reported as down then up) and fills `pointerInputCount` from the system's
///   HID mouse-down counters.
/// - flagsChanged events are **always** passed through, whatever the handler returns.
/// - If the handler consumed a keyDown for key code X, the matching keyUp for X is consumed too (the handler
///   is still called for it, so modes can track key releases).
/// - Re-enables itself on kCGEventTapDisabledByTimeout / ByUserInput.
/// - Ignores events whose kCGEventSourceUserData equals `SyntheticEventMarker.value` (events skey posts).
/// - Hyperkey (`hyperkey`): see docs/ARCHITECTURE.md ("Hyperkey").
/// - Must not block: the handler must return quickly; heavy work goes async.
public final class KeyboardInterceptor {
    public typealias Handler = (KeyEvent) -> KeyDisposition

    /// Called on the main thread for every keyboard event.
    public var handler: Handler?

    public private(set) var isRunning = false

    /// Hyperkey handling (Caps Lock remapped to F18 by `HyperkeyRemapper`): nil = off. When set, F18 key events
    /// are swallowed, and while F18 is held every other key event gets ⌃⌥⇧⌘ added: in the `KeyEvent` the handler
    /// sees (flagsChanged included) and in the key down / key up CGEvent the app receives. flagsChanged events reach
    /// the app with their own flags: F18's key up is swallowed, so no later flagsChanged would tell the app that
    /// ⌃⌥⇧⌘ went up again. F18 pressed and released alone (no other key, no mouse button press) within
    /// `tapThreshold` performs `aloneAction`. See `HyperkeyState`.
    public var hyperkey: HyperkeySettings? {
        didSet {
            if hyperkey != oldValue { hyperkeySettingsChanged() }
        }
    }

    public struct HyperkeySettings: Equatable, Sendable {
        public var aloneAction: CapsLockAloneAction
        public var tapThreshold: TimeInterval

        public init(aloneAction: CapsLockAloneAction, tapThreshold: TimeInterval) {
            self.aloneAction = aloneAction
            self.tapThreshold = tapThreshold
        }
    }

    /// Called on the main thread (asynchronously, outside the tap callback) when a Caps Lock event arrives while
    /// `hyperkey` is set: the Caps Lock → F18 remap is not in effect (another tool reset the HID mapping, a
    /// Modifier Keys remap in System Settings comes first, …). The app may reinstall the remap; it should
    /// rate-limit that, since every Caps Lock press reports it again.
    public var onCapsLockWhileHyperkey: (() -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var watchdog: Timer?
    private let translator = KeyTranslator.shared
    private let layouts = KeyboardLayouts.shared

    /// Hyperkey state machine; replaced (reset) whenever `hyperkey` changes.
    private var hyperState = HyperkeyState()
    /// Whether `CGEventSource.keyState(.hidSystemState)` reported F18 as down at its last key down. Only then is
    /// it trusted to detect a missed F18 key up (Secure Event Input swallows events from the tap).
    private var f18KeyStateReliable = false
    /// Whether F18 is down in the HID system state now (`CGEventSource.keyState`). Replaceable in tests.
    var f18KeyState: () -> Bool = { CGEventSource.keyState(.hidSystemState, key: CGKeyCode(KeyCode.f18)) }
    /// When the latest mouse button press happened, on the `ProcessInfo.systemUptime` clock
    /// (`hidLastPointerDownTime()`). Replaceable in tests.
    var lastPointerDownTime: () -> TimeInterval = { KeyboardInterceptor.hidLastPointerDownTime() }
    /// Posts a synthetic event (the Escape of a lone Hyperkey tap). Replaceable in tests, which must never post.
    var postEvent: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }
    /// Last Secure Event Input state seen by the watchdog (for logging transitions).
    private var secureInputActive = false
    /// Source of the Escape the Hyperkey sends when tapped alone. Created on first use.
    private lazy var syntheticKeySource: CGEventSource? = {
        let source = CGEventSource(stateID: .privateState)
        source?.userData = SyntheticEventMarker.value
        // The default 0.25 s suppression would swallow the keys typed right after the Escape.
        source?.localEventsSuppressionInterval = 0
        return source
    }()

    /// consumedDown[keyCode] == true while the key's (non-repeat) keyDown was swallowed and its keyUp
    /// has not arrived yet. Fixed size so the callback never allocates.
    private var consumedDown = [Bool](repeating: false, count: KeyboardInterceptor.trackedKeyCodes)
    private static let trackedKeyCodes = 256

    /// Physical fn state, tracked from flagsChanged. Needed because the system sets
    /// `.maskSecondaryFn` on every arrow / navigation / F-key event whether or not fn is held.
    private var fnHeld = false
    /// Flags of the previous flagsChanged event, for modifier key codes we do not know.
    private var lastModifierFlags: CGEventFlags = []
    /// Timestamp of the previous event handed to the handler, so timestamps never go backwards.
    private var lastTimestamp: TimeInterval = 0

    public init() {}

    private func hyperkeySettingsChanged() {
        if let settings = hyperkey {
            hyperState = HyperkeyState(aloneAction: settings.aloneAction, tapThreshold: settings.tapThreshold)
        } else {
            hyperState = HyperkeyState()
        }
        f18KeyStateReliable = false
    }

    deinit {
        stop()
    }

    /// Creates and enables the tap. Returns false when Accessibility permission is missing
    /// (CGEvent.tapCreate returns nil).
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }

        let mask: CGEventMask = (1 << CGEventMask(CGEventType.keyDown.rawValue))
            | (1 << CGEventMask(CGEventType.keyUp.rawValue))
            | (1 << CGEventMask(CGEventType.flagsChanged.rawValue))

        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: keyboardInterceptorTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.input.error("KeyboardInterceptor: CGEvent.tapCreate failed (Accessibility permission missing?)")
            return false
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            Log.input.error("KeyboardInterceptor: could not create the run loop source")
            CFMachPortInvalidate(tap)
            return false
        }

        resetState()
        // Build the key tables now so the first key event does not pay for TIS/UCKeyTranslate.
        translator.preload()
        layouts.preload()

        eventTap = tap
        runLoopSource = source
        isRunning = true
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        startWatchdog()
        Log.input.info("KeyboardInterceptor: event tap started")
        return true
    }

    public func stop() {
        watchdog?.invalidate()
        watchdog = nil
        // Clear isRunning first so a tapDisabledByUserInput caused by our own disable is not re-enabled.
        isRunning = false
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            Log.input.info("KeyboardInterceptor: event tap stopped")
        }
        eventTap = nil
        runLoopSource = nil
        resetState()
    }

    // MARK: - Event processing (main thread, inside the tap callback)

    /// Handles one tapped event. Returns nil to swallow it, the event itself to pass it.
    func process(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            break
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            reenableTap(reason: type == .tapDisabledByTimeout ? "timeout" : "user input")
            return pass
        default:
            return pass
        }

        if event.getIntegerValueField(.eventSourceUserData) == SyntheticEventMarker.value {
            return pass
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let physicalFlags = event.flags
        let (timestamp, eventAge) = eventTime(event)
        let isModifierEvent = type == .flagsChanged
        let isDown = type == .keyDown
        let isRepeat = isDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // Flags the rest of the system sees: the physical ones, plus Hyper while the Hyperkey is held.
        var flags = physicalFlags
        if hyperkey != nil {
            let modifierDown = isModifierEvent
                && (keyCode == KeyCode.capsLock
                    || Self.modifierIsDown(keyCode: keyCode, flags: physicalFlags, previous: lastModifierFlags))
            let decision = hyperkeyDecision(keyCode: keyCode, isDown: isModifierEvent ? modifierDown : isDown,
                                            isRepeat: isRepeat, isModifierKey: isModifierEvent,
                                            timestamp: timestamp, eventAge: eventAge)
            if !isModifierEvent, keyCode == KeyCode.f18 {
                // The Hyperkey itself never reaches the handler or the app, whatever the state machine says.
                if case .consume(sendEscape: true) = decision {
                    sendAloneEscape(physicalFlags: physicalFlags, timestamp: timestamp)
                }
                return nil
            }
            if decision == .addHyper {
                flags = Self.addingHyper(to: physicalFlags)
                // Only key downs and key ups carry Hyper to the app. A flagsChanged with Hyper added would leave apps
                // that track modifiers from flagsChanged with ⌃⌥⇧⌘ down after the release (F18's key up is
                // swallowed); the handler still sees Hyper on it.
                if !isModifierEvent { event.flags = flags }
            }
            if isModifierEvent, keyCode == KeyCode.capsLock, let callback = onCapsLockWhileHyperkey {
                DispatchQueue.main.async { callback() }
            }
        }

        if isModifierEvent {
            processFlagsChanged(keyCode: keyCode, flags: flags, physicalFlags: physicalFlags, timestamp: timestamp)
            return pass // modifier events always reach the system
        }

        let modifiers = modifiers(for: keyCode, flags: flags)
        let capsLock = flags.contains(.maskAlphaShift)
        let keyEvent = KeyEvent(keyCode: keyCode,
                                phase: isDown ? .down : .up,
                                isRepeat: isRepeat,
                                isModifierKey: false,
                                modifiers: modifiers,
                                character: translator.character(for: keyCode),
                                timestamp: timestamp,
                                text: isDown ? typedText(event, keyCode: keyCode, modifiers: modifiers,
                                                         capsLock: capsLock, isRepeat: isRepeat) : nil,
                                capsLock: capsLock,
                                heldModifierKeys: Self.heldModifierKeys(flags: physicalFlags))
        let disposition = handler?(keyEvent) ?? .pass
        let index = Int(keyCode)
        let tracked = index < consumedDown.count

        if isDown {
            if isRepeat {
                // The app never saw this key's initial keyDown: keep its repeats away from it too.
                if disposition == .consume || (tracked && consumedDown[index]) { return nil }
                return pass
            }
            if tracked { consumedDown[index] = disposition == .consume }
            return disposition == .consume ? nil : pass
        }

        // keyUp
        var swallow = disposition == .consume
        if tracked, consumedDown[index] {
            consumedDown[index] = false
            swallow = true
        }
        return swallow ? nil : pass
    }

    /// `flags`: what the event carries now (Hyper added while the Hyperkey is held), reported as `modifiers`.
    /// `physicalFlags`: the flags as they arrived, which tell whether `keyCode` went down or up.
    private func processFlagsChanged(keyCode: UInt16, flags: CGEventFlags, physicalFlags: CGEventFlags,
                                     timestamp: TimeInterval) {
        defer { lastModifierFlags = physicalFlags }
        fnHeld = physicalFlags.contains(.maskSecondaryFn)
        let modifiers = Self.modifiers(from: flags)
        let pointerCount = Self.pointerInputCount()

        if keyCode == KeyCode.capsLock {
            // Caps lock reports its toggle state, not whether the key is held: one event per press.
            // Report a complete press so nobody sees it stuck down.
            _ = handler?(KeyEvent(keyCode: keyCode, phase: .down, isModifierKey: true, modifiers: modifiers,
                                  timestamp: timestamp, pointerInputCount: pointerCount))
            _ = handler?(KeyEvent(keyCode: keyCode, phase: .up, isModifierKey: true, modifiers: modifiers,
                                  timestamp: timestamp, pointerInputCount: pointerCount))
            return
        }

        let phase: KeyPhase = Self.modifierIsDown(keyCode: keyCode, flags: physicalFlags, previous: lastModifierFlags)
            ? .down : .up
        _ = handler?(KeyEvent(keyCode: keyCode, phase: phase, isModifierKey: true, modifiers: modifiers,
                              timestamp: timestamp, pointerInputCount: pointerCount,
                              heldModifierKeys: Self.heldModifierKeys(flags: physicalFlags)))
    }

    private func modifiers(for keyCode: UInt16, flags: CGEventFlags) -> Modifiers {
        var result = Self.modifiers(from: flags)
        if Self.systemFunctionKeyCodes.contains(keyCode) {
            // For these keys the system always sets the fn flag; report fn only when it is physically held.
            if fnHeld { result.insert(.function) } else { result.remove(.function) }
        }
        return result
    }

    private func resetState() {
        for i in consumedDown.indices { consumedDown[i] = false }
        fnHeld = false
        lastModifierFlags = []
        lastTimestamp = 0
        hyperState.reset()
        f18KeyStateReliable = false
    }

    // MARK: - Key text

    /// `KeyEvent.text` of a key down: nil with ⌘ or ⌃ and for keys that type no text. From the current layout's
    /// Unicode data when it has some, else the string the event itself carries (input sources without layout data).
    private func typedText(_ event: CGEvent, keyCode: UInt16, modifiers: Modifiers, capsLock: Bool,
                           isRepeat: Bool) -> String? {
        guard Self.mayTypeText(keyCode: keyCode, modifiers: modifiers) else { return nil }
        if layouts.hasLayoutData {
            let keyboardType = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeyboardType))
            return layouts.text(forKeyCode: keyCode, modifiers: modifiers, capsLock: capsLock,
                                keyboardType: keyboardType, isRepeat: isRepeat)
        }
        return Self.eventText(event)
    }

    /// Whether a key down with `modifiers` can type text at all (no ⌘ / ⌃, not a non-printing key; Space can).
    static func mayTypeText(keyCode: UInt16, modifiers: Modifiers) -> Bool {
        if modifiers.contains(.command) || modifiers.contains(.control) { return false }
        if keyCode == KeyCode.space { return true }
        return !KeyTranslator.nonPrintingKeyCodes.contains(keyCode)
    }

    /// The Unicode string the event carries, without control and private-use characters; nil when empty.
    static func eventText(_ event: CGEvent) -> String? {
        var length = 0
        var chars = [UniChar](repeating: 0, count: 16)
        event.keyboardGetUnicodeString(maxStringLength: chars.count, actualStringLength: &length,
                                       unicodeString: &chars)
        let text = KeyboardLayouts.cleanText(String(utf16CodeUnits: chars, count: max(0, min(length, chars.count))))
        return text.isEmpty ? nil : text
    }

    // MARK: - Hyperkey

    /// Runs `hyperState` for one event, first releasing a Hyperkey whose key up was missed.
    ///
    /// `eventAge`: how long before now the event happened (nil when it carries no usable time). The HID key state
    /// is the state now, not when a queued event happened: while the main thread was busy, F18's key up can be
    /// waiting behind this event although F18 is already up. So a missed key up is assumed only for an event that
    /// is at most `maxKeyStateEventAge` old.
    private func hyperkeyDecision(keyCode: UInt16, isDown: Bool, isRepeat: Bool, isModifierKey: Bool,
                                  timestamp: TimeInterval, eventAge: TimeInterval?) -> HyperkeyState.Decision {
        let isF18 = keyCode == KeyCode.f18 && !isModifierKey
        if !isF18, hyperState.isHeld, f18KeyStateReliable, Self.keyStateApplies(toEventAge: eventAge),
           !f18KeyState() {
            Log.input.notice("KeyboardInterceptor: Hyperkey release was missed; reset")
            hyperState.reset()
        }
        if isF18, !isDown, hyperState.isHeld {
            // A click while Caps Lock was held makes the press no tap (the tap sees no mouse events).
            hyperState.pointerButtonPressed(at: lastPointerDownTime())
        }
        let decision = hyperState.process(keyCode: keyCode, isDown: isDown, isRepeat: isRepeat,
                                          isModifierKey: isModifierKey, timestamp: timestamp)
        if isF18, isDown, !isRepeat {
            f18KeyStateReliable = hyperState.isHeld && f18KeyState()
        }
        return decision
    }

    /// Oldest event (time since it happened) for which the HID key state still tells whether F18's key up was
    /// missed. Tap delivery normally takes about a millisecond; a busy main thread delays it more.
    static let maxKeyStateEventAge: TimeInterval = 0.02

    /// Whether an event of this age (nil: unknown) is recent enough to compare with the HID key state.
    static func keyStateApplies(toEventAge age: TimeInterval?) -> Bool {
        guard let age else { return false }
        return age <= maxKeyStateEventAge
    }

    /// The Hyperkey was tapped alone with `aloneAction == .escape`: Escape down + up. The handler sees it first,
    /// like a real Escape (so it ends an active mode); when the handler passes it, it is posted to the system
    /// (marked as skey's, so the tap lets it through).
    private func sendAloneEscape(physicalFlags: CGEventFlags, timestamp: TimeInterval) {
        let flags = Self.escapeFlags(from: physicalFlags, fnHeld: fnHeld)
        let modifiers = Self.modifiers(from: flags)
        let capsLock = flags.contains(.maskAlphaShift)
        let down = KeyEvent(keyCode: KeyCode.escape, phase: .down, modifiers: modifiers, timestamp: timestamp,
                            capsLock: capsLock)
        let disposition = handler?(down) ?? .pass
        _ = handler?(KeyEvent(keyCode: KeyCode.escape, phase: .up, modifiers: modifiers, timestamp: timestamp,
                              capsLock: capsLock))
        guard disposition == .pass else { return }
        postSyntheticKey(KeyCode.escape, down: true, flags: flags)
        postSyntheticKey(KeyCode.escape, down: false, flags: flags)
    }

    private func postSyntheticKey(_ keyCode: UInt16, down: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: syntheticKeySource, virtualKey: CGKeyCode(keyCode),
                                  keyDown: down) else {
            Log.input.error("KeyboardInterceptor: could not create a key event")
            return
        }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
        postEvent(event)
    }

    /// ⌃⌥⇧⌘ as the generic masks plus the left-side device bits (what holding the four left modifiers sets).
    static let hyperFlagMask: UInt64 = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskShift.rawValue | CGEventFlags.maskCommand.rawValue
        | DeviceFlag.leftControl | DeviceFlag.leftOption | DeviceFlag.leftShift | DeviceFlag.leftCommand

    /// `flags` with Hyper added; every other bit (fn, keypad, Caps Lock, right-side bits) kept.
    static func addingHyper(to flags: CGEventFlags) -> CGEventFlags {
        CGEventFlags(rawValue: flags.rawValue | hyperFlagMask)
    }

    /// Flags for the Escape a lone Hyperkey tap sends: the modifiers physically held (⇧⌃⌥⌘, their device bits,
    /// Caps Lock), without the fn and keypad bits the system sets on F18 itself (fn kept when it is really held).
    static func escapeFlags(from physicalFlags: CGEventFlags, fnHeld: Bool) -> CGEventFlags {
        var keep: UInt64 = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
            | CGEventFlags.maskShift.rawValue | CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlphaShift.rawValue
            | DeviceFlag.leftControl | DeviceFlag.leftOption | DeviceFlag.leftShift | DeviceFlag.leftCommand
            | DeviceFlag.rightControl | DeviceFlag.rightOption | DeviceFlag.rightShift | DeviceFlag.rightCommand
        if fnHeld { keep |= CGEventFlags.maskSecondaryFn.rawValue }
        return CGEventFlags(rawValue: physicalFlags.rawValue & keep)
    }

    // MARK: - Event time and pointer input

    /// When `event` happened, in seconds on the `ProcessInfo.systemUptime` clock: the event's own timestamp
    /// when it is usable, otherwise the delivery time. Never earlier than the previous event's timestamp, so
    /// durations between two events are never negative. `age`: how long ago the event's own timestamp is (nil when
    /// it is not usable).
    private func eventTime(_ event: CGEvent) -> (timestamp: TimeInterval, age: TimeInterval?) {
        let now = ProcessInfo.processInfo.systemUptime
        let time = Self.eventTime(rawTimestamp: event.timestamp, now: now,
                                  secondsPerMachTick: Self.secondsPerMachTick)
        let result = max(time ?? now, lastTimestamp)
        lastTimestamp = result
        return (result, time.map { now - $0 })
    }

    /// Seconds per mach absolute time tick (1e-9 when the timebase is 1:1, as on Intel).
    static let secondsPerMachTick: Double = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.numer != 0, info.denom != 0 else { return 1e-9 }
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    /// Oldest event time accepted, relative to delivery. The active tap holds events back at most until it
    /// times out, so anything older means the raw value is in another unit or was set by another poster.
    static let maxEventAge: TimeInterval = 10
    /// Rounding slack for event times that come out slightly after `now`.
    static let maxEventLead: TimeInterval = 0.05

    /// Converts a raw CGEvent timestamp to seconds on the uptime clock (`ProcessInfo.systemUptime`).
    ///
    /// CGEvent timestamps are documented as nanoseconds since startup, but hardware events can carry mach
    /// absolute time instead; the two differ wherever the timebase is not 1:1 (Apple silicon: 125/3).
    /// Both readings are tried and the one that lands within `maxEventAge` before `now` wins (the closer one
    /// if both do; they can both fit only in the first seconds after boot). nil when neither fits, for
    /// example a timestamp of 0, which events created in memory carry.
    static func eventTime(rawTimestamp: CGEventTimestamp, now: TimeInterval,
                          secondsPerMachTick: Double) -> TimeInterval? {
        guard rawTimestamp != 0 else { return nil }
        let raw = Double(rawTimestamp)
        let asNanoseconds = raw / 1e9
        let asMachTicks = raw * secondsPerMachTick
        func fits(_ time: TimeInterval) -> Bool {
            let age = now - time
            return age >= -maxEventLead && age <= maxEventAge
        }
        let time: TimeInterval
        switch (fits(asNanoseconds), fits(asMachTicks)) {
        case (true, true):
            time = abs(now - asNanoseconds) <= abs(now - asMachTicks) ? asNanoseconds : asMachTicks
        case (true, false):
            time = asNanoseconds
        case (false, true):
            time = asMachTicks
        case (false, false):
            return nil
        }
        return min(time, now) // an event cannot happen after it was delivered
    }

    /// Running total of system-wide mouse-button presses: the HID system counters for left, right and other
    /// mouse down, added with wrapping. Read for flagsChanged events only (a few microseconds per read).
    /// Scroll wheel is left out on purpose: momentum scrolling keeps that counter moving after the fingers
    /// lift, which would break real modifier taps made right after a scroll.
    static func pointerInputCount() -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(.hidSystemState, eventType: .rightMouseDown)
            &+ CGEventSource.counterForEventType(.hidSystemState, eventType: .otherMouseDown)
    }

    /// When the latest left, right or other mouse button press happened in the HID system state, on the
    /// `ProcessInfo.systemUptime` clock (`CGEventSource.secondsSinceLastEventType`); -infinity when unknown. Scroll
    /// wheel is left out, as in `pointerInputCount()`.
    static func hidLastPointerDownTime() -> TimeInterval {
        lastPointerDownTime(now: ProcessInfo.processInfo.systemUptime) { type in
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type)
        }
    }

    /// `now` minus the smallest of `secondsSince` for left, right and other mouse down (invalid values ignored);
    /// -infinity when none is valid.
    static func lastPointerDownTime(now: TimeInterval, secondsSince: (CGEventType) -> CFTimeInterval) -> TimeInterval {
        var latest = -TimeInterval.infinity
        for type in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let since = secondsSince(type)
            guard since.isFinite, since >= 0 else { continue }
            latest = max(latest, now - since)
        }
        return latest
    }

    // MARK: - Tap health

    private func reenableTap(reason: String) {
        guard isRunning, let tap = eventTap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        // Key ups may have been lost while the tap was off.
        hyperState.reset()
        Log.input.notice("KeyboardInterceptor: tap disabled by \(reason, privacy: .public); re-enabled")
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.checkTap()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func checkTap() {
        guard isRunning, let tap = eventTap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            hyperState.reset()
            Log.input.notice("KeyboardInterceptor: watchdog found the tap disabled; re-enabled")
        }
        // While Secure Event Input is on (password fields) the tap gets no key events, so the Hyperkey's key up
        // can be lost.
        let secure = IsSecureEventInputEnabled()
        if secure != secureInputActive {
            secureInputActive = secure
            Log.input.info("KeyboardInterceptor: Secure Event Input \(secure ? "on" : "off", privacy: .public)")
        }
        if secure { hyperState.reset() }
    }

    // MARK: - Flag helpers

    /// Device-dependent (side-specific) modifier bits from IOKit's NX_DEVICE*KEYMASK.
    enum DeviceFlag {
        static let leftControl: UInt64 = 0x0000_0001
        static let leftShift: UInt64 = 0x0000_0002
        static let rightShift: UInt64 = 0x0000_0004
        static let leftCommand: UInt64 = 0x0000_0008
        static let rightCommand: UInt64 = 0x0000_0010
        static let leftOption: UInt64 = 0x0000_0020
        static let rightOption: UInt64 = 0x0000_0040
        static let rightControl: UInt64 = 0x0000_2000
    }

    /// Globe key code reported by some newer Apple keyboards (fn otherwise uses 0x3F).
    static let globeKeyCode: UInt16 = 0xB3

    /// Keys for which the system sets `.maskSecondaryFn` regardless of the physical fn key:
    /// arrows, Help, Forward Delete, Home, End, Page Up/Down and F1...F20.
    static let systemFunctionKeyCodes: Set<UInt16> = [
        KeyCode.arrowLeft, KeyCode.arrowRight, KeyCode.arrowDown, KeyCode.arrowUp,
        KeyCode.home, KeyCode.end, KeyCode.pageUp, KeyCode.pageDown, KeyCode.forwardDelete, 0x72,
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
        0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A,
    ]

    static func modifiers(from flags: CGEventFlags) -> Modifiers {
        var m: Modifiers = []
        if flags.contains(.maskCommand) { m.insert(.command) }
        if flags.contains(.maskAlternate) { m.insert(.option) }
        if flags.contains(.maskControl) { m.insert(.control) }
        if flags.contains(.maskShift) { m.insert(.shift) }
        if flags.contains(.maskSecondaryFn) { m.insert(.function) }
        return m
    }

    /// Side-specific modifier keys held according to `flags` (`KeyEvent.heldModifierKeys`). A modifier whose flags
    /// carry no device bits counts as held on both sides (`modifierIsDown`'s fallback).
    static func heldModifierKeys(flags: CGEventFlags) -> Set<UInt16> {
        var held = Set<UInt16>()
        for code in sideModifierKeyCodes where modifierIsDown(keyCode: code, flags: flags, previous: []) {
            held.insert(code)
        }
        return held
    }

    static let sideModifierKeyCodes: [UInt16] = [
        KeyCode.leftCommand, KeyCode.rightCommand, KeyCode.leftOption, KeyCode.rightOption,
        KeyCode.leftShift, KeyCode.rightShift, KeyCode.leftControl, KeyCode.rightControl,
    ]

    /// Whether the modifier key `keyCode` is held after a flagsChanged event with `flags`.
    ///
    /// Uses the side-specific device bits, so releasing right ⇧ while left ⇧ is still held reports
    /// right ⇧ as up even though the generic shift flag stays set. When an event carries no device bits
    /// at all for that modifier (some synthetic events), falls back to the generic flag.
    static func modifierIsDown(keyCode: UInt16, flags: CGEventFlags, previous: CGEventFlags) -> Bool {
        let raw = flags.rawValue
        func side(_ own: UInt64, other: UInt64, generic: CGEventFlags) -> Bool {
            if raw & own != 0 { return true }
            if raw & other != 0 { return false } // only the other side is held
            return flags.contains(generic)        // no device bits: trust the generic flag
        }
        switch keyCode {
        case KeyCode.leftCommand:
            return side(DeviceFlag.leftCommand, other: DeviceFlag.rightCommand, generic: .maskCommand)
        case KeyCode.rightCommand:
            return side(DeviceFlag.rightCommand, other: DeviceFlag.leftCommand, generic: .maskCommand)
        case KeyCode.leftShift:
            return side(DeviceFlag.leftShift, other: DeviceFlag.rightShift, generic: .maskShift)
        case KeyCode.rightShift:
            return side(DeviceFlag.rightShift, other: DeviceFlag.leftShift, generic: .maskShift)
        case KeyCode.leftOption:
            return side(DeviceFlag.leftOption, other: DeviceFlag.rightOption, generic: .maskAlternate)
        case KeyCode.rightOption:
            return side(DeviceFlag.rightOption, other: DeviceFlag.leftOption, generic: .maskAlternate)
        case KeyCode.leftControl:
            return side(DeviceFlag.leftControl, other: DeviceFlag.rightControl, generic: .maskControl)
        case KeyCode.rightControl:
            return side(DeviceFlag.rightControl, other: DeviceFlag.leftControl, generic: .maskControl)
        case KeyCode.function, globeKeyCode:
            return flags.contains(.maskSecondaryFn)
        case KeyCode.capsLock:
            return flags.contains(.maskAlphaShift)
        default:
            // Unknown key code: down if any generic modifier was added compared to the previous event.
            let generic: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift,
                                         .maskSecondaryFn, .maskAlphaShift]
            let now = flags.intersection(generic)
            let before = previous.intersection(generic)
            return !now.subtracting(before).isEmpty
        }
    }
}

/// C callback for the event tap. Captures nothing; the interceptor comes in through `userInfo`
/// (passUnretained: the interceptor invalidates the tap in `stop()` / `deinit`, before it can dangle).
private func keyboardInterceptorTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                            userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let interceptor = Unmanaged<KeyboardInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
    return interceptor.process(type: type, event: event)
}

/// Marker stored in kCGEventSourceUserData of every event skey synthesizes.
public enum SyntheticEventMarker {
    public static let value: Int64 = 0x736B_6579 // "skey"
}
