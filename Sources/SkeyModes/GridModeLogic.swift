import CoreGraphics
import Foundation
import SkeyCore

/// A display grid mode can cover.
struct GridScreen: Equatable, Sendable {
    /// Full frame, CG global.
    var frame: CGRect
    /// `NSScreen.localizedName`, matched against `GridDisplaySpec.displayName`.
    var name: String?

    init(frame: CGRect, name: String?) {
        self.frame = frame
        self.name = name
    }

    /// Taller than wide (`GridConfig.portraitSpec`).
    var isPortrait: Bool { frame.height > frame.width }
}

/// A grid key that returned `.selected` and is still held (docs/ARCHITECTURE.md, "Grid mode (v0.2)", held-key
/// nudges): arrows move the point by a fraction of the selected cell, the action runs at the point on the key's
/// key up.
struct GridHeldNudge: Equatable, Sendable {
    /// The held key; its key up runs the action.
    let keyCode: UInt16
    /// Where the action runs, CG global.
    private(set) var point: CGPoint
    /// Modifiers held at the key down; passed to the click (⌘-click, ⇧-click).
    let modifiers: Modifiers
    /// Side-specific modifier keys held at the key down (`GeneralConfig.holdKeys`).
    let heldModifierKeys: Set<UInt16>
    /// The selected cell without nudge (highlighted; its size sets the step).
    let cell: CGRect

    init(keyCode: UInt16, point: CGPoint, modifiers: Modifiers, heldModifierKeys: Set<UInt16> = [], cell: CGRect) {
        self.keyCode = keyCode
        self.point = point
        self.modifiers = modifiers
        self.heldModifierKeys = heldModifierKeys
        self.cell = cell
    }

    /// One nudge: (cell width / nudgesPerCell, cell height / nudgesPerCell); values below 1 count as 1.
    static func step(cell: CGRect, nudgesPerCell: Int) -> CGSize {
        let n = CGFloat(max(1, nudgesPerCell))
        let c = cell.standardized
        return CGSize(width: c.width / n, height: c.height / n)
    }

    /// Moves the point one step towards `arrow`, clamped to `bounds` (`GridMath.clamp`). Non-arrow keys do nothing.
    mutating func nudge(_ arrow: SpecialKey, nudgesPerCell: Int, bounds: CGRect) {
        guard let unit = GridMath.arrowVector(arrow) else { return }
        let step = Self.step(cell: cell, nudgesPerCell: nudgesPerCell)
        point = GridMath.clamp(CGPoint(x: point.x + unit.dx * step.width, y: point.y + unit.dy * step.height),
                               to: bounds)
    }
}

/// Pure helpers of grid mode.
enum GridMath {
    /// Unit vector of an arrow key in CG global space (y grows down); nil for other keys.
    static func arrowVector(_ key: SpecialKey?) -> CGVector? {
        switch key {
        case .arrowLeft: return CGVector(dx: -1, dy: 0)
        case .arrowRight: return CGVector(dx: 1, dy: 0)
        case .arrowUp: return CGVector(dx: 0, dy: -1)
        case .arrowDown: return CGVector(dx: 0, dy: 1)
        default: return nil
        }
    }

    /// GridSelection's clamp rule: x in [minX, maxX - 1], y in [minY, maxY - 1], so the point stays on this screen
    /// (maxX / maxY belong to the neighbouring display). Degenerate bounds clamp to the min edge.
    static func clamp(_ p: CGPoint, to bounds: CGRect) -> CGPoint {
        let b = bounds.standardized
        return CGPoint(x: min(max(p.x, b.minX), max(b.minX, b.maxX - 1)),
                       y: min(max(p.y, b.minY), max(b.minY, b.maxY - 1)))
    }

    /// Keys of the levels in use: level 1 only for `.level1`, levels 1 and 2 for `.level2`, all three for
    /// `.subgrid`. `[` and `]` switch screens unless they are one of these.
    static func activeKeys(spec: GridSpec, actionLevel: GridActionLevel) -> Set<String> {
        var keys = Set(spec.level1.keyList)
        if actionLevel != .level1 { keys.formUnion(spec.level2.keyList) }
        if actionLevel == .subgrid { keys.formUnion(spec.subgrid.keyList) }
        return keys
    }

    /// The level-1 cells and the labeled cells the overlay draws. With `.level1` the level-1 cells are labeled with
    /// their single key (passed as the leaf cells); otherwise the leaves with their two-key labels.
    static func overlayCells(geometry: GridGeometry,
                             actionLevel: GridActionLevel) -> (level1: [GridCell], leaves: [GridCell]) {
        let level1 = geometry.level1Cells()
        return (level1, actionLevel == .level1 ? level1 : geometry.leafCells())
    }

    /// The cell `key` selects at `stage` (the stage before typing it): a level-1 cell, a leaf or a subcell. Used
    /// when `GridSelection.lastSelectedCell` is not available. nil for a key of no cell at that stage.
    static func cell(selectedBy key: String, at stage: GridSelection.Stage, geometry: GridGeometry) -> CGRect? {
        func pick(_ cells: [GridCell], _ index: Int?) -> CGRect? {
            guard let index, cells.indices.contains(index) else { return nil }
            return cells[index].rect
        }
        switch stage {
        case .level1:
            return pick(geometry.level1Cells(), geometry.level1Index(forKey: key))
        case let .level2(l1):
            return pick(geometry.level2Cells(inLevel1: l1), geometry.level2Index(forKey: key))
        case let .subgrid(l1, l2):
            guard let leaf = pick(geometry.level2Cells(inLevel1: l1), l2) else { return nil }
            return pick(geometry.subgridCells(in: leaf), geometry.subgridIndex(forKey: key))
        }
    }

    /// Index of the screen `bounds` belongs to among `frames` (exact frame, else the one containing its center),
    /// and the index `delta` steps away, wrapping. nil with fewer than two screens.
    static func screenIndex(from bounds: CGRect, by delta: Int, in frames: [CGRect]) -> Int? {
        guard frames.count > 1 else { return nil }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let current = frames.firstIndex(of: bounds) ?? frames.firstIndex { $0.contains(center) } ?? 0
        return ((current + delta) % frames.count + frames.count) % frames.count
    }
}
