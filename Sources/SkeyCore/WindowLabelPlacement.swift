import CoreGraphics
import Foundation

/// Where a window switcher label goes on a window. Behavior in docs/ARCHITECTURE.md ("Window switcher").
public struct WindowAnchor: Equatable, Sendable {
    /// Label center, CG global.
    public var point: CGPoint
    /// No part of the window is visible (all of it is behind windows in front or off every screen).
    public var covered: Bool

    public init(point: CGPoint, covered: Bool) {
        self.point = point
        self.covered = covered
    }
}

/// Details of this implementation:
/// - The visible part of window i is its frame, inside the union of the screens, minus the frames of windows
///   0..<i. "The largest part" is the largest-area axis-aligned rectangle inside that visible part (found exactly
///   on the grid of all the involved edges), and the anchor is its center. Among rectangles of equal area the one
///   whose center is nearest to the window's center wins.
/// - Visible pieces thinner than `minimumVisibleSize` in either direction do not count, so a window showing only
///   a hairline is `covered`.
/// - A covered window is anchored at the center of the largest part of its frame that is on a screen (behind the
///   windows in front); a window entirely off screen at its center moved onto the nearest screen.
/// - With no usable screens (empty list) nothing is clipped to screens. Frames are standardized; an empty or
///   non-finite frame is covered, anchored at its (clamped) center.
public enum WindowLabelPlacement {
    /// Thinnest visible piece that counts as visible, points.
    public static let minimumVisibleSize: CGFloat = 1

    /// One anchor per frame. `frames` are window frames front to back (index 0 is frontmost); `screens` are
    /// the display frames. The anchor is inside the largest part of the window that is on a screen and not
    /// covered by a window in front of it, nearest to that part's center.
    public static func anchors(frames: [CGRect], screens: [CGRect]) -> [WindowAnchor] {
        let windows = frames.map(usable)
        let displays = screens.map(usable).filter { !$0.isEmpty }
        return windows.indices.map { anchor(window: windows[$0], inFrontOf: windows[..<$0], screens: displays) }
    }

    // MARK: One window

    private static func anchor(window frame: CGRect, inFrontOf front: ArraySlice<CGRect>,
                               screens: [CGRect]) -> WindowAnchor {
        guard !frame.isEmpty else {
            let center = frame.isNull ? CGPoint.zero : CGPoint(x: frame.midX, y: frame.midY)
            return WindowAnchor(point: clampToScreens(center, screens), covered: true)
        }
        let onScreen = screens.isEmpty ? [frame] : screens.map { $0.intersection(frame) }.filter { !$0.isEmpty }
        guard !onScreen.isEmpty else {
            return WindowAnchor(point: clampToScreens(CGPoint(x: frame.midX, y: frame.midY), screens), covered: true)
        }
        let occluders = front.map { $0.intersection(frame) }.filter { !$0.isEmpty }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let visible = largestRectangle(in: frame, include: onScreen, exclude: occluders, near: center) {
            return WindowAnchor(point: CGPoint(x: visible.midX, y: visible.midY), covered: false)
        }
        // Covered: the center of the biggest on-screen part, behind the windows in front.
        let part = onScreen.max { $0.width * $0.height < $1.width * $1.height } ?? frame
        return WindowAnchor(point: CGPoint(x: part.midX, y: part.midY), covered: true)
    }

    /// Largest rectangle inside `bounds` that lies in the union of `include` and outside every `exclude` rect,
    /// at least `minimumVisibleSize` in both directions; nil when there is none.
    ///
    /// The plane is cut along every edge into a grid of cells, each fully in or out. Row by row, `heights[c]` is the
    /// height of the run of free cells ending in this row in column c, and the largest rectangle of the histogram
    /// (variable column widths) is found with a stack, which visits every maximal free rectangle.
    static func largestRectangle(in bounds: CGRect, include: [CGRect], exclude: [CGRect],
                                 near target: CGPoint) -> CGRect? {
        let xs = sortedEdges(bounds.minX, bounds.maxX, (include + exclude).flatMap { [$0.minX, $0.maxX] })
        let ys = sortedEdges(bounds.minY, bounds.maxY, (include + exclude).flatMap { [$0.minY, $0.maxY] })
        let columns = xs.count - 1, rows = ys.count - 1
        guard columns >= 1, rows >= 1 else { return nil }

        let inside = coverage(include, xs: xs, ys: ys)
        let blocked = coverage(exclude, xs: xs, ys: ys)

        var best: CGRect?
        var bestArea: CGFloat = 0
        var bestDistance = CGFloat.infinity
        func consider(_ rect: CGRect) {
            guard rect.width >= minimumVisibleSize, rect.height >= minimumVisibleSize else { return }
            let area = rect.width * rect.height
            let distance = hypot(rect.midX - target.x, rect.midY - target.y)
            let tolerance = max(area, bestArea) * 1e-9
            if area > bestArea + tolerance || (abs(area - bestArea) <= tolerance && distance < bestDistance) {
                best = rect
                bestArea = area
                bestDistance = distance
            }
        }

        var heights = [CGFloat](repeating: 0, count: columns)
        var stack: [Int] = []
        stack.reserveCapacity(columns)
        for row in 0 ..< rows {
            let rowHeight = ys[row + 1] - ys[row]
            for column in 0 ..< columns {
                let cell = row * columns + column
                heights[column] = inside[cell] > 0 && blocked[cell] == 0 ? heights[column] + rowHeight : 0
            }
            stack.removeAll(keepingCapacity: true)
            for column in 0 ... columns {
                let height = column < columns ? heights[column] : 0
                while let top = stack.last, heights[top] >= height {
                    stack.removeLast()
                    let barHeight = heights[top]
                    guard barHeight > 0 else { continue }
                    let left = stack.last.map { $0 + 1 } ?? 0
                    consider(CGRect(x: xs[left], y: ys[row + 1] - barHeight,
                                    width: xs[column] - xs[left], height: barHeight))
                }
                if column < columns { stack.append(column) }
            }
        }
        return best
    }

    /// Sorted, distinct edges between `lo` and `hi` (both included; values outside are dropped).
    private static func sortedEdges(_ lo: CGFloat, _ hi: CGFloat, _ values: [CGFloat]) -> [CGFloat] {
        var edges = values.filter { $0 > lo && $0 < hi }
        edges.append(lo)
        edges.append(hi)
        edges.sort()
        var unique: [CGFloat] = []
        unique.reserveCapacity(edges.count)
        for edge in edges where unique.last != edge { unique.append(edge) }
        return unique
    }

    /// Number of `rects` covering each grid cell (row-major), with a 2-D difference array.
    private static func coverage(_ rects: [CGRect], xs: [CGFloat], ys: [CGFloat]) -> [Int] {
        let columns = xs.count - 1, rows = ys.count - 1
        var diff = [Int](repeating: 0, count: (columns + 1) * (rows + 1))
        let stride = columns + 1
        for rect in rects {
            let c0 = lowerBound(xs, rect.minX), c1 = lowerBound(xs, rect.maxX)
            let r0 = lowerBound(ys, rect.minY), r1 = lowerBound(ys, rect.maxY)
            guard c0 < c1, r0 < r1 else { continue }
            diff[r0 * stride + c0] += 1
            diff[r0 * stride + c1] -= 1
            diff[r1 * stride + c0] -= 1
            diff[r1 * stride + c1] += 1
        }
        var counts = [Int](repeating: 0, count: columns * rows)
        var above = [Int](repeating: 0, count: columns)
        for row in 0 ..< rows {
            var running = 0
            for column in 0 ..< columns {
                running += diff[row * stride + column]
                above[column] += running
                counts[row * columns + column] = above[column]
            }
        }
        return counts
    }

    /// Index of the first edge ≥ `value` (edges clipped to the bounds map to the outer edges).
    private static func lowerBound(_ edges: [CGFloat], _ value: CGFloat) -> Int {
        var lo = 0, hi = edges.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if edges[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    // MARK: Helpers

    /// Standardized frame; `.null` when any value is not finite.
    private static func usable(_ rect: CGRect) -> CGRect {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
            return .null
        }
        return rect.standardized
    }

    /// `point` moved onto the nearest screen (x in [minX, maxX − 1], y in [minY, maxY − 1]); unchanged when it
    /// is on a screen already or there are no screens.
    static func clampToScreens(_ point: CGPoint, _ screens: [CGRect]) -> CGPoint {
        guard !screens.isEmpty, !screens.contains(where: { $0.contains(point) }) else { return point }
        var best = point
        var bestDistance = CGFloat.infinity
        for screen in screens {
            let clamped = CGPoint(x: min(max(point.x, screen.minX), max(screen.minX, screen.maxX - 1)),
                                  y: min(max(point.y, screen.minY), max(screen.minY, screen.maxY - 1)))
            let distance = hypot(clamped.x - point.x, clamped.y - point.y)
            if distance < bestDistance {
                best = clamped
                bestDistance = distance
            }
        }
        return best
    }
}
