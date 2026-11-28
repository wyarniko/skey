import CoreGraphics
import Foundation

/// The process that owns the Mission Control AX tree.
enum MissionControlHost: Equatable {
    /// macOS 13–26: Dock > AXGroup "mc" > "mc.display" > "mc.windows" / "mc.spaces".
    case dock
    /// macOS 27: com.apple.WindowManager > "mc.display" (thumbnails are direct children with a "wid").
    case windowManager

    var bundleIdentifier: String {
        switch self {
        case .dock: return "com.apple.dock"
        case .windowManager: return "com.apple.WindowManager"
        }
    }

    /// Hosts to try. macOS 13–26 keep the tree in the Dock only (WindowManager has no children there, and the
    /// first AX contact with it alone costs ~50 ms); macOS 27 has it in WindowManager, the Dock as a fallback.
    static func lookupOrder(majorVersion: Int) -> [MissionControlHost] {
        majorVersion >= 27 ? [.windowManager, .dock] : [.dock]
    }
}

/// Parses the Mission Control AX tree (docs/ARCHITECTURE.md, "Mission Control"). Generic over the element type
/// so it can be tested with a fake tree; `MissionControl` runs it on real AX elements.
enum MissionControlTree {
    /// What one batched read of a tree element gives.
    struct Node<Element> {
        var identifier: String?
        var role: String
        var title: String?
        var detail: String?
        /// AXPosition + AXSize, CG global (for WindowManager's Spaces Bar tiles AXPosition is the center).
        var frame: CGRect?
        var children: [Element]
        /// The private "wid" attribute (macOS 27 thumbnails).
        var windowID: CGWindowID?

        init(identifier: String?, role: String, title: String? = nil, detail: String? = nil, frame: CGRect? = nil,
             children: [Element] = [], windowID: CGWindowID? = nil) {
            self.identifier = identifier
            self.role = role
            self.title = title
            self.detail = detail
            self.frame = frame
            self.children = children
            self.windowID = windowID
        }
    }

    struct Item<Element> {
        let element: Element
        let kind: MissionControlTarget.Kind
        let title: String
        let frame: CGRect
    }

    static let root = "mc"
    static let display = "mc.display"
    static let windows = "mc.windows"
    static let spaces = "mc.spaces"
    static let spacesList = "mc.spaces.list"
    static let button = "AXButton"
    static let group = "AXGroup"

    /// The overview's targets: window thumbnails of every display in AX order, then desktop tiles left to right;
    /// nil when the host has no Mission Control tree (not showing). `appChildren` are the host app element's
    /// children. `onScreen` (macOS 27 only): thumbnails whose "wid" is not an on-screen window are dropped (the
    /// tree also lists other Spaces' windows while a full-screen Space is viewed), but only when at least one
    /// thumbnail's "wid" is on screen, the proof that this macOS keeps the real windows on screen during Mission
    /// Control; otherwise, and for thumbnails without a "wid", nothing is dropped. nil = no filter.
    static func parse<Element>(host: MissionControlHost, appChildren: [Element], onScreen: Set<CGWindowID>?,
                               read: (Element) -> Node<Element>?) -> [Item<Element>]? {
        var displays: [(Element, Node<Element>)] = []
        switch host {
        case .dock:
            // On macOS 27 the Dock keeps an empty "mc" stub: only a group with children counts.
            var found = false
            for child in appChildren {
                guard let node = read(child), node.identifier == root, !node.children.isEmpty else { continue }
                found = true
                for d in node.children {
                    if let dn = read(d), dn.identifier == display { displays.append((d, dn)) }
                }
                break
            }
            if !found { return nil }
        case .windowManager:
            for child in appChildren {
                if let node = read(child), node.identifier == display { displays.append((child, node)) }
            }
            if displays.isEmpty { return nil }
        }

        // Thumbnails in tree order, with their "wid" (macOS 27 direct children only) for the on-screen filter.
        var thumbnails: [(item: Item<Element>, windowID: CGWindowID?)] = []
        var tiles: [Item<Element>] = []
        for (_, displayNode) in displays {
            for child in displayNode.children {
                guard let node = read(child) else { continue }
                switch node.identifier {
                case windows?:
                    var found: [Item<Element>] = []
                    for t in node.children { appendThumbnails(t, read: read, depth: 0, into: &found) }
                    thumbnails += found.map { ($0, nil) }
                case spaces?:
                    for s in node.children {
                        guard let list = read(s), list.identifier == spacesList else { continue }
                        for tile in list.children {
                            guard let tn = read(tile), tn.role == button, let frame = tn.frame else { continue }
                            let origin = host == .windowManager
                                ? CGRect(x: frame.minX - frame.width / 2, y: frame.minY - frame.height / 2,
                                         width: frame.width, height: frame.height)
                                : frame
                            tiles.append(Item(element: tile, kind: .space, title: tn.title ?? tn.detail ?? "",
                                              frame: origin))
                        }
                    }
                default:
                    // macOS 27: thumbnails are direct AXButton children whose identifier is not "mc.*".
                    guard host == .windowManager, node.role == button, let frame = node.frame,
                          !(node.identifier ?? "").hasPrefix("mc.") else { continue }
                    thumbnails.append((Item(element: child, kind: .window, title: node.title ?? node.detail ?? "",
                                            frame: frame), node.windowID))
                }
            }
        }
        tiles.sort { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
        return onScreenOnly(thumbnails, onScreen: onScreen) + tiles
    }

    /// The thumbnails whose window ID is in `onScreen`, plus those without one, in order; all of them when
    /// `onScreen` is nil or holds none of their window IDs.
    static func onScreenOnly<T>(_ thumbnails: [(item: T, windowID: CGWindowID?)], onScreen: Set<CGWindowID>?) -> [T] {
        guard let onScreen,
              thumbnails.contains(where: { $0.windowID.map(onScreen.contains) == true }) else {
            return thumbnails.map(\.item)
        }
        return thumbnails.filter { $0.windowID.map(onScreen.contains) ?? true }.map(\.item)
    }

    /// A thumbnail AXButton, or the buttons of a window group (App Exposé groups windows per app).
    private static func appendThumbnails<Element>(_ element: Element, read: (Element) -> Node<Element>?, depth: Int,
                                                  into out: inout [Item<Element>]) {
        guard let node = read(element) else { return }
        if node.role == button, let frame = node.frame {
            out.append(Item(element: element, kind: .window, title: node.title ?? node.detail ?? "", frame: frame))
        } else if node.role == group, depth == 0 {
            for child in node.children { appendThumbnails(child, read: read, depth: depth + 1, into: &out) }
        }
    }

    /// Two reads show the same layout: same number of targets, same kinds, frames within half a point.
    /// Empty reads never count as settled (the tree is still being built).
    static func isSettled(_ a: [(kind: MissionControlTarget.Kind, frame: CGRect)],
                          _ b: [(kind: MissionControlTarget.Kind, frame: CGRect)]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { $0.kind == $1.kind && RectMath.nearlyEqual($0.frame, $1.frame, tolerance: 0.5) }
    }

    /// Reads every `interval` until two consecutive reads are settled, at most `timeout` seconds; returns the
    /// last read (settled or not), or nil as soon as a read is nil.
    static func waitUntilSettled<T>(timeout: TimeInterval, interval: TimeInterval = 0.05, read: () -> [T]?,
                                    layout: (T) -> (kind: MissionControlTarget.Kind, frame: CGRect),
                                    now: () -> TimeInterval, sleep: (TimeInterval) -> Void) -> [T]? {
        let end = now() + max(0, timeout)
        guard var previous = read() else { return nil }
        while now() + interval <= end {
            sleep(interval)
            guard let current = read() else { return nil }
            if isSettled(previous.map(layout), current.map(layout)) { return current }
            previous = current
        }
        return previous
    }
}
