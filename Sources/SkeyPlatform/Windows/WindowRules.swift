import CoreGraphics
import Foundation

/// One entry of `CGWindowListCopyWindowInfo`, as the window switcher needs it.
struct CGWindowEntry: Equatable {
    let windowID: CGWindowID
    let pid: pid_t
    /// kCGWindowOwnerName (the process name; never kCGWindowName, which needs Screen Recording).
    let ownerName: String
    /// CGWindowLevel: 0 = normal windows.
    let layer: Int
    let alpha: Double
    /// CG global coordinates.
    let frame: CGRect
}

/// What `WindowCatalog` read from one AX window of an app.
struct AXWindowRecord<Element> {
    let element: Element
    /// From `_AXUIElementGetWindow`; nil when the private function is missing or failed for this element.
    let windowID: CGWindowID?
    let role: String
    let subrole: String?
    let title: String?
    /// AXPosition + AXSize, CG global.
    let frame: CGRect?
    let minimized: Bool
}

/// The pure rules of the window switcher's listing (docs/ARCHITECTURE.md, "Window switcher"): which window
/// server entries are candidates, how AX windows are matched to them, and the stacking checks.
enum WindowRules {
    static let minimumWidth: CGFloat = 100
    static let minimumHeight: CGFloat = 50
    static let minimumAlpha = 0.01
    /// Frame tolerance (points) for matching an AX window to a window server entry without a window ID.
    static let frameTolerance: CGFloat = 3

    /// Window server entries, front to back; malformed entries (no number, owner or bounds) are skipped.
    static func parse(_ list: [[String: Any]]) -> [CGWindowEntry] {
        var out: [CGWindowEntry] = []
        out.reserveCapacity(list.count)
        for info in list {
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let name = info[kCGWindowOwnerName as String] as? String ?? ""
            out.append(CGWindowEntry(windowID: number, pid: owner, ownerName: name, layer: layer, alpha: alpha,
                                     frame: frame))
        }
        return out
    }

    /// A normal, visible, reasonably large window: layer 0, alpha > 0.01, at least 100 × 50 pt.
    static func isNormalWindow(_ entry: CGWindowEntry) -> Bool {
        entry.layer == 0 && entry.alpha > minimumAlpha
            && entry.frame.width >= minimumWidth && entry.frame.height >= minimumHeight
    }

    /// Switcher candidate: a normal window not owned by skey (`ownPID`) nor by a hidden app.
    static func isCandidate(_ entry: CGWindowEntry, ownPID: pid_t, isHidden: (pid_t) -> Bool) -> Bool {
        isNormalWindow(entry) && entry.pid != ownPID && !isHidden(entry.pid)
    }

    /// An AX window the switcher lists: role AXWindow, subrole AXStandardWindow, AXDialog or none, not minimized.
    static func isListable<Element>(_ record: AXWindowRecord<Element>) -> Bool {
        guard record.role == AXName.window, !record.minimized else { return false }
        guard let subrole = record.subrole, !subrole.isEmpty else { return true }
        return subrole == AXName.standardWindow || subrole == AXName.dialog
    }

    /// Pairs each candidate (front to back) with its AX window: by window ID first, else, for AX windows whose ID
    /// is unknown, the first unclaimed one of the same pid whose frame is within `frameTolerance`. Candidates
    /// without a match, or whose match is not `isListable`, are dropped; an AX window is used at most once.
    /// Candidates of a pid missing from `axWindows` (unreadable or hung app) are dropped too.
    static func match<Element>(candidates: [CGWindowEntry], axWindows: [pid_t: [AXWindowRecord<Element>]])
        -> [(entry: CGWindowEntry, ax: AXWindowRecord<Element>)] {
        var claimed: [pid_t: Set<Int>] = [:]
        var out: [(entry: CGWindowEntry, ax: AXWindowRecord<Element>)] = []
        for entry in candidates {
            guard let records = axWindows[entry.pid] else { continue }
            var used = claimed[entry.pid] ?? []
            var index = records.indices.first { !used.contains($0) && records[$0].windowID == entry.windowID }
            if index == nil {
                index = records.indices.first { i in
                    guard !used.contains(i), records[i].windowID == nil, let frame = records[i].frame else {
                        return false
                    }
                    return RectMath.nearlyEqual(frame, entry.frame, tolerance: frameTolerance)
                }
            }
            guard let i = index else { continue }
            used.insert(i)
            claimed[entry.pid] = used
            if isListable(records[i]) { out.append((entry, records[i])) }
        }
        return out
    }

    /// pid of the owner of the frontmost normal window sharing an area with `rect`, ignoring `ownPID`.
    static func topmostOwner(in rect: CGRect, entries: [CGWindowEntry], ownPID: pid_t) -> pid_t? {
        entries.first { isNormalWindow($0) && $0.pid != ownPID && RectMath.overlaps($0.frame, rect) }?.pid
    }

    /// Whether `pid` owns a normal window sharing an area with `rect`.
    static func hasWindow(of pid: pid_t, in rect: CGRect, entries: [CGWindowEntry]) -> Bool {
        entries.contains { $0.pid == pid && isNormalWindow($0) && RectMath.overlaps($0.frame, rect) }
    }

    /// Whether another app's layer-0 window (not `ownPID`'s) is in front of window `windowID` and overlaps it.
    /// False when the window is not in the list (closed, other Space).
    static func isCovered(windowID: CGWindowID, entries: [CGWindowEntry], ownPID: pid_t) -> Bool {
        guard let index = entries.firstIndex(where: { $0.windowID == windowID }) else { return false }
        let window = entries[index]
        return entries[..<index].contains {
            $0.layer == 0 && $0.alpha > minimumAlpha && $0.pid != window.pid && $0.pid != ownPID
                && RectMath.overlaps($0.frame, window.frame)
        }
    }

    /// The SkyLight "make key window" event record (AltTab's layout): 0x100 zero bytes; 0x04 = 0xf8 (record
    /// length), 0x08 = 0x01 (mouse down only), 0x3a = 0x10, the point (300000, 300000) as two doubles at 0x20 (far
    /// outside any content, so no app sees a click on its controls), the window ID at 0x3c. A smaller buffer
    /// crashes the window server on macOS 14.7.4 and later.
    static func makeKeyWindowRecord(windowID: CGWindowID) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 0x100)
        bytes[0x04] = 0xf8
        bytes[0x08] = 0x01
        bytes[0x3a] = 0x10
        var point = (Double(300_000), Double(300_000))
        withUnsafeBytes(of: &point) { raw in
            for (i, b) in raw.enumerated() { bytes[0x20 + i] = b }
        }
        var id = windowID.littleEndian
        withUnsafeBytes(of: &id) { raw in
            for (i, b) in raw.enumerated() { bytes[0x3c + i] = b }
        }
        return bytes
    }
}
