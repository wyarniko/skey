import SkeyCore
import SwiftUI

struct HintsSettingsView: View {
    @ObservedObject var store: ConfigStore
    /// Shared by the tabs of the Settings window (`SettingsView`): the typable characters and the translated default
    /// alphabet.
    @ObservedObject var layout: KeyboardLayoutStatus

    private var hints: HintsConfig { store.config.hints }

    /// The fixed theme the labels' look (`appearance.hints`) has, nil for a custom look. Picking one keeps the font.
    private var themeBinding: Binding<HintTheme?> {
        Binding(
            get: { store.config.appearance.hints.matchingTheme },
            set: { theme in
                guard let theme else { return }
                var config = store.config
                config.appearance.hints = config.appearance.hints.withColors(of: theme)
                config.hints.theme = theme
                store.config = config
            }
        )
    }

    var body: some View {
        Form {
            Section("Labels") {
                LabeledContent {
                    TextField("Alphabet", text: $store.config.hints.alphabet)
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .frame(minWidth: 220)
                } label: {
                    RowLabel(title: "Alphabet", caption: "Characters used to build labels. Put the keys you reach fastest first.")
                }
                alphabetMessages
                Picker(selection: themeBinding) {
                    ForEach(HintTheme.allCases, id: \.self) { theme in
                        Text(theme.title).tag(Optional(theme))
                    }
                    if themeBinding.wrappedValue == nil {
                        Text("Custom").tag(HintTheme?.none)
                    }
                } label: {
                    RowLabel(title: "Theme", caption: "The labels' colors. Fonts, shadow and your own colors: Appearance tab.")
                }
                SliderRow(title: "Font size", value: $store.config.hints.fontSize,
                          range: 9...24, step: 1, format: Format.points)
                Picker("Label position", selection: $store.config.hints.position) {
                    ForEach(LabelPosition.allCases, id: \.self) { position in
                        Text(position.title).tag(position)
                    }
                }
            }

            Section("Elements") {
                Picker(selection: $store.config.hints.displays) {
                    ForEach(HintDisplays.allCases, id: \.self) { displays in
                        Text(displays.title).tag(displays)
                    }
                } label: {
                    RowLabel(title: "Show labels on", caption: hints.displays.caption)
                }
                ToggleRow(title: "Include menu bar",
                          caption: "Also label the menu bar items of the active app.",
                          isOn: $store.config.hints.includeMenuBar)
                ToggleRow(title: "Chromium and Electron accessibility",
                          caption: "Asks Chrome, Edge, Slack, VS Code and other Chromium or Electron apps to expose their web content, so links, buttons and clickable elements inside pages get labels. skey asks when such an app becomes active, so the page is ready by the first hint key; the app stays in this mode until skey quits or this is turned off.",
                          isOn: $store.config.hints.enableChromiumAccessibility)
                ToggleRow(title: "Firefox / Zen web content",
                          caption: "Asks Firefox, Zen and other Gecko browsers to expose their pages, so links and buttons inside pages get labels. This turns on their enhanced accessibility mode, which can make them a little slower and disturb window animations and window managers, until skey quits or this is turned off. Needs Chromium and Electron accessibility.",
                          isOn: $store.config.hints.enableGeckoAccessibility)
                    .disabled(!hints.enableChromiumAccessibility)
                SliderRow(title: "Max elements",
                          caption: "Upper limit of labels per scan. Lower it if huge pages feel slow.",
                          value: $store.config.hints.maxElements.asDouble,
                          range: 200...5000, step: 100, format: Format.integer)
                SliderRow(title: "Scan time limit",
                          caption: "Labels found within this time are shown.",
                          value: $store.config.hints.scanTimeout,
                          range: 0.2...3.0, step: 0.1, format: Format.seconds)
            }

            Section {
                ToggleRow(title: "Chain clicks by default",
                          caption: "Stay in hint mode after a click and label the screen again. Return toggles it inside the mode; clicking a text field always ends the chain.",
                          isOn: $store.config.hints.chainByDefault)
                SliderRow(title: "Chain delay",
                          caption: "Pause after a click before relabeling, so the app can update.",
                          value: $store.config.hints.chainDelay,
                          range: 0.1...1.5, step: 0.05, format: Format.seconds)
            } header: {
                Text("Clicking")
            } footer: {
                Text("Where the pointer goes after a click and the click sounds are set in General.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Keys in hint mode") {
                KeyReference(items: [
                    KeyReferenceItem([Self.sample(hints.normalizedAlphabet)], "Type a label to click its element. Typed letters are highlighted."),
                    KeyReferenceItem(["⌫"], "Remove the last typed letter."),
                    KeyReferenceItem(["⇥", "⇧⇥"], "Next / previous action: left, right, double, middle click, move."),
                    KeyReferenceItem(["↩"], "Chain clicks on / off."),
                    KeyReferenceItem(["⌘", "⇧", "⌥", "⌃"], "Hold while typing the last letter for a modifier click (⌘ opens a link in a new tab)."),
                    KeyReferenceItem(["/"], slashOpensSearch
                                     ? "Switch to search mode: type the element's text instead of its label."
                                     : "Types a label letter: / is in the alphabet, so it does not open search mode."),
                    KeyReferenceItem(["esc"], "Close hint mode."),
                ])
            }
        }
        .formStyle(.grouped)
        .onAppear { layout.refresh() }
    }

    /// `/` switches to search mode unless it is a label character.
    private var slashOpensSearch: Bool { !hints.normalizedAlphabet.contains("/") }

    @ViewBuilder
    private var alphabetMessages: some View {
        let raw = hints.alphabet
        MessageList(messages: AlphabetValidation.messages(raw: raw, fallback: HintsConfig().alphabet,
                                                          mode: "hint mode",
                                                          typable: layout.typable))
        let defaultAlphabet = layout.defaults.hints.alphabet
        if raw != defaultAlphabet {
            Button("Use Default Alphabet") { store.config.hints.alphabet = defaultAlphabet }
        }
    }
}

extension HintsSettingsView {
    /// "s a d …" for the key reference.
    static func sample(_ keys: String) -> String {
        let shown = keys.prefix(3).map(String.init).joined(separator: " ")
        return keys.count > 3 ? shown + " …" : shown
    }
}

extension HintTheme {
    var title: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .classic: return "Classic (yellow)"
        }
    }
}

extension LabelPosition {
    var title: String {
        switch self {
        case .topLeft: return "Top left of the element"
        case .leftCenter: return "Left edge, centered"
        case .center: return "Center of the element"
        }
    }
}

extension HintDisplays {
    var title: String {
        switch self {
        case .all: return "All displays"
        case .withCursor: return "Display with the mouse pointer"
        case .withFocusedWindow: return "Display of the focused window"
        }
    }

    var caption: String {
        switch self {
        case .all: return "Hint and search mode label the active app's windows on every display."
        case .withCursor: return "Only the display with the pointer. When the active app has no window there, the app with the frontmost window on that display is labeled."
        case .withFocusedWindow: return "Only the display of the active app's focused window."
        }
    }
}
