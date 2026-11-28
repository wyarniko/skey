import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import SkeyCore
@testable import SkeyModes
@testable import SkeyOverlay
@testable import SkeyPlatform

// The window switcher's pure parts, and the mode driven with fakes: no window list, no AX, no panels, no focusing.

private func key(_ code: UInt16, _ character: String? = nil, mods: Modifiers = [], isRepeat: Bool = false)
    -> KeyEvent {
    KeyEvent(keyCode: code, phase: .down, isRepeat: isRepeat, modifiers: mods, character: character)
}

private func letter(_ c: Character, mods: Modifiers = []) -> KeyEvent {
    key(KeyCode.ansiKeyCode(for: c) ?? 0, String(c), mods: mods)
}

private func window(_ id: CGWindowID, app: String, title: String, frame: CGRect, order: Int) -> WindowInfo {
    WindowInfo(windowID: id, pid: pid_t(1000 + Int(id)), appName: app, bundleIdentifier: nil, title: title,
               frame: frame, order: order, axWindow: nil)
}

@Suite struct WindowKeyTests {
    let alphabet: Set<String> = ["a", "s", "d"]

    @Test func routes() {
        #expect(WindowKey.route(key(KeyCode.escape), alphabet: alphabet) == .exit)
        #expect(WindowKey.route(key(KeyCode.backspace), alphabet: alphabet) == .backspace)
        #expect(WindowKey.route(letter("a"), alphabet: alphabet) == .letter("a", shift: false))
        #expect(WindowKey.route(letter("s", mods: [.shift]), alphabet: alphabet) == .letter("s", shift: true))
        #expect(WindowKey.route(letter("x"), alphabet: alphabet) == .ignore)
        #expect(WindowKey.route(letter("a", mods: [.command]), alphabet: alphabet) == .letter("a", shift: false))
        #expect(WindowKey.route(key(KeyCode.a, "a", isRepeat: true), alphabet: alphabet) == .ignore)
        #expect(WindowKey.route(key(KeyCode.tab), alphabet: alphabet) == .ignore)
    }
}

@Suite struct WindowLabelSessionTests {
    @Test func typingSelects() {
        var s = WindowLabelSession(alphabet: "asd")
        #expect(s.setLabels(["a", "s", "d"]) == .redraw)
        #expect(s.handle(letter("s")) == .select(index: 1, shift: false))
    }

    @Test func twoLetterLabelsAndBackspace() {
        var s = WindowLabelSession(alphabet: "as")
        let labels = LabelGenerator.labels(count: 4, alphabet: "as") // aa as sa ss
        _ = s.setLabels(labels)
        #expect(s.handle(letter("s")) == .redraw)
        #expect(s.typed == "s")
        #expect(s.handle(key(KeyCode.backspace)) == .redraw)
        #expect(s.typed == "")
        #expect(s.handle(key(KeyCode.backspace)) == .none)
        _ = s.handle(letter("s"))
        #expect(s.handle(letter("a", mods: [.shift])) == .select(index: 2, shift: true))
    }

    @Test func noMatchAndExit() {
        var s = WindowLabelSession(alphabet: "asd")
        _ = s.setLabels(["a", "s"])
        #expect(s.handle(letter("d")) == .noMatch)
        #expect(s.handle(letter("x")) == .none)
        #expect(s.handle(key(KeyCode.escape)) == .exit)
    }

    @Test func keysWhileLoadingAreReplayed() {
        var s = WindowLabelSession(alphabet: "as")
        #expect(!s.isReady)
        #expect(s.handle(letter("s")) == .none)
        #expect(s.handle(key(KeyCode.backspace)) == .none)
        #expect(s.handle(letter("a")) == .none)
        #expect(s.handle(letter("s", mods: [.shift])) == .none)
        #expect(s.setLabels(["aa", "as", "sa", "ss"]) == .select(index: 1, shift: true))
    }

    @Test func escapeWhileLoadingExitsAtOnce() {
        var s = WindowLabelSession(alphabet: "as")
        _ = s.handle(letter("a"))
        #expect(s.handle(key(KeyCode.escape)) == .exit)
    }

    @Test func replayStopsAtNothingButSelection() {
        var s = WindowLabelSession(alphabet: "asd")
        _ = s.handle(letter("d")) // no such label once loaded
        _ = s.handle(letter("a"))
        #expect(s.setLabels(["a", "s"]) == .select(index: 0, shift: false))
    }
}

@Suite struct WindowSwitcherLayoutTests {
    let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900)]

    @Test func itemsFrontToBack() {
        let windows = [
            window(1, app: "Safari", title: "Apple", frame: CGRect(x: 0, y: 0, width: 800, height: 600), order: 0),
            window(2, app: "Notes", title: "", frame: CGRect(x: 400, y: 300, width: 800, height: 500), order: 1),
        ]
        let items = WindowSwitcherLayout.items(windows: windows, screens: screens, alphabet: "asdf")
        let anchors = WindowLabelPlacement.anchors(frames: windows.map(\.frame), screens: screens)
        #expect(items.map(\.label) == ["a", "s"])
        #expect(items.map(\.appName) == ["Safari", "Notes"])
        #expect(items.map(\.title) == ["Apple", ""])
        #expect(items.map(\.frame) == windows.map(\.frame))
        #expect(items.map(\.pid) == [1001, 1002])
        #expect(items.map(\.anchor) == anchors.map(\.point))
        #expect(items.map(\.covered) == anchors.map(\.covered))
    }

    @Test func manyWindowsGetLongerLabels() {
        let windows = (0 ..< 5).map {
            window(CGWindowID($0), app: "App", title: "\($0)", frame: CGRect(x: 0, y: 0, width: 200, height: 100),
                   order: $0)
        }
        let items = WindowSwitcherLayout.items(windows: windows, screens: screens, alphabet: "as")
        #expect(items.map(\.label) == LabelGenerator.labels(count: 5, alphabet: "as"))
        #expect(WindowSwitcherLayout.items(windows: [], screens: screens, alphabet: "as").isEmpty)
    }

    @Test func missionControlOrderPutsDesktopsLast() {
        let entries = [
            MissionControlEntry(kind: .space, title: "Desktop 2", frame: CGRect(x: 600, y: 0, width: 100, height: 60)),
            MissionControlEntry(kind: .window, title: "Front", frame: CGRect(x: 500, y: 300, width: 300, height: 200)),
            MissionControlEntry(kind: .space, title: "Desktop 1", frame: CGRect(x: 400, y: 0, width: 100, height: 60)),
            MissionControlEntry(kind: .window, title: "Back", frame: CGRect(x: 100, y: 300, width: 300, height: 200)),
        ]
        let order = WindowSwitcherLayout.missionControlOrder(entries)
        #expect(order == [1, 3, 2, 0])
        let items = WindowSwitcherLayout.missionControlItems(order.map { entries[$0] }, alphabet: "asdf")
        #expect(items.map(\.label) == ["a", "s", "d", "f"])
        #expect(items.map(\.title) == ["Front", "Back", "Desktop 1", "Desktop 2"])
        #expect(items.map(\.appName) == ["", "", "Desktop", "Desktop"])
        #expect(items[0].anchor == CGPoint(x: 650, y: 400))
        #expect(items[0].frame == entries[1].frame)
        #expect(items.allSatisfy { !$0.covered && $0.pid == 0 })
    }

    @Test func shiftInvertsMoveCursor() {
        #expect(WindowSwitcherLayout.movesCursor(setting: false, shift: false) == false)
        #expect(WindowSwitcherLayout.movesCursor(setting: false, shift: true) == true)
        #expect(WindowSwitcherLayout.movesCursor(setting: true, shift: false) == true)
        #expect(WindowSwitcherLayout.movesCursor(setting: true, shift: true) == false)
    }

    @Test func fontSizeIsClamped() {
        #expect(WindowSwitcherLayout.fontSize(18) == 18)
        #expect(WindowSwitcherLayout.fontSize(2) == 8)
        #expect(WindowSwitcherLayout.fontSize(500) == 72)
        #expect(WindowSwitcherLayout.fontSize(.nan) == 18)
    }
}

/// Window label recorder.
private final class WindowFakeOverlay: WindowOverlayDrawing {
    var windows: [WindowOverlayState] = []
    var flashes: [String] = []
    var hideAllCount = 0

    func showWindows(_ state: WindowOverlayState) { windows.append(state) }
    func showHints(_ state: HintOverlayState) {}
    func showGrid(_ state: GridOverlayState) {}
    func showHUD(_ text: String, screenPoint: CGPoint?) {}
    func flashHUD(_ text: String, duration: TimeInterval, screenPoint: CGPoint?) { flashes.append(text) }
    func hideHUD() {}
    func hideAll() { hideAllCount += 1 }
}

/// The window switcher driven with fakes: two windows, or the Mission Control overview when
/// `missionControlShowing` is set before activation.
@MainActor
private final class WindowHarness {
    let pointer = ModeFakePointer()
    let overlay = WindowFakeOverlay()
    let watch = ModeFakeMissionControlWatch()
    var windows = [
        window(1, app: "Safari", title: "Apple", frame: CGRect(x: 0, y: 0, width: 800, height: 600), order: 0),
        window(2, app: "Notes", title: "", frame: CGRect(x: 400, y: 300, width: 800, height: 500), order: 1),
    ]
    /// Listing and settling complete at once unless held.
    var holdListing = false
    var holdSettling = false
    var missionControlShowing = false
    var missionControlTargets: [MissionControlTarget]? = [
        MissionControlTarget(element: AXUIElementCreateApplication(getpid()), kind: .window, title: "Front",
                             frame: CGRect(x: 500, y: 300, width: 300, height: 200)),
        MissionControlTarget(element: AXUIElementCreateApplication(getpid()), kind: .space, title: "Desktop 1",
                             frame: CGRect(x: 400, y: 0, width: 100, height: 60)),
    ]
    private(set) var focused: [CGWindowID] = []
    private(set) var pressed: [String] = []
    private(set) var cancels = 0
    var handovers: [ModeKind] = []
    var finishes = 0
    private(set) var mode: WindowMode!

    init() {
        let env = WindowMode.Environment(
            pointer: pointer,
            overlay: overlay,
            listWindows: { [weak self] completion in
                guard let self, !self.holdListing else { return }
                completion(self.windows)
            },
            cancelListing: { [weak self] in self?.cancels += 1 },
            focusWindow: { [weak self] window in
                self?.focused.append(window.windowID)
                return true
            },
            checkMissionControl: { [weak self] completion in completion(self?.missionControlShowing ?? false) },
            settledMissionControl: { [weak self] completion in
                guard let self, !self.holdSettling else { return }
                completion(self.missionControlTargets)
            },
            pressMissionControl: { [weak self] target in self?.pressed.append(target.title) },
            missionControlWatch: watch.watch,
            screens: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] },
            playSound: { _ in }
        )
        mode = WindowMode(configStore: ModeFakeStores.make(), environment: env)
        mode.finish = { [weak self] in self?.finishes += 1 }
        mode.switchMode = { [weak self] kind in
            self?.handovers.append(kind)
            self?.mode.deactivate()
        }
    }

    var labels: [String] { overlay.windows.last?.items.map(\.label) ?? [] }

    func type(_ label: String) -> [KeyDisposition] {
        label.map { mode.handle(ModeKeys.down(String($0))) }
    }

    func escape() -> KeyDisposition { mode.handle(ModeKeys.special(KeyCode.escape)) }
}

@MainActor
@Suite struct WindowModeTests {
    @Test func labelsFocusTheWindow() async throws {
        let h = WindowHarness()
        h.mode.activate()
        #expect(h.labels.count == 2)
        let second = try #require(h.labels.last)
        #expect(h.type(second).allSatisfy { $0 == .consume })
        #expect(h.finishes == 1)
        try await settleModeTests(0.05)
        #expect(h.focused == [2])
    }

    @Test func escapeOnTheDesktopIsConsumed() {
        let h = WindowHarness()
        h.mode.activate()
        #expect(h.escape() == .consume)
        #expect(h.finishes == 1)
    }

    @Test func missionControlOpeningOverTheLabelsRestartsTheSwitcher() {
        let h = WindowHarness()
        h.mode.activate()
        #expect(h.watch.starts == 1)
        h.watch.open()
        // The fresh switcher's activation finds the overview and labels it.
        #expect(h.handovers == [.windows])
        #expect(!h.watch.isRunning)
    }

    @Test func missionControlOpeningWhileListingRestartsTheSwitcher() {
        let h = WindowHarness()
        h.holdListing = true
        h.mode.activate()
        #expect(h.labels.isEmpty)
        h.watch.open()
        #expect(h.handovers == [.windows])
        #expect(h.cancels == 1)
    }

    @Test func escapeOverMissionControlAlsoReachesTheDock() {
        let h = WindowHarness()
        h.missionControlShowing = true
        h.mode.activate()
        #expect(h.labels.count == 2)
        #expect(h.watch.starts == 0) // the overview is already open
        #expect(h.escape() == .pass)
        #expect(h.finishes == 1)
        #expect(h.mode.handle(ModeKeys.special(KeyCode.escape)) == .pass) // ended: nothing left to consume
    }

    @Test func escapeWhileTheOverviewSettlesAlsoReachesTheDock() {
        let h = WindowHarness()
        h.missionControlShowing = true
        h.holdSettling = true
        h.mode.activate()
        #expect(h.escape() == .pass)
        #expect(h.finishes == 1)
    }

    @Test func otherKeysOverMissionControlAreConsumed() throws {
        let h = WindowHarness()
        h.missionControlShowing = true
        h.mode.activate()
        #expect(h.mode.handle(ModeKeys.special(KeyCode.tab)) == .consume)
        let first = try #require(h.labels.first)
        #expect(h.type(first).allSatisfy { $0 == .consume })
        #expect(h.pressed == ["Front"])
        #expect(h.finishes == 1)
    }

    @Test func dispositions() {
        #expect(WindowMode.disposition(for: .exit, overMissionControl: true) == .pass)
        #expect(WindowMode.disposition(for: .exit, overMissionControl: false) == .consume)
        #expect(WindowMode.disposition(for: .redraw, overMissionControl: true) == .consume)
        #expect(WindowMode.disposition(for: .select(index: 0, shift: false), overMissionControl: true) == .consume)
    }
}
