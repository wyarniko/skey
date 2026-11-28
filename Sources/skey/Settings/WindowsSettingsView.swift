import SkeyCore
import SwiftUI

/// Window switcher: one letter per visible window, typing it focuses the window.
struct WindowsSettingsView: View {
    @ObservedObject var store: ConfigStore
    /// Shared by the tabs of the Settings window (`SettingsView`): the typable characters and the translated default
    /// alphabet.
    @ObservedObject var layout: KeyboardLayoutStatus

    private var windows: WindowsConfig { store.config.windows }

    var body: some View {
        Form {
            Section("Labels") {
                LabeledContent {
                    TextField("Alphabet", text: $store.config.windows.alphabet)
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .frame(minWidth: 220)
                } label: {
                    RowLabel(title: "Alphabet",
                             caption: "Window labels, in order of preference: the frontmost window gets the first one.")
                }
                alphabetMessages
                SliderRow(title: "Font size", value: $store.config.windows.fontSize,
                          range: 12...36, step: 1, format: Format.points)
                ToggleRow(title: "Show titles",
                          caption: "Show the app name and window title next to each letter.",
                          isOn: $store.config.windows.showTitles)
            }

            Section("Switching") {
                ToggleRow(title: "Move pointer to the window",
                          caption: "After focusing a window, put the pointer on it. Holding ⇧ on the last letter does the opposite.",
                          isOn: $store.config.windows.moveCursorToWindow)
                ToggleRow(title: "Start in Mission Control",
                          caption: "Open the window switcher by itself when Mission Control opens, labeling its windows and desktops.",
                          isOn: $store.config.windows.autoActivateInMissionControl)
                InlineMessage(kind: .info, text: "Mission Control labels rely on an undocumented macOS interface and may stop working after a macOS update. The window switcher hotkey labels Mission Control too while it is showing.")
            }

            Section("Keys in the window switcher") {
                KeyReference(items: [
                    KeyReferenceItem([HintsSettingsView.sample(windows.normalizedAlphabet)], "Type a window's label to focus it (in Mission Control: a window or desktop)."),
                    KeyReferenceItem(["⇧"], "Hold on the last letter to invert “Move pointer to the window”."),
                    KeyReferenceItem(["⌫"], "Remove the last typed letter."),
                    KeyReferenceItem(["esc"], "Close the window switcher."),
                ])
            }
        }
        .formStyle(.grouped)
        .onAppear { layout.refresh() }
    }

    @ViewBuilder
    private var alphabetMessages: some View {
        let raw = windows.alphabet
        MessageList(messages: AlphabetValidation.messages(raw: raw, fallback: WindowsConfig().alphabet,
                                                          mode: "the window switcher",
                                                          typable: layout.typable))
        let defaultAlphabet = layout.defaults.windows.alphabet
        if raw != defaultAlphabet {
            Button("Use Default Alphabet") { store.config.windows.alphabet = defaultAlphabet }
        }
    }
}
