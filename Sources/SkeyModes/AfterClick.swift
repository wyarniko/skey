import AppKit
import ApplicationServices
import Foundation
import SkeyCore
import SkeyPlatform

/// Cursor handling after a click (`config.general.afterClick`), shared by hint, search and grid mode.
/// Runs `delay` after the click so the click events are delivered first, independent of the mode's lifetime.
/// Behavior in docs/ARCHITECTURE.md ("Cursor after a click", "Hide cursor"). Callers apply it to clicks only:
/// not to move or drag actions, not to continuous-grid clicks, not to free mode.
enum AfterClick {
    static let delay: TimeInterval = 0.05
    /// Roles of elements whose menu a click opens; parking the cursor away from them would close it.
    static let menuRoles: Set<String> = ["AXMenuButton", "AXPopUpButton", "AXMenuBarItem", "AXMenuItem"]
    /// Roles that mean "a menu is under the click point" for the hit test of `Step.parkUnlessMenu`: the menu-like
    /// controls, plus an open menu itself (a pop-up button's menu opens over the button).
    static let hitTestMenuRoles: Set<String> = menuRoles.union(["AXMenu"])
    /// How many ancestors of the hit-tested element are checked for a menu role (a menu item's text or image
    /// child can be what the hit test returns).
    static let hitTestAncestorDepth = 2
    /// Below this distance (points) between the cursor's origin and the click point there is nothing to restore.
    static let restoreTolerance: CGFloat = 0.5
    /// Longest wait (seconds) for the hit test of `Step.parkUnlessMenu`. A hit test that has not answered by then
    /// (the app under the point is hung) counts as failed: the cursor is parked and the late answer is ignored.
    static let hitTestTimeout: TimeInterval = 0.25
    /// Runs the hit tests one at a time, so an app that does not answer holds one thread, not one per click.
    static let hitTestQueue = DispatchQueue(label: "dev.skey.after-click.hit-test", qos: .userInitiated)
    /// Messaging timeout (seconds) of the role and parent reads of `rolesAtPoint`, set on each element it reads.
    static let elementTimeout: Float = 0.1

    /// What to do after a click. Pure; see `step(for:origin:clickPoint:targetRole:)`.
    enum Step: Equatable {
        case none
        /// Move the cursor back to this point (where it was before the mode moved it).
        case restore(CGPoint)
        /// `MouseController.parkCursor(near:)` with the click point.
        case park(CGPoint)
        /// The clicked element's role is unknown (grid mode): hit-test the click point first and park only when
        /// no menu-like element is there.
        case parkUnlessMenu(CGPoint)
    }

    /// - `.stay`: nothing.
    /// - `.restore`: back to `origin`, unless the cursor already was at the click point.
    /// - `.hide`: park near the click point; nothing for menu-like `targetRole`s; with no `targetRole`, decide after
    ///   a hit test at the click point.
    static func step(for setting: CursorAfterClick, origin: CGPoint, clickPoint: CGPoint,
                     targetRole: String?) -> Step {
        switch setting {
        case .stay:
            return .none
        case .restore:
            let distance = hypot(origin.x - clickPoint.x, origin.y - clickPoint.y)
            guard distance.isFinite, distance >= restoreTolerance else { return .none }
            return .restore(origin)
        case .hide:
            guard let targetRole else { return .parkUnlessMenu(clickPoint) }
            return menuRoles.contains(targetRole) ? .none : .park(clickPoint)
        }
    }

    /// - origin: where the cursor was before the mode moved it (restore target).
    /// - clickPoint: where the click happened (`.hide` parks the cursor on that point's screen).
    /// - targetRole: AX role of the clicked element when known. `.hide` does nothing for menu-like roles, because
    ///   moving away would close the menu the click just opened. nil (grid mode) → the element under the click
    ///   point is hit-tested (read-only AX, background queue, at most `hitTestTimeout`) before parking.
    /// A restore target that is on no screen any more (display removed meanwhile) is skipped.
    static func apply(_ setting: CursorAfterClick, origin: CGPoint, clickPoint: CGPoint, targetRole: String? = nil,
                      mouse: ModePointer = MouseController.shared) {
        perform(step(for: setting, origin: origin, clickPoint: clickPoint, targetRole: targetRole), mouse: mouse)
    }

    /// Runs `step` after `delay`. Main thread. `roleAtPoint` runs on `hitTestQueue` (background); `isOnScreen` on
    /// main. `.parkUnlessMenu` decides when `roleAtPoint` answers or `hitTestTimeout` after it was due to be asked,
    /// whichever comes first (no answer in time → park, like a failed hit test; a late answer is ignored).
    static func perform(_ step: Step, mouse: ModePointer,
                        roleAtPoint: @escaping (CGPoint) -> [String] = AfterClick.rolesAtPoint,
                        isOnScreen: @escaping (CGPoint) -> Bool = { ScreenGeometry.screen(containing: $0) != nil },
                        hitTestTimeout: TimeInterval = AfterClick.hitTestTimeout,
                        hitTestQueue: DispatchQueue = AfterClick.hitTestQueue) {
        switch step {
        case .none:
            return
        case .restore(let origin):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard isOnScreen(origin) else {
                    Log.modes.debug("After click: restore target is on no screen; cursor left where it clicked")
                    return
                }
                mouse.move(to: origin)
            }
        case .park(let point):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { mouse.parkCursor(near: point) }
        case .parkUnlessMenu(let point):
            let decision = ParkDecision(point: point, mouse: mouse)
            let asked = DispatchTime.now() + delay
            let deadline = asked + max(0, hitTestTimeout)
            hitTestQueue.asyncAfter(deadline: asked) {
                // Queued behind a hit test that did not answer: this click was already decided (parked).
                guard DispatchTime.now() < deadline else { return }
                let roles = roleAtPoint(point)
                DispatchQueue.main.async { decision.decide(roles: roles) }
            }
            DispatchQueue.main.asyncAfter(deadline: deadline) { decision.decide(roles: nil) }
        }
    }

    /// The park-or-not decision of one `.parkUnlessMenu` click, taken once: by the hit test's answer or by its
    /// timeout. Main thread.
    private final class ParkDecision {
        private let point: CGPoint
        private let mouse: ModePointer
        private var decided = false

        init(point: CGPoint, mouse: ModePointer) {
            self.point = point
            self.mouse = mouse
        }

        /// - roles: the hit test's answer; nil when it did not answer within `hitTestTimeout`.
        func decide(roles: [String]?) {
            guard !decided else { return }
            decided = true
            guard let roles else {
                Log.modes.debug("After click: hit test did not answer in time; parking the cursor")
                mouse.parkCursor(near: point)
                return
            }
            if roles.contains(where: { hitTestMenuRoles.contains($0) }) {
                Log.modes.debug("After click: menu under the click point; cursor not parked")
                return
            }
            mouse.parkCursor(near: point)
        }
    }

    /// The AX calls of `rolesAtPoint`, over any element type (tests pass fakes).
    struct HitTestReader<Element> {
        /// The element whose hit test covers every app (`AXUIElementCreateSystemWide()`). Never given a messaging
        /// timeout: the timeout of the system-wide element is the default of every AX call in the process.
        var systemWide: Element
        /// `AXUIElementCopyElementAtPosition`; nil when it fails.
        var elementAtPosition: (_ element: Element, _ point: CGPoint) -> Element?
        /// `AXUIElementSetMessagingTimeout` for this one element.
        var setMessagingTimeout: (_ element: Element, _ seconds: Float) -> Void
        /// `kAXRoleAttribute`; nil when it cannot be read.
        var role: (Element) -> String?
        /// `kAXParentAttribute`; nil at the top or when it cannot be read.
        var parent: (Element) -> Element?
    }

    /// Roles of the element under `point` (CG global) and up to `hitTestAncestorDepth` of its ancestors, innermost
    /// first; empty when the hit test fails. Read-only AX queries. Any thread; can block while the app under the
    /// point does not answer (`perform` stops waiting after `hitTestTimeout`).
    static func rolesAtPoint(_ point: CGPoint) -> [String] {
        roles(at: point, reader: axReader())
    }

    /// `rolesAtPoint` through `reader`. The hit test runs with the process's default messaging timeout (setting one
    /// on the system-wide element would change it for every AX call skey makes, see `AXUIElementSetMessagingTimeout`);
    /// the role and parent reads carry `elementTimeout`, set on each element they read.
    static func roles<Element>(at point: CGPoint, reader: HitTestReader<Element>) -> [String] {
        guard point.x.isFinite, point.y.isFinite,
              var element = reader.elementAtPosition(reader.systemWide, point) else { return [] }
        var roles: [String] = []
        for level in 0 ... hitTestAncestorDepth {
            reader.setMessagingTimeout(element, elementTimeout)
            if let role = reader.role(element) { roles.append(role) }
            guard level < hitTestAncestorDepth, let parent = reader.parent(element) else { break }
            element = parent
        }
        return roles
    }

    private static func axReader() -> HitTestReader<AXUIElement> {
        HitTestReader(
            systemWide: AXUIElementCreateSystemWide(),
            elementAtPosition: { element, point in
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(element, Float(point.x), Float(point.y), &hit) == .success
                else { return nil }
                return hit
            },
            setMessagingTimeout: { element, seconds in AXUIElementSetMessagingTimeout(element, seconds) },
            role: { element in
                var role: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success
                else { return nil }
                return role as? String
            },
            parent: { element in
                var parent: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
                      let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
                return (parent as! AXUIElement) // type checked above
            }
        )
    }
}
