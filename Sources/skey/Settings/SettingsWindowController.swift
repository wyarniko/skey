import AppKit
import SwiftUI

/// Settings tabs, in tab bar order.
enum SettingsTab: String, CaseIterable, Hashable {
    case general, hotkeys, hints, search, scroll, grid, free, windows, appearance, ignoredApps, about
}

/// Selected tab, shared between the window controller (deep links) and the SwiftUI TabView.
@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab = .general
}

/// One reusable settings window: SwiftUI content in an NSWindow (NSHostingController).
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let services: AppServices
    private let navigation = SettingsNavigation()
    private var window: NSWindow?
    /// Called when the window closes (focus hand-back).
    var onClose: ((NSWindow) -> Void)?

    init(services: AppServices) {
        self.services = services
        super.init()
    }

    func show(tab: SettingsTab? = nil) {
        if let tab { navigation.tab = tab }
        let window = self.window ?? makeWindow()
        activateApp()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let root = SettingsView(services: services, navigation: navigation)
        let controller = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: controller)
        window.title = "skey Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.center()
        window.setFrameAutosaveName("skey.settings")
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // SwiftUI does not reliably send onDisappear when the window closes.
        services.hotkeyRecorder.cancel()
        if let window = notification.object as? NSWindow { onClose?(window) }
    }
}
