import SkeyCore
import SkeyModes
import SwiftUI

struct HotkeysSettingsView: View {
    @ObservedObject var store: ConfigStore
    @ObservedObject var recorder: HotkeyRecorder
    @ObservedObject var accessibility: AccessibilityController
    /// Whether Caps Lock works as the Hyperkey right now (`isActive`), not only whether the option is on.
    @ObservedObject var hyperkey: HyperkeyController

    var body: some View {
        Form {
            Section {
                ForEach(HotkeyAction.allCases, id: \.self) { action in
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent {
                            HotkeyRecorderView(action: action,
                                               store: store,
                                               recorder: recorder,
                                               canRecord: accessibility.isTapRunning)
                        } label: {
                            RowLabel(title: action.title, caption: action.summary)
                        }
                        MessageList(messages: HotkeyWarnings.messages(
                            for: action, in: store.config.hotkeys,
                            hyperkey: HotkeyWarnings.Hyperkey(optionOn: store.config.hyperkey.capsLockToHyper,
                                                              isActive: hyperkey.isActive)))
                    }
                }
            } header: {
                Text("Global hotkeys")
            } footer: {
                if !accessibility.isTapRunning {
                    InlineMessage(kind: .warning, text: "Recording needs Accessibility access (General tab).")
                }
            }

            Section("How shortcuts work") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Click a shortcut, then press the new one. Esc cancels; the × button clears it.")
                    Text("**Key combination**: hold modifiers and press a key, for example ⌥⇧J. The keys are swallowed, so the app behind never sees them.")
                    Text("**Tap**: press a modifier on its own and release it quickly, for example Right ⌘. Left and right keys are different, so the left one keeps working for normal shortcuts. Taps never block the key.")
                    Text("**Double tap**: tap the same modifier twice. A tap bound to the same key also fires on each of the two taps.")
                    Text("**Hyper**: a combination with all of ⌃⌥⇧⌘ shows as Hyper, for example Hyper J. Turn on Caps Lock as Hyperkey in General to press them all with Caps Lock.")
                    Text("How quick a tap must be is set by the tap threshold and double-tap interval in General.")
                    Text("Pressing the hotkey of the open mode closes it; another mode's hotkey switches to it.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Default Hotkeys") {
                        recorder.cancel()
                        store.config.hotkeys = HotkeysConfig()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { recorder.cancel() }
    }
}

/// Recorder button (shows the combo, "Not set" or "Press shortcut…") and a clear button.
struct HotkeyRecorderView: View {
    let action: HotkeyAction
    @ObservedObject var store: ConfigStore
    @ObservedObject var recorder: HotkeyRecorder
    var canRecord: Bool

    private var combo: KeyCombo? { store.config.hotkeys[action] }
    private var isRecording: Bool { recorder.recording == action }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                recorder.toggle(action)
            } label: {
                Text(title)
                    .foregroundStyle(isRecording ? Color.accentColor : (combo == nil ? Color.secondary : Color.primary))
                    .frame(minWidth: 150)
            }
            .disabled(!canRecord && !isRecording)
            .help(canRecord ? "Click, then press the new shortcut. Esc cancels." : "Grant Accessibility access to record shortcuts.")

            Button {
                recorder.cancel(ifRecording: action)
                store.config.hotkeys[action] = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(combo == nil)
            .help("Clear shortcut")
        }
        .onDisappear { recorder.cancel(ifRecording: action) }
    }

    private var title: String {
        if isRecording { return "Press shortcut…" }
        return combo?.displayString ?? "Not set"
    }
}

extension HotkeyAction {
    var title: String {
        switch self {
        case .hints: return "Hints"
        case .scroll: return "Scroll"
        case .grid: return "Grid"
        case .free: return "Free mode"
        case .search: return "Search"
        case .windows: return "Window switcher"
        }
    }

    var summary: String {
        switch self {
        case .hints: return "Label the clickable elements of the active app."
        case .scroll: return "Scroll the area under the cursor with j k h l."
        case .grid: return "Pick any point on the screen with a keyboard grid."
        case .free: return "Move the pointer with the keyboard (i j k l), click with Space."
        case .search: return "Type text to find and click an element of the active app."
        case .windows: return "Focus any visible window with one letter."
        }
    }
}

enum HotkeyWarnings {
    /// Default shortcuts of Homerow and other keyboard-mouse apps, which are often installed next to skey.
    static let knownConflicts: [(combo: KeyCombo, owner: String)] = [
        (KeyCombo(keyCode: KeyCode.space, modifiers: [.shift, .command]), "Homerow"),
        (KeyCombo(keyCode: KeyCode.j, modifiers: [.shift, .command]), "Homerow"),
        (KeyCombo(keyCode: KeyCode.leftCommand, trigger: .tap), "another keyboard-mouse app"),
        (KeyCombo(keyCode: KeyCode.leftOption, trigger: .tap), "another keyboard-mouse app"),
    ]

    /// Whether Hyper combos can be pressed with Caps Lock.
    enum Hyperkey: Equatable {
        /// Caps Lock works as the Hyperkey (`HyperkeyController.isActive`).
        case active
        /// "Caps Lock as Hyperkey" is on but the remap is not in effect (refused, failed, waiting for the tap).
        case inactive
        /// The option is off.
        case off

        init(optionOn: Bool, isActive: Bool) {
            self = isActive ? .active : (optionOn ? .inactive : .off)
        }
    }

    /// Problems with the shortcut of `action`, most important first. `hyperkey`: whether Caps Lock presses Hyper
    /// now; a Hyper combo gets a note when it does not.
    static func messages(for action: HotkeyAction, in hotkeys: HotkeysConfig,
                         hyperkey: Hyperkey = .active) -> [SettingsMessage] {
        guard let combo = hotkeys[action] else { return [] }
        var result: [SettingsMessage] = []
        let others = HotkeyAction.allCases.filter { $0 != action }

        let same = others.filter { hotkeys[$0] == combo }
        if !same.isEmpty {
            result.append(SettingsMessage(.warning, "Same shortcut as \(same.map(\.title).joined(separator: " and ")). Give each action its own shortcut."))
        }

        if combo.trigger != .press {
            let overlapping = others.filter { other in
                guard let o = hotkeys[other], o != combo, o.trigger != .press else { return false }
                return o.keyCode == combo.keyCode && o.modifiers == combo.modifiers
            }
            if !overlapping.isEmpty {
                result.append(SettingsMessage(.warning, "Shares \(KeyCode.name(for: combo.keyCode)) with \(overlapping.map(\.title).joined(separator: " and ")). The tap also fires on each tap of the double tap, so both run."))
            }
        }

        if combo.trigger == .press && !combo.isModifierOnly && combo.modifiers.subtracting(.shift).isEmpty
            && !isFunctionKey(combo.keyCode) {
            result.append(SettingsMessage(.warning, "Without ⌘, ⌥ or ⌃ this key is swallowed everywhere and can no longer be typed."))
        }

        if combo.trigger == .press && combo.isModifierOnly {
            result.append(SettingsMessage(.warning, "Modifier keys work as a tap or double tap, not as a key combination."))
        }

        for known in knownConflicts where known.combo == combo {
            result.append(SettingsMessage(.warning, "\(known.owner) uses this shortcut by default. If it is running, change one of them."))
        }

        if combo.modifiers.isSuperset(of: .hyper) {
            switch hyperkey {
            case .active:
                break
            case .inactive:
                result.append(SettingsMessage(.warning, "Caps Lock as Hyperkey is on but not active (see General), so for now Hyper needs ⌃⌥⇧⌘ held together."))
            case .off:
                result.append(SettingsMessage(.info, "Hyper needs ⌃⌥⇧⌘ held together. Turn on Caps Lock as Hyperkey in General, or use a keyboard tool that sends Hyper."))
            }
        }
        return result
    }

    /// F1–F20 are reasonable hotkeys without modifiers.
    static func isFunctionKey(_ code: UInt16) -> Bool {
        let name = KeyCode.name(for: code)
        guard name.hasPrefix("F"), name.count > 1 else { return false }
        return name.dropFirst().allSatisfy(\.isNumber)
    }
}
