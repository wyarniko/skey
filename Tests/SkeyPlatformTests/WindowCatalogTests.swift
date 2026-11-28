import CoreGraphics
import Foundation
import Testing
@testable import SkeyPlatform

private func entry(_ id: CGWindowID, pid: pid_t, layer: Int = 0, alpha: Double = 1,
                   _ frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 600)) -> CGWindowEntry {
    CGWindowEntry(windowID: id, pid: pid, ownerName: "App\(pid)", layer: layer, alpha: alpha, frame: frame)
}

private func record(_ element: String, id: CGWindowID?, role: String = "AXWindow",
                    subrole: String? = "AXStandardWindow", title: String? = nil, frame: CGRect? = nil,
                    minimized: Bool = false) -> AXWindowRecord<String> {
    AXWindowRecord(element: element, windowID: id, role: role, subrole: subrole, title: title, frame: frame,
                   minimized: minimized)
}

@Suite struct WindowListParsingTests {
    @Test func parsesWindowServerEntriesInOrder() {
        let list: [[String: Any]] = [
            [kCGWindowNumber as String: NSNumber(value: 42), kCGWindowOwnerPID as String: NSNumber(value: 501),
             kCGWindowOwnerName as String: "Finder", kCGWindowLayer as String: NSNumber(value: 0),
             kCGWindowAlpha as String: NSNumber(value: 1.0),
             kCGWindowBounds as String: ["X": 10, "Y": 20, "Width": 300, "Height": 200] as NSDictionary],
            // no bounds: skipped
            [kCGWindowNumber as String: NSNumber(value: 43), kCGWindowOwnerPID as String: NSNumber(value: 501)],
            [kCGWindowNumber as String: NSNumber(value: 44), kCGWindowOwnerPID as String: NSNumber(value: 77),
             kCGWindowLayer as String: NSNumber(value: 24),
             kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1728, "Height": 33] as NSDictionary],
        ]
        let entries = WindowRules.parse(list)
        #expect(entries.count == 2)
        #expect(entries[0] == CGWindowEntry(windowID: 42, pid: 501, ownerName: "Finder", layer: 0, alpha: 1,
                                            frame: CGRect(x: 10, y: 20, width: 300, height: 200)))
        #expect(entries[1].windowID == 44)
        #expect(entries[1].layer == 24)
        #expect(entries[1].alpha == 1)  // missing alpha means opaque
        #expect(entries[1].ownerName == "")
    }

    @Test func liveListIsReadable() {
        // Read-only window server query; may be empty on a headless machine, but must not crash.
        _ = WindowList.onScreen()
    }
}

@Suite struct WindowCandidateTests {
    @Test func candidatesAreNormalVisibleLargeWindowsOfOtherApps() {
        let own: pid_t = 99
        let visible = { (_: pid_t) in false }
        #expect(WindowRules.isCandidate(entry(1, pid: 1), ownPID: own, isHidden: visible))
        #expect(!WindowRules.isCandidate(entry(2, pid: 1, layer: 3), ownPID: own, isHidden: visible))   // floating
        #expect(!WindowRules.isCandidate(entry(3, pid: 1, layer: 24), ownPID: own, isHidden: visible))  // menu bar
        #expect(!WindowRules.isCandidate(entry(4, pid: 1, alpha: 0.01), ownPID: own, isHidden: visible))
        #expect(WindowRules.isCandidate(entry(5, pid: 1, alpha: 0.02), ownPID: own, isHidden: visible))
        #expect(!WindowRules.isCandidate(entry(6, pid: 1, CGRect(x: 0, y: 0, width: 99, height: 400)), ownPID: own,
                                         isHidden: visible))
        #expect(!WindowRules.isCandidate(entry(7, pid: 1, CGRect(x: 0, y: 0, width: 400, height: 49)), ownPID: own,
                                         isHidden: visible))
        #expect(WindowRules.isCandidate(entry(8, pid: 1, CGRect(x: 0, y: 0, width: 100, height: 50)), ownPID: own,
                                        isHidden: visible))
        #expect(!WindowRules.isCandidate(entry(9, pid: own), ownPID: own, isHidden: visible))           // skey
        #expect(!WindowRules.isCandidate(entry(10, pid: 1), ownPID: own, isHidden: { $0 == 1 }))         // hidden app
    }

    @Test func listableAXWindows() {
        #expect(WindowRules.isListable(record("a", id: 1)))
        #expect(WindowRules.isListable(record("a", id: 1, subrole: "AXDialog")))
        #expect(WindowRules.isListable(record("a", id: 1, subrole: nil)))
        #expect(!WindowRules.isListable(record("a", id: 1, subrole: "AXFloatingWindow")))
        #expect(!WindowRules.isListable(record("a", id: 1, subrole: "AXSystemDialog")))
        #expect(!WindowRules.isListable(record("a", id: 1, minimized: true)))
        #expect(!WindowRules.isListable(record("a", id: nil, role: "AXScrollArea", subrole: nil)))  // Finder's desktop
    }
}

@Suite struct WindowMatchingTests {
    @Test func matchesByWindowIDKeepingWindowServerOrder() {
        let candidates = [entry(30, pid: 1), entry(10, pid: 2), entry(20, pid: 1)]
        let ax: [pid_t: [AXWindowRecord<String>]] = [
            1: [record("one-20", id: 20, title: "B"), record("one-30", id: 30, title: "A")],
            2: [record("two-10", id: 10, title: "C")],
        ]
        let matched = WindowRules.match(candidates: candidates, axWindows: ax)
        #expect(matched.map(\.entry.windowID) == [30, 10, 20])
        #expect(matched.map(\.ax.element) == ["one-30", "two-10", "one-20"])
    }

    @Test func fallsBackToFrameWithinThreePointsForWindowsWithoutID() {
        let f1 = CGRect(x: 100, y: 100, width: 800, height: 600)
        let f2 = CGRect(x: 120, y: 140, width: 800, height: 600)
        let candidates = [entry(1, pid: 5, f1), entry(2, pid: 5, f2)]
        let ax: [pid_t: [AXWindowRecord<String>]] = [
            5: [record("second", id: nil, frame: f2.offsetBy(dx: 2, dy: -3)),
                record("first", id: nil, frame: f1.offsetBy(dx: 0, dy: 1))],
        ]
        let matched = WindowRules.match(candidates: candidates, axWindows: ax)
        #expect(matched.map(\.ax.element) == ["first", "second"])
    }

    @Test func sameFrameWindowsGetDistinctAXWindows() {
        let f = CGRect(x: 0, y: 25, width: 1000, height: 700)
        let candidates = [entry(1, pid: 5, f), entry(2, pid: 5, f)]
        let ax: [pid_t: [AXWindowRecord<String>]] = [
            5: [record("x", id: nil, frame: f), record("y", id: nil, frame: f)],
        ]
        #expect(WindowRules.match(candidates: candidates, axWindows: ax).map(\.ax.element) == ["x", "y"])
    }

    @Test func frameMatchIgnoresAXWindowsWithAnotherKnownID() {
        let f = CGRect(x: 0, y: 25, width: 1000, height: 700)
        let candidates = [entry(1, pid: 5, f)]
        // Same frame, but its ID says it is a different window (e.g. on another Space).
        let ax: [pid_t: [AXWindowRecord<String>]] = [5: [record("other", id: 77, frame: f)]]
        #expect(WindowRules.match(candidates: candidates, axWindows: ax).isEmpty)
    }

    @Test func dropsUnmatchedUnlistableAndUnansweredApps() {
        let candidates = [entry(1, pid: 1), entry(2, pid: 1), entry(3, pid: 2), entry(4, pid: 3)]
        let ax: [pid_t: [AXWindowRecord<String>]] = [
            1: [record("panel", id: 1, subrole: "AXFloatingWindow"), record("min", id: 2, minimized: true)],
            2: [],  // answered, no AX window for the CG window (a sheet, a full-screen toolbar strip)
            // pid 3 missing: hung or past the deadline
        ]
        #expect(WindowRules.match(candidates: candidates, axWindows: ax).isEmpty)
    }

    @Test func pidsAreNotMixed() {
        let f = CGRect(x: 0, y: 0, width: 500, height: 500)
        let candidates = [entry(1, pid: 1, f)]
        let ax: [pid_t: [AXWindowRecord<String>]] = [2: [record("theirs", id: nil, frame: f)], 1: []]
        #expect(WindowRules.match(candidates: candidates, axWindows: ax).isEmpty)
    }
}

@Suite struct WindowStackingTests {
    let left = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let right = CGRect(x: 1728, y: 0, width: 1920, height: 1080)

    @Test func topmostOwnerIsTheFrontmostNormalWindowOnTheRect() {
        let entries = [
            entry(1, pid: 9, layer: 25, CGRect(x: 1800, y: 0, width: 300, height: 30)),  // status item
            entry(2, pid: 99, CGRect(x: 1800, y: 100, width: 600, height: 400)),          // skey itself
            entry(3, pid: 4, CGRect(x: 0, y: 30, width: 1728, height: 1000)),             // other display
            entry(4, pid: 5, CGRect(x: 1900, y: 100, width: 800, height: 600)),
            entry(5, pid: 6, CGRect(x: 1750, y: 50, width: 800, height: 600)),
        ]
        #expect(WindowRules.topmostOwner(in: right, entries: entries, ownPID: 99) == 5)
        #expect(WindowRules.topmostOwner(in: left, entries: entries, ownPID: 99) == 4)
        #expect(WindowRules.topmostOwner(in: CGRect(x: 5000, y: 0, width: 10, height: 10), entries: entries,
                                         ownPID: 99) == nil)
    }

    @Test func hasWindowNeedsANormalWindowSharingAnArea() {
        let entries = [
            entry(1, pid: 4, CGRect(x: 0, y: 30, width: 1728, height: 1000)),
            entry(2, pid: 5, layer: 3, CGRect(x: 1800, y: 100, width: 300, height: 300)),
            entry(3, pid: 6, CGRect(x: 1000, y: 100, width: 728, height: 500)),  // ends at the right display's edge
        ]
        #expect(WindowRules.hasWindow(of: 4, in: left, entries: entries))
        #expect(!WindowRules.hasWindow(of: 4, in: right, entries: entries))
        #expect(!WindowRules.hasWindow(of: 5, in: right, entries: entries))  // floating panel only
        #expect(!WindowRules.hasWindow(of: 6, in: right, entries: entries))  // touching is not intersecting
    }

    @Test func coveredByAnotherAppsWindowInFront() {
        let target = CGRect(x: 100, y: 100, width: 800, height: 600)
        let entries = [
            entry(1, pid: 9, layer: 24, CGRect(x: 0, y: 0, width: 1728, height: 33)),  // menu bar
            entry(2, pid: 3, CGRect(x: 500, y: 300, width: 800, height: 600)),
            entry(3, pid: 2, target),
        ]
        #expect(WindowRules.isCovered(windowID: 3, entries: entries, ownPID: 99))
        #expect(!WindowRules.isCovered(windowID: 2, entries: entries, ownPID: 99))
        // The same app's window in front, a menu-bar-level window or skey's overlay do not count.
        let own = [entry(1, pid: 2, CGRect(x: 0, y: 0, width: 400, height: 400)), entry(2, pid: 99, target),
                   entry(3, pid: 2, target)]
        #expect(!WindowRules.isCovered(windowID: 3, entries: own, ownPID: 99))
        #expect(!WindowRules.isCovered(windowID: 404, entries: entries, ownPID: 99))
    }
}

@Suite struct WindowFocusRecordTests {
    @Test func makeKeyWindowRecordLayout() {
        let bytes = WindowRules.makeKeyWindowRecord(windowID: 0x1234_5678)
        #expect(bytes.count == 0x100)
        #expect(bytes[0x04] == 0xf8)
        #expect(bytes[0x08] == 0x01)
        #expect(bytes[0x3a] == 0x10)
        #expect(Array(bytes[0x3c..<0x40]) == [0x78, 0x56, 0x34, 0x12])
        let x = bytes[0x20..<0x28].withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        let y = bytes[0x28..<0x30].withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        #expect(x == 300_000)
        #expect(y == 300_000)
        let set: Set<Int> = Set([0x04, 0x08, 0x3a] + Array(0x20..<0x30) + Array(0x3c..<0x40))
        #expect(bytes.indices.filter { !set.contains($0) }.allSatisfy { bytes[$0] == 0 })
    }

    @Test func privateSymbolLookupDoesNotCrash() {
        // Resolving is read-only; nothing is called. A missing symbol is nil, never a crash.
        _ = PrivateSymbols.axGetWindow
        #expect(PrivateSymbols.address("skeyDefinitelyNotASymbol") == nil)
    }
}
