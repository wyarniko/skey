import AppKit
import SkeyCore
import SkeyOverlay
import SwiftUI

/// Colors, lines, fonts and sizes of the grid, the hint labels and free mode's indicator (`config.appearance`), with
/// a live preview drawn by the overlay's own views.
struct AppearanceSettingsView: View {
    @ObservedObject var store: ConfigStore
    @StateObject private var preview = AppearancePreviewModel()
    /// A preset picked while the style has changes: waits for the confirmation.
    @State private var presetToApply: AppearancePreset?

    private var style: AppearanceConfig { store.config.appearance }

    var body: some View {
        HStack(spacing: 0) {
            Form {
                presetSection
                cellsSection
                linesSection
                labelsSection
                platesSection
                highlightSection
                cursorSection
                Section {
                    FontRows(font: bind(\.grid.font))
                } header: {
                    Text("Grid font")
                }
                hintsSection
                indicatorSection
                opacitySection
            }
            .formStyle(.grouped)
            Divider()
            AppearancePreviewColumn(model: preview)
                .frame(width: 356)
        }
        .onAppear { preview.schedule(store.config) }
        .onReceive(store.$config) { preview.schedule($0) }
        .confirmationDialog(confirmationTitle, isPresented: confirmationShown, presenting: presetToApply) { preset in
            Button("Switch and Discard Changes", role: .destructive) { apply(preset) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Your changes to \(style.basedOn.title) are replaced by the preset's values.")
        }
    }

    // MARK: Bindings

    /// A binding into the style. Every edit also keeps `hints.theme` close to the labels' look, for older skey
    /// builds (they read only that).
    private func bind<T>(_ path: WritableKeyPath<AppearanceConfig, T>) -> Binding<T> {
        Binding(
            get: { store.config.appearance[keyPath: path] },
            set: { value in
                var config = store.config
                config.appearance[keyPath: path] = value
                config.hints.theme = config.appearance.hints.nearestTheme
                if config != store.config { store.config = config }
            }
        )
    }

    private func apply(_ preset: AppearancePreset) {
        var config = store.config
        config.appearance = .preset(preset)
        config.hints.theme = config.appearance.hints.nearestTheme
        store.config = config
    }

    private var presetBinding: Binding<AppearancePreset> {
        Binding(
            get: { style.basedOn },
            set: { preset in
                guard preset != style.basedOn else { return }
                if style.isModified { presetToApply = preset } else { apply(preset) }
            }
        )
    }

    private var confirmationShown: Binding<Bool> {
        Binding(get: { presetToApply != nil }, set: { if !$0 { presetToApply = nil } })
    }

    private var confirmationTitle: String { "Switch to \(presetToApply?.title ?? "")?" }

    // MARK: Style

    private var presetSection: some View {
        Section {
            Picker(selection: presetBinding) {
                ForEach(AppearancePreset.allCases, id: \.self) { preset in
                    Text(preset.title).tag(preset)
                }
            } label: {
                RowLabel(title: "Preset", caption: style.isModified
                         ? "Changed: the settings below differ from the preset. The config file keeps only the differences."
                         : "The starting point. Change anything below; Reset goes back to it.")
            }
            HStack {
                if style.isModified {
                    Text("Modified").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button("Reset to Preset") { apply(style.basedOn) }
                    .disabled(!style.isModified)
            }
        } header: {
            Text("Style")
        }
    }

    // MARK: Grid

    private var cellsSection: some View {
        Section {
            Picker(selection: bind(\.grid.cellPattern)) {
                Text("Checkerboard").tag(GridCellPattern.checkerboard)
                Text("Blocks in reading order").tag(GridCellPattern.cycle)
            } label: {
                RowLabel(title: "Pattern", caption: style.grid.cellPattern == .checkerboard
                         ? "Neighboring cells alternate through the colors."
                         : "Each color covers a run of cells, left to right, top to bottom.")
            }
            if style.grid.cellPattern == .cycle {
                Stepper(value: bind(\.grid.cellBlockSize), in: 0...100) {
                    RowLabel(title: "Cells per color: \(style.grid.cellBlockSize)",
                             caption: style.grid.cellBlockSize == 0 ? "0 splits the cells evenly between the colors." : nil)
                }
            }
            ForEach(Array(style.grid.cellColors.indices), id: \.self) { i in
                HStack(alignment: .center, spacing: 6) {
                    ColorRow(title: "Color \(i + 1)", color: cellColor(i))
                    Button {
                        var colors = style.grid.cellColors
                        guard colors.indices.contains(i) else { return }
                        colors.remove(at: i)
                        bind(\.grid.cellColors).wrappedValue = colors
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this color")
                }
            }
            Button("Add Color") {
                var colors = style.grid.cellColors
                colors.append(colors.last ?? .white(1, alpha: 0.1))
                bind(\.grid.cellColors).wrappedValue = colors
            }
            .disabled(style.grid.cellColors.count >= GridAppearance.maxCellColors)
        } header: {
            Text("Grid cells")
        } footer: {
            Text("Tints of the large cells. No colors: no tint. Backdrop opacity (at the bottom) fades them.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func cellColor(_ i: Int) -> Binding<RGBA> {
        Binding(
            get: { style.grid.cellColors.indices.contains(i) ? style.grid.cellColors[i] : .clear },
            set: { color in
                var colors = style.grid.cellColors
                guard colors.indices.contains(i) else { return }
                colors[i] = color
                bind(\.grid.cellColors).wrappedValue = colors
            }
        )
    }

    private var linesSection: some View {
        Section {
            Picker("Line style", selection: bind(\.grid.lineStyle)) {
                Text("Lines").tag(GridLineStyle.lines)
                Text("Dots at the corners").tag(GridLineStyle.dots)
                Text("Crosses at the corners").tag(GridLineStyle.crosses)
                Text("None").tag(GridLineStyle.none)
            }
            LineRows(title: "Large cells", line: bind(\.grid.level1Line))
            LineRows(title: "Cells", line: bind(\.grid.leafLine))
            LineRows(title: "Subgrid", line: bind(\.grid.subgridLine))
        } header: {
            Text("Grid lines")
        } footer: {
            Text("Each line sits on a wider casing, a darker or lighter edge that keeps it visible on any background. Width 0 hides it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var labelsSection: some View {
        Section {
            ColorRow(title: "Letters", color: bind(\.grid.label.text))
            ColorRow(title: "First key", caption: "Before anything is typed.", color: bind(\.grid.label.accent))
            ColorRow(title: "Typed keys", color: bind(\.grid.label.typed))
            ColorRow(title: "Subgrid letters", color: bind(\.grid.subgridText))
            Picker(selection: bind(\.grid.label.outline)) {
                Text("Automatic").tag(LabelOutline.auto)
                Text("None").tag(LabelOutline.none)
            } label: {
                RowLabel(title: "Outline", caption: "Automatic: letters get an outline as the plates fade (Backdrop opacity), dark around light letters, light around dark ones.")
            }
            SliderRow(title: "Label height",
                      caption: "Share of the cell height the automatic label size may use (Label size scales the result).",
                      value: bind(\.grid.label.heightFraction),
                      range: GridLabelAppearance.heightFractionRange, step: 0.01, format: Format.percent)
            ColorRow(title: "Shadow", caption: "Clear: no shadow.", color: bind(\.grid.label.shadow.color))
            SliderRow(title: "Shadow blur", value: bind(\.grid.label.shadow.blur), range: 0...10, step: 0.5,
                      format: Format.width)
                .disabled(style.grid.label.shadow.color.isClear)
        } header: {
            Text("Grid letters")
        }
    }

    private var platesSection: some View {
        Section {
            ColorRow(title: "Plate", caption: "Clear: letters without plates.", color: bind(\.grid.chip.color))
            ColorRow(title: "Plate border", color: bind(\.grid.chip.border))
            SliderRow(title: "Side padding", caption: "Share of the font size.", value: bind(\.grid.chip.paddingX),
                      range: 0...1, step: 0.02, format: Format.percent)
            SliderRow(title: "Top and bottom padding", value: bind(\.grid.chip.paddingY), range: 0...1, step: 0.02,
                      format: Format.percent)
            SliderRow(title: "Roundness", caption: "Corner radius as a share of the font size; about 50 % makes a pill.",
                      value: bind(\.grid.chip.roundness), range: 0...1, step: 0.02, format: Format.percent)
        } header: {
            Text("Label plates")
        }
    }

    private var highlightSection: some View {
        Section {
            ColorRow(title: "Selected cell", color: bind(\.grid.highlightFill))
            ColorRow(title: "Selection outline", color: bind(\.grid.highlightStroke))
            ColorRow(title: "Outline casing", color: bind(\.grid.highlightCasing))
            ColorRow(title: "Dim around the subgrid", color: bind(\.grid.subgridDim))
        } header: {
            Text("Selection")
        }
    }

    private var cursorSection: some View {
        Section {
            SliderRow(title: "Size", caption: "Ring radius; the arms and the dot follow it.",
                      value: bind(\.grid.cursor.radius), range: GridCursorAppearance.radiusRange, step: 1,
                      format: Format.points)
            ColorRow(title: "Casing", color: bind(\.grid.cursor.casing))
            ColorRow(title: "Click", color: bind(\.grid.cursor.primary))
            ColorRow(title: "Right click", color: bind(\.grid.cursor.rightButton))
            ColorRow(title: "Move", color: bind(\.grid.cursor.move))
            ColorRow(title: "Drag", caption: "Also while a drag waits for its drop point.", color: bind(\.grid.cursor.drag))
            ColorRow(title: "Other actions", caption: "Double click, middle click, back, forward.", color: bind(\.grid.cursor.other))
            ColorRow(title: "Drag start marker", color: bind(\.grid.dragOrigin))
        } header: {
            Text("Grid cursor")
        } footer: {
            Text("The cursor takes the color of what the next key will do: ⇥ and the hold keys (General) change it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Hints, indicator

    private var hintsSection: some View {
        Section {
            ColorRow(title: "Background", color: bind(\.hints.background))
            Toggle(isOn: gradientBinding) {
                RowLabel(title: "Gradient", caption: "From the background color at the top to a second color at the bottom.")
            }
            if style.hints.backgroundBottom != nil {
                ColorRow(title: "Bottom color", color: gradientBottomBinding)
            }
            ColorRow(title: "Border", color: bind(\.hints.border))
            ColorRow(title: "Letters", color: bind(\.hints.text))
            ColorRow(title: "Typed keys", color: bind(\.hints.typed))
            SliderRow(title: "Roundness", caption: "Corner radius as a share of the font size.",
                      value: bind(\.hints.roundness), range: 0...1, step: 0.01, format: Format.percent)
            ColorRow(title: "Shadow", caption: "Clear: no shadow.", color: bind(\.hints.shadow.color))
            SliderRow(title: "Shadow blur", value: bind(\.hints.shadow.blur), range: 0...10, step: 0.5, format: Format.width)
                .disabled(style.hints.shadow.color.isClear)
            FontRows(font: bind(\.hints.font))
        } header: {
            Text("Hint labels")
        } footer: {
            Text("Label size and position: Hints tab. Search mode's focused match keeps its blue label.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var gradientBinding: Binding<Bool> {
        Binding(
            get: { style.hints.backgroundBottom != nil },
            set: { on in
                bind(\.hints.backgroundBottom).wrappedValue = on ? (style.hints.backgroundBottom ?? style.hints.background) : nil
            }
        )
    }

    private var gradientBottomBinding: Binding<RGBA> {
        Binding(get: { style.hints.backgroundBottom ?? style.hints.background },
                set: { bind(\.hints.backgroundBottom).wrappedValue = $0 })
    }

    private var indicatorSection: some View {
        Section {
            SliderRow(title: "Size", caption: "Diameter of the dot; the drag dot and the scroll capsule follow it.",
                      value: bind(\.freeIndicator.size), range: FreeIndicatorAppearance.sizeRange, step: 1,
                      format: Format.points)
            SliderRow(title: "Offset right", caption: "From the pointer's tip (larger with a larger pointer size).",
                      value: bind(\.freeIndicator.offsetX), range: FreeIndicatorAppearance.offsetRange, step: 1,
                      format: Format.points)
            SliderRow(title: "Offset down", value: bind(\.freeIndicator.offsetY), range: FreeIndicatorAppearance.offsetRange,
                      step: 1, format: Format.points)
            ColorRow(title: "Casing", color: bind(\.freeIndicator.casing))
            ColorRow(title: "Idle", color: bind(\.freeIndicator.normal))
            ColorRow(title: "Button held", color: bind(\.freeIndicator.buttonDown))
            ColorRow(title: "Scrolling", color: bind(\.freeIndicator.scrolling))
        } header: {
            Text("Free mode indicator")
        } footer: {
            Text("Shown when Free mode → Indicator includes the dot.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var opacitySection: some View {
        Section {
            SliderRow(title: "Opacity", caption: "The whole grid. The opacity grid commands change it from inside the grid.",
                      value: $store.config.grid.opacity, range: 0.3...1, step: 0.05, format: Format.percent)
            SliderRow(title: "Backdrop opacity",
                      caption: "Cell tints, the dimming around the chosen cell and the label plates.",
                      value: $store.config.grid.backdropOpacity, range: 0...1, step: 0.05, format: Format.percent)
            SliderRow(title: "Label size", caption: "Relative to the automatic size picked from the cell size.",
                      value: $store.config.grid.labelScale, range: GridConfig.labelScaleRange, step: 0.05,
                      format: Format.percent)
        } header: {
            Text("Grid opacity and size")
        } footer: {
            Text("The same settings as on the Grid tab; they are kept apart from the style.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Rows

/// A color with a picker (opacity included) and its `#RRGGBBAA` value, which can be typed.
struct ColorRow: View {
    let title: String
    var caption: String?
    @Binding var color: RGBA
    @State private var text = ""

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                TextField("", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(width: 98)
                    .onSubmit(commit)
                ColorPicker("", selection: pickerColor, supportsOpacity: true)
                    .labelsHidden()
            }
        } label: {
            RowLabel(title: title, caption: caption)
        }
        .onAppear { text = color.hexString }
        .onChange(of: color) { text = $0.hexString }
    }

    private var pickerColor: Binding<CGColor> {
        Binding(
            get: { color.cgColor },
            set: { picked in
                // The color panel works in Display P3: stored as sRGB, out-of-gamut colors clamped.
                if let rgba = RGBA(cgColor: picked), rgba != color { color = rgba }
            }
        )
    }

    private func commit() {
        if let parsed = RGBA(hexString: text) {
            color = parsed
            text = parsed.hexString
        } else {
            text = color.hexString
            NSSound.beep()
        }
    }
}

/// One set of grid lines: line color and width over a casing.
struct LineRows: View {
    let title: String
    @Binding var line: LineAppearance

    var body: some View {
        ColorRow(title: "\(title): line", color: $line.color)
        SliderRow(title: "\(title): width", value: $line.width, range: 0...6, step: 0.5, format: Format.width)
        ColorRow(title: "\(title): casing", color: $line.casing)
        SliderRow(title: "\(title): casing width", value: $line.casingWidth, range: 0...8, step: 0.5, format: Format.width)
    }
}

/// Family, weight, italic and vertical offset of a `FontSpec`.
struct FontRows: View {
    @Binding var font: FontSpec
    @State private var monospacedOnly = true

    private static let weights: [(Int, String)] = [
        (100, "Thin"), (200, "Extra Light"), (300, "Light"), (400, "Regular"), (500, "Medium"), (600, "Semibold"),
        (700, "Bold"), (800, "Heavy"), (900, "Black"),
    ]

    var body: some View {
        let families = FontFamilyList.shared.families(monospacedOnly: monospacedOnly)
        let isSystem = font.family == FontSpec.systemMonospaced || font.family == FontSpec.system
        Picker(selection: $font.family) {
            Text("SF Mono (system)").tag(FontSpec.systemMonospaced)
            Text("SF Pro (system)").tag(FontSpec.system)
            Divider()
            ForEach(families, id: \.self) { family in
                Text(family).tag(family)
            }
            if !isSystem && !families.contains(font.family) {
                Text(OverlayFonts.isAvailable(font.family) ? font.family : "\(font.family) (not installed)")
                    .tag(font.family)
            }
        } label: {
            RowLabel(title: "Font", caption: monospacedOnly
                     ? "Monospaced fonts keep labels even; others work too (turn the filter off)."
                     : "Proportional fonts are centered on plates sized for their widest letter.")
        }
        if !OverlayFonts.isAvailable(font.family) {
            InlineMessage(kind: .warning, text: "“\(font.family)” is not installed: SF Mono is drawn instead.")
        }
        Toggle("Monospaced fonts only", isOn: $monospacedOnly)
        Picker("Weight", selection: $font.weight) {
            ForEach(Self.weights, id: \.0) { weight, name in
                Text(name).tag(weight)
            }
        }
        Toggle(isOn: $font.italic) {
            RowLabel(title: "Italic", caption: "Fonts without an italic face are slanted.")
        }
        SliderRow(title: "Vertical offset", caption: "Moves the letters down (positive) or up, as a share of the font size.",
                  value: $font.yOffset, range: -0.3...0.3, step: 0.01, format: Format.signedPercent)
    }
}

/// Installed font families, looked up once per Settings session (the monospaced test opens every family).
@MainActor
final class FontFamilyList {
    static let shared = FontFamilyList()
    private var all: [String]?
    private var monospaced: [String]?

    func families(monospacedOnly: Bool) -> [String] {
        if monospacedOnly {
            if monospaced == nil { monospaced = OverlayFonts.families(monospacedOnly: true) }
            return monospaced ?? []
        }
        if all == nil { all = OverlayFonts.families(monospacedOnly: false) }
        return all ?? []
    }
}

// MARK: - Preview

/// Renders the preview pictures off the settings' change stream: at most one render per 60 ms, only the pictures
/// whose inputs changed.
@MainActor
final class AppearancePreviewModel: ObservableObject {
    @Published private(set) var grid: NSImage?
    @Published private(set) var hints: NSImage?
    @Published private(set) var indicator: NSImage?
    @Published var stage: AppearancePreview.Stage = .level2 { didSet { if stage != oldValue { renderSoon() } } }
    @Published var darkContent = false { didSet { if darkContent != oldValue { renderSoon() } } }
    @Published var cursorAction: GridCursorAction = .primary { didSet { if cursorAction != oldValue { renderSoon() } } }

    static let size = CGSize(width: 328, height: 228)

    private struct GridInputs: Equatable {
        let style: GridAppearance
        let options: AppearancePreview.GridOptions
    }

    private struct LabelInputs: Equatable {
        let style: HintAppearance
        let fontSize: Double
        let dark: Bool
    }

    private struct IndicatorInputs: Equatable {
        let look: FreeIndicatorAppearance
        let dark: Bool
    }

    private var config: SkeyConfig?
    private var pending = false
    private var renderedGrid: GridInputs?
    private var renderedLabels: LabelInputs?
    private var renderedIndicator: IndicatorInputs?

    func schedule(_ config: SkeyConfig) {
        self.config = config
        renderSoon()
    }

    private func renderSoon() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.render()
        }
    }

    private func render() {
        guard let config else { return }
        let style = config.appearance
        let spec = config.grid.spec.isValid ? config.grid.spec : GridSpec()
        let screen = NSScreen.main?.frame.size ?? CGSize(width: 1512, height: 982)
        let options = AppearancePreview.GridOptions(
            stage: stage, darkContent: darkContent, cursorAction: cursorAction, opacity: config.grid.opacity,
            backdropOpacity: config.grid.backdropOpacity, labelScale: config.grid.labelScale, spec: spec,
            screenSize: CGSize(width: max(screen.width, Self.size.width), height: max(screen.height, Self.size.height)),
            size: Self.size)
        let gridInputs = GridInputs(style: style.grid, options: options)
        if gridInputs != renderedGrid {
            grid = AppearancePreview.grid(style.grid, options: options)
            renderedGrid = gridInputs
        }
        let labelInputs = LabelInputs(style: style.hints, fontSize: config.hints.fontSize, dark: darkContent)
        if labelInputs != renderedLabels {
            hints = AppearancePreview.hints(style.hints, fontSize: config.hints.fontSize, darkContent: darkContent,
                                            size: CGSize(width: Self.size.width, height: 60))
            renderedLabels = labelInputs
        }
        let indicatorInputs = IndicatorInputs(look: style.freeIndicator, dark: darkContent)
        if indicatorInputs != renderedIndicator {
            indicator = AppearancePreview.indicator(style.freeIndicator, darkContent: darkContent,
                                                    size: CGSize(width: Self.size.width, height: 84))
            renderedIndicator = indicatorInputs
        }
    }
}

struct AppearancePreviewColumn: View {
    @ObservedObject var model: AppearancePreviewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Preview").font(.headline)
                Picker("Stage", selection: $model.stage) {
                    Text("Start").tag(AppearancePreview.Stage.level1)
                    Text("Cell").tag(AppearancePreview.Stage.level2)
                    Text("Subgrid").tag(AppearancePreview.Stage.subgrid)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                picture(model.grid, height: AppearancePreviewModel.size.height)
                HStack {
                    Picker("Cursor", selection: $model.cursorAction) {
                        Text("Click").tag(GridCursorAction.primary)
                        Text("Right click").tag(GridCursorAction.rightButton)
                        Text("Move").tag(GridCursorAction.move)
                        Text("Drag").tag(GridCursorAction.drag)
                        Text("Other").tag(GridCursorAction.other)
                    }
                    .fixedSize()
                    Spacer()
                    Toggle("Dark content", isOn: $model.darkContent)
                        .toggleStyle(.checkbox)
                }
                .disabled(false)
                Text("Hint labels").font(.subheadline).foregroundStyle(.secondary)
                picture(model.hints, height: 60)
                Text("Free mode").font(.subheadline).foregroundStyle(.secondary)
                picture(model.indicator, height: 84)
                Text("Real size, on sample content. The overlay uses the new look the next time a mode opens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func picture(_ image: NSImage?, height: CGFloat) -> some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.none)
            } else {
                Color.secondary.opacity(0.1)
            }
        }
        .frame(width: AppearancePreviewModel.size.width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
    }
}
