import AppKit
import Combine
import SkeyCore
import SkeyModes
import SkeyPlatform

/// The menu bar icon and its menu.
///
/// Icon: SF Symbol `keyboard` (template), `keyboard.fill` while a mode is active, dimmed while skey is
/// disabled. Dynamic items (hotkey titles, Enabled, "Ignore <app>", Accessibility) are refreshed in
/// `menuWillOpen`. The mode items are disabled, with a note why, while the keyboard tap is not running:
/// without it no key reaches a mode.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    struct Actions {
        var showSettings: () -> Void
        var showOnboarding: () -> Void
        /// True when the keyboard tap runs (started now if possible); otherwise explains why and returns false.
        var ensureTapForModes: () -> Bool
    }

    /// Mode items run this long after the menu closes, so the previously active app is frontmost again
    /// and the menu is gone from the screen before scanning / drawing starts.
    static let modeActionDelay: TimeInterval = 0.2

    private let services: AppServices
    private let actions: Actions
    private let statusItem: NSStatusItem
    private let menu = NSMenu(title: "skey")

    private var modeItems: [ModeKind: NSMenuItem] = [:]
    /// Shown under the mode items while they are disabled because the keyboard tap is not running.
    private let modesUnavailableItem = NSMenuItem(title: "Modes need Accessibility access", action: nil, keyEquivalent: "")
    private let enabledItem = NSMenuItem(title: "Enabled", action: nil, keyEquivalent: "")
    private let ignoreItem = NSMenuItem(title: "Ignore", action: nil, keyEquivalent: "")
    private let accessibilityItem = NSMenuItem(title: "Accessibility", action: nil, keyEquivalent: "")
    private let secureInputItem = NSMenuItem(title: "Secure input is on: hotkeys are blocked", action: nil, keyEquivalent: "")

    private var activeMode: ModeKind?
    private var isEnabled = true
    private var cancellables = Set<AnyCancellable>()

    init(services: AppServices, actions: Actions) {
        self.services = services
        self.actions = actions
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        statusItem.autosaveName = "skey"
        buildMenu()
        statusItem.menu = menu
        updateIcon()

        // Dim the icon while disabled. The publisher fires in willSet, so use the emitted value.
        services.configStore.$config
            .map(\.general.enabled)
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.isEnabled = enabled
                self?.updateIcon()
            }
            .store(in: &cancellables)
    }

    /// Called from `ModeCoordinator.onActiveModeChange`.
    func setActiveMode(_ kind: ModeKind?) {
        activeMode = kind
        updateIcon()
    }

    // MARK: - Icon

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let name = activeMode == nil ? "keyboard" : "keyboard.fill"
        let description = activeMode.map { "skey (\(Self.title(of: $0)) mode)" } ?? "skey"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description)
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: description)
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = !isEnabled
        button.toolTip = isEnabled ? "skey" : "skey (disabled)"
    }

    // MARK: - Menu

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        for kind in ModeKind.allCases {
            let item = NSMenuItem(title: Self.title(of: kind), action: #selector(modeItemClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            modeItems[kind] = item
            menu.addItem(item)
        }
        modesUnavailableItem.isEnabled = false
        modesUnavailableItem.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        modesUnavailableItem.isHidden = true
        menu.addItem(modesUnavailableItem)
        menu.addItem(.separator())

        enabledItem.target = self
        enabledItem.action = #selector(toggleEnabled(_:))
        menu.addItem(enabledItem)

        ignoreItem.target = self
        ignoreItem.action = #selector(toggleIgnored(_:))
        menu.addItem(ignoreItem)
        menu.addItem(.separator())

        accessibilityItem.target = self
        menu.addItem(accessibilityItem)
        secureInputItem.isEnabled = false
        secureInputItem.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        menu.addItem(secureInputItem)

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: "Quit skey", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    func menuWillOpen(_ menu: NSMenu) {
        let config = services.configStore.config
        let access = services.accessibility
        access.refresh()

        // Without the keyboard tap no key reaches a mode (Esc could not even close a grid): the mode items
        // are disabled, except the open mode so it can still be closed. The Accessibility item offers the fix.
        let modesAvailable = access.isTapRunning
        let reason = access.isTrusted
            ? "The keyboard tap is not running. Retry it below, or remove skey from Privacy & Security → Accessibility and add it again."
            : "skey needs Accessibility access to read keys while a mode is open."
        modesUnavailableItem.title = access.isTrusted
            ? "Modes unavailable: keyboard tap not running"
            : "Modes need Accessibility access"
        modesUnavailableItem.toolTip = reason
        modesUnavailableItem.isHidden = modesAvailable

        // Mode items: title + hotkey, checkmark on the active mode.
        let titles = ModeKind.allCases.map { kind in (kind, Self.title(of: kind), config.hotkeys[kind.hotkeyAction]?.displayString) }
        let tabStop = Self.hotkeyTabStop(for: titles.map { ($0.1, $0.2) })
        for (kind, title, hotkey) in titles {
            guard let item = modeItems[kind] else { continue }
            let isActive = services.coordinator.activeMode?.kind == kind
            let enabled = modesAvailable || isActive
            item.title = title
            item.attributedTitle = Self.attributedTitle(title, hotkey: hotkey, tabStop: tabStop, enabled: enabled)
            item.state = isActive ? .on : .off
            item.isEnabled = enabled
            item.toolTip = enabled ? nil : reason
        }

        enabledItem.state = config.general.enabled ? .on : .off

        // "Ignore <frontmost app>": the menu does not activate skey, so the frontmost app is still the one
        // the user was working in. Hidden when it is skey itself or has no bundle id.
        if let app = FrontmostApp.current,
           let bundleID = app.bundleIdentifier,
           bundleID != Bundle.main.bundleIdentifier,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let name = app.localizedName ?? bundleID
            ignoreItem.title = "Ignore \(name)"
            ignoreItem.representedObject = bundleID
            ignoreItem.state = config.general.ignoredApps.contains(bundleID) ? .on : .off
            ignoreItem.toolTip = "Hotkeys pass through to \(name) (\(bundleID))"
            ignoreItem.isHidden = false
        } else {
            ignoreItem.representedObject = nil
            ignoreItem.isHidden = true
        }

        if !access.isTrusted {
            accessibilityItem.title = "Grant Accessibility access…"
            accessibilityItem.action = #selector(grantAccessibility(_:))
            accessibilityItem.isEnabled = true
            accessibilityItem.state = .off
        } else if !access.isTapRunning {
            accessibilityItem.title = "Hotkeys inactive: retry starting the keyboard tap"
            accessibilityItem.action = #selector(retryTap(_:))
            accessibilityItem.isEnabled = true
            accessibilityItem.state = .off
        } else {
            accessibilityItem.title = "Accessibility: granted"
            accessibilityItem.action = nil
            accessibilityItem.isEnabled = false
            accessibilityItem.state = .on
        }
        secureInputItem.isHidden = !access.isSecureInputEnabled
    }

    // MARK: - Actions

    @objc private func modeItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = ModeKind(rawValue: raw) else { return }
        // The action is sent when the menu closes; wait until the menu is gone and focus is back.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.modeActionDelay) { [weak self] in
            guard let self else { return }
            // Closing the open mode always works; opening one needs the keyboard tap (it can stop while
            // the menu is open).
            if self.services.coordinator.activeMode?.kind != kind, !self.actions.ensureTapForModes() { return }
            self.services.coordinator.toggle(kind)
        }
    }

    @objc private func toggleEnabled(_ sender: NSMenuItem) {
        services.configStore.config.general.enabled.toggle()
    }

    @objc private func toggleIgnored(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String else { return }
        var ignored = services.configStore.config.general.ignoredApps
        if let index = ignored.firstIndex(of: bundleID) {
            ignored.remove(at: index)
        } else {
            ignored.append(bundleID)
        }
        services.configStore.config.general.ignoredApps = ignored
    }

    @objc private func grantAccessibility(_ sender: NSMenuItem) {
        actions.showOnboarding()
    }

    @objc private func retryTap(_ sender: NSMenuItem) {
        services.accessibility.retryNow()
    }

    @objc private func openSettings(_ sender: NSMenuItem) {
        actions.showSettings()
    }

    // MARK: - Titles

    static func title(of kind: ModeKind) -> String {
        kind.title
    }

    private static var menuFont: NSFont { NSFont.menuFont(ofSize: 0) }

    /// Right-aligned tab stop so the hotkeys line up like key equivalents.
    private static func hotkeyTabStop(for rows: [(String, String?)]) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: menuFont]
        let widest = rows.map { title, hotkey -> CGFloat in
            let t = (title as NSString).size(withAttributes: attrs).width
            let h = ((hotkey ?? "") as NSString).size(withAttributes: attrs).width
            return t + h
        }.max() ?? 0
        return ceil(max(widest + 32, 160))
    }

    /// `enabled: false` dims the text explicitly: an attributed title is not greyed out reliably.
    private static func attributedTitle(_ title: String, hotkey: String?, tabStop: CGFloat,
                                        enabled: Bool = true) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: tabStop)]
        var titleAttributes: [NSAttributedString.Key: Any] = [.font: menuFont, .paragraphStyle: paragraph]
        if !enabled { titleAttributes[.foregroundColor] = NSColor.disabledControlTextColor }
        let result = NSMutableAttributedString(string: title, attributes: titleAttributes)
        if let hotkey {
            result.append(NSAttributedString(string: "\t" + hotkey, attributes: [
                .font: menuFont,
                .foregroundColor: enabled ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor,
                .paragraphStyle: paragraph,
            ]))
        }
        return result
    }
}
