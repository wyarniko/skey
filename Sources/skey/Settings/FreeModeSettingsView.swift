import SkeyCore
import SkeyPlatform
import SwiftUI

/// Free mode: move the pointer with held keys, click and scroll from the keyboard.
struct FreeModeSettingsView: View {
    @ObservedObject var store: ConfigStore
    /// Shared by the tabs of the Settings window (`SettingsView`): the layout the key names are checked against and
    /// the defaults of "Restore Default Keys".
    @ObservedObject var layout: KeyboardLayoutStatus

    private var free: FreeConfig { store.config.free }

    /// Character names no key of the current ASCII-capable layout types (`FreeKeymap.unreachableNames`). Main thread.
    private var unreachableNames: [String] {
        FreeKeymap.unreachableNames(free.keys, characterForKeyCode: { KeyTranslator.shared.character(for: $0) })
    }

    var body: some View {
        Form {
            Section("Motion") {
                SliderRow(title: "Start speed",
                          caption: "Speed right after a direction key goes down. It sets how far a quick tap moves.",
                          value: $store.config.free.startSpeed,
                          range: 50...1000, step: 10, format: Format.pointsPerSecond)
                SliderRow(title: "Top speed",
                          caption: "Speed reached while a direction key stays held.",
                          value: $store.config.free.speed,
                          range: 200...6000, step: 50, format: Format.pointsPerSecond)
                SliderRow(title: "Acceleration time",
                          caption: "Time from the start speed to the top speed.",
                          value: $store.config.free.accelerationTime,
                          range: 0...2, step: 0.05, format: Format.seconds)
                SliderRow(title: "Fast multiplier",
                          caption: "Speed factor of each held fast key; several fast keys multiply.",
                          value: $store.config.free.fastMultiplier,
                          range: 1...5, step: 0.5, format: Format.multiplier)
                SliderRow(title: "Slow multiplier",
                          caption: "Speed factor while the slow key is held (no acceleration then).",
                          value: $store.config.free.slowMultiplier,
                          range: 0.05...1, step: 0.05, format: Format.fineMultiplier)
                SliderRow(title: "Easing",
                          caption: "How quickly the pointer reaches its speed and stops: low values glide, 1 is instant.",
                          value: $store.config.free.easing,
                          range: 0.05...1, step: 0.05, format: Self.easingText)
                SliderRow(title: "Scroll speed",
                          caption: "While a scroll key is held. The multipliers apply too.",
                          value: $store.config.free.scrollSpeed,
                          range: 300...4000, step: 50, format: Format.pointsPerSecond)
                MessageList(messages: FreeModeValidation.messages(for: free))
            }

            Section("Behavior") {
                SliderRow(title: "Close after",
                          caption: "Free mode closes after this long without a key press while nothing is held.",
                          value: $store.config.free.idleTimeout,
                          range: 0...60, step: 1, format: Format.secondsOrNever)
                ToggleRow(title: "Close in text fields",
                          caption: "When a click puts the cursor into a text field, free mode closes so typing goes to the field.",
                          isOn: $store.config.free.exitOnTextInput)
                Picker(selection: $store.config.free.indicator) {
                    ForEach(FreeIndicator.allCases, id: \.self) { indicator in
                        Text(indicator.title).tag(indicator)
                    }
                } label: {
                    RowLabel(title: "Indicator", caption: "Shows that free mode is on.")
                }
            }

            keysSection

            Section("Keys in free mode") {
                KeyReference(items: FreeKeyReference.items(for: free, unreachable: unreachableNames))
            }
        }
        .formStyle(.grouped)
        .onAppear { layout.refresh() }
    }

    // MARK: Key bindings

    @ViewBuilder
    private var keysSection: some View {
        let keys = free.keys
        let keymap = FreeKeymap(keys)
        let unreachable = unreachableNames
        Section {
            ForEach(FreeKeyBinding.all) { binding in
                LabeledContent(binding.title) {
                    FreeKeyField(names: $store.config.free.keys[dynamicMember: binding.keyPath])
                }
                MessageList(messages: FreeKeyValidation.messages(for: binding, keys: keys, keymap: keymap,
                                                                 unreachable: unreachable,
                                                                 layoutName: layout.layoutName))
            }
            let unmatched = FreeKeyValidation.unmatchedProblems(keys: keys, problems: keymap.problems)
            if !unmatched.isEmpty {
                InlineMessage(kind: .error, text: "Not key names, or bound to more than one action: \(unmatched.map { "\"\($0)\"" }.joined(separator: " ")).")
            }
            HStack {
                Spacer()
                let defaults = layout.defaults.free.keys
                Button("Restore Default Keys") { store.config.free.keys = defaults }
                    .disabled(keys == defaults)
            }
        } header: {
            Text("Key bindings")
        } footer: {
            Text("Key names separated by commas: a character as the \(layout.layoutName) layout types it without Shift (i , /), or \(FreeKeyNames.namedKeys.joined(separator: ", ")). Esc always closes free mode.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func easingText(_ v: Double) -> String {
        v >= 1 ? "Instant" : String(format: "%.2f", v)
    }
}

/// Text field for one binding's key names. It keeps the text as typed (a trailing ", " stays while typing the next
/// name) and writes the parsed names to the config on every change; a change from elsewhere (reset, reload)
/// replaces the text.
struct FreeKeyField: View {
    @Binding var names: [String]
    @State private var text: String

    init(names: Binding<[String]>) {
        _names = names
        _text = State(initialValue: FreeKeyNames.format(names.wrappedValue))
    }

    var body: some View {
        TextField("Not set", text: Binding(
            get: { text },
            set: { newText in
                text = newText
                let parsed = FreeKeyNames.parse(newText)
                if parsed != names { names = parsed }
            }
        ))
        .labelsHidden()
        .font(.system(.body, design: .monospaced))
        .frame(minWidth: 220)
        .onChange(of: names) { newNames in
            if FreeKeyNames.parse(text) != newNames { text = FreeKeyNames.format(newNames) }
        }
    }
}

enum FreeKeyReference {
    /// Key reference built from the configured keys: the first working key of each binding (all of them for fast
    /// and slow; arrows as symbols). Only keys that do that action in free mode are shown
    /// (`FreeKeyResolution.workingNames`): no invalid name, no key an earlier binding takes and none of
    /// `unreachable` (`FreeKeymap.unreachableNames`).
    static func items(for free: FreeConfig, unreachable: [String] = []) -> [KeyReferenceItem] {
        let keys = free.keys
        let keymap = FreeKeymap(keys)
        func working(_ keyPath: WritableKeyPath<FreeKeys, [String]>) -> [String] {
            guard let binding = FreeKeyBinding.binding(for: keyPath) else { return [] }
            return FreeKeyResolution.workingNames(of: binding, in: keys, keymap: keymap, unreachable: unreachable)
        }
        func first(_ names: [String]) -> String? { names.first.map(FreeKeyNames.symbol(for:)) }
        /// The first key of each binding that has one, and their labels joined with " / ".
        func group(_ parts: [([String], String)]) -> (caps: [String], labels: String)? {
            let present = parts.compactMap { names, label in first(names).map { ($0, label) } }
            guard !present.isEmpty else { return nil }
            return (present.map(\.0), present.map(\.1).joined(separator: " / "))
        }

        var items: [KeyReferenceItem] = []
        if let move = group([(working(\.up), "up"), (working(\.left), "left"),
                             (working(\.down), "down"), (working(\.right), "right")]) {
            let diagonal = move.caps.count > 1 ? "; hold two for a diagonal" : ""
            items.append(KeyReferenceItem(move.caps, "Move \(move.labels) while held\(diagonal)."))
            items.append(KeyReferenceItem(["⇧"] + move.caps, "Jump to that edge of the screen."))
        }
        if let left = first(working(\.leftButton)) {
            items.append(KeyReferenceItem([left], "Left button: down while held, so hold and move to drag. Press again quickly for a double click."))
        }
        if let buttons = group([(working(\.rightButton), "right"), (working(\.middleButton), "middle"),
                                (working(\.backButton), "back"), (working(\.forwardButton), "forward")]) {
            let text = buttons.labels.prefix(1).uppercased() + buttons.labels.dropFirst()
            items.append(KeyReferenceItem(buttons.caps, "\(text) button, held like the left one."))
        }
        if let scroll = group([(working(\.scrollUp), "up"), (working(\.scrollDown), "down"),
                               (working(\.scrollLeft), "left"), (working(\.scrollRight), "right")]) {
            items.append(KeyReferenceItem(scroll.caps, "Scroll \(scroll.labels) while held."))
        }
        let fast = working(\.fast).map(FreeKeyNames.symbol(for:))
        if !fast.isEmpty {
            items.append(KeyReferenceItem(fast, "Faster while held (\(Format.multiplier(free.fastMultiplier)) each, they stack)."))
        }
        let slow = working(\.slow).map(FreeKeyNames.symbol(for:))
        if !slow.isEmpty {
            items.append(KeyReferenceItem(slow, "Slower while held (\(Format.fineMultiplier(free.slowMultiplier)))."))
        }
        items.append(KeyReferenceItem(["⌘", "⇧", "⌥", "⌃"], "Hold with a button key for a modifier click (⌘ and ⌃ on the left button). Other ⌘ and ⌃ shortcuts reach the app."))
        items.append(KeyReferenceItem(["esc"], "Close free mode (a held button is released first)."))
        return items
    }
}

extension FreeIndicator {
    var title: String {
        switch self {
        case .dot: return "Dot next to the pointer"
        case .hud: return "“Free mode” label"
        case .both: return "Dot and label"
        case .none: return "None"
        }
    }
}
