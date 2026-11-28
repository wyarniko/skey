import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore
import SkeyPlatform

/// What a read of the keyboard focus found (free mode's text-input check). Generic over the element type, so the
/// rule runs in tests without AX.
enum FreeFocus<Element> {
    /// The focused application reports this focused element.
    case element(Element)
    /// The focused application reports no focused element.
    case none
    /// The read failed (no focused application, messaging timeout).
    case unknown
}

/// The reads free mode's text-input check makes; `accessibility` is the real one, tests pass fakes. Called on the
/// check's background queue, never on the main thread.
struct FreeFocusProbe<Element> {
    /// The focused element of the focused application.
    var focusedElement: () -> FreeFocus<Element>
    /// Keyboard focus is in a text input (`FocusedElement.isTextInputFocused`).
    var isTextInputFocused: () -> Bool
    /// The element under `point` (CG global) is `element` or inside it.
    var contains: (_ element: Element, _ point: CGPoint) -> Bool
    /// Two reads name the same element.
    var same: (Element, Element) -> Bool
}

/// `free.exitOnTextInput` (docs/ARCHITECTURE.md, "Free mode"): decides after a left-button release whether that
/// click put keyboard focus into a text input. Focus that already was in a text input before the press does not
/// count unless the click landed in that input, so clicks on a toolbar, a tab, a scroll bar or a title bar of an
/// app whose text view keeps focus (Terminal, Xcode, chat apps) do not end free mode.
///
/// The focus is read when the left button goes down and again `delay` after its release, both on `queue` (serial,
/// never the main thread: AX calls). Other buttons are not checked. Main thread API; completions run on main.
final class FreeTextInputCheck<Element> {
    private let probe: FreeFocusProbe<Element>
    private let queue: DispatchQueue
    private let delay: TimeInterval
    /// Main thread: bumped by every left-button press.
    private var press = 0
    /// `queue` only: the focus read at press `press`.
    private var before: (press: Int, focus: FreeFocus<Element>)?

    init(probe: FreeFocusProbe<Element>, queue: DispatchQueue, delay: TimeInterval) {
        self.probe = probe
        self.queue = queue
        self.delay = delay
    }

    /// A button goes down. For the left button the focus is read now; call it before posting the mouse down, so
    /// the read usually sees the focus from before the click.
    func buttonDown(_ button: MouseButton) {
        guard button == .left else { return }
        press &+= 1
        let id = press
        let probe = self.probe
        queue.async { [weak self] in
            let focus = probe.focusedElement()
            self?.before = (id, focus)
        }
    }

    /// The left button went up at `point`: `completion` runs on main, `delay` later, with whether the click put
    /// focus into a text input (`clickFocusedTextInput`). Other buttons: no check, `completion` is not called.
    func buttonUp(_ button: MouseButton, at point: CGPoint, completion: @escaping (Bool) -> Void) {
        guard button == .left else { return }
        let id = press
        let probe = self.probe
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            var before = FreeFocus<Element>.unknown
            if let read = self?.before, read.press == id { before = read.focus }
            let result = Self.clickFocusedTextInput(before: before, probe: probe, point: point)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// The rule. After the release, focus must be in a text input, and either
    /// - focus moved there with this click: at the press another element (or nothing) had focus, or
    /// - the click landed in it (`point` is on the focused element or inside it): a click into the field that
    ///   already had focus, or a press whose own mouse down moved focus before the first read.
    /// When the focus at the press is unknown, only the second part counts.
    static func clickFocusedTextInput(before: FreeFocus<Element>, probe: FreeFocusProbe<Element>,
                                      point: CGPoint) -> Bool {
        guard probe.isTextInputFocused(), case .element(let now) = probe.focusedElement() else { return false }
        switch before {
        case .element(let previous):
            if !probe.same(previous, now) { return true }
        case .none:
            return true
        case .unknown:
            break
        }
        return probe.contains(now, point)
    }
}

extension FreeFocusProbe where Element == AXUIElement {
    /// Read-only AX queries. The messaging timeout is set on the focused app's elements only, never on the
    /// system-wide element (its timeout is the process-wide default).
    static var accessibility: FreeFocusProbe<AXUIElement> {
        FreeFocusProbe(focusedElement: { FreeAXFocus.focusedElement() },
                       isTextInputFocused: { FocusedElement.isTextInputFocused(timeout: FreeAXFocus.timeout) },
                       contains: { FreeAXFocus.element($0, contains: $1) },
                       same: { CFEqual($0, $1) })
    }
}

/// The AX reads behind `FreeFocusProbe.accessibility`. Any thread (free mode calls them on its focus queue).
enum FreeAXFocus {
    /// AX messaging timeout of every read, seconds.
    static let timeout: Float = 0.15
    /// Ancestors of the hit-tested element compared with the focused element (web text is nested: a text run in
    /// a paragraph in a list in the editable root).
    static let hitTestDepth = 6

    /// The system-wide AXFocusedApplication's AXFocusedUIElement.
    static func focusedElement() -> FreeFocus<AXUIElement> {
        var appValue: AnyObject?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),
                                            kAXFocusedApplicationAttribute as CFString, &appValue) == .success,
              let app = element(appValue) else { return .unknown }
        AXUIElementSetMessagingTimeout(app, timeout)
        var value: AnyObject?
        switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) {
        case .success:
            return element(value).map { .element($0) } ?? .none
        case .noValue, .attributeUnsupported:
            return .none
        default:
            return .unknown
        }
    }

    /// Whether the element of `target`'s application under `point` (CG global) is `target` or one of its
    /// descendants (up to `hitTestDepth` levels up from the hit).
    static func element(_ target: AXUIElement, contains point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(target, &pid) == .success, pid > 0 else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              var current = hit else { return false }
        for level in 0 ... hitTestDepth {
            if CFEqual(current, target) { return true }
            guard level < hitTestDepth else { break }
            AXUIElementSetMessagingTimeout(current, timeout)
            var parent: AnyObject?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let next = element(parent) else { break }
            current = next
        }
        return false
    }

    private static func element(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement) // type checked above
    }
}
