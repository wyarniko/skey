import CoreGraphics
import Foundation
import SkeyCore

// Everything handed to the overlay is in CG global coordinates (top-left origin of the primary display).
// The overlay converts to each screen's local, flipped view coordinates itself.

public struct HintLabelModel: Equatable, Sendable {
    public var label: String
    /// Visible frame of the target element, CG global.
    public var anchor: CGRect
    /// Drawn in an accent style with an outline around `anchor` (search mode's focused match).
    public var emphasized: Bool

    public init(label: String, anchor: CGRect, emphasized: Bool = false) {
        self.label = label
        self.anchor = anchor
        self.emphasized = emphasized
    }
}

public struct HintOverlayState: Equatable, Sendable {
    public var labels: [HintLabelModel]
    /// Already typed prefix: matching labels show it highlighted, non-matching labels are hidden.
    public var typed: String
    public var theme: HintTheme
    public var fontSize: CGFloat
    public var position: LabelPosition
    /// The labels' look (`AppearanceConfig.hints`); nil = the fixed look of `theme`.
    public var style: HintAppearance?

    public init(labels: [HintLabelModel], typed: String = "", theme: HintTheme = .dark,
                fontSize: CGFloat = 12, position: LabelPosition = .leftCenter, style: HintAppearance? = nil) {
        self.labels = labels
        self.typed = typed
        self.theme = theme
        self.fontSize = fontSize
        self.position = position
        self.style = style
    }

    /// The look to draw: `style`, else `theme`'s.
    public var resolvedStyle: HintAppearance { style ?? .theme(theme) }
}

public struct GridOverlayState: Equatable, Sendable {
    /// Area covered by the grid (a screen frame), CG global.
    public var bounds: CGRect
    /// Level-1 cells: drawn with stronger separator lines.
    public var level1Cells: [GridCell]
    /// Leaf cells with their two-key labels. Labels not starting with `typedPrefix` are dimmed.
    public var leafCells: [GridCell]
    /// Subgrid cells (single-key labels) when a leaf is selected, else empty. Not empty means the subgrid stage:
    /// the leaf drawn as selected is the area these cells cover.
    public var subgridCells: [GridCell]
    /// Currently selected rect (level-1 cell or leaf), highlighted; nil at level 1. In the subgrid stage it may be
    /// one of `subgridCells` (a held subgrid key): that subcell is outlined inside the still highlighted leaf.
    public var highlight: CGRect?
    public var typedPrefix: String
    /// Where the action will happen; drawn as a small crosshair.
    public var virtualCursor: CGPoint?
    /// Drag start point while a drag is in progress; drawn as a marker.
    public var dragOrigin: CGPoint?
    /// 0...1 overall opacity.
    public var opacity: CGFloat
    /// 0...1 opacity of the cell tints, dimming, highlight tint and label chips (`GridConfig.backdropOpacity`).
    public var backdropOpacity: CGFloat
    /// Label size relative to the automatic size (`GridConfig.labelScale`).
    public var labelScale: CGFloat
    /// Colors, lines, label plates, font and cursor (`AppearanceConfig.grid`).
    public var style: GridAppearance
    /// What the next action will do: picks the virtual cursor's color.
    public var cursorAction: GridCursorAction

    public init(bounds: CGRect, level1Cells: [GridCell], leafCells: [GridCell], subgridCells: [GridCell] = [],
                highlight: CGRect? = nil, typedPrefix: String = "", virtualCursor: CGPoint? = nil,
                dragOrigin: CGPoint? = nil, opacity: CGFloat = 0.9, backdropOpacity: CGFloat = 1,
                labelScale: CGFloat = 1, style: GridAppearance = .skeyDark, cursorAction: GridCursorAction = .primary) {
        self.bounds = bounds
        self.level1Cells = level1Cells
        self.leafCells = leafCells
        self.subgridCells = subgridCells
        self.highlight = highlight
        self.typedPrefix = typedPrefix
        self.virtualCursor = virtualCursor
        self.dragOrigin = dragOrigin
        self.opacity = opacity
        self.backdropOpacity = backdropOpacity
        self.labelScale = labelScale
        self.style = style
        self.cursorAction = cursorAction
    }
}

public struct ScrollOverlayState: Equatable, Sendable {
    /// Scroll area frames, CG global.
    public var areas: [CGRect]
    /// Highlighted (active) area index.
    public var activeIndex: Int
    /// Show "1"…"9" badges on the areas (when more than one).
    public var showNumbers: Bool

    public init(areas: [CGRect], activeIndex: Int, showNumbers: Bool = true) {
        self.areas = areas
        self.activeIndex = activeIndex
        self.showNumbers = showNumbers
    }
}

/// Search mode's query bar: a wide pill near the top of one screen, shown together with hint labels. When
/// visible labels would sit under it, it moves to the lower part of that screen (and stays there while it is shown).
public struct SearchBarState: Equatable, Sendable {
    /// What the user typed (shown as typed, not normalized).
    public var query: String
    /// Text of a pending dead key (e.g. "´" before the vowel it accents), drawn dimmed and underlined after
    /// the query, like marked text. Empty = none.
    public var pending: String
    /// Shown instead of the query while it is empty ("Type to search").
    public var placeholder: String
    /// Number of matching elements (all of them, not only the labeled ones).
    public var matchCount: Int
    /// 0-based index of the focused match, nil when there is none.
    public var focusedIndex: Int?
    /// Extra right-aligned note, e.g. the selected action ("Right click"). nil = none.
    public var note: String?
    /// The bar is drawn on the screen containing this point (CG global); nil = the screen with the mouse.
    public var screenPoint: CGPoint?

    public init(query: String, placeholder: String = "Type to search", matchCount: Int = 0,
                focusedIndex: Int? = nil, note: String? = nil, screenPoint: CGPoint? = nil, pending: String = "") {
        self.query = query
        self.pending = pending
        self.placeholder = placeholder
        self.matchCount = matchCount
        self.focusedIndex = focusedIndex
        self.note = note
        self.screenPoint = screenPoint
    }
}

/// One window in the window switcher.
public struct WindowLabelModel: Equatable, Sendable {
    public var label: String
    /// Window frame, CG global (drawn as a thin outline).
    public var frame: CGRect
    /// Label center, CG global (`WindowLabelPlacement`).
    public var anchor: CGPoint
    /// The window is completely hidden behind others: drawn in a muted style.
    public var covered: Bool
    public var appName: String
    public var title: String
    /// Owning process, used to draw the app icon (NSRunningApplication.icon). 0 = no icon.
    public var pid: Int32

    public init(label: String, frame: CGRect, anchor: CGPoint, covered: Bool = false, appName: String,
                title: String, pid: Int32 = 0) {
        self.label = label
        self.frame = frame
        self.anchor = anchor
        self.covered = covered
        self.appName = appName
        self.title = title
        self.pid = pid
    }
}

public struct WindowOverlayState: Equatable, Sendable {
    public var items: [WindowLabelModel]
    /// Typed prefix: matching labels show it highlighted, others are hidden.
    public var typed: String
    public var fontSize: CGFloat
    /// Show app name and window title under the letter.
    public var showTitles: Bool

    public init(items: [WindowLabelModel], typed: String = "", fontSize: CGFloat = 18, showTitles: Bool = true) {
        self.items = items
        self.typed = typed
        self.fontSize = fontSize
        self.showTitles = showTitles
    }
}

/// Free mode's dot next to the cursor.
public struct CursorIndicatorState: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// Free mode idle or moving.
        case normal
        /// A mouse button is held (drag).
        case buttonDown
        /// A wheel key is held.
        case scrolling
    }

    /// Cursor position, CG global. The dot is drawn at a fixed offset below-right of it.
    public var cursor: CGPoint
    public var style: Style
    /// Size, offset and colors (`AppearanceConfig.freeIndicator`).
    public var appearance: FreeIndicatorAppearance

    public init(cursor: CGPoint, style: Style = .normal, appearance: FreeIndicatorAppearance = .skeyDefault) {
        self.cursor = cursor
        self.style = style
        self.appearance = appearance
    }
}
