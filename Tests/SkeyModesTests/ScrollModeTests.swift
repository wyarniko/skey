import CoreGraphics
import Foundation
import Testing
import SkeyCore
import SkeyOverlay
import SkeyPlatform
@testable import SkeyModes

final class ScrollFakePointer: ScrollPointer {
    var cursorLocation: CGPoint
    private(set) var moves: [CGPoint] = []
    private(set) var scrolls: [CGVector] = []

    init(cursor: CGPoint = CGPoint(x: 300, y: 300)) {
        cursorLocation = cursor
    }

    func move(to point: CGPoint) {
        moves.append(point)
        cursorLocation = point
    }

    func scroll(dx: CGFloat, dy: CGFloat) {
        scrolls.append(CGVector(dx: dx, dy: dy))
    }
}

final class ScrollFakeOverlay: ScrollOverlayDrawing {
    private(set) var states: [ScrollOverlayState] = []
    private(set) var flashes: [String] = []
    private(set) var hideAllCount = 0

    func showScroll(_ state: ScrollOverlayState) { states.append(state) }
    func showHUD(_ text: String, screenPoint: CGPoint?) {}
    func flashHUD(_ text: String, duration: TimeInterval, screenPoint: CGPoint?) { flashes.append(text) }
    func hideAll() { hideAllCount += 1 }
}

/// Scroll mode driven with fakes: one 800 × 600 area under the cursor, found at once; every key is physically down
/// unless the test lifts it from `keysDown`.
@MainActor
final class ScrollHarness {
    nonisolated static let frame = CGRect(x: 0, y: 0, width: 800, height: 600)

    let pointer = ScrollFakePointer()
    let overlay = ScrollFakeOverlay()
    let missionControl = ModeFakeMissionControlWatch()
    var areas = [ScrollArea(element: nil, frame: ScrollHarness.frame)]
    /// Key codes reported as physically down; nil = every key.
    var keysDown: Set<UInt16>?
    var finishes = 0
    private(set) var mode: ScrollMode!

    init(edit: (inout SkeyConfig) -> Void = { _ in }) {
        let store = ModeFakeStores.make(edit)
        let env = ScrollMode.Environment(
            pointer: pointer,
            overlay: overlay,
            findAreas: { [unowned self] completion in completion(self.areas) },
            isKeyDown: { [unowned self] code in self.keysDown?.contains(code) ?? true },
            missionControlWatch: missionControl.watch
        )
        mode = ScrollMode(configStore: store, environment: env)
        mode.finish = { [unowned self] in
            self.finishes += 1
            self.mode.deactivate()
        }
    }

    func down(_ c: String) -> KeyDisposition { mode.handle(ModeKeys.down(c)) }
    func up(_ c: String) -> KeyDisposition { mode.handle(ModeKeys.up(c)) }

    /// Lets the 60 Hz timer run until `condition` holds (at most 3 s; parallel tests can keep the main thread busy).
    func wait(until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(3)
        while !condition() && Date() < end {
            try await settleModeTests(0.02)
        }
    }
}

@MainActor
@Suite struct ScrollModeTests {
    @Test func heldKeyScrollsUntilItsKeyUp() throws {
        let h = ScrollHarness()
        h.mode.activate()
        #expect(h.overlay.states.count == 1)
        #expect(h.down("j") == .consume)
        #expect(h.mode.isScrolling)
        // First step right away: 1200 pt/s for one 60 Hz tick.
        let first = try #require(h.pointer.scrolls.first)
        #expect(first.dx == 0 && first.dy == 20)
        #expect(h.up("j") == .pass)
        #expect(!h.mode.isScrolling)
        h.mode.deactivate()
    }

    @Test func lostKeyUpStopsScrolling() async throws {
        let h = ScrollHarness()
        h.keysDown = [KeyCode.j]
        h.mode.activate()
        _ = h.down("j")
        #expect(h.mode.isScrolling)
        // Released while the tap was disabled: the key-up event never arrives.
        h.keysDown = []
        try await h.wait { !h.mode.isScrolling }
        #expect(!h.mode.isScrolling)
        let posted = h.pointer.scrolls.count
        try await settleModeTests(0.1)
        #expect(h.pointer.scrolls.count == posted)
        #expect(h.finishes == 0) // the mode stays; only that direction stopped
        _ = h.down("j")
        #expect(h.mode.isScrolling)
        h.mode.deactivate()
    }

    @Test func shortTapStillScrollsOnce() async throws {
        let h = ScrollHarness()
        h.keysDown = [] // already up at the HID level when its key down is handled
        h.mode.activate()
        _ = h.down("j")
        #expect(h.pointer.scrolls.count == 1)
        try await h.wait { !h.mode.isScrolling }
        #expect(!h.mode.isScrolling)
        #expect(h.up("j") == .pass) // the late key up changes nothing
        h.mode.deactivate()
    }

    @Test func onlyTheReleasedDirectionStops() async throws {
        let h = ScrollHarness()
        h.keysDown = [KeyCode.j, KeyCode.l]
        h.mode.activate()
        _ = h.down("j")
        _ = h.down("l")
        h.keysDown = [KeyCode.j] // l went up, its key up was lost
        let before = h.pointer.scrolls.count
        try await h.wait { h.pointer.scrolls.dropFirst(before).contains { $0.dx == 0 && $0.dy > 0 } }
        try await settleModeTests(0.05)
        #expect(h.mode.isScrolling)
        let last = try #require(h.pointer.scrolls.last)
        #expect(last.dx == 0 && last.dy > 0)
        h.mode.deactivate()
        #expect(!h.mode.isScrolling)
    }

    @Test func missionControlOpeningEndsTheMode() throws {
        let h = ScrollHarness()
        h.mode.activate()
        #expect(h.missionControl.isRunning)
        _ = h.down("j")
        #expect(h.mode.isScrolling)
        h.missionControl.open()
        #expect(h.finishes == 1)
        #expect(!h.mode.isScrolling)
        #expect(h.overlay.hideAllCount >= 1)
        #expect(h.down("k") == .pass)
    }

    @Test func endingStopsTheMissionControlWatch() {
        let h = ScrollHarness()
        h.mode.activate()
        #expect(h.missionControl.starts == 1)
        _ = h.mode.handle(ModeKeys.special(KeyCode.escape))
        #expect(h.finishes == 1)
        #expect(!h.missionControl.isRunning)
        h.missionControl.open() // a poll that was already running: ignored
        #expect(h.finishes == 1)
    }

    @Test func nothingToScroll() {
        let h = ScrollHarness()
        h.areas = []
        h.mode.activate()
        #expect(h.finishes == 1)
        #expect(h.overlay.flashes == ["Nothing to scroll"])
        #expect(!h.missionControl.isRunning)
    }
}
