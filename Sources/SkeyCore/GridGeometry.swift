import CoreGraphics
import Foundation

/// A cell of the grid in the same coordinate space as the `bounds` given to `GridGeometry`
/// (skey always passes CG global coordinates: origin top-left of the primary display, y grows down).
public struct GridCell: Equatable, Sendable {
    public var rect: CGRect
    /// Keys that select this cell: 1 char for level 1, 2 chars (level1 + level2 key) for leaf cells,
    /// 1 char for subgrid cells.
    public var label: String
    /// Row-major index within its parent.
    public var index: Int

    public init(rect: CGRect, label: String, index: Int) {
        self.rect = rect
        self.label = label
        self.index = index
    }
}

/// Pure geometry of a three-level grid over `bounds`.
///
/// Level 1 splits `bounds` into `level1.columns × level1.rows` cells. Each level-1 cell is split into
/// `level2.columns × level2.rows` leaf cells. A selected leaf is split into a
/// `subgrid.columns × subgrid.rows` subgrid. Row 0 is at `bounds.minY` (top, because y grows down).
/// Cell edges are computed so that cells tile their parent exactly (no gaps from rounding):
/// edge_i = parent.minX + parent.width * i / columns.
public struct GridGeometry: Sendable {
    public let spec: GridSpec
    public let bounds: CGRect

    public init(spec: GridSpec, bounds: CGRect) {
        self.spec = spec
        self.bounds = bounds
    }

    /// Cells of level 1 over `bounds`. Labels are the level-1 keys; a cell without a key (invalid spec)
    /// gets an empty label. Empty when the level has fewer than 1 column or row.
    public func level1Cells() -> [GridCell] {
        let keys = spec.level1.keyList
        return GridGeometry.split(bounds, columns: spec.level1.columns, rows: spec.level1.rows)
            .enumerated()
            .map { i, rect in GridCell(rect: rect, label: i < keys.count ? keys[i] : "", index: i) }
    }

    /// Leaf cells inside level-1 cell `level1Index`; labels are key1 + key2.
    /// Empty when `level1Index` is out of range.
    public func level2Cells(inLevel1 level1Index: Int) -> [GridCell] {
        guard let parent = level1Rect(level1Index) else { return [] }
        let keys1 = spec.level1.keyList
        let key1 = level1Index < keys1.count ? keys1[level1Index] : ""
        let keys2 = spec.level2.keyList
        return GridGeometry.split(parent, columns: spec.level2.columns, rows: spec.level2.rows)
            .enumerated()
            .map { i, rect in
                GridCell(rect: rect, label: i < keys2.count && !key1.isEmpty ? key1 + keys2[i] : "", index: i)
            }
    }

    /// All leaf cells of the whole grid, level-1 cell by level-1 cell.
    public func leafCells() -> [GridCell] {
        level1Cells().indices.flatMap { level2Cells(inLevel1: $0) }
    }

    /// Subgrid cells inside `rect` (usually a leaf); labels are single subgrid keys.
    public func subgridCells(in rect: CGRect) -> [GridCell] {
        let keys = spec.subgrid.keyList
        return GridGeometry.split(rect, columns: spec.subgrid.columns, rows: spec.subgrid.rows)
            .enumerated()
            .map { i, rect in GridCell(rect: rect, label: i < keys.count ? keys[i] : "", index: i) }
    }

    // MARK: Single-cell lookups (no allocation of the whole level)

    /// Rect of level-1 cell `index`, nil when out of range.
    func level1Rect(_ index: Int) -> CGRect? {
        GridGeometry.cellRect(in: bounds, columns: spec.level1.columns, rows: spec.level1.rows, index: index)
    }

    /// Rect of leaf `level2Index` inside level-1 cell `level1Index`, nil when either is out of range.
    func leafRect(level1 level1Index: Int, level2 level2Index: Int) -> CGRect? {
        guard let parent = level1Rect(level1Index) else { return nil }
        return GridGeometry.cellRect(in: parent, columns: spec.level2.columns, rows: spec.level2.rows,
                                     index: level2Index)
    }

    /// Rect of subgrid cell `index` inside `rect`, nil when out of range.
    func subgridRect(in rect: CGRect, index: Int) -> CGRect? {
        GridGeometry.cellRect(in: rect, columns: spec.subgrid.columns, rows: spec.subgrid.rows, index: index)
    }

    // MARK: Tiling

    /// Upper bound on cells per level, so a corrupt spec cannot allocate millions of rects.
    static let maxCellsPerLevel = 10_000

    static func isTileable(columns: Int, rows: Int) -> Bool {
        guard columns >= 1, rows >= 1 else { return false }
        let (count, overflow) = columns.multipliedReportingOverflow(by: rows)
        return !overflow && count <= maxCellsPerLevel
    }

    /// Edge `i` of `n` equal parts of [lo, hi]: lo + (hi - lo) * i / n, with the outer edges exact.
    /// Neighbouring cells use the same expression for their shared edge, so they tile without gaps.
    static func edge(_ i: Int, of n: Int, lo: CGFloat, length: CGFloat, hi: CGFloat) -> CGFloat {
        if i <= 0 { return lo }
        if i >= n { return hi }
        return lo + length * CGFloat(i) / CGFloat(n)
    }

    static func cellRect(in parent: CGRect, columns: Int, rows: Int, index: Int) -> CGRect? {
        guard isTileable(columns: columns, rows: rows), index >= 0, index < columns * rows else { return nil }
        let p = parent.standardized
        let row = index / columns, column = index % columns
        let x0 = edge(column, of: columns, lo: p.minX, length: p.width, hi: p.maxX)
        let x1 = edge(column + 1, of: columns, lo: p.minX, length: p.width, hi: p.maxX)
        let y0 = edge(row, of: rows, lo: p.minY, length: p.height, hi: p.maxY)
        let y1 = edge(row + 1, of: rows, lo: p.minY, length: p.height, hi: p.maxY)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Row-major cells of `parent` (row 0 at minY). Empty for fewer than 1 column/row.
    static func split(_ parent: CGRect, columns: Int, rows: Int) -> [CGRect] {
        guard isTileable(columns: columns, rows: rows) else { return [] }
        return (0 ..< columns * rows).compactMap { cellRect(in: parent, columns: columns, rows: rows, index: $0) }
    }

    public func level1Index(forKey key: String) -> Int? { spec.level1.keyList.firstIndex(of: key.lowercased()) }
    public func level2Index(forKey key: String) -> Int? { spec.level2.keyList.firstIndex(of: key.lowercased()) }
    public func subgridIndex(forKey key: String) -> Int? { spec.subgrid.keyList.firstIndex(of: key.lowercased()) }
}

/// Selection state machine for grid mode.
///
/// Stages: `.level1` → (level-1 key) → `.level2` → (level-2 key) → `.subgrid` → (subgrid key) → done.
/// `actionLevel` picks the stage whose key returns `.selected` instead of advancing: `.level1` (one key, the
/// level-1 cell's center), `.level2` (two keys, the leaf's center, no subgrid stage) or `.subgrid` (three keys).
/// The virtual cursor is the center of the current rect plus the accumulated nudge offset.
/// Typing a key that is not valid for the current stage returns `.ignored` and changes nothing.
///
/// Details of this implementation:
/// - The selected point is the selected cell's center plus the nudge made at that stage, clamped to the bounds
///   (like the subgrid stage in v0.1). A level-1 key (`actionLevel` `.level1`) selects the plain cell center: a
///   level-1 nudge moves the virtual cursor from the center of the bounds (grid mode anchors it at the mouse
///   instead when the mouse is on the grid), not from a cell, and v0.1 dropped it when a level-1 key was typed.
/// - `lastSelectedCell` keeps its value across `undo` and `reset` until the next `.selected`.
public struct GridSelection: Sendable {
    public enum Stage: Equatable, Sendable {
        case level1
        case level2(level1: Int)
        case subgrid(level1: Int, level2: Int)
    }

    public enum Result: Equatable, Sendable {
        /// Moved to the next stage.
        case advanced
        /// A key of the action level was typed: execute the action at this point (cell center, plus the nudge
        /// below level 1).
        case selected(CGPoint)
        case ignored
    }

    public let geometry: GridGeometry
    /// Stage whose key returns `.selected`.
    public let actionLevel: GridActionLevel
    public private(set) var stage: Stage = .level1
    /// Accumulated arrow-key nudge, reset whenever the stage changes.
    public private(set) var nudge: CGVector = .zero
    /// The cell (level-1 cell, leaf or subcell, without nudge) of the last `.selected` result; nil before.
    /// Grid mode sizes held-key nudges from it (`GridConfig.nudgesPerCell`).
    public private(set) var lastSelectedCell: CGRect?

    public init(geometry: GridGeometry, actionLevel: GridActionLevel = .subgrid) {
        self.geometry = geometry
        self.actionLevel = actionLevel
    }

    /// Keys are matched case-insensitively against the current stage's key list. At the stage of
    /// `actionLevel` a valid key returns `.selected` and leaves the stage unchanged (the caller resets or finishes).
    public mutating func type(_ key: String) -> Result {
        switch stage {
        case .level1:
            guard let i = geometry.level1Index(forKey: key), let cell = geometry.level1Rect(i) else { return .ignored }
            if actionLevel == .level1 { return select(cell, nudge: .zero) }
            stage = .level2(level1: i)
            nudge = .zero
            return .advanced
        case let .level2(l1):
            guard let i = geometry.level2Index(forKey: key),
                  let leaf = geometry.leafRect(level1: l1, level2: i) else { return .ignored }
            if actionLevel != .subgrid { return select(leaf, nudge: nudge) }
            stage = .subgrid(level1: l1, level2: i)
            nudge = .zero
            return .advanced
        case let .subgrid(l1, l2):
            guard let i = geometry.subgridIndex(forKey: key),
                  let leaf = geometry.leafRect(level1: l1, level2: l2),
                  let cell = geometry.subgridRect(in: leaf, index: i) else { return .ignored }
            return select(cell, nudge: nudge)
        }
    }

    /// Records `cell` as selected and returns its center plus `nudge`, clamped.
    private mutating func select(_ cell: CGRect, nudge: CGVector) -> Result {
        lastSelectedCell = cell
        return .selected(clamped(CGPoint(x: cell.midX + nudge.dx, y: cell.midY + nudge.dy)))
    }

    /// Goes back one stage (subgrid → level2 → level1). No-op at level 1.
    public mutating func undo() {
        switch stage {
        case .level1:
            return
        case .level2:
            stage = .level1
        case let .subgrid(l1, _):
            stage = .level2(level1: l1)
        }
        nudge = .zero
    }

    public mutating func reset() {
        stage = .level1
        nudge = .zero
    }

    /// Moves the virtual cursor; the result is clamped to `geometry.bounds`.
    /// The stored nudge is the clamped offset, so moving back from an edge takes effect immediately.
    public mutating func nudge(dx: CGFloat, dy: CGFloat) {
        let rect = currentRect
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let target = clamped(CGPoint(x: center.x + nudge.dx + dx, y: center.y + nudge.dy + dy))
        nudge = CGVector(dx: target.x - center.x, dy: target.y - center.y)
    }

    /// `bounds` at level 1, the selected level-1 cell at level 2, the selected leaf at the subgrid stage.
    public var currentRect: CGRect {
        switch stage {
        case .level1:
            return geometry.bounds
        case let .level2(l1):
            return geometry.level1Rect(l1) ?? geometry.bounds
        case let .subgrid(l1, l2):
            return geometry.leafRect(level1: l1, level2: l2) ?? geometry.bounds
        }
    }

    /// Center of `currentRect` plus nudge, clamped to bounds.
    public var virtualCursor: CGPoint {
        let rect = currentRect
        return clamped(CGPoint(x: rect.midX + nudge.dx, y: rect.midY + nudge.dy))
    }

    /// Typed keys so far ("" / "q" / "qy"), for dimming non-matching labels.
    public var typedPrefix: String {
        let keys1 = geometry.spec.level1.keyList, keys2 = geometry.spec.level2.keyList
        func key(_ list: [String], _ i: Int) -> String { list.indices.contains(i) ? list[i] : "" }
        switch stage {
        case .level1: return ""
        case let .level2(l1): return key(keys1, l1)
        case let .subgrid(l1, l2): return key(keys1, l1) + key(keys2, l2)
        }
    }

    /// Clamps to `geometry.bounds`: x in [minX, maxX - 1], y in [minY, maxY - 1] so the point stays on
    /// the screen (maxX / maxY belong to the neighbouring display). Degenerate bounds clamp to the min edge.
    func clamped(_ p: CGPoint) -> CGPoint {
        let b = geometry.bounds.standardized
        let x = min(max(p.x, b.minX), max(b.minX, b.maxX - 1))
        let y = min(max(p.y, b.minY), max(b.minY, b.maxY - 1))
        return CGPoint(x: x, y: y)
    }
}
