import SkeyCore
import SwiftUI

/// Search mode: type an element's text, the best matches get labels, Return clicks.
struct SearchSettingsView: View {
    @ObservedObject var store: ConfigStore

    private var search: SearchConfig { store.config.search }

    var body: some View {
        Form {
            Section {
                SliderRow(title: "Labeled results",
                          caption: "The best matches get a label you can type with ⇧ held. Fewer labels stay shorter.",
                          value: $store.config.search.maxResults.asDouble,
                          range: 5...150, step: 5, format: Format.integer)
                MessageList(messages: SearchValidation.messages(for: search,
                                                                alphabet: store.config.hints.normalizedAlphabet))
                ToggleRow(title: "Click a single match automatically",
                          caption: "As soon as the typed text leaves exactly one element, click it.",
                          isOn: $store.config.search.autoClickSingleMatch)
            } header: {
                Text("Results")
            } footer: {
                Text("Search mode labels the same elements as hint mode, with the label alphabet and the displays set in Hints. Where the pointer goes after a click is set in General.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Keys in search mode") {
                KeyReference(items: [
                    KeyReferenceItem(["a", "b", "c …"], "Type to search the active app's buttons, links and fields. Other enabled keyboard layouts are searched too."),
                    KeyReferenceItem(["⇧", HintsSettingsView.sample(store.config.hints.normalizedAlphabet)], "Type a label with ⇧ held to click its element."),
                    KeyReferenceItem(["⇥", "↓", "⌃N"], "Focus the next match."),
                    KeyReferenceItem(["⇧⇥", "↑", "⌃P"], "Focus the previous match."),
                    KeyReferenceItem(["↩"], "Click the focused match."),
                    KeyReferenceItem(["⇧↩", "⌥↩", "⌘↩", "⌃↩"], "Right click / move the pointer there / ⌘-click / double click."),
                    KeyReferenceItem(["⌫"], "Delete the last character (or label letter)."),
                    KeyReferenceItem(["⌥⌫", "⌘⌫"], "Delete the last word / clear the search."),
                    KeyReferenceItem(["esc"], "Close search mode."),
                ])
            }
        }
        .formStyle(.grouped)
    }
}

enum SearchValidation {
    /// How many matches search mode labels at most: `SearchSession` uses `max(1, maxResults)`, so the best match
    /// always gets a label.
    static func labeledResults(_ search: SearchConfig) -> Int {
        max(1, search.maxResults)
    }

    /// Notes on the numbers of search mode. `alphabet`: the normalized hint alphabet the labels come from.
    static func messages(for search: SearchConfig, alphabet: String) -> [SettingsMessage] {
        var result: [SettingsMessage] = []
        let labeled = labeledResults(search)
        if search.maxResults < 1 {
            result.append(SettingsMessage(.warning, "\(search.maxResults) labeled results is below 1, so search mode labels only the best match."))
        } else if alphabet.count >= 2 && labeled > alphabet.count {
            result.append(SettingsMessage(.info, "More results than the \(alphabet.count) label characters, so some labels have two letters."))
        }
        return result
    }
}
