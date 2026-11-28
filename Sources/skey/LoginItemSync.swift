import AppKit
import Combine
import ServiceManagement
import SkeyCore
import SkeyPlatform

/// Applies `config.general.launchAtLogin` to `LoginItem` (SMAppService.mainApp).
///
/// The config is the source of truth: at launch and on every change the system state is updated when it
/// differs. When the user flips the toggle and registration fails, the error is logged and published for
/// the General tab, and the toggle is reverted to the real state (the error stays visible).
@MainActor
final class LoginItemSync: ObservableObject {
    @Published private(set) var lastError: String?
    /// skey is registered but the user still has to allow it in System Settings → General → Login Items
    /// (for example after switching it off there). Updated on every apply and by `refresh()`.
    @Published private(set) var requiresApproval = false

    private let store: ConfigStore
    private var cancellable: AnyCancellable?
    private var isInitialValue = true
    /// The value the failure handler writes back into the config. Its apply must not clear `lastError`.
    private var revertingTo: Bool?

    init(store: ConfigStore) {
        self.store = store
    }

    /// True when running from an .app bundle (SMAppService.mainApp requires one).
    static var isRunningFromBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    /// Re-reads the approval state (call from onAppear).
    func refresh() {
        let value = LoginItem.requiresApproval
        if requiresApproval != value { requiresApproval = value }
    }

    /// Opens System Settings → General → Login Items.
    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func start() {
        // `$config` emits the current value on subscribe (initial reconcile), then every change (willSet:
        // the emitted value is the new one, `store.config` still holds the old one).
        cancellable = store.$config
            .map(\.general.launchAtLogin)
            .removeDuplicates()
            .sink { [weak self] desired in
                self?.apply(desired)
            }
    }

    private func apply(_ desired: Bool) {
        defer { refresh() }
        if let revertingTo, desired == revertingTo {
            // Our own revert after a failure: the config now matches the system, keep the error shown.
            self.revertingTo = nil
            return
        }
        revertingTo = nil
        let initial = isInitialValue
        isInitialValue = false
        guard LoginItem.isEnabled != desired else {
            lastError = nil
            return
        }
        do {
            try LoginItem.setEnabled(desired)
            lastError = nil
            Log.general.info("Launch at login \(desired ? "enabled" : "disabled", privacy: .public)")
        } catch {
            let message = "Could not \(desired ? "enable" : "disable") launch at login: \(error.localizedDescription)"
            Log.general.error("\(message, privacy: .public)")
            lastError = message
            guard !initial else { return }
            // Revert the toggle to what the system really does. Async: we are inside the willSet publisher.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let actual = LoginItem.isEnabled
                if self.store.config.general.launchAtLogin != actual {
                    self.revertingTo = actual
                    self.store.config.general.launchAtLogin = actual
                }
            }
        }
    }
}
