import SkeyCore
import SwiftUI

struct ScrollSettingsView: View {
    @ObservedObject var store: ConfigStore

    var body: some View {
        Form {
            Section("Speed") {
                SliderRow(title: "Scroll speed",
                          caption: "While j / k / h / l is held.",
                          value: $store.config.scroll.speed,
                          range: 300...4000, step: 50, format: Format.pointsPerSecond)
                SliderRow(title: "Dash multiplier",
                          caption: "Speed-up while ⇧ is held.",
                          value: $store.config.scroll.dashMultiplier,
                          range: 1.5...6, step: 0.5, format: Format.multiplier)
                SliderRow(title: "Half page",
                          caption: "How far d / u scroll, as a share of the area's height.",
                          value: $store.config.scroll.halfPageFraction,
                          range: 0.25...1, step: 0.05, format: Format.percent)
                ToggleRow(title: "Invert direction",
                          caption: "Turn on if j scrolls up, for example when a tool like Mos reverses scrolling.",
                          isOn: $store.config.scroll.invert)
            }

            Section("Cursor") {
                ToggleRow(title: "Move cursor to the scroll area",
                          caption: "Scroll events go to the view under the pointer, so the pointer is put on the active area.",
                          isOn: $store.config.scroll.moveCursorToArea)
                ToggleRow(title: "Restore cursor on exit",
                          caption: "Put the pointer back where it was when scroll mode closes.",
                          isOn: $store.config.scroll.restoreCursorOnExit)
            }

            Section("Keys in scroll mode") {
                KeyReference(items: [
                    KeyReferenceItem(["j", "k"], "Scroll down / up while held (or ↓ ↑)."),
                    KeyReferenceItem(["h", "l"], "Scroll left / right while held (or ← →)."),
                    KeyReferenceItem(["⇧"], "Hold for dash speed."),
                    KeyReferenceItem(["d", "u"], "Half a page down / up."),
                    KeyReferenceItem(["g g", "G"], "Jump to the top / bottom."),
                    KeyReferenceItem(["⇥", "⇧⇥"], "Next / previous scroll area."),
                    KeyReferenceItem(["1…9"], "Pick a numbered scroll area."),
                    KeyReferenceItem(["esc"], "Close scroll mode."),
                ])
            }
        }
        .formStyle(.grouped)
    }
}
