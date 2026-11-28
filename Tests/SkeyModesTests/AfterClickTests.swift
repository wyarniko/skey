import CoreGraphics
import Foundation
import Testing
import SkeyCore
@testable import SkeyModes

@Suite struct AfterClickStepTests {
    private let origin = CGPoint(x: 400, y: 300)
    private let click = CGPoint(x: 50, y: 60)

    @Test func stay() {
        #expect(AfterClick.step(for: .stay, origin: origin, clickPoint: click, targetRole: "AXButton") == .none)
    }

    @Test func restore() {
        #expect(AfterClick.step(for: .restore, origin: origin, clickPoint: click, targetRole: nil) == .restore(origin))
        // Already there: nothing to move.
        #expect(AfterClick.step(for: .restore, origin: click, clickPoint: CGPoint(x: 50.2, y: 60.1),
                                targetRole: nil) == .none)
        // Restore also after menu clicks (moving back is what the user asked for).
        #expect(AfterClick.step(for: .restore, origin: origin, clickPoint: click, targetRole: "AXMenuItem")
            == .restore(origin))
    }

    @Test func hideParksNearTheClick() {
        #expect(AfterClick.step(for: .hide, origin: origin, clickPoint: click, targetRole: "AXButton") == .park(click))
        #expect(AfterClick.step(for: .hide, origin: origin, clickPoint: click, targetRole: "AXLink") == .park(click))
    }

    @Test func hideSkipsMenuLikeTargets() {
        for role in ["AXMenuButton", "AXPopUpButton", "AXMenuBarItem", "AXMenuItem"] {
            #expect(AfterClick.step(for: .hide, origin: origin, clickPoint: click, targetRole: role) == .none)
        }
    }

    @Test func hideWithAnUnknownRoleHitTestsFirst() {
        #expect(AfterClick.step(for: .hide, origin: origin, clickPoint: click, targetRole: nil)
            == .parkUnlessMenu(click))
    }
}

@MainActor
@Suite struct AfterClickPerformTests {
    @Test func restoreRunsAfterTheDelay() async throws {
        let pointer = ModeFakePointer()
        AfterClick.perform(.restore(CGPoint(x: 5, y: 6)), mouse: pointer, isOnScreen: { _ in true })
        #expect(pointer.calls.isEmpty) // not before the click events are delivered
        try await settleModeTests()
        #expect(pointer.calls == [.move(CGPoint(x: 5, y: 6))])
    }

    @Test func restoreToAPointOnNoScreenIsSkipped() async throws {
        let pointer = ModeFakePointer()
        AfterClick.perform(.restore(CGPoint(x: -9000, y: -9000)), mouse: pointer, isOnScreen: { _ in false })
        try await settleModeTests()
        #expect(pointer.calls.isEmpty)
    }

    @Test func park() async throws {
        let pointer = ModeFakePointer()
        AfterClick.perform(.park(CGPoint(x: 1, y: 2)), mouse: pointer)
        try await settleModeTests()
        #expect(pointer.calls == [.park(CGPoint(x: 1, y: 2))])
    }

    @Test func parkUnlessMenuParksOverOrdinaryElements() async throws {
        let pointer = ModeFakePointer()
        AfterClick.perform(.parkUnlessMenu(CGPoint(x: 1, y: 2)), mouse: pointer,
                           roleAtPoint: { _ in ["AXStaticText", "AXButton", "AXGroup"] })
        try await waitUntil { !pointer.calls.isEmpty }
        try await settleModeTests(0.3) // past the deadline: still one park
        #expect(pointer.calls == [.park(CGPoint(x: 1, y: 2))])
    }

    @Test func parkUnlessMenuKeepsMenusOpen() async throws {
        for roles in [["AXMenuBarItem"], ["AXStaticText", "AXMenuItem"], ["AXMenu"], ["AXPopUpButton"]] {
            let pointer = ModeFakePointer()
            AfterClick.perform(.parkUnlessMenu(.zero), mouse: pointer, roleAtPoint: { _ in roles })
            try await settleModeTests(0.3)
            #expect(pointer.calls.isEmpty, "roles \(roles)")
        }
    }

    @Test func parkUnlessMenuParksWhenTheHitTestFails() async throws {
        let pointer = ModeFakePointer()
        AfterClick.perform(.parkUnlessMenu(.zero), mouse: pointer, roleAtPoint: { _ in [] })
        try await waitUntil { !pointer.calls.isEmpty }
        try await settleModeTests(0.3) // past the deadline: still one park
        #expect(pointer.calls == [.park(.zero)])
    }

    @Test func parkUnlessMenuStopsWaitingForAHungHitTest() async throws {
        let pointer = ModeFakePointer()
        let answered = AskedPoints()
        // The app under the point does not answer in time; its late answer would have said "menu". It answers only
        // once the test lets it (a fixed sleep raced the decision under the load of the full suite).
        let release = DispatchSemaphore(value: 0)
        AfterClick.perform(.parkUnlessMenu(CGPoint(x: 3, y: 4)), mouse: pointer,
                           roleAtPoint: { point in
                               _ = release.wait(timeout: .now() + 10)
                               answered.append(point)
                               return ["AXMenu"]
                           },
                           hitTestTimeout: 0.05,
                           hitTestQueue: DispatchQueue(label: "after-click-tests.hung"))
        try await waitUntil { !pointer.calls.isEmpty }
        #expect(answered.points.isEmpty) // decided before the hit test answered
        #expect(pointer.calls == [.park(CGPoint(x: 3, y: 4))])
        release.signal()
        try await waitUntil(seconds: 3) { !answered.points.isEmpty }
        try await settleModeTests(0.1)
        #expect(pointer.calls == [.park(CGPoint(x: 3, y: 4))]) // decided once; the late answer is ignored
    }

    @Test func hitTestsQueuedBehindAHungOneAreSkipped() async throws {
        let queue = DispatchQueue(label: "after-click-tests.queued")
        let asked = AskedPoints()
        let answered = AskedPoints()
        let pointer = ModeFakePointer()
        let roleAtPoint: (CGPoint) -> [String] = { point in
            asked.append(point)
            Thread.sleep(forTimeInterval: 0.5)
            answered.append(point)
            return []
        }
        AfterClick.perform(.parkUnlessMenu(CGPoint(x: 1, y: 1)), mouse: pointer, roleAtPoint: roleAtPoint,
                           hitTestTimeout: 0.05, hitTestQueue: queue)
        AfterClick.perform(.parkUnlessMenu(CGPoint(x: 2, y: 2)), mouse: pointer, roleAtPoint: roleAtPoint,
                           hitTestTimeout: 0.05, hitTestQueue: queue)
        try await waitUntil(seconds: 3) { pointer.calls.count == 2 && !answered.points.isEmpty }
        // Let the queue reach the second hit test (skipped: already decided when its turn came).
        queue.sync {}
        try await settleModeTests(0.1)
        // Both decided by their timeout (parked), in either order.
        #expect(pointer.calls.count == 2)
        #expect(pointer.calls.contains(.park(CGPoint(x: 1, y: 1))))
        #expect(pointer.calls.contains(.park(CGPoint(x: 2, y: 2))))
        #expect(asked.points == [CGPoint(x: 1, y: 1)])
    }

    @Test func noneDoesNothing() async throws {
        let pointer = ModeFakePointer()
        AfterClick.apply(.stay, origin: CGPoint(x: 9, y: 9), clickPoint: .zero, mouse: pointer)
        try await settleModeTests()
        #expect(pointer.calls.isEmpty)
    }
}

/// Lets main-queue work run until `condition` holds or `seconds` passed (parallel tests can keep the main thread
/// busy for a while, so fixed waits are not enough for deadlines).
@MainActor
private func waitUntil(seconds: Double = 2, _ condition: () -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while !condition() && Date() < end {
        try await settleModeTests(0.02)
    }
}

/// Points a hit-test closure was asked about (it runs on a background queue).
private final class AskedPoints: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CGPoint] = []

    func append(_ point: CGPoint) {
        lock.lock()
        storage.append(point)
        lock.unlock()
    }

    var points: [CGPoint] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// The AX walk of `AfterClick.rolesAtPoint` on fake elements: "system" (the system-wide element) → hit "text" →
/// parents "item" → "menu" → "window".
@Suite struct AfterClickHitTestTests {
    private final class Recorder {
        var hitTests: [(element: String, point: CGPoint)] = []
        var timeouts: [(element: String, seconds: Float)] = []
        var roleReads: [String] = []
    }

    private static let roles = ["text": "AXStaticText", "item": "AXMenuItem", "menu": "AXMenu", "window": "AXWindow"]
    private static let parents = ["text": "item", "item": "menu", "menu": "window"]

    private func reader(_ recorder: Recorder, hit: String? = "text") -> AfterClick.HitTestReader<String> {
        AfterClick.HitTestReader(
            systemWide: "system",
            elementAtPosition: { element, point in
                recorder.hitTests.append((element, point))
                return hit
            },
            setMessagingTimeout: { element, seconds in recorder.timeouts.append((element, seconds)) },
            role: { element in
                recorder.roleReads.append(element)
                return Self.roles[element]
            },
            parent: { Self.parents[$0] }
        )
    }

    @Test func walksTheHitElementAndItsAncestors() {
        let recorder = Recorder()
        let roles = AfterClick.roles(at: CGPoint(x: 5, y: 6), reader: reader(recorder))
        #expect(roles == ["AXStaticText", "AXMenuItem", "AXMenu"]) // hitTestAncestorDepth 2
        #expect(recorder.hitTests.map(\.element) == ["system"])
        #expect(recorder.hitTests.first?.point == CGPoint(x: 5, y: 6))
        #expect(recorder.roleReads == ["text", "item", "menu"])
    }

    @Test func neverSetsTheTimeoutOfTheSystemWideElement() {
        // A timeout set on the system-wide element is the default of every AX call in the process.
        let recorder = Recorder()
        _ = AfterClick.roles(at: CGPoint(x: 5, y: 6), reader: reader(recorder))
        #expect(!recorder.timeouts.contains { $0.element == "system" })
        #expect(recorder.timeouts.map(\.element) == ["text", "item", "menu"])
        #expect(recorder.timeouts.allSatisfy { $0.seconds == AfterClick.elementTimeout })
    }

    @Test func failedHitTestAndNonFinitePoints() {
        let recorder = Recorder()
        #expect(AfterClick.roles(at: CGPoint(x: 5, y: 6), reader: reader(recorder, hit: nil)).isEmpty)
        #expect(AfterClick.roles(at: CGPoint(x: CGFloat.nan, y: 6), reader: reader(recorder)).isEmpty)
        #expect(AfterClick.roles(at: CGPoint(x: 1, y: CGFloat.infinity), reader: reader(recorder)).isEmpty)
        #expect(recorder.hitTests.count == 1) // non-finite points are not hit-tested
        #expect(recorder.timeouts.isEmpty)
    }

    @Test func stopsAtTheTop() {
        let recorder = Recorder()
        #expect(AfterClick.roles(at: .zero, reader: reader(recorder, hit: "menu")) == ["AXMenu", "AXWindow"])
    }
}
