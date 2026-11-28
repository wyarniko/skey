import AppKit
import Carbon
import Combine
import SkeyCore
import SkeyModes
import SkeyPlatform

/// App lifecycle. Startup order (docs/ARCHITECTURE.md, "App"):
///
/// 0. main.swift: a `--hyperkey-guardian <pid>` launch runs the crash guardian instead (`HyperkeyGuardian`);
///    otherwise the instance lock (`InstanceLock`) is taken and NSApplication starts.
/// 1. `applicationWillFinishLaunching`: register the `kAEGetURL` handler (a launch-by-URL event arrives
///    before `applicationDidFinishLaunching`, so URLs are queued until the services exist), install the
///    hidden main menu for key equivalents.
/// 2. `applicationDidFinishLaunching`: quit cleanly on SIGTERM / SIGINT / SIGHUP (`TerminationSignals`; when the
///    main thread hangs, the Caps Lock remap is removed from the signal queue and the process exits) → defaults
///    translated to the keyboard layout (`ConfigStore.makeDefaults`, cached per layout) → load config → create
///    interceptor + coordinator → `coordinator.start()` → status item → launch-at-login sync → Accessibility: start
///    the tap when trusted, otherwise show onboarding and poll every second (start the tap, retrying, and close
///    onboarding once trusted) → Hyperkey (removes a leftover remap) → Mission Control auto-activation → `skeyctl`
///    command server → URLs that arrived during launch.
/// 3. `applicationWillTerminate`: stop listening for commands, remove the Caps Lock remap (waits for it; the crash
///    guardian is dismissed after a clean removal), end the mode, stop the tap, flush a pending config save.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var services: AppServices?
    private var statusBar: StatusBarController?
    private var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?
    /// URLs received before the services were ready.
    private var pendingURLs: [URL] = []
    private var focusReturner: FocusReturner?
    private var commandRunner: CommandRunner?
    private let terminationSignals = TerminationSignals()
    private var webAccessibilityCancellable: AnyCancellable?

    // MARK: - Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        NSApp.mainMenu = MainMenu.make(
            target: self,
            showSettings: #selector(showSettingsAction(_:)),
            showAbout: #selector(showAboutAction(_:))
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminationSignals.install(quit: { NSApp.terminate(nil) }, emergencyCleanup: {
            HyperkeyController.removeOwnRemapNow()
        })

        let store = ConfigStore.shared
        // Before the first load: the first launch (no file) and "Reset to defaults" get keys for the current layout.
        store.makeDefaults = Self.layoutDefaults
        store.load()

        let services = AppServices(configStore: store)
        self.services = services

        services.coordinator.onActiveModeChange = { [weak self] kind in
            self?.statusBar?.setActiveMode(kind)
            if kind == nil { self?.scheduleFocusReturn() }
        }
        services.coordinator.start()
        resetWebAccessibilityWhenTurnedOff(store: store)

        let focusReturner = FocusReturner()
        focusReturner.shouldReturn = { [weak services] in services?.coordinator.activeMode == nil }
        self.focusReturner = focusReturner

        statusBar = StatusBarController(services: services, actions: .init(
            showSettings: { [weak self] in self?.showSettings() },
            showOnboarding: { [weak self] in self?.showOnboarding() },
            ensureTapForModes: { [weak self] in self?.ensureTapForModes() ?? false }
        ))

        services.loginItem.start()

        let access = services.accessibility
        access.onTrustGained = { [weak self] in
            self?.onboardingWindow?.close()
            self?.services?.missionControlAutoActivator.accessibilityChanged()
            MissionControl.prewarm()
        }
        access.onTrustLost = { [weak self] in
            self?.services?.coordinator.deactivate()
            self?.services?.missionControlAutoActivator.accessibilityChanged()
            self?.showOnboarding()
        }
        access.begin()
        if !access.isTrusted {
            showOnboarding()
        } else {
            // The first AX contact with the Dock costs ~50 ms; pay it now, not at the first window switcher.
            MissionControl.prewarm()
        }

        // After `begin()`, so the tap state is known and the remap is not installed and removed again right away.
        services.hyperkey.start()
        services.missionControlAutoActivator.start()

        commandRunner = CommandRunner(environment: .init(
            coordinator: services.coordinator,
            configStore: store,
            ensureTapForModes: { [weak self] in self?.ensureTapForModes() ?? false },
            returnFocusIfStranded: { [weak self] in self?.focusReturner?.returnFocusIfStranded() ?? false },
            scheduleFocusReturn: { [weak self] in self?.scheduleFocusReturn() },
            showSettings: { [weak self] in self?.showSettings() }
        ))
        services.commandServer.status = { [weak services] in
            services?.status
                ?? SkeyStatus(enabled: false, activeMode: nil, accessibilityTrusted: false, version: SkeyAppInfo.version)
        }
        services.commandServer.execute = { [weak self] command in
            self?.commandRunner?.run(command, from: .skeyctl)
        }
        services.commandServer.start()

        Log.general.info("skey \(SkeyAppInfo.version, privacy: .public) started (trusted: \(access.isTrusted), tap running: \(access.isTapRunning))")

        let urls = pendingURLs
        pendingURLs = []
        urls.forEach(handle(url:))
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let services else { return }
        services.commandServer.stop()
        services.missionControlAutoActivator.stop()
        services.hotkeyRecorder.cancel()
        services.accessibility.stopMonitoring()
        services.coordinator.deactivate()
        services.coordinator.stop()
        // The HID mapping outlives skey (until logout): remove skey's Caps Lock remap before the tap goes away.
        services.hyperkey.stop()
        // Chromium / Electron (and, with the Gecko option, Firefox) apps stay slower while their
        // accessibility tree is switched on; turn it back off where a scan switched it on.
        if Permissions.isAccessibilityTrusted {
            AccessibilityScanner.resetWebAccessibility()
        }
        if services.interceptor.isRunning {
            services.interceptor.stop()
        }
        // Only a pending debounced save is written (ConfigStore also flushes it on terminate). An
        // unconditional save would overwrite hand edits made to config.json since it was loaded.
        services.configStore.flushPendingSave()
    }

    /// Opening skey.app again while it runs (Finder, Spotlight, `open`) shows the settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - URL scheme

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: string) else {
            Log.general.error("Received a GetURL event without a valid URL")
            return
        }
        handle(url: url)
    }

    /// `skey://…` URLs (`SkeyCommand.parse(url:)`); unknown ones are logged and ignored.
    private func handle(url: URL) {
        guard services != nil, let commandRunner else {
            pendingURLs.append(url)
            return
        }
        guard let command = SkeyCommand.parse(url: url) else {
            Log.general.error("Unknown URL: \(url.absoluteString, privacy: .public)")
            return
        }
        commandRunner.run(command, from: .url)
    }

    // MARK: - Modes

    /// Modes need the keyboard tap: without it no key reaches the mode (a grid could not even be closed with
    /// Esc). Tries to start the tap; when it still does not run, explains why instead of opening the mode:
    /// the onboarding while Accessibility is not granted, otherwise the General tab (it has a Retry button).
    /// Returns true when a mode can open.
    private func ensureTapForModes() -> Bool {
        guard let services else { return false }
        let access = services.accessibility
        if access.ensureTapRunning() { return true }
        Log.input.error("Mode requested while the keyboard tap is not running (trusted: \(access.isTrusted))")
        if access.isTrusted {
            showSettings(tab: .general)
        } else {
            showOnboarding()
        }
        return false
    }

    /// skey can be left active with no window: a mode ended without a click into another app (Esc, the
    /// move action, "No clickable elements") while skey was frontmost, or `open skey://…` without -g
    /// brought it forward. Hands focus back shortly after, unless a mode is open, a click activated another
    /// app or an skey window is visible by then.
    private func scheduleFocusReturn() {
        DispatchQueue.main.asyncAfter(deadline: .now() + StatusBarController.modeActionDelay) { [weak self] in
            guard let self, self.services?.coordinator.activeMode == nil else { return }
            self.focusReturner?.returnFocusIfStranded()
        }
    }

    // MARK: - Layout-aware defaults

    /// Built-in defaults with the keys that are defined by US-ANSI positions translated to the user's ASCII-capable
    /// layout (docs/ARCHITECTURE.md, "Layout-aware default keys"). Follows the layout selected at call time, so
    /// "Reset to defaults" uses the current one; the translation is cached per layout (`LayoutDefaults`), and its
    /// log line is written only when the layout changes. Main thread (`KeyTranslator`).
    nonisolated static func layoutDefaults() -> SkeyConfig {
        let translator = KeyTranslator.shared
        let characters = (0..<LayoutDefaults.keyCodeCount).map { translator.character(for: UInt16($0)) }
        return LayoutDefaults.shared.defaults(characters: characters, layoutName: { translator.layoutName }) { line in
            Log.general.info("\(line, privacy: .public)")
        }
    }

    // MARK: - Web accessibility

    /// Turning "Chromium and Electron accessibility" or the Gecko option off switches the attribute back
    /// off in the apps where a scan switched it on (the next scan switches it on again when needed).
    private func resetWebAccessibilityWhenTurnedOff(store: ConfigStore) {
        webAccessibilityCancellable = store.$config
            .map { [$0.hints.enableChromiumAccessibility, $0.hints.enableGeckoAccessibility] }
            .removeDuplicates()
            .scan(([Bool](), [Bool]())) { ($0.1, $1) } // (previous, current); previous is empty at first
            .sink { previous, current in
                guard zip(previous, current).contains(where: { wasOn, isOn in wasOn && !isOn }),
                      Permissions.isAccessibilityTrusted else { return }
                // AX calls with a timeout per app: keep them off the main thread (WebAccessibility is locked).
                DispatchQueue.global(qos: .utility).async {
                    AccessibilityScanner.resetWebAccessibility()
                }
            }
    }

    // MARK: - Windows

    func showSettings(tab: SettingsTab? = nil) {
        guard let services else { return }
        if settingsWindow == nil {
            let controller = SettingsWindowController(services: services)
            controller.onClose = { [weak self] window in self?.focusReturner?.windowWillClose(window) }
            settingsWindow = controller
        }
        settingsWindow?.show(tab: tab)
    }

    func showOnboarding() {
        guard let services else { return }
        if onboardingWindow == nil {
            let controller = OnboardingWindowController(accessibility: services.accessibility)
            controller.onClose = { [weak self] window in self?.focusReturner?.windowWillClose(window) }
            onboardingWindow = controller
        }
        onboardingWindow?.show()
    }

    @objc private func showSettingsAction(_ sender: Any?) {
        showSettings()
    }

    @objc private func showAboutAction(_ sender: Any?) {
        showSettings(tab: .about)
    }
}

/// Brings the (accessory) app forward so its window gets keyboard focus.
@MainActor
func activateApp() {
    if #available(macOS 14.0, *) {
        NSApp.activate()
    } else {
        NSApp.activate(ignoringOtherApps: true)
    }
}
