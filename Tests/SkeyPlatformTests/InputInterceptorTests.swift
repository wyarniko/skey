import CoreGraphics
import Foundation
import Testing
import SkeyCore
@testable import SkeyPlatform

/// Drives `KeyboardInterceptor.process` with key events created in memory. No tap is installed and nothing is
/// posted: `postEvent` is replaced by a counter, and the tests that use the Escape alone action also consume the
/// Escape in the handler, so the post path is not even reached. The HID key state and mouse-down time are fakes.
/// Main actor: key text reads TIS.
@Suite @MainActor struct InputInterceptorTests {
    static func key(_ code: UInt16, down: Bool, flags: CGEventFlags = [], repeating: Bool = false,
                    at timestamp: CGEventTimestamp? = nil) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down))
        event.flags = flags
        if repeating { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        if let timestamp { event.timestamp = timestamp }
        return event
    }

    /// Now as a CGEvent timestamp (nanoseconds of uptime, the `ProcessInfo.systemUptime` clock).
    static func now(minus seconds: Double = 0) -> CGEventTimestamp {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - CGEventTimestamp(seconds * 1e9)
    }

    static func seconds(_ timestamp: CGEventTimestamp) -> TimeInterval {
        Double(timestamp) / 1e9
    }

    final class Recorder {
        var events: [KeyEvent] = []
        var disposition: KeyDisposition = .pass
        var posted = 0
        /// The fake HID state of F18.
        var f18Down = true
        var lastPointerDown = -TimeInterval.infinity
    }

    static func interceptor(_ recorder: Recorder) -> KeyboardInterceptor {
        let interceptor = KeyboardInterceptor()
        // Never post anything from a test.
        interceptor.postEvent = { _ in recorder.posted += 1 }
        interceptor.f18KeyState = { recorder.f18Down }
        interceptor.lastPointerDownTime = { recorder.lastPointerDown }
        interceptor.handler = { event in
            recorder.events.append(event)
            return recorder.disposition
        }
        return interceptor
    }

    /// Processes `event`; the flags it reaches the app with, nil when it is swallowed. (The interceptor changes the
    /// event in place and returns it unretained, so the caller's reference keeps it alive.)
    static func passedFlags(_ interceptor: KeyboardInterceptor, _ type: CGEventType, _ event: CGEvent) -> UInt64? {
        guard interceptor.process(type: type, event: event) != nil else { return nil }
        return event.flags.rawValue
    }

    static let hyperBits: UInt64 = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskCommand.rawValue

    // MARK: text and capsLock

    @Test func keyDownCarriesTextAndKeyUpDoesNot() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        #expect(interceptor.process(type: .keyDown, event: try Self.key(KeyCode.space, down: true)) != nil)
        #expect(interceptor.process(type: .keyUp, event: try Self.key(KeyCode.space, down: false)) != nil)
        #expect(interceptor.process(type: .keyDown, event: try Self.key(0x00, down: true)) != nil)
        #expect(recorder.events.map(\.text) == [" ", nil, recorder.events.last?.text])
        // Every layout types something on the A key.
        #expect(recorder.events.last?.text?.isEmpty == false)
    }

    @Test func noTextWithCommandOrControlOrForNonPrintingKeys() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        _ = interceptor.process(type: .keyDown, event: try Self.key(0x00, down: true, flags: .maskCommand))
        _ = interceptor.process(type: .keyDown, event: try Self.key(0x00, down: true, flags: .maskControl))
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.escape, down: true))
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.returnKey, down: true))
        _ = interceptor.process(type: .keyDown, event: try Self.key(0x7A, down: true)) // F1
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.arrowLeft, down: true))
        #expect(recorder.events.count == 6)
        #expect(recorder.events.allSatisfy { $0.text == nil })
    }

    @Test func capsLockFlagIsReported() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        _ = interceptor.process(type: .keyDown, event: try Self.key(0x00, down: true, flags: .maskAlphaShift))
        _ = interceptor.process(type: .keyUp, event: try Self.key(0x00, down: false))
        #expect(recorder.events.map(\.capsLock) == [true, false])
    }

    @Test func mayTypeText() {
        #expect(KeyboardInterceptor.mayTypeText(keyCode: 0x00, modifiers: []))
        #expect(KeyboardInterceptor.mayTypeText(keyCode: 0x00, modifiers: [.shift, .option]))
        #expect(KeyboardInterceptor.mayTypeText(keyCode: KeyCode.space, modifiers: .shift))
        #expect(!KeyboardInterceptor.mayTypeText(keyCode: 0x00, modifiers: .command))
        #expect(!KeyboardInterceptor.mayTypeText(keyCode: 0x00, modifiers: .hyper))
        #expect(!KeyboardInterceptor.mayTypeText(keyCode: KeyCode.tab, modifiers: []))
        #expect(!KeyboardInterceptor.mayTypeText(keyCode: KeyCode.f18, modifiers: []))
        #expect(!KeyboardInterceptor.mayTypeText(keyCode: KeyCode.leftShift, modifiers: []))
    }

    @Test func eventTextComesFromTheEventString() throws {
        let event = try Self.key(0x00, down: true)
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: [UniChar(0x0416)]) // Ж
        #expect(KeyboardInterceptor.eventText(event) == "Ж")
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: [UniChar(0x0D)])
        #expect(KeyboardInterceptor.eventText(event) == nil)
    }

    // MARK: pass / consume rules

    @Test func consumedKeyDownSwallowsItsKeyUp() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        recorder.disposition = .consume
        #expect(interceptor.process(type: .keyDown, event: try Self.key(0x26, down: true)) == nil)
        recorder.disposition = .pass
        #expect(interceptor.process(type: .keyDown, event: try Self.key(0x26, down: true, repeating: true)) == nil)
        #expect(interceptor.process(type: .keyUp, event: try Self.key(0x26, down: false)) == nil)
        #expect(interceptor.process(type: .keyUp, event: try Self.key(0x26, down: false)) != nil)
        #expect(recorder.events.count == 4)
    }

    @Test func skeysOwnEventsAreIgnored() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        let event = try Self.key(KeyCode.escape, down: true)
        event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
        recorder.disposition = .consume
        #expect(interceptor.process(type: .keyDown, event: event) != nil)
        #expect(recorder.events.isEmpty)
    }

    @Test func flagsChangedAlwaysPasses() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        recorder.disposition = .consume
        let event = try Self.key(KeyCode.leftShift, down: true, flags: CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02))
        #expect(interceptor.process(type: .flagsChanged, event: event) != nil)
        #expect(recorder.events.first?.isModifierKey == true)
        #expect(recorder.events.first?.phase == .down)
    }

    // MARK: Hyperkey

    @Test func f18IsSwallowedWhileTheHyperkeyIsOn() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        interceptor.hyperkey = .init(aloneAction: .nothing, tapThreshold: 0.25)
        #expect(interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true)) == nil)
        #expect(interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true, repeating: true)) == nil)
        #expect(interceptor.process(type: .keyUp, event: try Self.key(KeyCode.f18, down: false)) == nil)
        #expect(recorder.events.isEmpty)
        interceptor.hyperkey = nil
    }

    @Test func f18IsAnOrdinaryKeyWhileTheHyperkeyIsOff() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        #expect(interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true)) != nil)
        #expect(recorder.events.map(\.keyCode) == [KeyCode.f18])
    }

    @Test func capsLockEventWhileTheHyperkeyIsOnIsReported() async throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        var reports = 0
        interceptor.onCapsLockWhileHyperkey = { reports += 1 }
        interceptor.hyperkey = .init(aloneAction: .nothing, tapThreshold: 0.25)
        let caps = try Self.key(KeyCode.capsLock, down: true, flags: .maskAlphaShift)
        #expect(interceptor.process(type: .flagsChanged, event: caps) != nil)
        // Delivered asynchronously on the main queue.
        for _ in 0..<50 where reports == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
        #expect(reports == 1)
        interceptor.hyperkey = nil
    }

    /// The HID key state is the state now: an event that waited in the queue while F18 went up meanwhile still
    /// belongs to the hold (F18's key up comes after it).
    @Test func missedKeyUpGuardIgnoresQueuedEvents() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        interceptor.hyperkey = .init(aloneAction: .nothing, tapThreshold: 0.25)
        #expect(interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true, at: Self.now(minus: 0.3))) == nil)
        recorder.f18Down = false // Caps Lock is up, its key up still queued
        let queued = try #require(Self.passedFlags(interceptor, .keyDown, try Self.key(KeyCode.j, down: true, at: Self.now(minus: 0.2))))
        #expect(queued & Self.hyperBits == Self.hyperBits)
        #expect(recorder.events.last?.modifiers == .hyper)
        // Its key up arrives: the hold ends normally.
        #expect(interceptor.process(type: .keyUp, event: try Self.key(KeyCode.f18, down: false, at: Self.now(minus: 0.1))) == nil)
        let after = try #require(Self.passedFlags(interceptor, .keyDown, try Self.key(KeyCode.k, down: true, at: Self.now())))
        #expect(after & Self.hyperBits == 0)
        interceptor.hyperkey = nil
    }

    /// A fresh event while the HID state says F18 is up: its key up was lost (Secure Input), so Hyper ends.
    @Test func missedKeyUpGuardResetsOnAFreshEvent() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        interceptor.hyperkey = .init(aloneAction: .nothing, tapThreshold: 0.25)
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true, at: Self.now(minus: 1)))
        let held = try #require(Self.passedFlags(interceptor, .keyDown, try Self.key(KeyCode.j, down: true, at: Self.now())))
        #expect(held & Self.hyperBits == Self.hyperBits)
        recorder.f18Down = false
        let fresh = try #require(Self.passedFlags(interceptor, .keyDown, try Self.key(KeyCode.k, down: true, at: Self.now())))
        #expect(fresh & Self.hyperBits == 0)
        #expect(recorder.events.last?.modifiers == [])
        // Without a usable event time the state is not trusted either way: the hold goes on.
        recorder.f18Down = true
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true, at: Self.now()))
        recorder.f18Down = false
        let untimed = try #require(Self.passedFlags(interceptor, .keyDown, try Self.key(KeyCode.l, down: true, at: 0)))
        #expect(untimed & Self.hyperBits == Self.hyperBits)
        interceptor.hyperkey = nil
    }

    @Test func keyStateAppliesOnlyToRecentEvents() {
        #expect(KeyboardInterceptor.keyStateApplies(toEventAge: 0))
        #expect(KeyboardInterceptor.keyStateApplies(toEventAge: KeyboardInterceptor.maxKeyStateEventAge))
        #expect(!KeyboardInterceptor.keyStateApplies(toEventAge: 0.1))
        #expect(!KeyboardInterceptor.keyStateApplies(toEventAge: nil))
    }

    /// flagsChanged events reach the app with their own flags (nothing could take Hyper back after F18's swallowed
    /// key up); the handler still sees Hyper on them, and key events still carry it.
    @Test func modifierEventsKeepTheirFlagsWhileHyperIsHeld() throws {
        let recorder = Recorder()
        let interceptor = Self.interceptor(recorder)
        interceptor.hyperkey = .init(aloneAction: .nothing, tapThreshold: 0.25)
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true))
        let shiftFlags = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02)
        let shiftDown = try #require(Self.passedFlags(interceptor, .flagsChanged, try Self.key(KeyCode.leftShift, down: true, flags: shiftFlags)))
        #expect(shiftDown & Self.hyperBits == 0)
        #expect(shiftDown & CGEventFlags.maskShift.rawValue != 0)
        #expect(recorder.events.last?.modifiers == .hyper)
        #expect(recorder.events.last?.phase == .down)
        let shiftUp = try #require(Self.passedFlags(interceptor, .flagsChanged, try Self.key(KeyCode.leftShift, down: false)))
        #expect(shiftUp & (Self.hyperBits | CGEventFlags.maskShift.rawValue) == 0)
        #expect(recorder.events.last?.phase == .up)
        #expect(recorder.events.last?.modifiers == .hyper)
        let k = try #require(Self.passedFlags(interceptor, .keyDown, try Self.key(KeyCode.k, down: true)))
        #expect(k & KeyboardInterceptor.hyperFlagMask == KeyboardInterceptor.hyperFlagMask)
        interceptor.hyperkey = nil
    }

    /// Caps Lock held for a click and released quickly sends no Escape.
    @Test func clickDuringThePressSendsNoEscape() throws {
        let recorder = Recorder()
        recorder.disposition = .consume // the handler takes the Escape, so nothing would be posted anyway
        let interceptor = Self.interceptor(recorder)
        interceptor.hyperkey = .init(aloneAction: .escape, tapThreshold: 10)

        let down = Self.now(minus: 0.1)
        recorder.lastPointerDown = Self.seconds(down) + 0.01
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true, at: down))
        _ = interceptor.process(type: .keyUp, event: try Self.key(KeyCode.f18, down: false, at: Self.now()))
        #expect(recorder.events.isEmpty)

        // A click before the press does not count: a tap.
        let again = Self.now(minus: 0.05)
        recorder.lastPointerDown = Self.seconds(again) - 1
        _ = interceptor.process(type: .keyDown, event: try Self.key(KeyCode.f18, down: true, at: again))
        _ = interceptor.process(type: .keyUp, event: try Self.key(KeyCode.f18, down: false, at: Self.now()))
        #expect(recorder.events.map(\.keyCode) == [KeyCode.escape, KeyCode.escape])
        #expect(recorder.events.map(\.phase) == [.down, .up])
        #expect(recorder.posted == 0)
        interceptor.hyperkey = nil
    }

    @Test func lastPointerDownTime() {
        let since: (CGEventType) -> CFTimeInterval = { type in
            switch type {
            case .leftMouseDown: return 50
            case .rightMouseDown: return 2
            default: return 1000
            }
        }
        #expect(KeyboardInterceptor.lastPointerDownTime(now: 100, secondsSince: since) == 98)
        #expect(KeyboardInterceptor.lastPointerDownTime(now: 100) { _ in .nan } == -.infinity)
        #expect(KeyboardInterceptor.lastPointerDownTime(now: 100) { $0 == .leftMouseDown ? -1 : .infinity } == -.infinity)
        // The real query (read-only): never in the future.
        #expect(KeyboardInterceptor.hidLastPointerDownTime() <= ProcessInfo.processInfo.systemUptime + 0.001)
    }

    @Test func hyperFlagArithmetic() {
        #expect(KeyboardInterceptor.hyperFlagMask == 0x1E_002B)
        let added = KeyboardInterceptor.addingHyper(to: [])
        #expect(added.contains([.maskControl, .maskAlternate, .maskShift, .maskCommand]))
        #expect(KeyboardInterceptor.modifiers(from: added) == .hyper)
        // Device bits of the left keys, so side-aware readers see a left-hand chord.
        #expect(added.rawValue & 0xFF == 0x2B)
        // Other bits survive: fn, keypad, Caps Lock, right-side device bits.
        let other = CGEventFlags(rawValue: CGEventFlags.maskSecondaryFn.rawValue | CGEventFlags.maskNumericPad.rawValue
                                 | CGEventFlags.maskAlphaShift.rawValue | 0x10)
        #expect(KeyboardInterceptor.addingHyper(to: other).rawValue == other.rawValue | 0x1E_002B)
        #expect(KeyboardInterceptor.addingHyper(to: added) == added)
    }

    @Test func escapeFlagsKeepOnlyHeldModifiers() {
        let f18Flags = CGEventFlags(rawValue: CGEventFlags.maskSecondaryFn.rawValue | CGEventFlags.maskNonCoalesced.rawValue)
        #expect(KeyboardInterceptor.escapeFlags(from: f18Flags, fnHeld: false) == [])
        #expect(KeyboardInterceptor.escapeFlags(from: f18Flags, fnHeld: true) == .maskSecondaryFn)
        let shift = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02 | CGEventFlags.maskNonCoalesced.rawValue)
        #expect(KeyboardInterceptor.escapeFlags(from: shift, fnHeld: false).rawValue
                == CGEventFlags.maskShift.rawValue | 0x02)
    }

    /// The modifier phase comes from the physical flags, so releasing left ⌘ while Hyper (which sets the left ⌘
    /// device bit) is held still reads as a release.
    @Test func modifierPhaseUsesDeviceBits() {
        let hyperOnly = KeyboardInterceptor.addingHyper(to: [])
        #expect(KeyboardInterceptor.modifierIsDown(keyCode: KeyCode.leftCommand, flags: hyperOnly, previous: []))
        #expect(!KeyboardInterceptor.modifierIsDown(keyCode: KeyCode.leftCommand, flags: [], previous: hyperOnly))
    }
}

@Suite struct HeldModifierKeysTests {
    @Test func sideBitsGiveTheHeldKeys() {
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10 // right ⌘
            | CGEventFlags.maskAlternate.rawValue | 0x20) // left ⌥
        #expect(KeyboardInterceptor.heldModifierKeys(flags: flags) == [KeyCode.rightCommand, KeyCode.leftOption])
    }

    @Test func noModifiersNoKeys() {
        #expect(KeyboardInterceptor.heldModifierKeys(flags: []).isEmpty)
    }

    @Test func genericFlagWithoutSideBitsCountsAsBothSides() {
        #expect(KeyboardInterceptor.heldModifierKeys(flags: .maskShift) == [KeyCode.leftShift, KeyCode.rightShift])
    }
}
