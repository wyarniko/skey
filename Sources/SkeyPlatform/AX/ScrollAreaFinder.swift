import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore

/// A scrollable region on screen.
public struct ScrollArea: @unchecked Sendable {
    /// The AXScrollArea (or AXWebArea / window) element; nil for a synthesized fallback.
    public let element: AXUIElement?
    /// Visible frame, CG global coordinates.
    public let frame: CGRect

    public init(element: AXUIElement?, frame: CGRect) {
        self.element = element
        self.frame = frame
    }

    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

/// Finds scroll areas in the frontmost app's focused window.
///
/// Collects AXScrollArea elements (and AXWebArea elements not inside an AXScrollArea), keeps those whose
/// visible frame is at least 40×40 pt, drops areas fully contained in a larger area with nearly the same
/// frame (> 90 % overlap), sorts by visible area descending, and caps the list at 9 (digits 1-9).
/// If nothing is found, returns one fallback area: the focused window's frame (element = window).
/// If there is no on-screen window (none at all, or only windows on other Spaces), returns [].
/// Background queue; `completion` on main.
public final class ScrollAreaFinder {
    private let queue = DispatchQueue(label: "dev.skey.ax.scroll-areas", qos: .userInteractive)

    public init() {}

    /// `pid` nil → frontmost application.
    public func findScrollAreas(pid: pid_t? = nil, timeout: TimeInterval = 0.5,
                                completion: @escaping ([ScrollArea]) -> Void) {
        guard let pid = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        let screens = ScreenSpace.current()
        queue.async {
            let started = axNow()
            let areas = ScrollAreaWalker(pid: pid, timeout: timeout, screens: screens).run()
            Log.ax.debug("scroll areas pid \(pid): \(areas.count) in \(Int((axNow() - started) * 1000)) ms")
            DispatchQueue.main.async { completion(areas) }
        }
    }
}

/// Synchronous search for scroll areas in one app's focused window (runs on the finder's queue).
final class ScrollAreaWalker {
    private struct Item {
        let element: AXUIElement
        let clip: CGRect
        let insideScrollArea: Bool
        let depth: Int
    }

    private static let minSide: CGFloat = 40
    private static let maxAreas = 9
    private static let maxNodes = 4000
    private static let maxDepth = 80
    /// Subtrees that never contain scroll areas worth listing (rows, cells, controls), or are too
    /// expensive to search (web content: Chromium and WebKit expose inner scrollers as plain groups).
    private static let skipRoles: Set<String> = [
        "AXWebArea", "AXTable", "AXOutline", "AXList", "AXRow", "AXCell", "AXColumn", "AXScrollBar",
        "AXStaticText", "AXImage", "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXTextField", "AXComboBox", "AXSlider", "AXIncrementor", "AXDisclosureTriangle", "AXValueIndicator",
        "AXLink", "AXMenu", "AXMenuItem", "AXSplitter", "AXProgressIndicator", "AXBusyIndicator",
        "AXLevelIndicator", "AXColorWell", "AXHandle", "AXGrowArea",
    ]

    private let pid: pid_t
    private let screens: ScreenSpace
    private let deadline: TimeInterval

    init(pid: pid_t, timeout: TimeInterval, screens: ScreenSpace) {
        self.pid = pid
        self.screens = screens
        let budget = timeout.isFinite && timeout > 0 ? timeout : 0.5
        deadline = axNow() + max(0.05, budget)
    }

    func run() -> [ScrollArea] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXRead.messagingTimeout)
        guard let (window, windowNode, windowFrame) = focusedWindow(app) else { return [] }
        guard let windowVisible = screens.clip(windowFrame) else { return [] }

        var areas: [ScrollArea] = []
        var stack: [Item] = windowNode.children.reversed().map {
            Item(element: $0, clip: windowVisible, insideScrollArea: false, depth: 1)
        }
        var visited = 0
        while let item = stack.popLast() {
            if visited >= Self.maxNodes || axNow() >= deadline { break }
            guard let node = AXRead.node(item.element) else { continue }
            visited += 1
            // Same pruning as the hint scanner: a framed node outside the clip loses its subtree; only
            // scroll areas and web areas clip their descendants.
            var visibleOwn: CGRect?
            if let frame = node.frame {
                let v = frame.intersection(item.clip)
                if v.isNull || v.width < 1 || v.height < 1 { continue }
                visibleOwn = v
            }
            var clip = item.clip
            var inside = item.insideScrollArea
            let isScrollArea = node.role == AXName.scrollArea
            let isArea = isScrollArea || (node.role == AXName.webArea && !inside)
            if isArea, let own = visibleOwn {
                if let visible = screens.clip(own), visible.width >= Self.minSide, visible.height >= Self.minSide {
                    areas.append(ScrollArea(element: item.element, frame: visible))
                }
                clip = own
            }
            if isScrollArea { inside = true }
            if item.depth >= Self.maxDepth || Self.skipRoles.contains(node.role) { continue }
            for child in node.children.reversed() {
                stack.append(Item(element: child, clip: clip, insideScrollArea: inside, depth: item.depth + 1))
            }
        }

        let result = Self.select(areas)
        if result.isEmpty { return [ScrollArea(element: window, frame: windowVisible)] }
        return result
    }

    /// Largest first; an area nearly identical (> 90 % overlap) to a larger one is dropped; at most 9.
    static func select(_ areas: [ScrollArea]) -> [ScrollArea] {
        let sorted = areas.enumerated().sorted { a, b in
            let aa = RectMath.area(a.element.frame), ab = RectMath.area(b.element.frame)
            return aa != ab ? aa > ab : a.offset < b.offset
        }.map(\.element)
        var kept: [ScrollArea] = []
        for area in sorted {
            if kept.contains(where: { RectMath.overlap($0.frame, area.frame) > 0.9 }) { continue }
            kept.append(area)
            if kept.count == maxAreas { break }
        }
        return kept
    }

    /// The focused window, else the main window, else the first window, that is on screen. AXFocusedWindow
    /// and AXMainWindow can be windows on another Space: like the hint scanner, a window counts only when
    /// the window server lists a matching on-screen window of the app.
    private func focusedWindow(_ app: AXUIElement) -> (AXUIElement, AXNode, CGRect)? {
        let names = [AXName.focusedWindow, AXName.mainWindow, AXName.windows] as CFArray
        guard let v = AXRead.values(app, names, count: 3) else { return nil }
        var candidates: [AXUIElement] = []
        if let focused = AXRead.element(v[0]) { candidates.append(focused) }
        if let main = AXRead.element(v[1]) { candidates.append(main) }
        candidates += AXRead.elements(v[2])
        let serverFrames = WindowServer.onScreenWindowFrames(pid: pid)
        var tried: [AXUIElement] = []
        for element in candidates {
            if tried.contains(where: { CFEqual($0, element) }) { continue }
            tried.append(element)
            guard let node = AXRead.window(element), node.minimized != true,
                  let frame = node.frame, screens.intersects(frame) else { continue }
            guard node.role == AXName.window || node.role == AXName.popover else { continue }
            if let serverFrames, WindowServer.match(frame, in: serverFrames) == nil,
               WindowServer.looseMatch(frame, in: serverFrames) == nil { continue }  // other Space, hidden
            return (element, node, frame)
        }
        return nil
    }
}
