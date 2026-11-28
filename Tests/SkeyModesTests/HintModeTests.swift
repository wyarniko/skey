import CoreGraphics
import Foundation
import Testing
import SkeyCore
import SkeyOverlay
import SkeyPlatform
@testable import SkeyModes

/// Hint mode driven with fakes: two targets labeled "s" (left) and "a" (right) with the default alphabet.
@MainActor
final class HintHarness {
    nonisolated static let left = CGRect(x: 10, y: 10, width: 40, height: 20)
    nonisolated static let right = CGRect(x: 100, y: 10, width: 40, height: 20)

    let pointer = ModeFakePointer(cursor: CGPoint(x: 300, y: 300))
    let overlay = ModeFakeOverlay()
    let scanner = ModeFakeScanner()
    let missionControl = ModeFakeMissionControlWatch()
    var preparation: HintScanPlan.Preparation = .plan(HintScanPlan(pid: 4242, options: ScanOptions()))
    /// `checkMissionControl` of every prepare call.
    var prepareCalls: [Bool] = []
    var sounds: [ModeSound] = []
    var handovers: [ModeKind] = []
    var finishes = 0
    private(set) var mode: HintMode!

    init(roles: (String, String) = ("AXButton", "AXButton"), edit: (inout SkeyConfig) -> Void = { _ in }) {
        scanner.targets = [ModeFakeTargets.target(Self.right, role: roles.1), ModeFakeTargets.target(Self.left, role: roles.0)]
        let store = ModeFakeStores.make(edit)
        let env = HintMode.Environment(
            pointer: pointer,
            overlay: overlay,
            scanner: scanner,
            prepare: { [unowned self] _, checkMissionControl, completion in
                self.prepareCalls.append(checkMissionControl)
                completion(self.preparation)
            },
            playSound: { [unowned self] in self.sounds.append($0) },
            missionControlWatch: missionControl.watch
        )
        mode = HintMode(configStore: store, environment: env)
        mode.finish = { [unowned self] in self.finishes += 1 }
        mode.switchMode = { [unowned self] kind in
            self.handovers.append(kind)
            self.mode.deactivate()
        }
    }

    func down(_ c: String, _ modifiers: Modifiers = [], text: String? = nil) -> KeyDisposition {
        mode.handle(ModeKeys.down(c, modifiers: modifiers, text: text))
    }
}

private let leftCenter = CGPoint(x: 30, y: 20)

@MainActor
@Suite struct HintModeTests {
    @Test func labelsInReadingOrderAndClick() throws {
        let h = HintHarness()
        h.mode.activate()
        let shown = try #require(h.overlay.hints.last)
        #expect(shown.labels.map(\.label) == ["s", "a"])
        #expect(shown.labels.first?.anchor == HintHarness.left)
        #expect(h.down("s") == .consume)
        #expect(h.pointer.calls == [.click(leftCenter, .left, 1, [])])
        #expect(h.finishes == 1)
        #expect(h.overlay.hideAllCount >= 1)
        #expect(h.prepareCalls == [true])
    }

    @Test func scansThePlansProcessWithItsOptions() throws {
        var options = ScanOptions()
        options.displayFilter = CGRect(x: 0, y: 0, width: 800, height: 600)
        options.includeMenuBar = false
        let h = HintHarness()
        h.preparation = .plan(HintScanPlan(pid: 77, options: options, scansOtherApp: true))
        h.mode.activate()
        let scan = try #require(h.scanner.scans.first)
        #expect(scan.pid == 77)
        #expect(scan.options.displayFilter == options.displayFilter)
        #expect(!scan.options.includeMenuBar)
    }

    @Test func slashHandsOverToSearch() {
        let h = HintHarness()
        h.mode.activate()
        #expect(h.down("/") == .consume)
        #expect(h.handovers == [.search])
        #expect(h.pointer.calls.isEmpty)
        #expect(h.finishes == 0)
    }

    @Test func slashHandsOverWhileScanning() {
        let h = HintHarness()
        h.scanner.completesImmediately = false
        h.mode.activate()
        _ = h.down("/")
        #expect(h.handovers == [.search])
        #expect(h.scanner.cancelCount == 1)
    }

    @Test func slashInTheAlphabetIsALabelKey() throws {
        let h = HintHarness { $0.hints.alphabet = "/s" }
        h.mode.activate()
        #expect(h.overlay.hints.last?.labels.map(\.label) == ["/", "s"])
        _ = h.down("/")
        #expect(h.handovers.isEmpty)
        #expect(h.pointer.calls == [.click(leftCenter, .left, 1, [])])
    }

    @Test func noHandoverWithoutACoordinatorJustEnds() {
        let h = HintHarness()
        h.mode.switchMode = { _ in }
        h.mode.activate()
        _ = h.down("/")
        #expect(h.finishes == 1)
    }

    @Test func missionControlHandsOverToTheWindowSwitcher() {
        let h = HintHarness()
        h.preparation = .missionControl
        h.mode.activate()
        #expect(h.handovers == [.windows])
        #expect(h.scanner.scans.isEmpty)
        #expect(h.overlay.hints.isEmpty)
    }

    @Test func missionControlOpeningOverTheLabelsHandsOver() {
        let h = HintHarness()
        h.mode.activate()
        #expect(h.missionControl.starts == 1)
        #expect(h.overlay.hints.count == 1)
        h.missionControl.open()
        #expect(h.handovers == [.windows])
        #expect(h.overlay.hideAllCount >= 1)
        #expect(!h.missionControl.isRunning)
        // The stale labels are gone: typing one clicks nothing.
        #expect(h.down("s") == .pass)
        #expect(h.pointer.calls.isEmpty)
    }

    @Test func missionControlOpeningWhileScanningHandsOver() {
        let h = HintHarness()
        h.scanner.completesImmediately = false
        h.mode.activate()
        h.missionControl.open()
        #expect(h.handovers == [.windows])
        #expect(h.scanner.cancelCount == 1)
        h.scanner.complete() // a late scan result draws nothing
        #expect(h.overlay.hints.isEmpty)
    }

    @Test func missionControlOpeningDuringAChainWaitHandsOver() async throws {
        let h = HintHarness {
            $0.hints.chainByDefault = true
            $0.hints.chainDelay = 0.05
        }
        h.mode.activate()
        _ = h.down("s")
        #expect(h.pointer.clicks.count == 1)
        h.missionControl.open()
        #expect(h.handovers == [.windows])
        try await settleModeTests()
        #expect(h.scanner.scans.count == 1) // no relabel after the chain delay
    }

    @Test func endingStopsTheMissionControlWatch() {
        let h = HintHarness()
        h.mode.activate()
        _ = h.mode.handle(ModeKeys.special(KeyCode.escape))
        #expect(h.finishes == 1)
        #expect(!h.missionControl.isRunning)
        h.missionControl.open()
        #expect(h.handovers.isEmpty)
    }

    @Test func noActiveApp() {
        let h = HintHarness()
        h.preparation = .noActiveApp
        h.mode.activate()
        #expect(h.finishes == 1)
        #expect(h.overlay.flashes == ["No active app"])
        #expect(h.scanner.scans.isEmpty)
    }

    @Test func noTargets() {
        let h = HintHarness()
        h.scanner.targets = []
        h.mode.activate()
        #expect(h.finishes == 1)
        #expect(h.overlay.flashes == ["No clickable elements"])
    }

    @Test func keysTypedWhileScanningAreReplayed() {
        let h = HintHarness()
        h.scanner.completesImmediately = false
        h.mode.activate()
        _ = h.down("s")
        #expect(h.pointer.calls.isEmpty)
        h.scanner.complete()
        #expect(h.pointer.calls == [.click(leftCenter, .left, 1, [])])
    }

    @Test func modifiersOfTheLastLetterArePassed() {
        let h = HintHarness()
        h.mode.activate()
        _ = h.down("s", [.command])
        #expect(h.pointer.calls == [.click(leftCenter, .left, 1, [.command])])
    }

    @Test func holdKeysOfTheLastLetterChangeTheClick() {
        let h = HintHarness {
            $0.general.holdKeys.rightButton = ["rightCommand"]
            $0.general.holdKeys.move = ["leftOption"]
            $0.general.holdKeys.drag = ["leftCommand"]
        }
        h.mode.activate()
        var event = ModeKeys.down("s", modifiers: [.command, .shift])
        event.heldModifierKeys = [KeyCode.rightCommand, KeyCode.leftShift]
        _ = h.mode.handle(event)
        #expect(h.pointer.calls == [.click(leftCenter, .right, 1, [.shift])])
    }

    @Test func holdForMoveHovers() {
        let h = HintHarness { $0.general.holdKeys.move = ["leftOption"] }
        h.mode.activate()
        var event = ModeKeys.down("s", modifiers: [.option])
        event.heldModifierKeys = [KeyCode.leftOption]
        _ = h.mode.handle(event)
        #expect(h.pointer.calls == [.move(leftCenter)])
    }

    @Test func holdForDragDoesNothingInHintMode() {
        let h = HintHarness { $0.general.holdKeys.drag = ["leftCommand"] }
        h.mode.activate()
        var event = ModeKeys.down("s", modifiers: [.command])
        event.heldModifierKeys = [KeyCode.leftCommand]
        _ = h.mode.handle(event)
        #expect(h.pointer.calls == [.click(leftCenter, .left, 1, [.command])])
    }

    @Test func tabCyclesToRightClickAndMove() {
        let h = HintHarness()
        h.mode.activate()
        _ = h.mode.handle(ModeKeys.special(KeyCode.tab))
        #expect(h.overlay.huds.last == "Right click")
        _ = h.mode.handle(ModeKeys.special(KeyCode.tab, modifiers: [.shift]))
        _ = h.mode.handle(ModeKeys.special(KeyCode.tab, modifiers: [.shift]))
        #expect(h.overlay.huds.last == "Move")
        _ = h.down("s")
        #expect(h.pointer.calls == [.move(leftCenter)])
    }

    @Test func soundsForClickAndNoMatch() {
        let h = HintHarness { $0.general.playSounds = true }
        h.mode.activate()
        _ = h.down("d") // in the alphabet, no such label
        #expect(h.sounds == [.noMatch])
        _ = h.down("s")
        #expect(h.sounds == [.noMatch, .click])
    }

    @Test func hideParksExceptAfterMenuClicks() async throws {
        let h = HintHarness(roles: ("AXMenuBarItem", "AXButton")) { $0.general.afterClick = .hide }
        h.mode.activate()
        _ = h.down("s") // the menu bar item
        try await settleModeTests()
        #expect(!h.pointer.calls.contains { if case .park = $0 { return true } else { return false } })

        let other = HintHarness(roles: ("AXMenuBarItem", "AXButton")) { $0.general.afterClick = .hide }
        other.mode.activate()
        _ = other.down("a") // the button
        try await settleModeTests()
        #expect(other.pointer.calls.last == .park(CGPoint(x: 120, y: 20)))
    }

    @Test func restoreMovesBack() async throws {
        let h = HintHarness { $0.general.afterClick = .restore }
        h.mode.activate()
        _ = h.down("s")
        try await settleModeTests()
        #expect(h.pointer.calls.last == .move(CGPoint(x: 300, y: 300)))
    }

    @Test func chainOnAnotherAppToleratesTheAppSwitch() async throws {
        let h = HintHarness {
            $0.hints.chainByDefault = true
            $0.hints.chainDelay = 0
        }
        h.preparation = .plan(HintScanPlan(pid: 77, options: ScanOptions(), scansOtherApp: true))
        h.mode.activate()
        #expect(!h.mode.toleratesAppSwitch)
        _ = h.down("s")
        #expect(h.pointer.clicks.count == 1)
        #expect(h.finishes == 0)
        #expect(h.mode.toleratesAppSwitch)
        try await settleModeTests()
        // Relabeled (the scan plan checks Mission Control on activation only; the watch covers the rest); the
        // relabel ends the tolerance.
        #expect(h.prepareCalls == [true, false])
        #expect(h.overlay.hints.count == 2)
        #expect(!h.mode.toleratesAppSwitch)
    }

    @Test func chainOnTheFrontmostAppDoesNotTolerateAppSwitches() {
        let h = HintHarness { $0.hints.chainByDefault = true }
        h.mode.activate()
        _ = h.down("s")
        #expect(h.finishes == 0)
        #expect(!h.mode.toleratesAppSwitch)
        h.mode.deactivate()
    }

    @Test func chainStopsAfterATextInput() {
        let h = HintHarness { $0.hints.chainByDefault = true }
        h.scanner.targets = [ModeFakeTargets.target(HintHarness.left, role: "AXTextField", isTextInput: true)]
        h.mode.activate()
        _ = h.down("s")
        #expect(h.pointer.clicks.count == 1)
        #expect(h.finishes == 1)
    }
}

@Suite struct HintKeyRoutingTests {
    private let alphabet: Set<String> = ["s", "a", "d"]

    @Test func specialKeys() {
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.escape), alphabet: alphabet) == .exit)
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.tab), alphabet: alphabet) == .nextAction)
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.tab, modifiers: [.shift]), alphabet: alphabet)
            == .previousAction)
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.tab, isRepeat: true), alphabet: alphabet) == .ignore)
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.returnKey), alphabet: alphabet) == .toggleChain)
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.returnKey, isRepeat: true), alphabet: alphabet) == .ignore)
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.backspace, isRepeat: true), alphabet: alphabet) == .type)
        #expect(HintMode.action(for: ModeKeys.special(KeyCode.space), alphabet: alphabet) == .ignore)
    }

    @Test func letters() {
        #expect(HintMode.action(for: ModeKeys.down("s"), alphabet: alphabet) == .type)
        #expect(HintMode.action(for: ModeKeys.down("s", modifiers: [.command]), alphabet: alphabet) == .type)
        #expect(HintMode.action(for: ModeKeys.down("s", isRepeat: true), alphabet: alphabet) == .ignore)
        #expect(HintMode.action(for: ModeKeys.down("q"), alphabet: alphabet) == .ignore)
    }

    @Test func slashOpensSearch() {
        #expect(HintMode.action(for: ModeKeys.down("/"), alphabet: alphabet) == .openSearch)
        // ⇧/ ("?") is the same key.
        #expect(HintMode.action(for: ModeKeys.down("/", modifiers: [.shift], text: "?"), alphabet: alphabet)
            == .openSearch)
        // AZERTY: "/" is ⇧ on the ":" key.
        #expect(HintMode.action(for: ModeKeys.down(":", modifiers: [.shift], text: "/"), alphabet: alphabet)
            == .openSearch)
        // Russian layout active, ABC as the ASCII-capable layout: the base character is "/".
        #expect(HintMode.action(for: ModeKeys.down("/", text: "."), alphabet: alphabet) == .openSearch)
    }

    @Test func slashDoesNotOpenSearch() {
        #expect(HintMode.action(for: ModeKeys.down("/", modifiers: [.command]), alphabet: alphabet) == .ignore)
        #expect(HintMode.action(for: ModeKeys.down("/", modifiers: [.control]), alphabet: alphabet) == .ignore)
        #expect(HintMode.action(for: ModeKeys.down("/", isRepeat: true), alphabet: alphabet) == .ignore)
        #expect(HintMode.action(for: ModeKeys.down("/"), alphabet: alphabet.union(["/"])) == .type)
        // A label letter wins over the text it types.
        #expect(HintMode.action(for: ModeKeys.down("s", modifiers: [.shift], text: "/"), alphabet: alphabet) == .type)
    }
}
