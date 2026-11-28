import AppKit
import SkeyCore
import SwiftUI

struct GridSettingsView: View {
    @ObservedObject var store: ConfigStore
    /// Shared by the tabs of the Settings window (`SettingsView`): the typable characters and the translated default
    /// layout.
    @ObservedObject var layout: KeyboardLayoutStatus
    /// The layout shown in the level editors.
    @State private var editing: GridLayoutTarget = .standard
    @State private var displays: [GridDisplayInfo] = GridSettingsView.connectedDisplays()

    private var grid: GridConfig { store.config.grid }
    /// `editing`, or the main layout when that layout was removed (for example by a config reload).
    private var target: GridLayoutTarget { grid.resolvedTarget(editing) }
    private var editedSpec: GridSpec { grid.layout(for: target) ?? GridSpec() }
    /// What grid mode uses on displays without their own layout: the main layout, or the default while it is invalid.
    private var effectiveSpec: GridSpec { grid.spec.isValid ? grid.spec : GridSpec() }

    var body: some View {
        Form {
            selectionSection
            behaviorSection
            displaysSection
            layoutSections
            keyReferenceSection
        }
        .formStyle(.grouped)
        .onAppear {
            displays = Self.connectedDisplays()
            layout.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = Self.connectedDisplays()
        }
    }

    // MARK: Selection

    private var selectionSection: some View {
        Section {
            Picker(selection: $store.config.grid.actionLevel) {
                ForEach(GridActionLevel.allCases, id: \.self) { level in
                    Text(level.title).tag(level)
                }
            } label: {
                RowLabel(title: "Action level", caption: grid.actionLevel.caption)
            }
            Picker(selection: $store.config.grid.startAction) {
                ForEach(GridStartAction.allCases, id: \.self) { action in
                    Text(action.title).tag(action)
                }
            } label: {
                RowLabel(title: "Start action", caption: "The action selected when the grid opens. ⇥ cycles from there.")
            }
            ToggleRow(title: "Free mode after Move",
                      caption: "After a Move action, free mode takes over at that point, so the keyboard can fine-tune it.",
                      isOn: $store.config.grid.freeModeAfterMove)
            ToggleRow(title: "Hold the acting key to nudge",
                      caption: "On: the key that acts waits for its release, so arrows can move the point while it is held. Off: it acts as soon as it goes down.",
                      isOn: $store.config.grid.holdToNudge)
            SliderRow(title: "Nudges per cell",
                      caption: "Hold the key that acts and press the arrow keys to move the point by this share of a cell. Releasing the key acts.",
                      value: $store.config.grid.nudgesPerCell.asDouble,
                      range: 1...12, step: 1, format: Format.cellFraction)
                .disabled(!grid.holdToNudge)
            HStack(alignment: .firstTextBaseline) {
                RowLabel(title: "Quick select + free mode",
                         caption: "Two keys move the pointer, then free mode fine-tunes it: action level 2 keys, start action Move, free mode after Move.")
                Spacer()
                Button("Apply Preset") { store.config.grid.applyQuickSelectPreset() }
                    .disabled(GridPresets.isQuickSelect(grid))
            }
        } header: {
            Text("Selection")
        }
    }

    // MARK: Behavior

    private var behaviorSection: some View {
        Section("Behavior") {
            Picker("Monitor", selection: $store.config.grid.monitor) {
                ForEach(GridMonitor.allCases, id: \.self) { monitor in
                    Text(monitor.title).tag(monitor)
                }
            }
            ToggleRow(title: "Continuous by default",
                      caption: "Keep the grid open after an action. Return toggles it inside the mode.",
                      isOn: $store.config.grid.continuousByDefault)
            SliderRow(title: "Opacity",
                      caption: "The whole grid: lines, labels and backdrop. The opacity grid commands change it from inside the grid.",
                      value: $store.config.grid.opacity,
                      range: 0.3...1, step: 0.05, format: Format.percent)
            SliderRow(title: "Backdrop opacity",
                      caption: "Cell tints, the dimming around the chosen cell and the dark chips under the labels. Lower it to see the screen, and where the click will land, through the grid. Label text gets a dark outline as the chips fade.",
                      value: $store.config.grid.backdropOpacity,
                      range: 0...1, step: 0.05, format: Format.percent)
            SliderRow(title: "Label size",
                      caption: "Grid label size relative to the automatic size picked from the cell size.",
                      value: $store.config.grid.labelScale,
                      range: GridConfig.labelScaleRange, step: 0.05, format: Format.percent)
            SliderRow(title: "Nudge step",
                      caption: "Arrow keys move the target point by this much before the last key (×4 with ⇧).",
                      value: $store.config.grid.nudgeStep,
                      range: 1...40, step: 1, format: Format.points)
            SliderRow(title: "Drag duration",
                      caption: "Length of the animated movement when dropping a drag.",
                      value: $store.config.grid.dragDuration,
                      range: 0.05...0.6, step: 0.05, format: Format.seconds)
        }
    }

    // MARK: Displays

    private var displaysSection: some View {
        Section {
            ForEach(displays) { display in
                LabeledContent {
                    Toggle("Custom layout", isOn: customLayoutBinding(display))
                        .toggleStyle(.checkbox)
                } label: {
                    RowLabel(title: display.name, caption: displayCaption(display))
                }
            }
            if displays.isEmpty {
                InlineMessage(kind: .info, text: "No display found.")
            }
            LabeledContent {
                Toggle("Custom layout", isOn: portraitBinding)
                    .toggleStyle(.checkbox)
            } label: {
                RowLabel(title: "Portrait displays",
                         caption: "Displays taller than wide that have no layout of their own. Off: they use the main layout.")
            }
            ForEach(grid.disconnectedDisplayNames(connected: displays.map(\.name)), id: \.self) { name in
                LabeledContent {
                    Button("Remove") { removeDisplayLayout(name) }
                } label: {
                    RowLabel(title: name, caption: "Not connected. Its layout is used when it is connected again.")
                }
            }
        } header: {
            Text("Displays")
        } footer: {
            Text("A custom layout is used on that display instead of the main layout. Edit it below.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func displayCaption(_ display: GridDisplayInfo) -> String {
        let source = grid.layoutSource(forDisplayName: display.name, isPortrait: display.isPortrait)
        return display.sizeText + (display.isPortrait ? " · portrait" : "") + " · uses " + source.title
    }

    private func customLayoutBinding(_ display: GridDisplayInfo) -> Binding<Bool> {
        Binding(
            get: { store.config.grid.hasCustomLayout(forDisplay: display.name) },
            set: { on in
                store.config.grid.setCustomLayout(on, forDisplay: display.name, isPortrait: display.isPortrait)
                if on {
                    editing = .display(display.name)
                } else if case .display(let name) = editing, name.caseInsensitiveCompare(display.name) == .orderedSame {
                    editing = .standard
                }
            }
        )
    }

    private var portraitBinding: Binding<Bool> {
        Binding(
            get: { store.config.grid.portraitSpec != nil },
            set: { on in
                store.config.grid.setPortraitLayout(on)
                if on {
                    editing = .portrait
                } else if editing == .portrait {
                    editing = .standard
                }
            }
        )
    }

    private func removeDisplayLayout(_ name: String) {
        store.config.grid.setCustomLayout(false, forDisplay: name, isPortrait: false)
        if case .display(let edited) = editing, edited.caseInsensitiveCompare(name) == .orderedSame {
            editing = .standard
        }
    }

    // MARK: Layout editor

    @ViewBuilder
    private var layoutSections: some View {
        let spec = specBinding(target)
        let level = grid.actionLevel
        Section {
            Picker("Edit layout", selection: Binding(get: { target }, set: { editing = $0 })) {
                ForEach(grid.editableLayouts, id: \.self) { layout in
                    Text(layout.title).tag(layout)
                }
            }
            if !editedSpec.isValid {
                InlineMessage(kind: .error, text: target.invalidMessage)
            }
            HStack {
                Spacer()
                let defaultSpec = layout.defaults.grid.spec
                Button("Restore Default Layout") { spec.wrappedValue = defaultSpec }
                    .disabled(editedSpec == defaultSpec)
            }
        } header: {
            Text("Layout")
        } footer: {
            Text("Each level splits the area chosen with the previous key. Keys are laid out row by row, left to right.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            GridLevelEditor(level: spec.level1, inUse: true, typable: layout.typable)
        } header: {
            Text("Level 1")
        } footer: {
            Text(level == .level1 ? "Splits the screen into cells; its keys act." : "Splits the screen into cells.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            GridLevelEditor(level: spec.level2, inUse: level != .level1, typable: layout.typable)
        } header: {
            Text("Level 2")
        } footer: {
            Text(level == .level1 ? "Not used with the “1 key” action level." : "Splits the chosen level-1 cell.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            GridLevelEditor(level: spec.subgrid, inUse: level == .subgrid, typable: layout.typable)
        } header: {
            Text("Subgrid")
        } footer: {
            Text(level == .subgrid
                 ? "Optional fine step inside the chosen level-2 cell. Space acts at the cell center instead."
                 : "Not used with the “\(level.title)” action level.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func specBinding(_ target: GridLayoutTarget) -> Binding<GridSpec> {
        Binding(
            get: { store.config.grid.layout(for: target) ?? GridSpec() },
            set: { store.config.grid.setLayout($0, for: target) }
        )
    }

    // MARK: Key reference

    private var keyReferenceSection: some View {
        Section("Keys in grid mode") {
            KeyReference(items: GridKeyReference.items(level: grid.actionLevel, spec: effectiveSpec,
                                                       nudgeStep: grid.nudgeStep, nudgesPerCell: grid.nudgesPerCell))
        }
    }

    // MARK: Displays list

    static func connectedDisplays() -> [GridDisplayInfo] {
        NSScreen.screens.map { GridDisplayInfo(name: $0.localizedName, size: $0.frame.size) }
    }
}

enum GridPresets {
    /// The config already has the "Quick select + free mode" preset (`GridConfig.applyQuickSelectPreset`).
    static func isQuickSelect(_ grid: GridConfig) -> Bool {
        var preset = grid
        preset.applyQuickSelectPreset()
        return preset == grid
    }
}

enum GridKeyReference {
    /// Keys of the levels in use, as grid mode computes them (`GridMath.activeKeys`): a `[` or `]` among them is a
    /// grid key and no longer switches displays.
    static func activeKeys(level: GridActionLevel, spec: GridSpec) -> Set<String> {
        var keys = Set(spec.level1.keyList)
        if level != .level1 { keys.formUnion(spec.level2.keyList) }
        if level == .subgrid { keys.formUnion(spec.subgrid.keyList) }
        return keys
    }

    /// The display switch row: the bracket keys that are no grid key; nil when both are grid keys.
    static func displaySwitchItem(activeKeys: Set<String>) -> KeyReferenceItem? {
        switch (activeKeys.contains("["), activeKeys.contains("]")) {
        case (false, false): return KeyReferenceItem(["[", "]"], "Move the grid to the previous / next display.")
        case (false, true): return KeyReferenceItem(["["], "Move the grid to the previous display.")
        case (true, false): return KeyReferenceItem(["]"], "Move the grid to the next display.")
        case (true, true): return nil
        }
    }

    static func items(level: GridActionLevel, spec: GridSpec, nudgeStep: Double,
                      nudgesPerCell: Int) -> [KeyReferenceItem] {
        let l1 = HintsSettingsView.sample(spec.level1.keyList.joined())
        let l2 = HintsSettingsView.sample(spec.level2.keyList.joined())
        let sub = HintsSettingsView.sample(spec.subgrid.keyList.joined())
        let pick: KeyReferenceItem
        switch level {
        case .level1:
            pick = KeyReferenceItem([l1], "Act at the center of a level-1 cell.")
        case .level2:
            pick = KeyReferenceItem([l1, l2], "Pick a level-1 cell, then act at the center of a level-2 cell.")
        case .subgrid:
            pick = KeyReferenceItem([l1, l2, sub], "Pick a level-1 cell and a level-2 cell, then act at a subgrid cell.")
        }
        let fraction = max(nudgesPerCell, 1)
        let share = fraction == 1 ? "a whole cell" : "1/\(fraction) of a cell"
        let displaySwitch = displaySwitchItem(activeKeys: activeKeys(level: level, spec: spec))
        return [
            pick,
            KeyReferenceItem(["space"], "Act at the current target: the cell center, or the mouse position before anything is picked."),
            KeyReferenceItem(["⌫"], "Undo the last pick."),
            KeyReferenceItem(["←", "→", "↑", "↓"], "Nudge the target point by \(Format.points(nudgeStep)) (×4 with ⇧). While the key that acts is still held: by \(share), and releasing the key acts."),
            KeyReferenceItem(["⇥", "⇧⇥"], "Next / previous action: left, right, double, middle click, move, drag. Drag: the first pick presses, the second drops."),
            KeyReferenceItem(["↩"], "Continuous mode on / off."),
            displaySwitch,
            KeyReferenceItem(["⌘", "⇧", "⌥", "⌃"], "Hold while typing the last key for a modifier click."),
            KeyReferenceItem(["esc"], "Close the grid (releases a drag in progress)."),
        ].compactMap { $0 }
    }
}

/// Columns, rows and keys of one grid level, with inline validation and a layout preview.
struct GridLevelEditor: View {
    @Binding var level: GridLevelSpec
    /// The action level uses this level (`GridLevelValidation.messages`).
    var inUse = true
    /// Characters grid mode can match (`KeyboardLayoutStatus.typable`).
    var typable: Set<Character> = KeyValidation.usTypable

    var body: some View {
        LabeledContent("Columns") {
            HStack(spacing: 6) {
                Text("\(level.columns)").monospacedDigit()
                Stepper("Columns", value: clamped(\.columns), in: 1...10).labelsHidden()
            }
        }
        LabeledContent("Rows") {
            HStack(spacing: 6) {
                Text("\(level.rows)").monospacedDigit()
                Stepper("Rows", value: clamped(\.rows), in: 1...10).labelsHidden()
            }
        }
        LabeledContent {
            TextField("Keys", text: $level.keys)
                .labelsHidden()
                .font(.system(.body, design: .monospaced))
                .frame(minWidth: 220)
        } label: {
            RowLabel(title: "Keys", caption: "\(level.cellCount) needed for \(level.columns) × \(level.rows)")
        }
        MessageList(messages: GridLevelValidation.messages(for: level, inUse: inUse, typable: typable))
        if level.isValid {
            LabeledContent("Layout") {
                VStack(alignment: .trailing, spacing: 2) {
                    ForEach(0..<level.rows, id: \.self) { row in
                        HStack(spacing: 3) {
                            ForEach(rowKeys(row).indices, id: \.self) { i in
                                KeyCap(key: rowKeys(row)[i])
                            }
                        }
                    }
                }
            }
        }
    }

    /// Steppers only offer 1...10, but a hand-edited config may hold other values; keep them in range.
    private func clamped(_ keyPath: WritableKeyPath<GridLevelSpec, Int>) -> Binding<Int> {
        Binding(
            get: { min(max(level[keyPath: keyPath], 1), 10) },
            set: { level[keyPath: keyPath] = min(max($0, 1), 10) }
        )
    }

    private func rowKeys(_ row: Int) -> [String] {
        let keys = level.keyList
        let start = row * level.columns
        guard start < keys.count else { return [] }
        return Array(keys[start..<min(start + level.columns, keys.count)])
    }
}

enum GridLevelValidation {
    typealias Message = SettingsMessage

    /// - Parameters:
    ///   - inUse: the action level uses this level (level 1 always, level 2 unless "1 key", the subgrid with
    ///     "3 keys"). Only then can its `[` and `]` take the place of the display switch.
    ///   - typable: characters grid mode can match (`KeyboardLayoutStatus.typable`).
    static func messages(for level: GridLevelSpec, inUse: Bool = true,
                         typable: Set<Character> = KeyValidation.usTypable) -> [Message] {
        var result: [Message] = []
        let keys = level.keys.lowercased().map { $0 }
        let needed = level.cellCount

        if !level.isValid {
            if level.columns < 1 || level.rows < 1 {
                result.append(Message(.error, "Columns and rows must be at least 1."))
            } else if keys.count < needed {
                result.append(Message(.error, "\(level.columns) × \(level.rows) needs \(needed) keys, there are \(keys.count)."))
            } else {
                var counts: [Character: Int] = [:]
                for k in keys.prefix(needed) { counts[k, default: 0] += 1 }
                let repeated = keys.prefix(needed).filter { (counts[$0] ?? 0) > 1 }
                var seen = Set<Character>()
                let list = repeated.filter { seen.insert($0).inserted }.map { $0 == " " ? "space" : "\"\($0)\"" }
                result.append(Message(.error, "Each key may be used once. Repeated: \(list.joined(separator: " "))."))
            }
        } else if keys.count > needed {
            result.append(Message(.info, "Only the first \(needed) keys are used."))
        }

        let used = Array(keys.prefix(needed))
        if used.contains(where: \.isWhitespace) {
            result.append(Message(.warning, "Space cannot be a grid key: it acts at the current target."))
        }
        // Grid mode switches displays with [ and ] only when they are no key of a level in use
        // (`GridMath.activeKeys`); as grid keys they work like any other.
        if inUse, let note = bracketNote(hasOpen: used.contains("["), hasClose: used.contains("]")) {
            result.append(Message(.warning, note))
        }
        let untypable = KeyValidation.untypable(in: String(used), typable: typable)
        if !untypable.isEmpty {
            result.append(Message(.warning, "\(KeyValidation.list(untypable)) cannot be typed in grid mode: keys are matched by the character a key types without Shift on your keyboard layout."))
        }
        return result
    }
}

extension GridLevelValidation {
    /// What a `[` or `]` among the keys of a level in use costs: that key no longer moves the grid to another
    /// display. nil without either.
    static func bracketNote(hasOpen: Bool, hasClose: Bool) -> String? {
        switch (hasOpen, hasClose) {
        case (true, true):
            return "[ and ] are grid keys in this layout, so they no longer move the grid to another display."
        case (true, false):
            return "[ is a grid key in this layout, so it no longer moves the grid to the previous display."
        case (false, true):
            return "] is a grid key in this layout, so it no longer moves the grid to the next display."
        case (false, false):
            return nil
        }
    }
}

extension GridMonitor {
    var title: String {
        switch self {
        case .withCursor: return "Display with the mouse pointer"
        case .main: return "Main display"
        case .lastUsed: return "Display the grid was last on"
        }
    }
}

extension GridActionLevel {
    var title: String {
        switch self {
        case .level1: return "1 key"
        case .level2: return "2 keys"
        case .subgrid: return "3 keys"
        }
    }

    var caption: String {
        switch self {
        case .level1: return "The level-1 key acts at the center of its cell."
        case .level2: return "The level-2 key acts at the center of its cell. No subgrid."
        case .subgrid: return "The subgrid key acts. Space acts earlier at the center of the current cell."
        }
    }
}

extension GridStartAction {
    var title: String {
        switch self {
        case .leftClick: return "Left click"
        case .rightClick: return "Right click"
        case .doubleClick: return "Double click"
        case .middleClick: return "Middle click"
        case .move: return "Move"
        case .drag: return "Drag"
        }
    }
}
