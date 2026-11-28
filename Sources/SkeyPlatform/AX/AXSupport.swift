import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Internal helpers shared by AccessibilityScanner and ScrollAreaFinder: batched attribute reads,
// CF value decoding, screen and window geometry. Everything here is safe to call off the main thread.

/// Accessibility attribute, role and action names as plain strings (the kAX* constants import as String).
enum AXName {
    // Attributes
    static let role = "AXRole"
    static let subrole = "AXSubrole"
    static let position = "AXPosition"
    static let size = "AXSize"
    static let enabled = "AXEnabled"
    static let title = "AXTitle"
    static let description = "AXDescription"
    static let value = "AXValue"
    static let placeholder = "AXPlaceholderValue"
    static let help = "AXHelp"
    static let children = "AXChildren"
    static let selected = "AXSelected"
    static let minimized = "AXMinimized"
    static let modal = "AXModal"
    static let parent = "AXParent"
    static let windows = "AXWindows"
    static let focusedWindow = "AXFocusedWindow"
    static let mainWindow = "AXMainWindow"
    static let menuBar = "AXMenuBar"
    static let visibleRows = "AXVisibleRows"
    static let visibleChildren = "AXVisibleChildren"
    static let header = "AXHeader"
    static let manualAccessibility = "AXManualAccessibility"
    static let titleUIElement = "AXTitleUIElement"
    static let identifier = "AXIdentifier"
    static let focusedUIElement = "AXFocusedUIElement"
    static let focusedApplication = "AXFocusedApplication"
    static let main = "AXMain"
    static let frontmost = "AXFrontmost"
    static let editableAncestor = "AXEditableAncestor"
    static let enhancedUserInterface = "AXEnhancedUserInterface"

    // Actions
    static let press = "AXPress"
    static let raise = "AXRaise"

    // Roles
    static let window = "AXWindow"
    static let sheet = "AXSheet"
    static let popover = "AXPopover"
    static let menu = "AXMenu"
    static let menuItem = "AXMenuItem"
    static let menuBarItem = "AXMenuBarItem"
    static let webArea = "AXWebArea"
    static let scrollArea = "AXScrollArea"
    static let row = "AXRow"
    static let outline = "AXOutline"
    static let textArea = "AXTextArea"
    static let textField = "AXTextField"
    static let comboBox = "AXComboBox"
    static let button = "AXButton"
    static let radioButton = "AXRadioButton"
    static let staticText = "AXStaticText"
    static let application = "AXApplication"

    // Subroles
    static let searchField = "AXSearchField"
    static let secureTextField = "AXSecureTextField"
    static let tabButton = "AXTabButton"
    static let standardWindow = "AXStandardWindow"
    static let dialog = "AXDialog"
}

/// Attributes of one element, decoded from a single batched read.
struct AXNode {
    var role = ""
    var subrole: String?
    /// AXPosition + AXSize when both exist and the size is positive; nil otherwise.
    var frame: CGRect?
    var enabled: Bool?
    var title: String?
    var detail: String?
    var children: [AXUIElement] = []
    var selected: Bool?
    var minimized: Bool?
    /// AXModal (windows only): an app-modal panel or alert blocks every other window of the app.
    var modal: Bool?
}

enum AXRead {
    /// Per-call timeout for every element we talk to, so a hung app cannot stall a scan for the
    /// system default of several seconds.
    static let messagingTimeout: Float = 0.25

    private static let nodeNames: [String] = [
        AXName.role, AXName.subrole, AXName.position, AXName.size, AXName.enabled,
        AXName.title, AXName.description, AXName.children,
    ]
    private static let nodeCF = nodeNames as CFArray
    private static let menuNodeCF = (nodeNames + [AXName.selected]) as CFArray
    private static let windowNames: [String] = [
        AXName.role, AXName.subrole, AXName.position, AXName.size, AXName.minimized,
        AXName.children, AXName.title, AXName.modal,
    ]
    private static let windowCF = windowNames as CFArray

    /// Batched read of role, subrole, frame, enabled, title, description, children (+ selected).
    static func node(_ element: AXUIElement, includeSelected: Bool = false) -> AXNode? {
        let names = includeSelected ? menuNodeCF : nodeCF
        guard let v = values(element, names, count: includeSelected ? 9 : 8) else { return nil }
        var n = AXNode()
        n.role = string(v[0]) ?? ""
        n.subrole = string(v[1])
        n.frame = frame(position: v[2], size: v[3])
        n.enabled = bool(v[4])
        n.title = text(v[5])
        n.detail = text(v[6])
        n.children = elements(v[7])
        if includeSelected { n.selected = bool(v[8]) }
        return n
    }

    /// Batched read for window elements (adds AXMinimized and AXModal).
    static func window(_ element: AXUIElement) -> AXNode? {
        guard let v = values(element, windowCF, count: 8) else { return nil }
        var n = AXNode()
        n.role = string(v[0]) ?? ""
        n.subrole = string(v[1])
        n.frame = frame(position: v[2], size: v[3])
        n.minimized = bool(v[4])
        n.children = elements(v[5])
        n.title = text(v[6])
        n.modal = bool(v[7])
        return n
    }

    /// AXUIElementCopyMultipleAttributeValues; missing attributes (kAXValueAXErrorType) become nil.
    /// Falls back to one-by-one reads for apps that reject the batched call.
    static func values(_ element: AXUIElement, _ names: CFArray, count: Int,
                       timeout: Float = messagingTimeout) -> [AnyObject?]? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var raw: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        if err == .success, let raw {
            let n = CFArrayGetCount(raw)
            var out = [AnyObject?](repeating: nil, count: count)
            for i in 0..<min(n, count) {
                guard let p = CFArrayGetValueAtIndex(raw, i) else { continue }
                let obj = Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue()
                out[i] = isAXError(obj) ? nil : obj
            }
            return out
        }
        switch err {
        case .invalidUIElement, .cannotComplete, .apiDisabled, .notificationUnsupported:
            return nil
        default:
            // Rare: the app does not implement the batched message. Read attributes individually.
            var out = [AnyObject?](repeating: nil, count: count)
            var anySuccess = false
            for i in 0..<min(CFArrayGetCount(names), count) {
                guard let p = CFArrayGetValueAtIndex(names, i) else { continue }
                let name = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue()
                var value: AnyObject?
                let e = AXUIElementCopyAttributeValue(element, name, &value)
                if e == .success { out[i] = value; anySuccess = true }
                if e == .invalidUIElement || e == .cannotComplete { return nil }
            }
            return anySuccess ? out : nil
        }
    }

    static func attribute(_ element: AXUIElement, _ name: String, timeout: Float = messagingTimeout) -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func hasPressAction(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let names else { return false }
        for i in 0..<CFArrayGetCount(names) {
            guard let p = CFArrayGetValueAtIndex(names, i) else { continue }
            let name = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
            if name == AXName.press { return true }
        }
        return false
    }

    // MARK: - Decoding

    static func isAXError(_ obj: AnyObject) -> Bool {
        guard CFGetTypeID(obj) == AXValueGetTypeID() else { return false }
        return AXValueGetType(unsafeBitCast(obj, to: AXValue.self)) == .axError
    }

    static func string(_ v: AnyObject?) -> String? {
        guard let v, CFGetTypeID(v) == CFStringGetTypeID() else { return nil }
        return unsafeBitCast(v, to: CFString.self) as String
    }

    /// Non-empty, single-line, trimmed, at most 120 characters.
    static func text(_ v: AnyObject?) -> String? {
        guard let s = string(v) else { return nil }
        return cleanText(s)
    }

    static func cleanText(_ s: String) -> String? {
        if s.isEmpty { return nil }
        var t = s.count > 400 ? String(s.prefix(400)) : s
        if t.contains(where: { $0.isNewline }) {
            t = t.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        return t.count > 120 ? String(t.prefix(119)) + "…" : t
    }

    static func bool(_ v: AnyObject?) -> Bool? {
        guard let v else { return nil }
        let type = CFGetTypeID(v)
        if type == CFBooleanGetTypeID() { return CFBooleanGetValue(unsafeBitCast(v, to: CFBoolean.self)) }
        if type == CFNumberGetTypeID() {
            var i: Int64 = 0
            CFNumberGetValue(unsafeBitCast(v, to: CFNumber.self), .sInt64Type, &i)
            return i != 0
        }
        return nil
    }

    static func point(_ v: AnyObject?) -> CGPoint? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        let value = unsafeBitCast(v, to: AXValue.self)
        guard AXValueGetType(value) == .cgPoint else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &p) ? p : nil
    }

    static func size(_ v: AnyObject?) -> CGSize? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        let value = unsafeBitCast(v, to: AXValue.self)
        guard AXValueGetType(value) == .cgSize else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(value, .cgSize, &s) ? s : nil
    }

    static func frame(position: AnyObject?, size sizeValue: AnyObject?) -> CGRect? {
        guard let p = point(position), let s = size(sizeValue) else { return nil }
        guard s.width > 0, s.height > 0, p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite,
              abs(p.x) < 1e6, abs(p.y) < 1e6, s.width < 1e6, s.height < 1e6 else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func element(_ v: AnyObject?) -> AXUIElement? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(v, to: AXUIElement.self)
    }

    static func elements(_ v: AnyObject?) -> [AXUIElement] {
        guard let v, CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
        let array = unsafeBitCast(v, to: CFArray.self)
        let n = CFArrayGetCount(array)
        if n == 0 { return [] }
        let axType = AXUIElementGetTypeID()
        var out: [AXUIElement] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            guard let p = CFArrayGetValueAtIndex(array, i) else { continue }
            let obj = Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue()
            if CFGetTypeID(obj) == axType { out.append(unsafeBitCast(obj, to: AXUIElement.self)) }
        }
        return out
    }
}

// MARK: - Geometry

enum RectMath {
    static func area(_ r: CGRect) -> CGFloat {
        r.isNull || r.isEmpty ? 0 : r.width * r.height
    }

    /// Intersection area divided by the larger of the two areas: > 0.9 means "nearly the same rect".
    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = area(a.intersection(b))
        if inter <= 0 { return 0 }
        let larger = max(area(a), area(b))
        return larger > 0 ? inter / larger : 0
    }

    /// The rects share an area of positive width and height (touching edges do not count).
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > 0 && i.height > 0
    }

    static func nearlyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

/// Frames of the active displays in CG global coordinates (origin top-left of the primary display).
struct ScreenSpace {
    let frames: [CGRect]
    /// Bounding box of all screens.
    let bounds: CGRect

    init(frames: [CGRect]) {
        self.frames = frames
        bounds = frames.reduce(CGRect.null) { $0.union($1) }
    }

    /// CGDisplayBounds is already in CG global points and thread-safe. Falls back to NSScreen
    /// (converted with y = primaryHeight - maxY) when CoreGraphics reports no display.
    static func current() -> ScreenSpace {
        var count: UInt32 = 0
        var frames: [CGRect] = []
        if CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 {
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            if CGGetActiveDisplayList(count, &ids, &count) == .success {
                frames = ids.prefix(Int(count)).map { CGDisplayBounds($0) }.filter { $0.width > 0 && $0.height > 0 }
            }
        }
        if frames.isEmpty, Thread.isMainThread {
            let screens = NSScreen.screens
            if let primary = screens.first {
                let h = primary.frame.maxY
                frames = screens.map {
                    CGRect(x: $0.frame.minX, y: h - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
                }
            }
        }
        if frames.isEmpty { frames = [CGRect(x: 0, y: 0, width: 100_000, height: 100_000)] }
        return ScreenSpace(frames: frames)
    }

    func intersects(_ r: CGRect) -> Bool {
        frames.contains { $0.intersects(r) }
    }

    /// `r` clipped to the screen it overlaps most (so its center lands on a real screen); nil when
    /// it is on no screen.
    func clip(_ r: CGRect) -> CGRect? {
        var best: CGRect?
        var bestArea: CGFloat = 0
        for f in frames {
            let i = f.intersection(r)
            let a = RectMath.area(i)
            if a > bestArea { bestArea = a; best = i }
        }
        return best
    }
}

/// One on-screen window as the window server reports it.
struct ServerWindow {
    let pid: pid_t
    /// CGWindowLevel: 0 normal windows, 3 floating panels, 8 modal panels, 20 Dock, 24 menu bar,
    /// 101 pop-up menus; negative for the desktop.
    let layer: Int
    let alpha: Double
    /// CG global coordinates.
    let frame: CGRect
}

/// What the window server knows about windows: which are really on screen (current Space, not hidden)
/// and their z-order.
enum WindowServer {
    /// Windows of every process that are on screen on the current Space (desktop elements excluded),
    /// front to back; nil when the window server could not be asked.
    static func onScreenWindows() -> [ServerWindow]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var windows: [ServerWindow] = []
        windows.reserveCapacity(list.count)
        for info in list {
            guard let owner = info[kCGWindowOwnerPID as String] as? Int,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.width > 0, rect.height > 0 else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            windows.append(ServerWindow(pid: pid_t(truncatingIfNeeded: owner), layer: layer, alpha: alpha, frame: rect))
        }
        return windows
    }

    /// Frames (CG global) of the process's visible windows on the current Space, front to back;
    /// nil when the window server could not be asked.
    static func onScreenWindowFrames(pid: pid_t) -> [CGRect]? {
        onScreenWindows()?.filter { $0.pid == pid && $0.alpha > 0 }.map(\.frame)
    }

    /// Index in `frames` (window server frames of one process) of the window whose AX frame is `frame`:
    /// nearly the same rect, else more than 97 % overlap. Indices in `excluding` (windows already
    /// matched to another AX window) are skipped, so two windows with the same frame get distinct ones.
    static func match(_ frame: CGRect, in frames: [CGRect], excluding: Set<Int> = []) -> Int? {
        frames.indices.first { !excluding.contains($0) && RectMath.nearlyEqual(frames[$0], frame, tolerance: 3) }
            ?? frames.indices.first { !excluding.contains($0) && RectMath.overlap(frames[$0], frame) > 0.97 }
    }

    /// Looser `match` for a focused window whose AX frame lags behind its real one (moving, resizing):
    /// the frame with the largest overlap, if that is more than half of the larger of the two rects.
    static func looseMatch(_ frame: CGRect, in frames: [CGRect], excluding: Set<Int> = []) -> Int? {
        var best: Int?
        var bestOverlap: CGFloat = 0.5
        for i in frames.indices where !excluding.contains(i) {
            let o = RectMath.overlap(frames[i], frame)
            if o > bestOverlap { bestOverlap = o; best = i }
        }
        return best
    }
}

/// Monotonic clock in seconds.
@inline(__always) func axNow() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

/// Thread-safe counter used to cancel scans: a scan is current while the counter still holds the
/// value it was started with.
final class GenerationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }

    var current: Int {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}
