import Foundation
import SkeyCore
import SkeyModes
import SkeyPlatform

/// Long-lived app objects, created once in `applicationDidFinishLaunching` after the config is loaded.
@MainActor
final class AppServices {
    let configStore: ConfigStore
    let interceptor: KeyboardInterceptor
    let coordinator: ModeCoordinator
    /// Accessibility trust + event tap lifecycle (polling, retries, revocation).
    let accessibility: AccessibilityController
    /// Settings hotkey recorder state, backed by `ModeCoordinator.recordNextCombo`.
    let hotkeyRecorder: HotkeyRecorder
    /// Keeps SMAppService in sync with `config.general.launchAtLogin`.
    let loginItem: LoginItemSync
    /// Caps Lock → Hyperkey remap lifecycle.
    let hyperkey: HyperkeyController
    /// `skeyctl` commands (distributed notifications).
    let commandServer: CommandServer
    /// `windows.autoActivateInMissionControl`.
    let missionControlAutoActivator: MissionControlAutoActivator

    init(configStore: ConfigStore) {
        self.configStore = configStore
        let interceptor = KeyboardInterceptor()
        let coordinator = ModeCoordinator(configStore: configStore, interceptor: interceptor)
        let accessibility = AccessibilityController(interceptor: interceptor)
        self.interceptor = interceptor
        self.coordinator = coordinator
        self.accessibility = accessibility
        self.hotkeyRecorder = HotkeyRecorder(coordinator: coordinator, store: configStore)
        self.loginItem = LoginItemSync(store: configStore)
        self.hyperkey = HyperkeyController(store: configStore, interceptor: interceptor)
        // Caps Lock is only remapped while the tap runs: without it F18 would be a dead key.
        hyperkey.observeTapState(accessibility.$isTapRunning.eraseToAnyPublisher())
        self.commandServer = CommandServer()
        self.missionControlAutoActivator = MissionControlAutoActivator(
            store: configStore, coordinator: coordinator, interceptor: interceptor
        )
    }

    /// The reply to `skeyctl status`.
    var status: SkeyStatus {
        SkeyStatus(
            enabled: configStore.config.general.enabled,
            activeMode: coordinator.activeKind?.hotkeyAction.rawValue,
            accessibilityTrusted: Permissions.isAccessibilityTrusted,
            version: SkeyAppInfo.version
        )
    }
}
