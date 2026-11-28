import CoreGraphics

/// Collision pass for hint pills: pure geometry in one screen's local, flipped (y-down) coordinates.
///
/// Every label starts at its preferred rect (from the label position, clamped to the screen). Labels are
/// placed one at a time, smallest anchor first (ties by index), so small controls such as disclosure
/// triangles, buttons and cells keep their spot and large containers such as rows and groups give way
/// inside themselves. A label whose preferred rect keeps `gap` from every placed pill stays there.
/// Otherwise it slides right, then left, past the pills in its way, on its own row, one or two pill rows
/// up and down, and just above and below its element (from its preferred x and centered on the element),
/// considering the free spots that lie inside `bounds`, still touch its own element and are
/// 1. unambiguous: every other element is more than `clearance` farther from the pill's center than the
///    label's own element (elements containing its own one, such as the row around a button, don't
///    count). Sliding goes on past an element that makes a spot ambiguous; or else
/// 2. ambiguous, but with the pill's center still on its own element.
/// A spot nearer to another element than to its own is never used: a label there would point at the
/// wrong element. Spots rank by that order, then by distance moved (vertical moves cost twice as much as
/// horizontal ones, and taking the preferred spot of a label placed later costs one pill width). When the
/// best spot is not an unambiguous one that leaves later labels' spots alone, the label first tries to keep
/// its row by pushing the pills in its way sideways, each staying on its own element (crowded rows,
/// labels clamped at a screen edge). A label with no usable spot keeps its preferred rect and is reported
/// as unresolved (pills larger than the gaps between elements, e.g. a big font in a dense list). The
/// search has a work budget proportional to the label count; once it is spent, the remaining labels keep
/// their preferred rect unchecked and count as unresolved, so input with no room at all (hundreds of
/// labels piled on one spot) stays fast.
///
/// Deterministic. Pills and anchors live in uniform grids: a pass over 1500 labels takes 0.5-2 ms in a
/// release build (about 4 ms for 500 list rows that each nest a triangle and a cell). Rects stay
/// whole-point when the input is whole-point (pixel-aligned sprite blits).
enum HintLabelLayout {
    struct Result {
        /// Final pill rects, in input order.
        var rects: [CGRect]
        /// Indices left at their preferred rect that overlap, or may overlap, another pill, ascending.
        var unresolved: [Int]
    }

    /// Minimum free space between two pills, points: side by side, so neighbors never read as one label,
    /// and stacked (stacked pills may touch; their text lines stay apart).
    static let defaultGap = CGSize(width: 2, height: 0)
    /// How far (points) a moved pill may sit above or below its element and still count as touching it.
    private static let touchSlack: CGFloat = 3
    /// How much farther (points) than its own element every other element must be from a moved pill's
    /// center for the spot to count as unambiguous.
    private static let clearance: CGFloat = 3
    /// Most stops a label makes in one direction on one row.
    private static let maxHops = 6
    /// Most pills one push may move.
    private static let maxPushes = 24
    /// Anchors covering more grid cells than this are checked linearly instead of being indexed.
    private static let maxIndexedCells = 64
    /// Search budget in grid entries visited: a fixed part plus a part per label, capped (about 10 ms).
    private static let baseWork = 100_000
    private static let workPerLabel = 300
    private static let maxWork = 600_000

    /// - Parameters:
    ///   - preferred: Preferred pill rect of each label (clamped into `bounds`).
    ///   - anchors: The element frame each label belongs to, same order and coordinates.
    static func resolve(preferred: [CGRect], anchors: [CGRect], bounds: CGRect,
                        gap: CGSize = defaultGap) -> Result {
        let n = preferred.count
        var rects = preferred
        guard n > 1, anchors.count == n, isUsable(bounds), bounds.width >= 1, bounds.height >= 1 else {
            return Result(rects: rects, unresolved: [])
        }
        let gapX = gap.width.isFinite ? max(0, gap.width) : defaultGap.width
        let gapY = gap.height.isFinite ? max(0, gap.height) : defaultGap.height

        // A cell at least as large as the largest pill: a pill touches at most 2×2 cells.
        var maxSide: CGFloat = 0
        for r in preferred where isUsable(r) { maxSide = max(maxSide, r.width, r.height) }
        let cellSize = max(32, min(maxSide + max(gapX, gapY), 512).rounded(.up))
        /// Placed pills. Moved pills are inserted again at their new place; lookups test `rects`.
        var pills = SpatialGrid(bounds: bounds, cellSize: cellSize)
        /// Preferred rects, to keep moved pills off the spots of labels placed later.
        var reserved = SpatialGrid(bounds: bounds, cellSize: cellSize)
        var targets = SpatialGrid(bounds: bounds, cellSize: cellSize)
        var largeTargets: [Int] = []
        var area = [CGFloat](repeating: .infinity, count: n)
        var placed = [Bool](repeating: false, count: n)
        var work = 0
        let budget = min(baseWork + workPerLabel * n, maxWork)
        for i in 0..<n {
            if isUsable(preferred[i]) { reserved.insert(i, preferred[i]) }
            let a = anchors[i]
            guard isUsable(a) else { continue }
            area[i] = a.width * a.height
            if targets.cellCount(of: a) <= maxIndexedCells {
                targets.insert(i, a)
            } else {
                largeTargets.append(i)
            }
        }

        /// Whether two pills are closer than the gap.
        func collide(_ a: CGRect, _ b: CGRect) -> Bool {
            a.minX - gapX < b.maxX && b.minX < a.maxX + gapX && a.minY - gapY < b.maxY && b.minY < a.maxY + gapY
        }

        /// Whether `r` lies inside `bounds` and overlaps element `a` horizontally (by up to 2 pt).
        func onElement(_ r: CGRect, _ a: CGRect) -> Bool {
            let inset = min(2, a.width / 2)
            return r.minX >= bounds.minX && r.maxX <= bounds.maxX && r.maxX >= a.minX + inset && r.minX <= a.maxX - inset
        }

        /// Leftmost minX and rightmost maxX of the placed pills too close to `r`, nil when none.
        func blockers(_ r: CGRect) -> (minX: CGFloat, maxX: CGFloat)? {
            var lo = CGFloat.infinity
            var hi = -CGFloat.infinity
            pills.forEach(near: r.insetBy(dx: -gapX, dy: -gapY)) { j in
                work += 1
                let o = rects[j]
                if collide(o, r) {
                    lo = min(lo, o.minX)
                    hi = max(hi, o.maxX)
                }
                return true
            }
            return lo <= hi ? (lo, hi) : nil
        }

        /// Whether `r` takes the preferred spot of a label not placed yet.
        func steals(_ r: CGRect, _ i: Int) -> Bool {
            var hit = false
            reserved.forEach(near: r.insetBy(dx: -gapX, dy: -gapY)) { j in
                work += 1
                if j != i, !placed[j], collide(preferred[j], r) { hit = true }
                return !hit
            }
            return hit
        }

        /// Rank of spot `r` for label `i` (2 unambiguous, 1 ambiguous with the center on its own element,
        /// 0 other) and an element that competes for it (nil when unambiguous).
        func judge(_ r: CGRect, _ i: Int) -> (rank: Int, rival: CGRect?) {
            let c = CGPoint(x: r.midX, y: r.midY)
            let own = anchors[i]
            let d0 = squaredDistance(c, own)
            let reach = d0.squareRoot() + clearance
            let limit = reach * reach
            func competes(_ j: Int) -> Bool {
                guard j != i else { return false }
                let other = anchors[j]
                return !contains(other, own) && squaredDistance(c, other) <= limit
            }
            var rival: Int?
            targets.forEach(near: CGRect(x: c.x - reach, y: c.y - reach, width: 2 * reach, height: 2 * reach)) { j in
                work += 1
                if competes(j) { rival = j }
                return rival == nil
            }
            if rival == nil { rival = largeTargets.first(where: competes) }
            guard let rival else { return (2, nil) }
            return (d0 == 0 ? 1 : 0, anchors[rival])
        }

        /// Whether every spot of label `i` centered at height `y` off its element ranks 0: another element
        /// (not containing label `i`'s one) spans its element's whole width and is at least as near to `y`,
        /// so it is at least as near to any such spot (the row next to a list row). Only checked for
        /// elements at least as wide as the pill, where it pays off.
        func isShadowed(_ y: CGFloat, _ i: Int) -> Bool {
            let own = anchors[i]
            let dyOwn = max(own.minY - y, 0, y - own.maxY)
            guard dyOwn > 0, own.width >= preferred[i].width else { return false }
            func shadows(_ j: Int) -> Bool {
                let o = anchors[j]
                return j != i && o.minX <= own.minX && o.maxX >= own.maxX && !contains(o, own)
                    && max(o.minY - y, 0, y - o.maxY) <= dyOwn
            }
            var shadowed = false
            targets.forEach(near: CGRect(x: own.minX, y: y - dyOwn, width: own.width, height: 2 * dyOwn)) { j in
                work += 1
                if shadows(j) { shadowed = true }
                return !shadowed
            }
            return shadowed || largeTargets.contains(where: shadows)
        }

        /// The best usable free spot touching label `i`'s element: highest rank (see `judge`; never 0),
        /// then lowest cost (distance moved, vertical moves counting twice, plus one pill width when the spot
        /// takes the preferred spot of a label placed later). `clean`: unambiguous and takes no such spot.
        func relocate(_ i: Int) -> (rect: CGRect, rank: Int, clean: Bool)? {
            let p = preferred[i]
            let a = anchors[i]
            guard isUsable(a) else { return nil }
            let step = p.height + gapY
            let stealCost = p.width + gapX
            var best: CGRect?
            var bestRank = 0
            var bestCost = CGFloat.infinity
            var bestClean = false
            // Rows: own, one and two pill heights up and down, and just above and below the element
            // (pills taller than their element), nearest first, skipping rows almost equal to a nearer one.
            var rows: [CGFloat] = [0, -step, step, -2 * step, 2 * step,
                                   (a.minY - gapY - p.height - p.minY).rounded(.down),
                                   (a.maxY + gapY - p.minY).rounded(.up)]
            rows.sort { abs($0) != abs($1) ? abs($0) < abs($1) : $0 < $1 }
            for (k, dy) in rows.enumerated() where !rows[..<k].contains(where: { abs($0 - dy) <= touchSlack }) {
                let rowCost = 2 * abs(dy)
                // Rank 2 can't be beaten, and every spot on farther rows costs more.
                if bestRank == 2 && bestCost <= rowCost || work >= budget { break }
                let row = p.offsetBy(dx: 0, dy: dy)
                guard row.minY >= bounds.minY, row.maxY <= bounds.maxY,
                      row.maxY >= a.minY - touchSlack, row.minY <= a.maxY + touchSlack,
                      !isShadowed(row.midY, i) else { continue }
                // Above or below the element, a pill centered on it is the clearest.
                let centered = (a.midX - p.width / 2).rounded()
                for start in 0..<(dy == 0 || centered == p.minX ? 2 : 4) {
                    let direction: CGFloat = start % 2 == 0 ? 1 : -1
                    var r = row
                    if start >= 2 { r.origin.x = centered }
                    for _ in 0..<maxHops {
                        var cost = abs(r.minX - p.minX) + rowCost
                        // Farther spots on this slide only cost more.
                        guard onElement(r, a), bestRank < 2 || cost < bestCost, work < budget else { break }
                        var next: CGFloat
                        if let block = blockers(r) {
                            next = direction > 0 ? block.maxX + gapX : block.minX - gapX - r.width
                        } else {
                            let (rank, rival) = judge(r, i)
                            let stealing = rank > 0 && steals(r, i)
                            if stealing { cost += stealCost }
                            if rank > 0, rank != bestRank ? rank > bestRank : cost < bestCost {
                                best = r
                                bestRank = rank
                                bestCost = cost
                                bestClean = rank == 2 && !stealing
                            }
                            // Look past the element that makes this spot ambiguous.
                            guard let rival else { break }
                            next = direction > 0 ? rival.maxX + gapX : rival.minX - gapX - r.width
                            guard direction > 0 ? next > r.minX : next < r.minX else { break }
                        }
                        r.origin.x = next
                    }
                }
            }
            return best.map { ($0, bestRank, bestClean) }
        }

        /// Puts label `i` on its row near its preferred rect by pushing pills sideways: it first slides past
        /// the pills behind it along `direction` (+1 right, -1 left), to a spot ranking at least `minRank`
        /// (see `judge`), then pushes the placed pills ahead of it further that way, in a chain, each
        /// staying on its own element and ranking no worse than before.
        /// On success `rects[i]` is set; on failure nothing changes.
        func push(_ i: Int, _ direction: CGFloat, minRank: Int) -> Bool {
            var r = preferred[i]
            for _ in 0..<maxHops {
                var behind: CGFloat?
                pills.forEach(near: r.insetBy(dx: -gapX, dy: -gapY)) { j in
                    work += 1
                    let o = rects[j]
                    if collide(o, r), direction > 0 ? o.minX < r.minX : o.maxX > r.maxX {
                        behind = direction > 0 ? max(behind ?? o.maxX, o.maxX) : min(behind ?? o.minX, o.minX)
                    }
                    return true
                }
                guard let edge = behind else { break }
                r.origin.x = direction > 0 ? edge + gapX : edge - gapX - r.width
            }
            guard onElement(r, anchors[i]), judge(r, i).rank >= minRank else { return false }
            var undo: [(index: Int, rect: CGRect)] = []
            var queue = [i]
            var k = 0
            let saved = rects[i]
            rects[i] = r
            func fail() -> Bool {
                for (j, old) in undo.reversed() { rects[j] = old }
                rects[i] = saved
                return false
            }
            while k < queue.count {
                guard work < budget else { return fail() }
                let m = queue[k]
                k += 1
                let mr = rects[m]
                var hits: [Int] = []
                pills.forEach(near: mr.insetBy(dx: -gapX, dy: -gapY)) { j in
                    work += 1
                    if j != m, placed[j], collide(rects[j], mr), !hits.contains(j) { hits.append(j) }
                    return true
                }
                for j in hits {
                    var o = rects[j]
                    guard collide(o, mr) else { continue }
                    let ahead = direction > 0 ? o.minX >= mr.minX : o.maxX <= mr.maxX
                    o.origin.x = direction > 0 ? mr.maxX + gapX : mr.minX - gapX - o.width
                    guard ahead, undo.count < maxPushes, onElement(o, anchors[j]),
                          judge(o, j).rank >= judge(rects[j], j).rank else { return fail() }
                    undo.append((j, rects[j]))
                    rects[j] = o
                    pills.insert(j, o)
                    queue.append(j)
                }
            }
            return true
        }

        let order = (0..<n).sorted { area[$0] != area[$1] ? area[$0] < area[$1] : $0 < $1 }
        var unresolved: [Int] = []
        for i in order {
            let p = preferred[i]
            guard isUsable(p) else { continue }
            if work >= budget {
                // Out of budget: keep the preferred rect without even checking it.
                unresolved.append(i)
            } else if blockers(p) != nil {
                let found = relocate(i)
                let minRank = max(1, found?.rank ?? 1)
                if let found, found.clean {
                    rects[i] = found.rect
                } else if push(i, 1, minRank: minRank) || push(i, -1, minRank: minRank) {
                    // Pushed its neighbors aside.
                } else if let found {
                    rects[i] = found.rect
                } else {
                    unresolved.append(i)
                }
            }
            placed[i] = true
            pills.insert(i, rects[i])
        }
        unresolved.sort()
        return Result(rects: rects, unresolved: unresolved)
    }

    // MARK: - Geometry

    private static func isUsable(_ r: CGRect) -> Bool {
        !r.isNull && r.minX.isFinite && r.minY.isFinite && r.width.isFinite && r.height.isFinite
            && abs(r.minX) < 1e7 && abs(r.minY) < 1e7 && r.width < 1e7 && r.height < 1e7
    }

    /// Inclusive containment (equal rects contain each other).
    private static func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.minX <= inner.minX && outer.minY <= inner.minY && outer.maxX >= inner.maxX && outer.maxY >= inner.maxY
    }

    /// Squared distance from `p` to the closest point of `r` (0 inside or on the edge).
    private static func squaredDistance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }
}

/// Uniform grid over `bounds` mapping cells to the indices of the rects inserted there (singly linked lists
/// in flat arrays, so inserting allocates nothing per cell). Rects outside `bounds` land in the edge cells.
private struct SpatialGrid {
    private let originX: CGFloat
    private let originY: CGFloat
    private let cellSize: CGFloat
    private let cols: Int
    private let rows: Int
    private var head: [Int32]
    private var next: [Int32] = []
    private var item: [Int32] = []

    init(bounds: CGRect, cellSize: CGFloat) {
        originX = bounds.minX
        originY = bounds.minY
        self.cellSize = cellSize
        cols = max(1, min(4096, Int((bounds.width / cellSize).rounded(.up))))
        rows = max(1, min(4096, Int((bounds.height / cellSize).rounded(.up))))
        head = [Int32](repeating: -1, count: cols * rows)
    }

    @inline(__always)
    private func cell(_ value: CGFloat, origin: CGFloat, count: Int) -> Int {
        let v = ((value - origin) / cellSize).rounded(.down)
        guard v.isFinite else { return 0 }
        return Int(max(0, min(CGFloat(count - 1), v)))
    }

    private func span(_ r: CGRect) -> (x0: Int, x1: Int, y0: Int, y1: Int) {
        (cell(r.minX, origin: originX, count: cols), cell(r.maxX, origin: originX, count: cols),
         cell(r.minY, origin: originY, count: rows), cell(r.maxY, origin: originY, count: rows))
    }

    func cellCount(of r: CGRect) -> Int {
        let s = span(r)
        return (s.x1 - s.x0 + 1) * (s.y1 - s.y0 + 1)
    }

    mutating func insert(_ index: Int, _ r: CGRect) {
        let s = span(r)
        for y in s.y0...s.y1 {
            for x in s.x0...s.x1 {
                let c = y * cols + x
                next.append(head[c])
                item.append(Int32(truncatingIfNeeded: index))
                head[c] = Int32(truncatingIfNeeded: next.count - 1)
            }
        }
    }

    /// Calls `body` with every index stored in the cells `r` touches (an index can repeat when its rect
    /// spans several of them) until `body` returns false.
    func forEach(near r: CGRect, _ body: (Int) -> Bool) {
        let s = span(r)
        for y in s.y0...s.y1 {
            for x in s.x0...s.x1 {
                var e = head[y * cols + x]
                while e >= 0 {
                    if !body(Int(item[Int(e)])) { return }
                    e = next[Int(e)]
                }
            }
        }
    }
}
