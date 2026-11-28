import CoreGraphics
import Testing
@testable import SkeyPlatform

private typealias Node = MissionControlTree.Node<Int>

private struct FakeMC {
    var nodes: [Int: Node] = [:]
    mutating func add(_ id: Int, _ identifier: String?, role: String = "AXGroup", title: String? = nil,
                      frame: CGRect? = nil, children: [Int] = [], wid: CGWindowID? = nil) {
        nodes[id] = Node(identifier: identifier, role: role, title: title, frame: frame, children: children,
                         windowID: wid)
    }

    func parse(_ host: MissionControlHost, _ appChildren: [Int], onScreen: Set<CGWindowID>? = nil)
        -> [MissionControlTree.Item<Int>]? {
        MissionControlTree.parse(host: host, appChildren: appChildren, onScreen: onScreen, read: { nodes[$0] })
    }
}

private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 100, _ h: CGFloat = 80) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

@Suite struct MissionControlTreeTests {
    @Test func dockTreeOnMacOS26() {
        var t = FakeMC()
        t.add(1, nil, role: "AXList", children: [100])          // the dock item list
        t.add(100, nil, role: "AXDockItem", title: "Finder")
        t.add(2, "mc", children: [3])
        t.add(3, "mc.display", children: [4, 5])
        t.add(4, "mc.windows", children: [41, 42, 43])
        t.add(41, nil, role: "AXButton", title: "Claude", frame: r(100, 200))
        t.add(42, nil, role: "AXGroup", children: [421])       // a window group (App Exposé)
        t.add(421, nil, role: "AXButton", title: "Finder — skey", frame: r(300, 200))
        t.add(43, nil, role: "AXButton", title: "no frame")     // skipped
        t.add(5, "mc.spaces", children: [6, 7])
        t.add(6, "mc.spaces.list", children: [61, 62])
        t.add(61, nil, role: "AXButton", title: "Desktop 2", frame: r(500, 0))
        t.add(62, nil, role: "AXButton", title: "Desktop 1", frame: r(200, 0))
        t.add(7, "mc.spaces.add", role: "AXButton", frame: r(900, 0))
        let items = t.parse(.dock, [1, 2])
        #expect(items?.map(\.title) == ["Claude", "Finder — skey", "Desktop 1", "Desktop 2"])
        #expect(items?.map(\.kind) == [.window, .window, .space, .space])
        #expect(items?.first?.frame == r(100, 200))
    }

    @Test func noTreeMeansNotShowing() {
        var t = FakeMC()
        t.add(1, nil, role: "AXList")
        t.add(2, "mc")  // macOS 27 leaves an empty stub on the Dock
        #expect(t.parse(.dock, [1, 2]) == nil)
        #expect(t.parse(.dock, []) == nil)
        #expect(t.parse(.windowManager, [1]) == nil)
    }

    @Test func windowManagerTreeOnMacOS27() {
        var t = FakeMC()
        t.add(1, "mc.display", children: [11, 12, 13, 14])
        t.add(11, "com.apple.finder.space.1", role: "AXButton", title: "Finder", frame: r(0, 100), wid: 7)
        t.add(12, "com.apple.Safari.space.2", role: "AXButton", title: "Other Space", frame: r(200, 100), wid: 8)
        t.add(13, "mc.spaces", children: [131])
        t.add(131, "mc.spaces.list", children: [1311])
        // WindowManager reports a tile's center as its AXPosition.
        t.add(1311, nil, role: "AXButton", title: "Desktop 1", frame: r(500, 40, 100, 60))
        t.add(14, "mc.spaces.add", role: "AXButton", frame: r(900, 0))
        let items = t.parse(.windowManager, [1], onScreen: [7])
        #expect(items?.map(\.title) == ["Finder", "Desktop 1"])
        #expect(items?.last?.frame == CGRect(x: 450, y: 10, width: 100, height: 60))
        #expect(t.parse(.windowManager, [1], onScreen: nil)?.count == 3)
    }

    @Test func onScreenFilterNeedsOneThumbnailOnScreen() {
        var t = FakeMC()
        t.add(1, "mc.display", children: [11, 12, 13, 14])
        t.add(11, "com.apple.finder.space.1", role: "AXButton", title: "Finder", frame: r(0, 100), wid: 7)
        t.add(12, "com.apple.Safari.space.1", role: "AXButton", title: "Safari", frame: r(200, 100), wid: 8)
        t.add(13, "com.apple.Notes.space.1", role: "AXButton", title: "No wid", frame: r(400, 100))
        t.add(14, "mc.spaces", children: [141])
        t.add(141, "mc.spaces.list", children: [1411])
        t.add(1411, nil, role: "AXButton", title: "Desktop 1", frame: r(500, 40, 100, 60))
        // No thumbnail's window is on screen (this macOS replaced them during the overview): nothing is dropped.
        #expect(t.parse(.windowManager, [1], onScreen: [999])?.map(\.title) == ["Finder", "Safari", "No wid", "Desktop 1"])
        #expect(t.parse(.windowManager, [1], onScreen: [])?.map(\.title) == ["Finder", "Safari", "No wid", "Desktop 1"])
        // One is on screen: the others with a wid are other Spaces' windows; a thumbnail without a wid stays.
        #expect(t.parse(.windowManager, [1], onScreen: [8, 999])?.map(\.title) == ["Safari", "No wid", "Desktop 1"])
    }

    @Test func onScreenOnlyKeepsOrder() {
        let thumbs: [(item: String, windowID: CGWindowID?)] = [("a", 1), ("b", nil), ("c", 2), ("d", 3)]
        #expect(MissionControlTree.onScreenOnly(thumbs, onScreen: nil) == ["a", "b", "c", "d"])
        #expect(MissionControlTree.onScreenOnly(thumbs, onScreen: [9]) == ["a", "b", "c", "d"])
        #expect(MissionControlTree.onScreenOnly(thumbs, onScreen: [3, 1]) == ["a", "b", "d"])
        #expect(MissionControlTree.onScreenOnly([(item: "x", windowID: nil)], onScreen: [1]) == ["x"])
        let none: [(item: String, windowID: CGWindowID?)] = []
        #expect(MissionControlTree.onScreenOnly(none, onScreen: [1]) == [])
    }

    @Test func everyDisplayIsListedThumbnailsFirst() {
        var t = FakeMC()
        t.add(1, "mc", children: [2, 3])
        t.add(2, "mc.display", children: [21, 22])
        t.add(21, "mc.windows", children: [211])
        t.add(211, nil, role: "AXButton", title: "Left window", frame: r(10, 10))
        t.add(22, "mc.spaces", children: [221])
        t.add(221, "mc.spaces.list", children: [2211])
        t.add(2211, nil, role: "AXButton", title: "Left desktop", frame: r(10, 0))
        t.add(3, "mc.display", children: [31, 32])
        t.add(31, "mc.windows", children: [311])
        t.add(311, nil, role: "AXButton", title: "Right window", frame: r(2000, 10))
        t.add(32, "mc.spaces", children: [321])
        t.add(321, "mc.spaces.list", children: [3211])
        t.add(3211, nil, role: "AXButton", title: "Right desktop", frame: r(2000, 0))
        let items = t.parse(.dock, [1])
        #expect(items?.map(\.title) == ["Left window", "Right window", "Left desktop", "Right desktop"])
    }

    @Test func hostOrder() {
        #expect(MissionControlHost.lookupOrder(majorVersion: 26) == [.dock])
        #expect(MissionControlHost.lookupOrder(majorVersion: 13) == [.dock])
        #expect(MissionControlHost.lookupOrder(majorVersion: 27) == [.windowManager, .dock])
    }
}

@Suite struct MissionControlSettleTests {
    typealias Layout = (kind: MissionControlTarget.Kind, frame: CGRect)

    @Test func settledNeedsSameKindsAndFrames() {
        let a: [Layout] = [(.window, r(0, 0)), (.space, r(10, 0))]
        #expect(MissionControlTree.isSettled(a, a))
        #expect(MissionControlTree.isSettled(a, [(.window, r(0.3, 0)), (.space, r(10, 0.4))]))
        #expect(!MissionControlTree.isSettled(a, [(.window, r(4, 0)), (.space, r(10, 0))]))
        #expect(!MissionControlTree.isSettled(a, [(.window, r(0, 0))]))
        #expect(!MissionControlTree.isSettled(a, [(.space, r(0, 0)), (.space, r(10, 0))]))
        #expect(!MissionControlTree.isSettled([], []))  // still being built
    }

    /// Runs `waitUntilSettled` over scripted reads with a fake clock.
    private func run(_ reads: [[CGFloat]?], timeout: Double = 1.0) -> (result: [CGFloat]?, reads: Int, waited: Double) {
        var clock = 0.0
        var index = 0
        let result = MissionControlTree.waitUntilSettled(
            timeout: timeout,
            read: { () -> [CGFloat]? in
                defer { index += 1 }
                return index < reads.count ? reads[index] : reads.last ?? nil
            },
            layout: { (kind: MissionControlTarget.Kind.window, frame: r($0, 0)) },
            now: { clock }, sleep: { clock += $0 })
        return (result, index, clock)
    }

    @Test func returnsOnceTwoReadsAgree() {
        let out = run([[0, 50], [10, 50], [12, 50], [12, 50], [99, 99]])
        #expect(out.result == [12, 50])
        #expect(out.reads == 4)
        #expect(abs(out.waited - 0.15) < 1e-9)
    }

    @Test func nilAsSoonAsMissionControlCloses() {
        #expect(run([nil]).result == nil)
        #expect(run([[0], [5], nil]).result == nil)
    }

    @Test func timeoutReturnsTheLastRead() {
        let moving = (0..<100).map { [CGFloat($0) * 10] }
        let out = run(moving, timeout: 0.22)
        #expect(out.result == [40])
        #expect(out.waited <= 0.22)
    }

    @Test func emptyOverviewIsReadUntilTimeout() {
        let out = run([[], [], [], [], [], []], timeout: 0.12)
        #expect(out.result == [])
        #expect(out.reads == 3)
    }
}

@Suite struct HostRestartTrackerTests {
    @Test func otherAppsLaunchingOrQuittingChangeNothing() {
        var t = HostRestartTracker()
        t.subscribed(100)
        #expect(t.update(running: [100]) == .none)
        #expect(t.update(running: [100]) == .none)
        #expect(t.subscribedPid == 100)
    }

    @Test func dockRestartDropsThenResubscribes() {
        var t = HostRestartTracker()
        t.subscribed(100)
        // killall Dock: the old instance is gone before the new one runs.
        #expect(t.update(running: []) == .lost)
        #expect(t.subscribedPid == nil)
        #expect(t.update(running: []) == .none)
        #expect(t.update(running: [200]) == .relaunched(200))
        // Further changes while the re-subscribe series runs start no second one.
        #expect(t.update(running: [200]) == .none)
        t.subscribed(200)
        #expect(t.update(running: [200]) == .none)
        // Another restart.
        #expect(t.update(running: [300]) == .relaunched(300))
    }

    @Test func restartSeenInOneChange() {
        var t = HostRestartTracker()
        t.subscribed(100)
        #expect(t.update(running: [200]) == .relaunched(200))
        #expect(t.subscribedPid == nil)
    }

    @Test func refusingHostIsNotRetriedAtEveryChange() {
        var t = HostRestartTracker()
        t.subscribed(100)
        #expect(t.update(running: [200]) == .relaunched(200))
        // The series gave up (the new Dock refused the notifications): later app launches do not retry it.
        #expect(t.update(running: [200]) == .none)
        #expect(t.update(running: [200]) == .none)
        #expect(t.update(running: []) == .none)
        #expect(t.update(running: [300]) == .relaunched(300))
    }
}
