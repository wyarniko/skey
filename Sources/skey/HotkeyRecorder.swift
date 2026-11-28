import Foundation
import SkeyCore
import SkeyModes

/// Settings-side state of the hotkey recorder. One recording at a time, shared by all rows.
///
/// Backed by `ModeCoordinator.recordNextCombo`, which consumes keys at the event tap while recording,
/// so the shortcut never reaches the settings window or any other app.
@MainActor
final class HotkeyRecorder: ObservableObject {
    /// The action whose shortcut is being recorded, nil when idle.
    @Published private(set) var recording: HotkeyAction?

    private let coordinator: ModeCoordinator
    private let store: ConfigStore
    /// Identifies the current recording so a stale completion (cancelled recording) is ignored.
    private var generation = 0

    init(coordinator: ModeCoordinator, store: ConfigStore) {
        self.coordinator = coordinator
        self.store = store
    }

    func start(_ action: HotkeyAction) {
        generation += 1
        let current = generation
        recording = action
        // Starting a new recording cancels a previous one in the coordinator (its completion gets nil and
        // is ignored here because the generation moved on).
        coordinator.recordNextCombo { [weak self] combo in
            guard let self, self.generation == current else { return }
            self.recording = nil
            if let combo {
                self.store.config.hotkeys[action] = combo
                Log.general.info("Recorded hotkey for \(action.rawValue, privacy: .public): \(combo.displayString, privacy: .public)")
            }
        }
    }

    func toggle(_ action: HotkeyAction) {
        if recording == action {
            cancel()
        } else {
            start(action)
        }
    }

    /// Cancels the recording in progress (if any).
    func cancel() {
        guard recording != nil else { return }
        generation += 1
        recording = nil
        coordinator.cancelRecording()
    }

    /// Cancels only if `action` is the one being recorded (row disappeared).
    func cancel(ifRecording action: HotkeyAction) {
        if recording == action { cancel() }
    }
}
