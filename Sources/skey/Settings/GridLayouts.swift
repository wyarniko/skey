import CoreGraphics
import SkeyCore

/// Which grid layout the Grid tab edits.
enum GridLayoutTarget: Hashable {
    /// `grid.spec`, used by every display without a more specific layout.
    case standard
    /// `grid.portraitSpec`, used by portrait displays without their own layout.
    case portrait
    /// The `grid.displaySpecs` entry of the display with this name.
    case display(String)
}

/// A connected display as the Grid tab lists it (`NSScreen.localizedName` and frame size).
struct GridDisplayInfo: Equatable, Identifiable {
    let name: String
    let size: CGSize

    var id: String { name }
    /// Same rule as grid mode: taller than wide.
    var isPortrait: Bool { size.height > size.width }
    /// "1728 × 1117 pt".
    var sizeText: String { String(format: "%.0f × %.0f pt", size.width, size.height) }
}

/// Where a display's grid layout comes from. Mirrors `GridConfig.spec(forDisplayName:isPortrait:)`.
enum GridLayoutSource: Equatable {
    /// Its own `displaySpecs` entry.
    case display
    /// `portraitSpec`.
    case portrait
    /// `spec`.
    case standard
    /// `GridSpec()`, because `spec` is invalid.
    case builtInDefault

    /// "its own layout", for "Uses its own layout".
    var title: String {
        switch self {
        case .display: return "its own layout"
        case .portrait: return "the portrait layout"
        case .standard: return "the main layout"
        case .builtInDefault: return "the default layout (the main layout has errors)"
        }
    }
}

/// Editing helpers for the per-display and portrait layouts. Display names match case-insensitively, like
/// `spec(forDisplayName:isPortrait:)`.
extension GridConfig {
    /// Index of the first `displaySpecs` entry for `name`.
    func displaySpecIndex(for name: String) -> Int? {
        displaySpecs.firstIndex { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
    }

    func hasCustomLayout(forDisplay name: String) -> Bool {
        displaySpecIndex(for: name) != nil
    }

    /// On: adds an entry for the display, starting from the layout it uses now (nothing when it has one).
    /// Off: removes every entry for the display.
    mutating func setCustomLayout(_ on: Bool, forDisplay name: String, isPortrait: Bool) {
        if on {
            guard !hasCustomLayout(forDisplay: name) else { return }
            let current = spec(forDisplayName: name, isPortrait: isPortrait)
            displaySpecs.append(GridDisplaySpec(displayName: name, spec: current))
        } else {
            displaySpecs.removeAll { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
        }
    }

    /// On: a portrait layout starting from the main layout (the default while that is invalid). Off: none.
    mutating func setPortraitLayout(_ on: Bool) {
        if on {
            if portraitSpec == nil { portraitSpec = spec.isValid ? spec : GridSpec() }
        } else {
            portraitSpec = nil
        }
    }

    /// Which layout grid mode uses on the display.
    func layoutSource(forDisplayName name: String?, isPortrait: Bool) -> GridLayoutSource {
        if let name, displaySpecs.contains(where: {
            $0.displayName.caseInsensitiveCompare(name) == .orderedSame && $0.spec.isValid
        }) {
            return .display
        }
        if isPortrait, let portraitSpec, portraitSpec.isValid { return .portrait }
        return spec.isValid ? .standard : .builtInDefault
    }

    /// The layout `target` edits; nil when that layout does not exist (no portrait layout, display removed).
    func layout(for target: GridLayoutTarget) -> GridSpec? {
        switch target {
        case .standard: return spec
        case .portrait: return portraitSpec
        case .display(let name): return displaySpecIndex(for: name).map { displaySpecs[$0].spec }
        }
    }

    /// Replaces the layout of `target`. Does nothing when it does not exist (see `layout(for:)`).
    mutating func setLayout(_ layout: GridSpec, for target: GridLayoutTarget) {
        switch target {
        case .standard:
            spec = layout
        case .portrait:
            if portraitSpec != nil { portraitSpec = layout }
        case .display(let name):
            if let index = displaySpecIndex(for: name) { displaySpecs[index].spec = layout }
        }
    }

    /// The layouts the Grid tab can edit, in menu order: main, portrait (when set), then each display entry
    /// (first spelling of each name).
    var editableLayouts: [GridLayoutTarget] {
        var result: [GridLayoutTarget] = [.standard]
        if portraitSpec != nil { result.append(.portrait) }
        var seen = Set<String>()
        for entry in displaySpecs where seen.insert(entry.displayName.lowercased()).inserted {
            result.append(.display(entry.displayName))
        }
        return result
    }

    /// Display names with a layout whose display is not connected (first spelling of each name).
    func disconnectedDisplayNames(connected: [String]) -> [String] {
        let connectedKeys = Set(connected.map { $0.lowercased() })
        var seen = Set<String>()
        return displaySpecs.map(\.displayName).filter { name in
            let key = name.lowercased()
            return !connectedKeys.contains(key) && seen.insert(key).inserted
        }
    }

    /// `target` when the Grid tab can still edit it, else `.standard`.
    func resolvedTarget(_ target: GridLayoutTarget) -> GridLayoutTarget {
        layout(for: target) == nil ? .standard : target
    }
}

extension GridLayoutTarget {
    /// Menu title.
    var title: String {
        switch self {
        case .standard: return "Main layout (all displays)"
        case .portrait: return "Portrait displays"
        case .display(let name): return name
        }
    }

    /// Shown when the edited layout is invalid.
    var invalidMessage: String {
        switch self {
        case .standard:
            return "The layout has errors. Grid mode uses the default layout until they are fixed."
        case .portrait:
            return "The portrait layout has errors. Portrait displays use the main layout until they are fixed."
        case .display(let name):
            return "This layout has errors. \(name) uses the portrait or main layout until they are fixed."
        }
    }
}
