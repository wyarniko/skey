import AppKit
import SkeyCore
import SkeyPlatform
import SwiftUI

/// Master switch, clicking, modifier taps, keyboard layout, Hyperkey, permissions and the config file.
struct GeneralSettingsView: View {
    @ObservedObject var store: ConfigStore
    @ObservedObject var accessibility: AccessibilityController
    @ObservedObject var loginItem: LoginItemSync
    @ObservedObject var hyperkey: HyperkeyController
    /// Shared by the tabs of the Settings window (`SettingsView`).
    @ObservedObject var layout: KeyboardLayoutStatus
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                ToggleRow(title: "Enabled",
                          caption: "When off, hotkeys do nothing. The menu bar items and skey:// URLs still work.",
                          isOn: $store.config.general.enabled)
                ToggleRow(title: "Launch at login", isOn: $store.config.general.launchAtLogin)
                if let error = loginItem.lastError {
                    InlineMessage(kind: .error, text: error)
                }
                if loginItem.requiresApproval && (store.config.general.launchAtLogin || loginItem.lastError != nil) {
                    HStack {
                        InlineMessage(kind: .warning, text: "skey still needs your approval in System Settings → General → Login Items. Allow it there to launch at login.")
                        Spacer()
                        Button("Open Login Items") { loginItem.openSystemSettings() }
                    }
                }
                if !LoginItemSync.isRunningFromBundle {
                    InlineMessage(kind: .info, text: "Launch at login only works when skey runs from skey.app (scripts/build-app.sh).")
                }
            }

            Section("Clicking") {
                Picker(selection: $store.config.general.afterClick) {
                    ForEach(CursorAfterClick.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    RowLabel(title: "After a click", caption: store.config.general.afterClick.caption)
                }
                ToggleRow(title: "Play sounds",
                          caption: "A short sound on every click in hint, search, grid and free mode, and when typed keys match nothing.",
                          isOn: $store.config.general.playSounds)
            }

            Section("Modifier taps") {
                SliderRow(title: "Tap threshold",
                          caption: "Longest press of a modifier key that still counts as a tap.",
                          value: $store.config.general.tapThreshold,
                          range: 0.10...0.50, step: 0.01, format: Format.seconds)
                SliderRow(title: "Double-tap interval",
                          caption: "Longest pause between the two taps of a double tap.",
                          value: $store.config.general.doubleTapInterval,
                          range: 0.15...0.60, step: 0.01, format: Format.seconds)
            }

            keyboardSection
            hyperkeySection

            Section("Permissions") {
                LabeledContent {
                    if accessibility.isTrusted {
                        Label("Granted", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 10) {
                            Label("Not granted", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Button("Open System Settings") { accessibility.openSystemSettings() }
                        }
                    }
                } label: {
                    RowLabel(title: "Accessibility",
                             caption: "Needed to read UI elements, listen for hotkeys and click for you.")
                }
                if accessibility.isTrusted && !accessibility.isTapRunning {
                    HStack {
                        InlineMessage(kind: .warning, text: "Access is granted but the keyboard tap is not running yet. If this persists, remove skey from the Accessibility list and add it again.")
                        Spacer()
                        Button("Retry") { accessibility.retryNow() }
                    }
                }
                if accessibility.isSecureInputEnabled {
                    InlineMessage(kind: .warning, text: "Secure keyboard entry is on (a password field or Terminal's Secure Keyboard Entry). macOS blocks hotkeys until it is turned off.")
                }
            }

            Section("Configuration") {
                LabeledContent("Config file") {
                    Text(abbreviatedPath(store.fileURL))
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Reveal Config File in Finder") { revealConfigFile() }
                    Button("Reload from Disk") { store.load() }
                        .help("Re-read config.json after editing it by hand.")
                    Spacer()
                    Button("Reset All Settings…", role: .destructive) { confirmReset = true }
                }
                if let error = store.lastLoadError {
                    InlineMessage(kind: .error, text: error)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            accessibility.refresh()
            loginItem.refresh()
            layout.refresh()
        }
        .alert("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { store.resetToDefaults() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every setting, including the hotkeys and the ignored apps list, returns to its default, with default keys matched to your keyboard layout. This cannot be undone.")
        }
    }

    // MARK: Keyboard layout

    @ViewBuilder
    private var keyboardSection: some View {
        let wouldChange = LayoutTranslation.wouldChange(store.config, using: KeyTranslator.shared.character(for:))
        Section {
            LabeledContent {
                Text(layout.layoutName)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } label: {
                RowLabel(title: "Keyboard layout",
                         caption: "Default keys are placed by key position (the grid starts at the top-left letter key), so they follow this layout. Your own keys are never changed.")
            }
            if layout.isFallback {
                InlineMessage(kind: .warning, text: "The keyboard layout could not be read. Keys are matched as on a U.S. keyboard.")
            }
            if wouldChange {
                HStack {
                    InlineMessage(kind: .info, text: "Some keys still have their U.S. defaults, which sit elsewhere on the \(layout.layoutName) layout.")
                    Spacer()
                    Button("Match Default Keys to \(layout.layoutName)") { matchDefaultKeys() }
                        .help("Translates the hint and window alphabets, the grid keys and the free-mode keys that still have their built-in defaults.")
                }
            }
        } header: {
            Text("Keyboard")
        }
    }

    private func matchDefaultKeys() {
        let translated = LayoutTranslation.translatingDefaults(store.config, using: KeyTranslator.shared.character(for:))
        if translated != store.config {
            store.config = translated
            Log.general.info("Default keys matched to the \(layout.layoutName, privacy: .public) layout")
        }
    }

    // MARK: Hyperkey

    @ViewBuilder
    private var hyperkeySection: some View {
        let hyper = store.config.hyperkey
        Section {
            ToggleRow(title: "Caps Lock as Hyperkey (⌃⌥⇧⌘)",
                      caption: "Holding Caps Lock presses ⌃⌥⇧⌘ at once, for hotkeys like Hyper J in skey and in other apps. Caps Lock no longer turns on capitals while this is on.",
                      isOn: $store.config.hyperkey.capsLockToHyper)
            Picker(selection: $store.config.hyperkey.capsLockAlone) {
                ForEach(CapsLockAloneAction.allCases, id: \.self) { action in
                    Text(action.title).tag(action)
                }
            } label: {
                RowLabel(title: "Caps Lock alone",
                         caption: "Pressed and released quickly (within the tap threshold) without another key.")
            }
            .disabled(!hyper.capsLockToHyper)
            hyperkeyStatus
            InlineMessage(kind: .info, text: "While this is on it replaces macOS's “Use Caps Lock to switch input source” (Keyboard → Input Sources): switch with ⌃Space or the Globe key instead. Hyper does not reach password fields.")
            InlineMessage(kind: .info, text: "Keep Caps Lock mapped to Caps Lock in Keyboard → Modifier Keys. With Karabiner-Elements use Karabiner's Hyper instead, and turn off Homerow's Hyper key if you use Homerow.")
        } header: {
            Text("Hyperkey")
        }
    }

    /// Whether the remap is in effect, Retry and the whole of `HyperkeyController.lastError`.
    private var hyperkeyStatus: some View {
        HyperkeyStatusRows(status: HyperkeyStatusDisplay(optionOn: store.config.hyperkey.capsLockToHyper,
                                                         isActive: hyperkey.isActive,
                                                         lastError: hyperkey.lastError,
                                                         tapRunning: accessibility.isTapRunning),
                           retry: { hyperkey.refresh() })
    }

    // MARK: Config file

    private func revealConfigFile() {
        let url = store.fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            store.save()
        }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func abbreviatedPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

extension CursorAfterClick {
    var title: String {
        switch self {
        case .stay: return "Stay where it clicked"
        case .restore: return "Move back"
        case .hide: return "Move out of the way"
        }
    }

    var caption: String {
        let scope = "Hint, search and grid clicks (not moves, drags, a continuous grid or free mode)."
        switch self {
        case .stay: return "The pointer stays on what was clicked. " + scope
        case .restore: return "The pointer goes back to where it was before the mode moved it. " + scope
        case .hide: return "The pointer moves to a screen edge so it does not cover what you clicked; it stays when the click opened a menu. " + scope
        }
    }
}

extension CapsLockAloneAction {
    var title: String {
        switch self {
        case .nothing: return "Does nothing"
        case .escape: return "Sends Escape"
        }
    }
}

/// Rows of the Hyperkey section about the remap: "Status: Active / Not active" with Retry
/// (`HyperkeyController.refresh()`) while the option is on, then `HyperkeyController.lastError` as an error, in full
/// and selectable (a refusal or a hidutil error can take several lines).
struct HyperkeyStatusRows: View {
    let status: HyperkeyStatusDisplay
    let retry: () -> Void

    var body: some View {
        if status.showsStatus {
            LabeledContent {
                HStack(spacing: 10) {
                    if status.isActive {
                        Label("Active", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label("Not active", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    if status.showsRetry {
                        Button("Retry", action: retry)
                            .help("Check the Caps Lock mapping again and install it if it is missing.")
                    }
                }
            } label: {
                RowLabel(title: "Status", caption: status.caption)
            }
        }
        if let error = status.error {
            InlineMessage(kind: .error, text: error)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What the Hyperkey section shows about the remap, from `HyperkeyController` and the keyboard tap state. Pure.
struct HyperkeyStatusDisplay: Equatable {
    /// Show the status row: the option is on.
    let showsStatus: Bool
    /// Caps Lock works as the Hyperkey now (`HyperkeyController.isActive`).
    let isActive: Bool
    /// `HyperkeyController.lastError` in full (only surrounding blank lines trimmed); nil when there is none.
    let error: String?
    /// Offer Retry (`HyperkeyController.refresh()`): the option is on and the keyboard tap runs, but the remap is not
    /// in effect or its last (re-)install failed. Without the tap a retry cannot help; the Permissions section has
    /// its own Retry for that.
    let showsRetry: Bool

    init(optionOn: Bool, isActive: Bool, lastError: String?, tapRunning: Bool) {
        let error = lastError.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        showsStatus = optionOn
        self.isActive = isActive
        self.error = error
        showsRetry = optionOn && tapRunning && (!isActive || error != nil)
    }

    var caption: String {
        isActive
            ? "Caps Lock works as the Hyperkey now."
            : "Caps Lock is left as it is for now, so Hyper hotkeys need ⌃⌥⇧⌘ held together."
    }
}
