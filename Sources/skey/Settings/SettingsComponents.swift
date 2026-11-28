import SkeyCore
import SkeyPlatform
import SwiftUI

// MARK: - Root

struct SettingsView: View {
    let services: AppServices
    @ObservedObject var navigation: SettingsNavigation
    /// The keyboard layout and what depends on it (translated defaults, typable characters), shared by the tabs and
    /// computed once per layout change instead of on every redraw.
    @StateObject private var layout: KeyboardLayoutStatus

    /// Fits the eleven tab titles of the tab bar without truncation, and the Appearance tab's form beside its
    /// preview.
    static let size = CGSize(width: 860, height: 680)

    init(services: AppServices, navigation: SettingsNavigation) {
        self.services = services
        self.navigation = navigation
        let store = services.configStore
        _layout = StateObject(wrappedValue: KeyboardLayoutStatus(makeDefaults: { store.makeDefaults() }))
    }

    var body: some View {
        TabView(selection: $navigation.tab) {
            GeneralSettingsView(store: services.configStore,
                                accessibility: services.accessibility,
                                loginItem: services.loginItem,
                                hyperkey: services.hyperkey,
                                layout: layout)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            HotkeysSettingsView(store: services.configStore,
                                recorder: services.hotkeyRecorder,
                                accessibility: services.accessibility,
                                hyperkey: services.hyperkey)
                .tabItem { Label("Hotkeys", systemImage: "command") }
                .tag(SettingsTab.hotkeys)
            HintsSettingsView(store: services.configStore, layout: layout)
                .tabItem { Label("Hints", systemImage: "character.cursor.ibeam") }
                .tag(SettingsTab.hints)
            SearchSettingsView(store: services.configStore)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(SettingsTab.search)
            ScrollSettingsView(store: services.configStore)
                .tabItem { Label("Scroll", systemImage: "arrow.up.and.down") }
                .tag(SettingsTab.scroll)
            GridSettingsView(store: services.configStore, layout: layout)
                .tabItem { Label("Grid", systemImage: "square.grid.3x3") }
                .tag(SettingsTab.grid)
            FreeModeSettingsView(store: services.configStore, layout: layout)
                .tabItem { Label("Free mode", systemImage: "cursorarrow.motionlines") }
                .tag(SettingsTab.free)
            WindowsSettingsView(store: services.configStore, layout: layout)
                .tabItem { Label("Windows", systemImage: "macwindow.on.rectangle") }
                .tag(SettingsTab.windows)
            AppearanceSettingsView(store: services.configStore)
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
                .tag(SettingsTab.appearance)
            IgnoredAppsSettingsView(store: services.configStore)
                .tabItem { Label("Ignored Apps", systemImage: "nosign") }
                .tag(SettingsTab.ignoredApps)
            AboutSettingsView(store: services.configStore)
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

// MARK: - Rows

/// Title with an optional explanatory caption under it.
struct RowLabel: View {
    let title: String
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ToggleRow: View {
    let title: String
    var caption: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { RowLabel(title: title, caption: caption) }
    }
}

/// Slider without tick marks whose value snaps to `step` and is rounded to clean decimals (so the JSON
/// config shows 0.3, not 0.30000000000000004). The current value is shown next to it. A hand-edited value
/// outside `range` is kept (the slider shows the nearest end) and a note under the row says so.
struct SliderRow: View {
    let title: String
    var caption: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: snapped, in: range)
                    .labelsHidden()
                    .frame(minWidth: 160)
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .trailing)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                RowLabel(title: title, caption: caption)
                if let note = SliderRow.outOfRangeNote(value, range: range, format: format) {
                    InlineMessage(kind: .warning, text: note)
                }
            }
        }
    }

    private var snapped: Binding<Double> {
        Binding(
            get: { min(max(value, range.lowerBound), range.upperBound) },
            set: { newValue in
                let rounded = SliderRow.snap(newValue, step: step, in: range)
                if rounded != value { value = rounded }
            }
        )
    }

    static func snap(_ v: Double, step: Double, in range: ClosedRange<Double>) -> Double {
        let stepped = range.lowerBound + ((v - range.lowerBound) / step).rounded() * step
        let clamped = min(max(stepped, range.lowerBound), range.upperBound)
        return (clamped * 1000).rounded() / 1000
    }

    /// Note for a value outside the slider's range (a hand-edited config file); nil when it is inside.
    static func outOfRangeNote(_ value: Double, range: ClosedRange<Double>,
                               format: (Double) -> String) -> String? {
        guard !range.contains(value) || !value.isFinite else { return nil }
        let shown = value.isFinite ? format(value) : "\(value)"
        return "The config file sets \(shown), outside \(format(range.lowerBound))…\(format(range.upperBound)). Moving the slider replaces it."
    }
}

extension Binding where Value == Int {
    /// Int config value edited by a Double slider.
    var asDouble: Binding<Double> {
        Binding<Double>(get: { Double(wrappedValue) }, set: { wrappedValue = Int($0.rounded()) })
    }
}

/// Inline validation message.
struct InlineMessage: View {
    enum Kind { case error, warning, info }
    let kind: Kind
    let text: String

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
        }
        .font(.caption)
        .foregroundStyle(kind == .info ? Color.secondary : color)
    }

    private var symbol: String {
        switch kind {
        case .error: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        }
    }

    private var color: Color {
        switch kind {
        case .error: return .red
        case .warning: return .orange
        case .info: return .secondary
        }
    }
}

/// A validation result shown as an `InlineMessage`. Produced by the pure validation helpers of the tabs.
struct SettingsMessage: Equatable, Hashable {
    let kind: InlineMessage.Kind
    let text: String

    init(_ kind: InlineMessage.Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

/// One `InlineMessage` per message, in order.
struct MessageList: View {
    let messages: [SettingsMessage]

    var body: some View {
        ForEach(messages, id: \.self) { message in
            InlineMessage(kind: message.kind, text: message.text)
        }
    }
}

// MARK: - Key reference

struct KeyCap: View {
    let key: String

    var body: some View {
        Text(key)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .frame(minWidth: 18)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.45), lineWidth: 0.5)
            )
    }
}

struct KeyReferenceItem {
    let keys: [String]
    let text: String

    init(_ keys: [String], _ text: String) {
        self.keys = keys
        self.text = text
    }
}

/// Two-column table of keys and what they do inside a mode.
struct KeyReference: View {
    let items: [KeyReferenceItem]

    var body: some View {
        KeyReferenceLayout(columnSpacing: 14, rowSpacing: 7) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                HStack(spacing: 3) {
                    ForEach(item.keys.indices, id: \.self) { k in
                        KeyCap(key: item.keys[k])
                    }
                }
                Text(item.text)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Lays out subviews in pairs (keys, description) as two columns: the key column is as wide as its widest cell and
/// right-aligned, the description gets the rest of the width and wraps; each row aligns the first text baselines.
///
/// A `Grid` measured inside a grouped `Form` row wraps the descriptions narrower than they are drawn, so the row's
/// height comes out too small and the last rows are clipped. This layout reports the exact height for the proposed
/// width in one pass.
struct KeyReferenceLayout: Layout {
    var columnSpacing: CGFloat
    var rowSpacing: CGFloat

    struct Row {
        var keyOrigin: CGPoint
        var textOrigin: CGPoint
        var keySize: CGSize
        var textSize: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (_, width, height) = arrange(width: proposal.width, subviews: subviews)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (rows, _, _) = arrange(width: bounds.width, subviews: subviews)
        for (index, row) in rows.enumerated() {
            subviews[2 * index].place(at: CGPoint(x: bounds.minX + row.keyOrigin.x, y: bounds.minY + row.keyOrigin.y),
                                      proposal: ProposedViewSize(row.keySize))
            if 2 * index + 1 < subviews.count {
                subviews[2 * index + 1].place(at: CGPoint(x: bounds.minX + row.textOrigin.x,
                                                          y: bounds.minY + row.textOrigin.y),
                                              proposal: ProposedViewSize(row.textSize))
            }
        }
    }

    /// Row frames for a total width (nil: ideal, descriptions on one line), and the total size.
    private func arrange(width: CGFloat?, subviews: Subviews) -> (rows: [Row], width: CGFloat, height: CGFloat) {
        let pairCount = (subviews.count + 1) / 2
        let keySizes = (0..<pairCount).map { subviews[2 * $0].sizeThatFits(.unspecified) }
        let keyColumn = keySizes.map(\.width).max() ?? 0
        let textX = keyColumn + columnSpacing
        let textWidth: CGFloat? = width.map { max($0 - textX, 40) }

        var rows: [Row] = []
        var y: CGFloat = 0
        var widest: CGFloat = 0
        for index in 0..<pairCount {
            let keyView = subviews[2 * index]
            let keySize = keySizes[index]
            let keyBaseline = keyView.dimensions(in: ProposedViewSize(keySize))[VerticalAlignment.firstTextBaseline]
            var textSize = CGSize.zero
            var textBaseline: CGFloat = 0
            if 2 * index + 1 < subviews.count {
                let textView = subviews[2 * index + 1]
                let proposal = ProposedViewSize(width: textWidth, height: nil)
                textSize = textView.sizeThatFits(proposal)
                textBaseline = textView.dimensions(in: proposal)[VerticalAlignment.firstTextBaseline]
            }
            let baseline = max(keyBaseline, textBaseline)
            let keyY = y + baseline - keyBaseline
            let textY = y + baseline - textBaseline
            rows.append(Row(keyOrigin: CGPoint(x: keyColumn - keySize.width, y: keyY),
                            textOrigin: CGPoint(x: textX, y: textY),
                            keySize: keySize, textSize: textSize))
            let bottom = max(keyY + keySize.height, textY + textSize.height)
            widest = max(widest, textX + textSize.width)
            y = bottom + (index < pairCount - 1 ? rowSpacing : 0)
        }
        return (rows, width ?? widest, y)
    }
}

// MARK: - Formatting and validation helpers

enum Format {
    static func seconds(_ v: Double) -> String { String(format: "%.2f s", v) }
    static func percent(_ v: Double) -> String { String(format: "%.0f %%", v * 100) }
    static func signedPercent(_ v: Double) -> String { String(format: "%+.0f %%", v * 100) }
    /// Line widths: "None" at 0.
    static func width(_ v: Double) -> String { v <= 0 ? "None" : String(format: "%.1f pt", v) }
    static func points(_ v: Double) -> String { String(format: "%.0f pt", v) }
    static func pointsPerSecond(_ v: Double) -> String { String(format: "%.0f pt/s", v) }
    static func multiplier(_ v: Double) -> String { String(format: "×%.1f", v) }
    /// Two decimals, for factors below 1 (×0.25).
    static func fineMultiplier(_ v: Double) -> String { String(format: "×%.2f", v) }
    static func integer(_ v: Double) -> String { String(format: "%.0f", v) }
    /// Whole seconds, "Never" for 0.
    static func secondsOrNever(_ v: Double) -> String { v <= 0 ? "Never" : String(format: "%.0f s", v) }
    /// "1/4 cell".
    static func cellFraction(_ v: Double) -> String { v >= 1 ? String(format: "1/%.0f cell", v) : integer(v) }
}

enum KeyValidation {
    /// What `KeyEvent.character` can be on a U.S. layout (unshifted base characters). The fallback when the
    /// current layout's characters are unknown.
    static let usTypable = Set("abcdefghijklmnopqrstuvwxyz0123456789-=[];',./`\u{5C}")

    /// Characters a mode can match on the current ASCII-capable layout: `KeyEvent.character` is the unshifted
    /// base character of a key (`KeyTranslator`). Main thread.
    @MainActor
    static func currentTypable() -> Set<Character> {
        var result = Set<Character>()
        for code in 0..<UInt16(128) {
            guard let text = KeyTranslator.shared.character(for: code), text.count == 1, let c = text.first else {
                continue
            }
            result.insert(c)
        }
        return result.isEmpty ? usTypable : result
    }

    /// Characters in `text` that can never be typed in a mode (need Shift, not on the layout, …), in order.
    static func untypable(in text: String, typable: Set<Character> = usTypable) -> [Character] {
        var seen = Set<Character>()
        return text.lowercased().filter { !$0.isWhitespace && !typable.contains($0) && seen.insert($0).inserted }
    }

    static func list(_ chars: [Character]) -> String {
        chars.map { "\"\($0)\"" }.joined(separator: " ")
    }
}

/// Messages for a label alphabet (hint mode, window switcher), which is normalized like
/// `HintsConfig.normalizedAlphabet`.
enum AlphabetValidation {
    /// - Parameters:
    ///   - raw: the alphabet as configured.
    ///   - fallback: the alphabet used while `raw` has fewer than 2 usable characters.
    ///   - mode: "hint mode", "the window switcher" (for the untypable warning).
    ///   - typable: characters the mode can match (`KeyboardLayoutStatus.typable`).
    static func messages(raw: String, fallback: String, mode: String,
                         typable: Set<Character> = KeyValidation.usTypable) -> [SettingsMessage] {
        var seen = Set<Character>()
        let normalized = String(raw.lowercased().filter { !$0.isWhitespace && seen.insert($0).inserted })
        guard normalized.count >= 2 else {
            return [SettingsMessage(.error, "Use at least 2 different characters. Until then the default alphabet \"\(fallback)\" is used.")]
        }
        var result = [SettingsMessage(.info, "Labels use: \(normalized.map(String.init).joined(separator: " "))  (\(normalized.count) characters)")]
        if normalized != raw {
            result.append(SettingsMessage(.info, "Capitals, spaces and repeated characters are ignored."))
        }
        let untypable = KeyValidation.untypable(in: raw, typable: typable)
        if !untypable.isEmpty {
            result.append(SettingsMessage(.warning, "\(KeyValidation.list(untypable)) cannot be typed in \(mode): keys are matched by the character a key types without Shift on your keyboard layout."))
        }
        return result
    }
}
