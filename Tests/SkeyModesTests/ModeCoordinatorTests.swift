import Foundation
import Testing
import SkeyCore
import SkeyPlatform
@testable import SkeyModes

@Suite struct ModeTransitionTests {
    @Test func toggle() {
        #expect(ModeTransition.toggle(.grid, active: nil, blocker: nil) == .activate(.grid))
        #expect(ModeTransition.toggle(.grid, active: .grid, blocker: nil) == .close)
        #expect(ModeTransition.toggle(.free, active: .grid, blocker: nil) == .replace(.free))
        // Closing is always allowed; starting is refused while blocked.
        #expect(ModeTransition.toggle(.grid, active: .grid, blocker: "Secure input is on") == .close)
        #expect(ModeTransition.toggle(.grid, active: nil, blocker: "x") == .refuse("x"))
        #expect(ModeTransition.toggle(.search, active: .hints, blocker: "x") == .refuse("x"))
    }

    @Test func set() {
        #expect(ModeTransition.set(.windows, on: true, active: nil, blocker: nil) == .activate(.windows))
        #expect(ModeTransition.set(.windows, on: true, active: .windows, blocker: nil) == .none)
        #expect(ModeTransition.set(.windows, on: true, active: .hints, blocker: nil) == .replace(.windows))
        #expect(ModeTransition.set(.windows, on: false, active: .windows, blocker: "x") == .close)
        #expect(ModeTransition.set(.windows, on: false, active: .hints, blocker: nil) == .none)
        #expect(ModeTransition.set(.windows, on: false, active: nil, blocker: nil) == .none)
        #expect(ModeTransition.set(.windows, on: true, active: nil, blocker: "x") == .refuse("x"))
    }

    @Test func handover() {
        #expect(ModeTransition.handover(to: .free, active: .grid, blocker: nil) == .replace(.free))
        #expect(ModeTransition.handover(to: .search, active: .hints, blocker: nil) == .replace(.search))
        #expect(ModeTransition.handover(to: .grid, active: .grid, blocker: nil) == .replace(.grid))
        #expect(ModeTransition.handover(to: .free, active: .grid, blocker: "x") == .refuse("x"))
        #expect(ModeTransition.handover(to: .free, active: nil, blocker: nil) == .none)
    }

    @Test func refusedActivationsDidNotAct() {
        #expect(!ModeTransition.refuse("x").acted)
        #expect(ModeTransition.close.acted)
        #expect(ModeTransition.replace(.free).acted)
    }
}

/// A mode that records its lifecycle; `onActivate` runs inside `activate()`.
final class CoordinatorTestMode: Mode {
    let kind: ModeKind
    var finish: () -> Void = {}
    var switchMode: (ModeKind) -> Void = { _ in }
    var onActivate: ((CoordinatorTestMode) -> Void)?
    /// Combos `claimsHotkey` answers true for.
    var claimed: [KeyCombo] = []
    private(set) var activations = 0
    private(set) var deactivations = 0
    private(set) var handled: [KeyEvent] = []

    init(kind: ModeKind) { self.kind = kind }

    func activate() {
        activations += 1
        onActivate?(self)
    }

    func deactivate() { deactivations += 1 }
    func handle(_ event: KeyEvent) -> KeyDisposition {
        handled.append(event)
        return .consume
    }
    func claimsHotkey(_ combo: KeyCombo) -> Bool { claimed.contains(combo) }
}

@MainActor
final class CoordinatorHarness {
    let interceptor = KeyboardInterceptor() // never started: no event tap
    var blocker: String?
    var flashes: [String] = []
    var notifications: [ModeKind?] = []
    var created: [CoordinatorTestMode] = []
    var configure: ((CoordinatorTestMode) -> Void)?
    var soundPreloads = 0
    let store: ConfigStore
    private(set) var coordinator: ModeCoordinator!

    init(edit: (inout SkeyConfig) -> Void = { _ in }) {
        store = ModeFakeStores.make(edit)
        let hooks = ModeCoordinator.Hooks(
            makeMode: { [unowned self] kind in
                let mode = CoordinatorTestMode(kind: kind)
                self.configure?(mode)
                self.created.append(mode)
                return mode
            },
            activationBlocker: { [unowned self] in self.blocker },
            flashHUD: { [unowned self] in self.flashes.append($0) },
            preloadSounds: { [unowned self] in self.soundPreloads += 1 }
        )
        coordinator = ModeCoordinator(configStore: store, interceptor: interceptor, hooks: hooks)
        coordinator.onActiveModeChange = { [unowned self] in self.notifications.append($0) }
    }
}

@MainActor
@Suite struct ModeCoordinatorTests {
    @Test func toggleActivatesAndCloses() {
        let h = CoordinatorHarness()
        h.coordinator.toggle(.grid)
        #expect(h.coordinator.activeKind == .grid)
        #expect(h.created.first?.activations == 1)
        h.coordinator.toggle(.grid)
        #expect(h.coordinator.activeKind == nil)
        #expect(h.created.first?.deactivations == 1)
        #expect(h.notifications == [.grid, nil])
    }

    @Test func toggleSwitchesWithoutAnIdleNotification() {
        let h = CoordinatorHarness()
        h.coordinator.toggle(.hints)
        h.coordinator.toggle(.free)
        #expect(h.coordinator.activeKind == .free)
        #expect(h.created.map(\.kind) == [.hints, .free])
        #expect(h.created[0].deactivations == 1)
        #expect(h.notifications == [.hints, .free])
        h.coordinator.deactivate()
    }

    @Test func handoverReplacesTheModeLikeAHotkeySwitch() {
        let h = CoordinatorHarness()
        h.coordinator.toggle(.grid)
        let grid = h.created[0]
        grid.switchMode(.free)
        #expect(h.coordinator.activeKind == .free)
        #expect(grid.deactivations == 1)
        #expect(h.created.last?.activations == 1)
        #expect(h.notifications == [.grid, .free])
        #expect(h.flashes.isEmpty)
        h.coordinator.deactivate()
    }

    @Test func handoverFromInsideActivate() {
        // Hint mode over Mission Control hands over to the window switcher while it activates.
        let h = CoordinatorHarness()
        h.configure = { mode in
            if mode.kind == .hints { mode.onActivate = { $0.switchMode(.windows) } }
        }
        h.coordinator.toggle(.hints)
        #expect(h.coordinator.activeKind == .windows)
        #expect(h.created.map(\.kind) == [.hints, .windows])
        #expect(h.notifications == [.hints, .windows])
        h.coordinator.deactivate()
    }

    @Test func blockedHandoverEndsTheModeWithTheReason() {
        let h = CoordinatorHarness()
        h.coordinator.toggle(.hints)
        h.blocker = "Secure input is on"
        h.created[0].switchMode(.search)
        #expect(h.coordinator.activeKind == nil)
        #expect(h.created.count == 1)
        #expect(h.created[0].deactivations == 1)
        #expect(h.flashes == ["Secure input is on"])
        #expect(h.notifications == [.hints, nil])
    }

    @Test func staleModesCannotHandOverOrFinish() {
        let h = CoordinatorHarness()
        h.coordinator.toggle(.hints)
        let old = h.created[0]
        h.coordinator.toggle(.grid)
        old.switchMode(.search)
        old.finish()
        #expect(h.coordinator.activeKind == .grid)
        #expect(h.created.count == 2)
        h.coordinator.deactivate()
    }

    @Test func handoverToTheSameKindRestartsIt() {
        let h = CoordinatorHarness()
        h.coordinator.toggle(.grid)
        h.created[0].switchMode(.grid)
        #expect(h.coordinator.activeKind == .grid)
        #expect(h.created.count == 2)
        #expect(h.created[0].deactivations == 1)
        h.coordinator.deactivate()
    }

    @Test func endlessHandoversStop() {
        let h = CoordinatorHarness()
        h.configure = { mode in
            mode.onActivate = { $0.switchMode($0.kind == .hints ? .search : .hints) }
        }
        h.coordinator.toggle(.hints)
        #expect(h.coordinator.activeKind == nil)
        #expect(h.created.count <= 6)
        #expect(h.notifications.last == .some(nil))
    }

    @Test func refusedActivationFlashesTheReason() {
        let h = CoordinatorHarness()
        h.blocker = "skey needs Accessibility access"
        h.coordinator.toggle(.search)
        #expect(h.coordinator.activeKind == nil)
        #expect(h.created.isEmpty)
        #expect(h.flashes == ["skey needs Accessibility access"])
    }

    @Test func setModeOnAndOff() {
        let h = CoordinatorHarness()
        h.coordinator.setMode(.windows, active: true)
        h.coordinator.setMode(.windows, active: true)
        #expect(h.created.count == 1)
        h.coordinator.setMode(.grid, active: false)
        #expect(h.coordinator.activeKind == .windows)
        h.coordinator.setMode(.windows, active: false)
        #expect(h.coordinator.activeKind == nil)
        #expect(h.notifications == [.windows, nil])
    }

    @Test func finishEndsTheSession() {
        let h = CoordinatorHarness()
        h.coordinator.toggle(.free)
        h.created[0].finish()
        #expect(h.coordinator.activeKind == nil)
        #expect(h.notifications == [.free, nil])
    }

    @Test func soundsArePreloadedOnceTheyAreTurnedOn() {
        let h = CoordinatorHarness() // playSounds is off by default
        h.coordinator.start() // never starts the tap
        defer { h.coordinator.stop() }
        #expect(h.soundPreloads == 0)
        h.store.config.general.playSounds = true
        #expect(h.soundPreloads == 1)
        h.store.config.general.playSounds = false
        h.store.config.general.playSounds = true
        #expect(h.soundPreloads == 1)
    }

    @Test func soundsArePreloadedAtStartWhenOn() {
        let h = CoordinatorHarness { $0.general.playSounds = true }
        #expect(h.soundPreloads == 0)
        h.coordinator.start()
        defer { h.coordinator.stop() }
        #expect(h.soundPreloads == 1)
    }

    @Test func everyModeKindHasAHotkeyAction() {
        for kind in ModeKind.allCases {
            #expect(ModeKind(kind.hotkeyAction) == kind)
        }
        #expect(SkeyConfig().hotkeys.bindings.count == ModeKind.allCases.count)
    }
}

@MainActor
@Suite struct ModeCoordinatorClaimTests {
    private static let optionTap = KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap)

    private func tapLeftOption(_ h: CoordinatorHarness, at time: TimeInterval) {
        _ = h.interceptor.handler?(KeyEvent(keyCode: KeyCode.leftOption, phase: .down, isModifierKey: true,
                                            modifiers: [.option], timestamp: time))
        _ = h.interceptor.handler?(KeyEvent(keyCode: KeyCode.leftOption, phase: .up, isModifierKey: true,
                                            timestamp: time + 0.05))
    }

    @Test func aClaimedHotkeyGoesToTheActiveMode() {
        let h = CoordinatorHarness { $0.hotkeys.free = Self.optionTap }
        h.configure = { $0.claimed = [Self.optionTap] }
        h.coordinator.start()
        h.coordinator.toggle(.grid)
        tapLeftOption(h, at: 10)
        #expect(h.coordinator.activeKind == .grid)
        #expect(h.created.count == 1)
        #expect(h.created[0].handled.map(\.keyCode) == [KeyCode.leftOption, KeyCode.leftOption])
        h.coordinator.stop()
    }

    @Test func anUnclaimedHotkeySwitchesModes() {
        let h = CoordinatorHarness { $0.hotkeys.free = Self.optionTap }
        h.coordinator.start()
        h.coordinator.toggle(.grid)
        tapLeftOption(h, at: 10)
        #expect(h.coordinator.activeKind == .free)
        h.coordinator.stop()
    }

    @Test func theHotkeyStillWorksWhileIdle() {
        let h = CoordinatorHarness { $0.hotkeys.free = Self.optionTap }
        h.configure = { $0.claimed = [Self.optionTap] }
        h.coordinator.start()
        tapLeftOption(h, at: 10)
        #expect(h.coordinator.activeKind == .free)
        h.coordinator.stop()
    }

    @Test func aClaimedPressComboReachesTheModeWithItsKeyUp() {
        let combo = KeyCombo(keyCode: KeyCode.j, modifiers: [.option, .shift])
        let h = CoordinatorHarness { $0.hotkeys.scroll = combo }
        h.configure = { $0.claimed = [combo] }
        h.coordinator.start()
        h.coordinator.toggle(.grid)
        let down = KeyEvent(keyCode: KeyCode.j, phase: .down, modifiers: [.option, .shift], character: "j")
        let up = KeyEvent(keyCode: KeyCode.j, phase: .up, modifiers: [.option, .shift], character: "j")
        #expect(h.interceptor.handler?(down) == .consume) // the test mode consumes what it gets
        _ = h.interceptor.handler?(up)
        #expect(h.coordinator.activeKind == .grid)
        #expect(h.created[0].handled.map(\.phase) == [.down, .up])
        h.coordinator.stop()
    }
}
