import Foundation
import SkeyCore
import SkeyModes

/// Runs `SkeyCommand`s from both channels, the `skey://` URL scheme and `skeyctl` (`CommandServer`), the same way.
/// Behavior in docs/ARCHITECTURE.md ("Commands: URL scheme and skeyctl").
///
/// Commands work while skey is disabled (the master switch only silences hotkeys) and are not affected by ignored
/// apps. Opening a mode needs the keyboard tap (`ensureTapForModes` explains why when it does not run). When the
/// command brought skey forward (plain `open skey://hints`), focus goes back to the user's app first and the mode
/// opens `StatusBarController.modeActionDelay` later, like the menu items: a mode started while skey is frontmost
/// would label skey itself and leave it active when it ends.
@MainActor
final class CommandRunner {
    enum Origin: String {
        case url = "URL"
        case skeyctl
    }

    /// What a mode command does to `kind`, given the active mode. Pure.
    enum ModeEffect: Equatable {
        case nothing
        /// Close `kind` (it is the active mode).
        case close
        /// Activate `kind`, switching from another active mode like its hotkey would.
        case open
    }

    nonisolated static func effect(of change: SkeyCommand.ModeSwitch, on kind: ModeKind, activeKind: ModeKind?) -> ModeEffect {
        let isActive = activeKind == kind
        switch change {
        case .toggle: return isActive ? .close : .open
        case .on: return isActive ? .nothing : .open
        case .off: return isActive ? .close : .nothing
        }
    }

    /// The master switch after `.setEnabled(value)` (nil = flip). Pure.
    nonisolated static func enabledState(after value: Bool?, current: Bool) -> Bool {
        value ?? !current
    }

    struct Environment {
        var coordinator: ModeCoordinator
        var configStore: ConfigStore
        /// True when the keyboard tap runs (started now if possible); otherwise explains why and returns false.
        var ensureTapForModes: () -> Bool
        /// Hands focus back when skey is frontmost without a window; true when it did.
        var returnFocusIfStranded: () -> Bool
        /// Hands focus back shortly after, unless a mode or an skey window is open by then.
        var scheduleFocusReturn: () -> Void
        var showSettings: () -> Void
    }

    private let environment: Environment

    init(environment: Environment) {
        self.environment = environment
    }

    func run(_ command: SkeyCommand, from origin: Origin) {
        Log.general.info("\(origin.rawValue, privacy: .public) command: \(command.argument, privacy: .public)")
        switch command {
        case .mode(let action, let change):
            runMode(ModeKind(action), change)
        case .exitMode:
            environment.coordinator.deactivate()
        case .setEnabled(let value):
            let store = environment.configStore
            let enabled = Self.enabledState(after: value, current: store.config.general.enabled)
            if store.config.general.enabled != enabled {
                store.config.general.enabled = enabled
            }
            // Plain `open` brings skey forward; that activation can arrive before or after this event.
            if environment.coordinator.activeMode == nil { _ = environment.returnFocusIfStranded() }
            environment.scheduleFocusReturn()
        case .settings:
            environment.showSettings()
        case .reloadConfig:
            let store = environment.configStore
            store.load()
            if let error = store.lastLoadError {
                Log.general.error("Reload requested by a command failed: \(error, privacy: .public)")
            }
        case .status:
            // Answered by CommandServer; the URL scheme has no reply channel.
            if origin == .url {
                Log.general.info("skey://status has no reply; use skeyctl status")
            }
        }
    }

    private func runMode(_ kind: ModeKind, _ change: SkeyCommand.ModeSwitch) {
        let coordinator = environment.coordinator
        switch Self.effect(of: change, on: kind, activeKind: coordinator.activeKind) {
        case .nothing:
            return
        case .close:
            // Closing always works, even without the keyboard tap.
            coordinator.setMode(kind, active: false)
        case .open:
            guard environment.ensureTapForModes() else { return }
            if environment.returnFocusIfStranded() {
                DispatchQueue.main.asyncAfter(deadline: .now() + StatusBarController.modeActionDelay) { [weak self] in
                    // `setMode` re-checks: when `kind` was opened meanwhile (its hotkey), it stays open.
                    self?.environment.coordinator.setMode(kind, active: true)
                }
            } else {
                coordinator.setMode(kind, active: true)
            }
        }
    }
}
