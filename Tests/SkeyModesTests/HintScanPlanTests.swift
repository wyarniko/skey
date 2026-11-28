import CoreGraphics
import Foundation
import Testing
import SkeyCore
import SkeyPlatform
@testable import SkeyModes

private final class HintFakeProbe: HintScanProbe {
    var focusedWindow: CGRect?
    /// Owner of the topmost window per screen frame.
    var topmostOwner: [(screen: CGRect, pid: pid_t)] = []
    var windows: Set<pid_t> = []
    private(set) var calls: [String] = []

    func focusedWindowFrame() -> CGRect? {
        calls.append("focused")
        return focusedWindow
    }

    func topmostWindowOwner(in rect: CGRect) -> pid_t? {
        calls.append("topmost")
        return topmostOwner.first { $0.screen == rect }?.pid
    }

    func hasWindow(of pid: pid_t, in rect: CGRect) -> Bool {
        calls.append("has")
        return windows.contains(pid)
    }
}

@Suite struct HintScanPlanTests {
    private let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let right = CGRect(x: 1512, y: -200, width: 2560, height: 1440)
    private let frontmost: pid_t = 100

    private func context(mouse: CGPoint, frontmost: pid_t? = 100, screens: [CGRect]? = nil) -> HintScanContext {
        HintScanContext(frontmost: frontmost, mouseLocation: mouse, screens: screens ?? [primary, right])
    }

    private func hints(_ displays: HintDisplays) -> HintsConfig {
        var hints = HintsConfig()
        hints.displays = displays
        return hints
    }

    @Test func noFrontmostApp() {
        let plan = HintScanPlan.make(hints: hints(.all), collectSearchText: false,
                                     context: context(mouse: .zero, frontmost: nil), probe: HintFakeProbe())
        #expect(plan == nil)
    }

    @Test func allDisplaysScansTheFrontmostAppUnfiltered() throws {
        let probe = HintFakeProbe()
        let plan = try #require(HintScanPlan.make(hints: hints(.all), collectSearchText: true,
                                                  context: context(mouse: .zero), probe: probe))
        #expect(plan.pid == frontmost)
        #expect(plan.options.displayFilter == nil)
        #expect(plan.options.includeMenuBar)
        #expect(plan.options.collectSearchText)
        #expect(!plan.scansOtherApp)
        #expect(probe.calls.isEmpty)
    }

    @Test func optionsComeFromTheConfig() throws {
        var config = hints(.all)
        config.maxElements = 77
        config.includeMenuBar = false
        config.scanTimeout = 0.5
        let plan = try #require(HintScanPlan.make(hints: config, collectSearchText: false,
                                                  context: context(mouse: .zero), probe: HintFakeProbe()))
        #expect(plan.options.maxElements == 77)
        #expect(!plan.options.includeMenuBar)
        #expect(plan.options.timeout == 0.5)
        #expect(!plan.options.collectSearchText)
    }

    @Test func cursorDisplayWithAFrontmostWindowThere() throws {
        let probe = HintFakeProbe()
        probe.windows = [frontmost]
        probe.topmostOwner = [(right, 200)]
        let plan = try #require(HintScanPlan.make(hints: hints(.withCursor), collectSearchText: false,
                                                  context: context(mouse: CGPoint(x: 2000, y: 300)), probe: probe))
        #expect(plan.pid == frontmost)
        #expect(plan.options.displayFilter == right)
        #expect(plan.options.includeMenuBar)
    }

    @Test func cursorDisplayOwnedByAnotherApp() throws {
        let probe = HintFakeProbe()
        probe.topmostOwner = [(right, 200)]
        let plan = try #require(HintScanPlan.make(hints: hints(.withCursor), collectSearchText: false,
                                                  context: context(mouse: CGPoint(x: 2000, y: 300)), probe: probe))
        #expect(plan.pid == 200)
        #expect(plan.options.displayFilter == right)
        #expect(!plan.options.includeMenuBar) // the menu bar belongs to the frontmost app
        #expect(plan.scansOtherApp)
    }

    @Test func cursorDisplayWithNoWindowsKeepsTheFrontmostApp() throws {
        let plan = try #require(HintScanPlan.make(hints: hints(.withCursor), collectSearchText: false,
                                                  context: context(mouse: CGPoint(x: 100, y: 100)),
                                                  probe: HintFakeProbe()))
        #expect(plan.pid == frontmost)
        #expect(plan.options.displayFilter == primary)
        #expect(plan.options.includeMenuBar)
    }

    @Test func topmostOwnerIsTheFrontmostApp() throws {
        let probe = HintFakeProbe()
        probe.topmostOwner = [(primary, frontmost)]
        let plan = try #require(HintScanPlan.make(hints: hints(.withCursor), collectSearchText: false,
                                                  context: context(mouse: CGPoint(x: 10, y: 10)), probe: probe))
        #expect(plan.pid == frontmost)
        #expect(!plan.scansOtherApp)
    }

    @Test func cursorOnTheFarEdgeCountsForThatScreen() throws {
        let plan = try #require(HintScanPlan.make(hints: hints(.withCursor), collectSearchText: false,
                                                  context: context(mouse: CGPoint(x: 4072, y: 1240)),
                                                  probe: HintFakeProbe()))
        #expect(plan.options.displayFilter == right)
    }

    @Test func cursorOffEveryScreenFallsBackToThePrimary() throws {
        let plan = try #require(HintScanPlan.make(hints: hints(.withCursor), collectSearchText: false,
                                                  context: context(mouse: CGPoint(x: -500, y: -500)),
                                                  probe: HintFakeProbe()))
        #expect(plan.options.displayFilter == primary)
    }

    @Test func noScreensMeansNoFilter() throws {
        for displays in [HintDisplays.withCursor, .withFocusedWindow] {
            let probe = HintFakeProbe()
            probe.focusedWindow = CGRect(x: 0, y: 0, width: 100, height: 100)
            let plan = try #require(HintScanPlan.make(hints: hints(displays), collectSearchText: false,
                                                      context: context(mouse: .zero, screens: []), probe: probe))
            #expect(plan.options.displayFilter == nil)
            #expect(plan.pid == frontmost)
        }
    }

    @Test func focusedWindowDisplay() throws {
        let probe = HintFakeProbe()
        probe.focusedWindow = CGRect(x: 1700, y: 100, width: 800, height: 600)
        let plan = try #require(HintScanPlan.make(hints: hints(.withFocusedWindow), collectSearchText: false,
                                                  context: context(mouse: CGPoint(x: 10, y: 10)), probe: probe))
        #expect(plan.pid == frontmost)
        #expect(plan.options.displayFilter == right)
        #expect(probe.calls == ["focused"])
    }

    @Test func focusedWindowUnknownMeansNoFilter() throws {
        let plan = try #require(HintScanPlan.make(hints: hints(.withFocusedWindow), collectSearchText: false,
                                                  context: context(mouse: .zero), probe: HintFakeProbe()))
        #expect(plan.options.displayFilter == nil)
    }

    @Test func focusedWindowCenteredOffScreenUsesTheLargestOverlap() throws {
        let probe = HintFakeProbe()
        // Mostly on the primary display, center below every screen.
        probe.focusedWindow = CGRect(x: 100, y: 700, width: 600, height: 1200)
        let plan = try #require(HintScanPlan.make(hints: hints(.withFocusedWindow), collectSearchText: false,
                                                  context: context(mouse: .zero), probe: probe))
        #expect(plan.options.displayFilter == primary)
    }

    @Test func focusedWindowOnNoScreenMeansNoFilter() throws {
        let probe = HintFakeProbe()
        probe.focusedWindow = CGRect(x: -5000, y: -5000, width: 100, height: 100)
        let plan = try #require(HintScanPlan.make(hints: hints(.withFocusedWindow), collectSearchText: false,
                                                  context: context(mouse: .zero), probe: probe))
        #expect(plan.options.displayFilter == nil)
    }

    @Test func screenLookups() {
        let screens = [primary, right]
        #expect(HintScanContext.screen(containing: CGPoint(x: 1512, y: 0), in: screens) == right)
        #expect(HintScanContext.screen(containing: CGPoint(x: 1511.5, y: 981.5), in: screens) == primary)
        #expect(HintScanContext.screen(containing: CGPoint(x: 0, y: 982.5), in: screens) == primary)
        #expect(HintScanContext.screen(containing: CGPoint(x: 0, y: 1500), in: screens) == nil)
        #expect(HintScanContext.screen(for: CGRect(x: 1400, y: 0, width: 400, height: 300), in: screens) == right)
    }
}
