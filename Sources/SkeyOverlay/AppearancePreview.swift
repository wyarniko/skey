import AppKit
import SkeyCore

/// Offscreen pictures of a look for the Appearance settings: a piece of the grid at its real size, a few hint
/// labels and free mode's indicator, drawn by the same views as the overlay. Main thread.
public enum AppearancePreview {
    /// How far grid selection has gone in the picture.
    public enum Stage: String, CaseIterable, Sendable {
        /// Nothing typed: every label, first keys accented.
        case level1
        /// One key typed: its cell highlighted, the cursor in it.
        case level2
        /// A cell picked: its subgrid over the dimmed grid.
        case subgrid
    }

    public struct GridOptions: Equatable, Sendable {
        public var stage: Stage
        public var darkContent: Bool
        public var cursorAction: GridCursorAction
        public var opacity: Double
        public var backdropOpacity: Double
        public var labelScale: Double
        public var spec: GridSpec
        /// Screen the grid covers (the piece shown is cut from its middle), points.
        public var screenSize: CGSize
        /// Size of the piece shown, points.
        public var size: CGSize

        public init(stage: Stage = .level1, darkContent: Bool = false, cursorAction: GridCursorAction = .primary,
                    opacity: Double = 0.9, backdropOpacity: Double = 1, labelScale: Double = 1, spec: GridSpec = GridSpec(),
                    screenSize: CGSize = CGSize(width: 1512, height: 982), size: CGSize = CGSize(width: 330, height: 230)) {
            self.stage = stage
            self.darkContent = darkContent
            self.cursorAction = cursorAction
            self.opacity = opacity
            self.backdropOpacity = backdropOpacity
            self.labelScale = labelScale
            self.spec = spec
            self.screenSize = screenSize
            self.size = size
        }
    }

    // MARK: Grid

    @MainActor
    public static func grid(_ style: GridAppearance, options o: GridOptions) -> NSImage? {
        OverlaySnapshot.prepare()
        guard o.size.width >= 1, o.size.height >= 1, o.screenSize.width >= o.size.width,
              o.screenSize.height >= o.size.height, o.spec.isValid else { return nil }
        let screen = CGRect(origin: .zero, size: o.screenSize)
        let geometry = GridGeometry(spec: o.spec, bounds: screen)
        let level1 = geometry.level1Cells()
        let leaves = geometry.leafCells()
        // The piece: around the top-left corner of the level-1 cell nearest the screen's middle, mostly inside that
        // cell, so its neighbors, the lines between them and the edge of the highlight show too.
        let middle = CGPoint(x: screen.midX, y: screen.midY)
        guard let focus = level1.min(by: { distance($0.rect, middle) < distance($1.rect, middle) }) else { return nil }
        let anchor = CGPoint(x: focus.rect.minX + min(o.size.width * 0.3, focus.rect.width / 2),
                             y: focus.rect.minY + min(o.size.height * 0.3, focus.rect.height / 2))
        var crop = CGRect(x: anchor.x - o.size.width / 2, y: anchor.y - o.size.height / 2,
                          width: o.size.width, height: o.size.height)
        crop.origin.x = min(max(crop.minX, 0), screen.maxX - crop.width).rounded()
        crop.origin.y = min(max(crop.minY, 0), screen.maxY - crop.height).rounded()

        var state = GridOverlayState(bounds: screen, level1Cells: level1, leafCells: leaves,
                                     opacity: CGFloat(o.opacity), backdropOpacity: CGFloat(o.backdropOpacity),
                                     labelScale: CGFloat(o.labelScale), style: style, cursorAction: o.cursorAction)
        switch o.stage {
        case .level1:
            break
        case .level2:
            state.highlight = focus.rect
            state.typedPrefix = focus.label
            // In the piece: on the cell the next key would pick there (grid mode puts it at the cell's center).
            let cells = geometry.level2Cells(inLevel1: focus.index)
            let target = CGPoint(x: crop.midX + crop.width * 0.15, y: crop.midY + crop.height * 0.15)
            if let leaf = cells.min(by: { distance($0.rect, target) < distance($1.rect, target) }) {
                state.virtualCursor = CGPoint(x: leaf.rect.midX, y: leaf.rect.midY)
            }
        case .subgrid:
            let cells = geometry.level2Cells(inLevel1: focus.index)
            let center = CGPoint(x: crop.midX + crop.width * 0.15, y: crop.midY + crop.height * 0.15)
            if let leaf = cells.min(by: { distance($0.rect, center) < distance($1.rect, center) }) {
                state.highlight = leaf.rect
                state.typedPrefix = leaf.label
                state.subgridCells = geometry.subgridCells(in: leaf.rect)
                state.virtualCursor = CGPoint(x: leaf.rect.midX, y: leaf.rect.midY)
            }
        }

        let host = SnapshotHostView(frame: CGRect(origin: .zero, size: crop.size))
        host.drawBackground = { bounds in drawSampleContent(bounds, dark: o.darkContent) }
        let view = GridOverlayView(frame: host.bounds)
        view.screenFrame = crop
        view.paintsBackdrop = true
        view.state = state
        host.addSubview(view)
        return image(host)
    }

    // MARK: Hints and indicator

    /// Four labels, the first key typed on the last two, on sample content.
    @MainActor
    public static func hints(_ style: HintAppearance, fontSize: Double, darkContent: Bool,
                             size: CGSize = CGSize(width: 330, height: 64)) -> NSImage? {
        OverlaySnapshot.prepare()
        let host = SnapshotHostView(frame: CGRect(origin: .zero, size: size))
        host.drawBackground = { bounds in drawSampleContent(bounds, dark: darkContent) }
        let half = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)
        for (i, (labels, typed)) in [(["sa", "df"], ""), (["sj", "sk"], "s")].enumerated() {
            let frame = half.offsetBy(dx: CGFloat(i) * half.width, dy: 0)
            let step = frame.width / CGFloat(labels.count + 1)
            let models = labels.enumerated().map { j, label in
                HintLabelModel(label: label, anchor: CGRect(x: frame.minX + step * CGFloat(j + 1) - 20, y: frame.midY - 10,
                                                            width: 40, height: 20))
            }
            let view = HintOverlayView(frame: frame)
            view.screenFrame = frame
            view.update(HintOverlayState(labels: models, typed: typed, fontSize: CGFloat(fontSize), position: .center,
                                         style: style))
            host.addSubview(view)
        }
        return image(host)
    }

    /// The indicator idle, with a button held and scrolling, each beside an arrow pointer.
    @MainActor
    public static func indicator(_ look: FreeIndicatorAppearance, darkContent: Bool,
                                 size: CGSize = CGSize(width: 330, height: 84)) -> NSImage? {
        OverlaySnapshot.prepare()
        let host = SnapshotHostView(frame: CGRect(origin: .zero, size: size))
        let styles: [CursorIndicatorState.Style] = [.normal, .buttonDown, .scrolling]
        let tile = size.width / CGFloat(styles.count)
        var cursors: [CGPoint] = []
        for (i, style) in styles.enumerated() {
            let cursor = CGPoint(x: (CGFloat(i) * tile + tile / 2 - 14).rounded(), y: (size.height / 2 - 18).rounded())
            cursors.append(cursor)
            let frame = CursorIndicatorLayout.frame(cursor: cursor, screen: nil, appearance: look)
            let view = CursorIndicatorView(frame: frame)
            view.style = style
            view.look = look
            host.addSubview(view)
        }
        host.drawBackground = { bounds in
            drawSampleContent(bounds, dark: darkContent)
            for c in cursors { OverlaySnapshot.drawArrowCursor(at: c) }
        }
        return image(host)
    }

    // MARK: Drawing

    private static func image(_ host: SnapshotHostView) -> NSImage? {
        guard let rep = OverlaySnapshot.bitmap(host) else { return nil }
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private static func distance(_ rect: CGRect, _ p: CGPoint) -> CGFloat {
        hypot(rect.midX - p.x, rect.midY - p.y)
    }

    /// A window-like background with text lines and a colored button, so contrast can be judged.
    private static func drawSampleContent(_ bounds: CGRect, dark: Bool) {
        let base = dark ? NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 1)
                        : NSColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1)
        base.setFill()
        bounds.fill()
        let line = dark ? NSColor(white: 0.36, alpha: 1) : NSColor(white: 0.80, alpha: 1)
        line.setFill()
        var y: CGFloat = 14
        var i = 0
        while y < bounds.maxY - 8 {
            let width = bounds.width * [0.82, 0.64, 0.74, 0.5][i % 4]
            NSBezierPath(roundedRect: CGRect(x: 14, y: y, width: width, height: 7), xRadius: 3.5, yRadius: 3.5).fill()
            y += 22
            i += 1
        }
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1).setFill()
        NSBezierPath(roundedRect: CGRect(x: bounds.maxX - 96, y: bounds.maxY - 40, width: 78, height: 24),
                     xRadius: 6, yRadius: 6).fill()
    }
}
