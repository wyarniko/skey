import AppKit
import Testing
import SkeyCore
@testable import SkeyOverlay

// Pure layout logic of the v0.2 overlay content (window switcher, search bar, cursor indicator, emphasized hint
// labels) plus offscreen snapshot smoke tests. Nothing here orders a window in or posts events.

private func overlaps(_ a: CGRect, _ b: CGRect, gap: CGFloat = 0) -> Bool {
    a.minX - gap < b.maxX && b.minX < a.maxX + gap && a.minY - gap < b.maxY && b.minY < a.maxY + gap
}

@Suite("WindowLabelLayout")
struct WindowLabelLayoutTests {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func trivialInputs() {
        #expect(WindowLabelLayout.resolve(preferred: [], frames: [], bounds: bounds).isEmpty)
        let one = [CGRect(x: 10, y: 10, width: 100, height: 60)]
        #expect(WindowLabelLayout.resolve(preferred: one, frames: one, bounds: bounds) == one)
    }

    @Test func separateCardsStay() {
        let cards = [CGRect(x: 10, y: 10, width: 100, height: 60), CGRect(x: 300, y: 300, width: 100, height: 60)]
        #expect(WindowLabelLayout.resolve(preferred: cards, frames: cards, bounds: bounds) == cards)
    }

    @Test func collidingCardMovesFrontKeepsSpot() {
        let a = CGRect(x: 400, y: 300, width: 160, height: 80)
        let b = CGRect(x: 420, y: 310, width: 160, height: 80)
        let frames = [CGRect(x: 200, y: 100, width: 600, height: 500), CGRect(x: 250, y: 150, width: 500, height: 400)]
        let result = WindowLabelLayout.resolve(preferred: [a, b], frames: frames, bounds: bounds)
        #expect(result[0] == a)
        #expect(!overlaps(result[0], result[1], gap: WindowLabelLayout.defaultGap - 0.01))
        #expect(bounds.contains(result[1]))
        #expect(result[1].size == b.size)
        // Still on its own window.
        #expect(frames[1].contains(CGPoint(x: result[1].midX, y: result[1].midY)))
        // Deterministic.
        #expect(WindowLabelLayout.resolve(preferred: [a, b], frames: frames, bounds: bounds) == result)
    }

    @Test func manyIdenticalCardsAllSeparated() {
        let card = CGRect(x: 450, y: 370, width: 120, height: 60)
        let preferred = [CGRect](repeating: card, count: 12)
        let frames = [CGRect](repeating: bounds, count: 12)
        let result = WindowLabelLayout.resolve(preferred: preferred, frames: frames, bounds: bounds)
        for i in result.indices {
            #expect(bounds.contains(result[i]))
            for j in result.indices where j > i {
                #expect(!overlaps(result[i], result[j]), "cards \(i) and \(j)")
            }
        }
    }

    @Test func noRoomKeepsPreferred() {
        let tight = CGRect(x: 0, y: 0, width: 120, height: 60)
        let card = CGRect(x: 0, y: 0, width: 120, height: 60)
        let result = WindowLabelLayout.resolve(preferred: [card, card], frames: [tight, tight], bounds: tight)
        #expect(result == [card, card])
    }
}

@Suite("WindowCardGeometry")
struct WindowCardGeometryTests {
    let style = WindowLabelStyle(fontSize: 18)

    @Test func styleClampsFontSize() {
        #expect(WindowLabelStyle(fontSize: 2).fontSize == 10)
        #expect(WindowLabelStyle(fontSize: 400).fontSize == 48)
        #expect(WindowLabelStyle(fontSize: .nan).fontSize == WindowLabelStyle.defaultFontSize)
        #expect(WindowLabelStyle(fontSize: 36).scale == 2)
    }

    @Test func compactWithoutIcon() {
        let g = WindowCardGeometry.make(letterWidth: 4, nameWidth: 80, titleWidth: 120, hasIcon: false,
                                        showTitles: false, style: style)
        #expect(g.icon == nil && g.name == nil && g.title == nil)
        // A single narrow letter still gets a square key cap.
        #expect(g.keycap.width == style.keycapHeight)
        #expect(g.size == CGSize(width: g.keycap.width + 2 * style.compactPadding,
                                 height: style.keycapHeight + 2 * style.compactPadding))
    }

    @Test func compactWithIcon() throws {
        let g = WindowCardGeometry.make(letterWidth: 30, nameWidth: 0, titleWidth: 0, hasIcon: true,
                                        showTitles: true, style: style)
        let icon = try #require(g.icon)
        #expect(icon.maxX <= g.keycap.minX)
        #expect(abs(icon.midY - g.keycap.midY) < 0.5)
        #expect(g.size.width == g.keycap.maxX + style.compactPadding)
    }

    @Test func titledCardStacksRows() throws {
        let g = WindowCardGeometry.make(letterWidth: 12, nameWidth: 60, titleWidth: 900, hasIcon: true,
                                        showTitles: true, style: style)
        let name = try #require(g.name)
        let title = try #require(g.title)
        let icon = try #require(g.icon)
        #expect(name.minY >= g.keycap.maxY)
        #expect(title.minY >= name.maxY)
        #expect(title.width == style.maxTextWidth)
        #expect(icon.maxX <= name.minX)
        #expect(abs(g.keycap.midX - g.size.width / 2) <= 0.5)
        let bounds = CGRect(origin: .zero, size: g.size)
        for part in [g.keycap, name, title, icon] { #expect(bounds.contains(part)) }
    }

    @Test func titleOnly() throws {
        let g = WindowCardGeometry.make(letterWidth: 12, nameWidth: 0, titleWidth: 50, hasIcon: true,
                                        showTitles: true, style: style)
        #expect(g.name == nil)
        #expect(g.icon == nil) // the icon sits in the name row
        let title = try #require(g.title)
        #expect(title.minY >= g.keycap.maxY + style.rowGap)
    }
}

@Suite("Window card text")
struct WindowCardTextTests {
    @Test func singleLine() {
        #expect(WindowOverlayView.singleLine("  a\n\tb   c  ", limit: 40) == "a b c")
        #expect(WindowOverlayView.singleLine("abcdefghij", limit: 5) == "abcd…")
        #expect(WindowOverlayView.singleLine("abcde", limit: 5) == "abcde")
        #expect(WindowOverlayView.singleLine("", limit: 5) == "")
    }

    @Test func titleStartingWithAppNameReplacesIt() {
        #expect(WindowOverlayView.textLines(appName: "Desktop", title: "Desktop 1") == ("Desktop 1", ""))
        #expect(WindowOverlayView.textLines(appName: "Safari", title: "GitHub") == ("Safari", "GitHub"))
        #expect(WindowOverlayView.textLines(appName: "Finder", title: "") == ("Finder", ""))
        #expect(WindowOverlayView.textLines(appName: "", title: "Untitled") == ("", "Untitled"))
        #expect(WindowOverlayView.textLines(appName: "Notes", title: "notes") == ("notes", ""))
        #expect(WindowOverlayView.textLines(appName: "Mail", title: "Mail — Inbox") == ("Mail — Inbox", ""))
        #expect(WindowOverlayView.textLines(appName: "Desktop", title: "desktop 2") == ("desktop 2", ""))
        #expect(WindowOverlayView.textLines(appName: "Code", title: "Code: skey") == ("Code: skey", ""))
    }

    @Test func titleSharingOnlyTheFirstLettersKeepsTheName() {
        #expect(WindowOverlayView.textLines(appName: "Arc", title: "Archive.org — Wayback Machine")
            == ("Arc", "Archive.org — Wayback Machine"))
        #expect(WindowOverlayView.textLines(appName: "Mail", title: "Mailbox — 3 unread") == ("Mail", "Mailbox — 3 unread"))
        #expect(WindowOverlayView.textLines(appName: "Desktop", title: "Desktop2") == ("Desktop", "Desktop2"))
        #expect(WindowOverlayView.textLines(appName: "Notes", title: "Notesbook") == ("Notes", "Notesbook"))
    }

    @Test func startsWithWord() {
        #expect(WindowOverlayView.startsWithWord("Desktop 1", "desktop"))
        #expect(WindowOverlayView.startsWithWord("Safari", "Safari"))
        #expect(WindowOverlayView.startsWithWord("Safari—Start", "Safari"))
        #expect(!WindowOverlayView.startsWithWord("Archive", "Arc"))
        #expect(!WindowOverlayView.startsWithWord("Desktop2", "Desktop"))
        #expect(!WindowOverlayView.startsWithWord("My Mail", "Mail"))
        #expect(!WindowOverlayView.startsWithWord("Ma", "Mail"))
    }
}

@Suite("WindowOutlineClip")
struct WindowOutlineClipTests {
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)

    @Test func noFronts() {
        #expect(WindowOutlineClip.visibleRegion(bounds: bounds, fronts: []) == [bounds])
    }

    @Test func fullyCovered() {
        #expect(WindowOutlineClip.visibleRegion(bounds: bounds, fronts: [bounds.insetBy(dx: -5, dy: -5)]) == [])
    }

    @Test func partialCoverIsExact() throws {
        let fronts = [CGRect(x: 20, y: 10, width: 30, height: 30), CGRect(x: 40, y: 30, width: 80, height: 20)]
        let pieces = try #require(WindowOutlineClip.visibleRegion(bounds: bounds, fronts: fronts))
        for p in pieces {
            #expect(bounds.contains(p))
            for f in fronts { #expect(p.intersection(f).isNull || p.intersection(f).width * p.intersection(f).height == 0) }
        }
        for (i, a) in pieces.enumerated() {
            for b in pieces[(i + 1)...] {
                let r = a.intersection(b)
                #expect(r.isNull || r.width * r.height == 0)
            }
        }
        // Visible area = bounds − union(fronts ∩ bounds): 8000 − (900 + 60×20 − 10×10 overlap).
        let area = pieces.reduce(0) { $0 + $1.width * $1.height }
        #expect(abs(area - (8000 - (900 + 1200 - 100))) < 0.001)
    }

    @Test func subtractDisjoint() {
        let a = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(WindowOutlineClip.subtract(CGRect(x: 20, y: 20, width: 5, height: 5), from: a) == [a])
    }
}

@Suite("SearchBarLayout")
struct SearchBarLayoutTests {
    let visible = CGRect(x: 0, y: 25, width: 1512, height: 957)

    @Test func sizes() {
        #expect(SearchBarLayout.barSize(visible: visible) == CGSize(width: SearchBarLayout.maxWidth,
                                                                     height: SearchBarLayout.height))
        let narrow = CGRect(x: 0, y: 0, width: 500, height: 400)
        #expect(SearchBarLayout.barSize(visible: narrow).width == 500 - 2 * SearchBarLayout.sideMargin)
        let tiny = CGRect(x: 0, y: 0, width: 200, height: 100)
        #expect(SearchBarLayout.barSize(visible: tiny).width == 184)
    }

    @Test func topAndBottomRects() {
        let size = SearchBarLayout.barSize(visible: visible)
        let top = SearchBarLayout.barRect(size: size, visible: visible, placement: .top)
        #expect(abs(top.midX - visible.midX) <= 0.5)
        #expect(top.minY == visible.minY + (visible.height * SearchBarLayout.topFraction).rounded())
        let bottom = SearchBarLayout.barRect(size: size, visible: visible, placement: .bottom)
        #expect(bottom.maxY <= visible.maxY - SearchBarLayout.minBottomClearance)
        #expect(bottom.minY > top.maxY)
        // Secondary screen to the left, below the primary.
        let other = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let r = SearchBarLayout.barRect(size: size, visible: other, placement: .top)
        #expect(other.contains(r))
    }

    @Test func placementRules() {
        let size = SearchBarLayout.barSize(visible: visible)
        let top = SearchBarLayout.barRect(size: size, visible: visible, placement: .top)
        let bottom = SearchBarLayout.barRect(size: size, visible: visible, placement: .bottom)
        let underTop = CGRect(x: top.midX - 30, y: top.midY - 10, width: 60, height: 20)
        let underBottom = CGRect(x: bottom.midX - 30, y: bottom.midY - 10, width: 60, height: 20)
        let elsewhere = CGRect(x: 10, y: 500, width: 60, height: 20)
        func place(_ anchors: [CGRect], focused: CGRect? = nil, _ current: SearchBarLayout.Placement = .top)
            -> SearchBarLayout.Placement {
            SearchBarLayout.placement(barSize: size, visible: visible, avoiding: anchors, focused: focused,
                                      current: current)
        }
        #expect(place([]) == .top)
        #expect(place([elsewhere]) == .top)
        #expect(place([underTop]) == .bottom)
        #expect(place([underTop, underBottom]) == .top)
        #expect(place([underTop, underBottom], focused: underTop) == .bottom)
        #expect(place([underTop, underBottom], focused: underBottom) == .top)
        // Sticky: once at the bottom it stays while the bottom spot is clear.
        #expect(place([elsewhere], .bottom) == .bottom)
        #expect(place([underBottom], .bottom) == .top)
        // A label just next to the bar counts (pills stick out of their element).
        let near = CGRect(x: top.minX - 6, y: top.minY - 6, width: 4, height: 4)
        #expect(place([near]) == .bottom)
    }

    @Test func avoidedAnchorsFollowTypedPrefixAndScreen() {
        let hints = HintOverlayState(labels: [
            HintLabelModel(label: "a", anchor: CGRect(x: 10, y: 100, width: 50, height: 20)),
            HintLabelModel(label: "sd", anchor: CGRect(x: 10, y: 200, width: 50, height: 20), emphasized: true),
            HintLabelModel(label: "sf", anchor: CGRect(x: 3000, y: 200, width: 50, height: 20)),
        ], typed: "S")
        let result = SearchBarLayout.avoidedAnchors(hints, in: visible)
        #expect(result.anchors == [CGRect(x: 10, y: 200, width: 50, height: 20)])
        #expect(result.focused == CGRect(x: 10, y: 200, width: 50, height: 20))
    }
}

@Suite("SearchBarText")
struct SearchBarTextTests {
    @Test func counter() {
        #expect(SearchBarText.counter(query: "", matchCount: 5, focusedIndex: 0) == nil)
        #expect(SearchBarText.counter(query: "   ", matchCount: 0, focusedIndex: nil) == nil)
        #expect(SearchBarText.counter(query: "x", matchCount: 0, focusedIndex: nil) == "No matches")
        #expect(SearchBarText.counter(query: "x", matchCount: -3, focusedIndex: nil) == "No matches")
        #expect(SearchBarText.counter(query: "sa", matchCount: 12, focusedIndex: 2) == "3 of 12")
        #expect(SearchBarText.counter(query: "sa", matchCount: 12, focusedIndex: nil) == "12 matches")
        #expect(SearchBarText.counter(query: "sa", matchCount: 1, focusedIndex: nil) == "1 match")
        #expect(SearchBarText.counter(query: "sa", matchCount: 3, focusedIndex: 7) == "3 matches")
    }
}

@Suite("CursorIndicatorLayout")
struct CursorIndicatorLayoutTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test func belowRightByDefault() {
        let c = CursorIndicatorLayout.center(cursor: CGPoint(x: 100, y: 100), screen: screen)
        #expect(c == CGPoint(x: 100 + CursorIndicatorLayout.offset.dx, y: 100 + CursorIndicatorLayout.offset.dy))
        #expect(CursorIndicatorLayout.center(cursor: CGPoint(x: 1500, y: 970), screen: nil).x > 1500)
    }

    @Test func flipsNearRightAndBottomEdges() {
        let right = CursorIndicatorLayout.center(cursor: CGPoint(x: 1505, y: 100), screen: screen)
        #expect(right.x == 1505 + CursorIndicatorLayout.flippedOffset.dx)
        #expect(right.y == 100 + CursorIndicatorLayout.offset.dy)
        let bottom = CursorIndicatorLayout.center(cursor: CGPoint(x: 100, y: 975), screen: screen)
        #expect(bottom.x == 100 + CursorIndicatorLayout.offset.dx)
        #expect(bottom.y == 975 + CursorIndicatorLayout.flippedOffset.dy)
        // The shape (not the view's shadow margin) stays on the cursor's screen.
        func shape(_ c: CGPoint) -> CGRect {
            let e = CursorIndicatorLayout.extent
            return CGRect(x: c.x - e, y: c.y - e, width: 2 * e, height: 2 * e)
        }
        let corner = CursorIndicatorLayout.center(cursor: CGPoint(x: 1511, y: 981), screen: screen)
        #expect(screen.contains(shape(corner)))
        // Screens left of / above the primary have negative coordinates.
        let left = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let c = CursorIndicatorLayout.center(cursor: CGPoint(x: -2, y: 870), screen: left)
        #expect(left.contains(shape(c)))
        #expect(c == CGPoint(x: -2 + CursorIndicatorLayout.flippedOffset.dx, y: 870 + CursorIndicatorLayout.flippedOffset.dy))
    }

    @Test func pointerSizeScalesOffset() {
        let c = CursorIndicatorLayout.center(cursor: .zero, screen: screen, cursorScale: 2)
        #expect(c == CGPoint(x: 2 * CursorIndicatorLayout.offset.dx, y: 2 * CursorIndicatorLayout.offset.dy))
        let clamped = CursorIndicatorLayout.center(cursor: .zero, screen: screen, cursorScale: 40)
        #expect(clamped.x == 4 * CursorIndicatorLayout.offset.dx)
        #expect(CursorIndicatorLayout.center(cursor: .zero, screen: screen, cursorScale: .nan)
            == CursorIndicatorLayout.center(cursor: .zero, screen: screen))
        let scale = CursorIndicatorLayout.systemCursorScale()
        #expect(scale >= 1 && scale <= 4)
    }

    @Test func frameIsWholePoints() {
        let f = CursorIndicatorLayout.frame(cursor: CGPoint(x: 10.3, y: 20.7), screen: screen)
        #expect(f.size == CursorIndicatorLayout.viewSize)
        #expect(f.minX == f.minX.rounded() && f.minY == f.minY.rounded())
    }
}

/// What a fake pointer-size read saw; it runs on the cache's utility queue.
private final class ScaleReads: @unchecked Sendable {
    private let lock = NSLock()
    private var onMain: [Bool] = []

    func add(onMain value: Bool) {
        lock.lock(); defer { lock.unlock() }
        onMain.append(value)
    }

    var all: [Bool] {
        lock.lock(); defer { lock.unlock() }
        return onMain
    }
}

@Suite("CursorScaleCache")
@MainActor
struct CursorScaleCacheTests {
    private func refreshed(_ cache: CursorScaleCache) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in cache.refresh { done.resume() } }
    }

    @Test func readsOffTheMainThreadAndStoresOnIt() async {
        let reads = ScaleReads()
        let cache = CursorScaleCache(read: {
            reads.add(onMain: Thread.isMainThread)
            return 2.5
        })
        #expect(cache.value == 1)
        await refreshed(cache)
        #expect(cache.value == 2.5)
        #expect(reads.all == [false])
    }

    @Test func refreshNeverWaitsForTheReadAndFoldsCalls() async {
        let reads = ScaleReads()
        let gate = DispatchSemaphore(value: 0)
        let cache = CursorScaleCache(read: {
            gate.wait()
            reads.add(onMain: Thread.isMainThread)
            return 3
        })
        // The read is blocked, yet refresh returns: the event tap's path never waits for a preferences read.
        let finished = ScaleReads()
        cache.refresh { finished.add(onMain: Thread.isMainThread) }
        cache.refresh()
        cache.refresh()
        #expect(cache.value == 1)
        #expect(reads.all.isEmpty)
        gate.signal()
        gate.signal()
        await refreshed(cache)
        // The blocked read, then a single one for the three calls made while it ran.
        #expect(reads.all == [false, false])
        #expect(finished.all == [true])
        #expect(cache.value == 3)
    }

    @Test func outOfRangeReadsAreClamped() async {
        let huge = CursorScaleCache(read: { 40 })
        await refreshed(huge)
        #expect(huge.value == 4)
        let nan = CursorScaleCache(read: { .nan })
        await refreshed(nan)
        #expect(nan.value == 1)
        let small = CursorScaleCache(read: { 0.2 })
        await refreshed(small)
        #expect(small.value == 1)
    }
}

@Suite("Window screen assignment")
struct WindowScreenAssignmentTests {
    let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 800, height: 600)]

    func item(_ label: String, frame: CGRect, anchor: CGPoint) -> WindowLabelModel {
        WindowLabelModel(label: label, frame: frame, anchor: anchor, appName: "App", title: "")
    }

    @Test func anchorScreenThenOverlap() {
        let a = item("a", frame: CGRect(x: 900, y: 100, width: 400, height: 300), anchor: CGPoint(x: 1100, y: 250))
        #expect(OverlayLayout.screenIndex(forWindow: a, frames: screens) == 1)
        let b = item("b", frame: CGRect(x: 100, y: 700, width: 400, height: 300), anchor: CGPoint(x: 300, y: 900))
        #expect(OverlayLayout.screenIndex(forWindow: b, frames: screens) == 0)
        let c = item("c", frame: CGRect(x: 5000, y: 0, width: 100, height: 100), anchor: CGPoint(x: 5050, y: 50))
        #expect(OverlayLayout.screenIndex(forWindow: c, frames: screens) == nil)
    }

    @Test func bucketsAndVisibility() {
        let items = [
            item("a", frame: CGRect(x: 100, y: 100, width: 400, height: 300), anchor: CGPoint(x: 300, y: 250)),
            item("sd", frame: CGRect(x: 900, y: 100, width: 400, height: 300), anchor: CGPoint(x: 1100, y: 250)),
        ]
        let state = WindowOverlayState(items: items)
        let buckets = OverlayLayout.windowBuckets(state, frames: screens)
        #expect(buckets == [[0], [1]])
        var typed = state
        typed.typed = "S"
        // Screen 0 still draws the outline of "sd" (its frame crosses onto it), screen 1 its card.
        #expect(OverlayLayout.screenShowsWindows(typed, frame: screens[0], labelIndices: buckets[0]))
        #expect(OverlayLayout.screenShowsWindows(typed, frame: screens[1], labelIndices: buckets[1]))
        typed.typed = "x"
        #expect(!OverlayLayout.screenShowsWindows(typed, frame: screens[0], labelIndices: buckets[0]))
    }
}

@Suite("Overlay v0.2 snapshots")
@MainActor
struct OverlaySnapshotV02Tests {
    let screen = CGRect(x: 0, y: 0, width: 900, height: 600)

    func windows(_ count: Int) -> WindowOverlayState {
        let labels = LabelGenerator.labels(count: count, alphabet: WindowsConfig().normalizedAlphabet)
        var items: [WindowLabelModel] = []
        for i in 0..<count {
            let offset = CGFloat(i)
            let frame = CGRect(x: 50 + offset * 7, y: 40 + offset * 5, width: 500, height: 400)
            items.append(WindowLabelModel(label: labels[i], frame: frame, anchor: CGPoint(x: 300, y: 240),
                                          covered: i % 3 == 2, appName: "App \(i)", title: "Window \(i)"))
        }
        return WindowOverlayState(items: items)
    }

    @Test func windowsPNGAndCardLayout() throws {
        let state = windows(14)
        let data = try #require(OverlaySnapshot.png(windows: state, screenFrame: screen))
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.size == screen.size)
        let frames = OverlaySnapshot.windowCardFrames(state, screenFrame: screen).compactMap { $0 }
        #expect(frames.count == 14)
        for (i, a) in frames.enumerated() {
            #expect(screen.contains(a))
            for b in frames[(i + 1)...] { #expect(!overlaps(a, b)) }
        }
        var typed = state
        typed.typed = "a"
        let visible = OverlaySnapshot.windowCardFrames(typed, screenFrame: screen).compactMap { $0 }
        #expect(visible.count == state.items.filter { $0.label.hasPrefix("a") }.count)
        // Typing keeps the layout: the remaining cards stay where they were.
        let all = OverlaySnapshot.windowCardFrames(state, screenFrame: screen)
        let some = OverlaySnapshot.windowCardFrames(typed, screenFrame: screen)
        for i in state.items.indices where some[i] != nil { #expect(some[i] == all[i]) }
    }

    @Test func windowCardsOnOtherScreenAreLeftOut() {
        let state = WindowOverlayState(items: [
            WindowLabelModel(label: "a", frame: CGRect(x: 1000, y: 0, width: 300, height: 300),
                             anchor: CGPoint(x: 1150, y: 150), appName: "X", title: ""),
        ])
        #expect(OverlaySnapshot.windowCardFrames(state, screenFrame: screen) == [nil])
        #expect(OverlaySnapshot.png(windows: state, screenFrame: screen) != nil)
    }

    @Test func searchPNGAndBarFrame() throws {
        let hints = HintOverlayState(labels: [
            HintLabelModel(label: "a", anchor: CGRect(x: 100, y: 300, width: 80, height: 24), emphasized: true),
            HintLabelModel(label: "s", anchor: CGRect(x: 300, y: 300, width: 80, height: 24)),
        ])
        let bar = SearchBarState(query: "sha", matchCount: 2, focusedIndex: 0, note: "Right click", pending: "´")
        let data = try #require(OverlaySnapshot.png(search: bar, hints: hints, screenFrame: screen))
        #expect(NSBitmapImageRep(data: data)?.size == screen.size)
        let frame = try #require(OverlaySnapshot.searchBarFrame(bar, hints: hints, screenFrame: screen))
        #expect(screen.contains(frame))
        #expect(!hints.labels.contains { $0.anchor.intersects(frame) })
        // A label under the top spot sends the bar down.
        let top = SearchBarLayout.barRect(size: frame.size, visible: CGRect(x: 0, y: 24, width: 900, height: 576),
                                          placement: .top)
        var covered = hints
        covered.labels.append(HintLabelModel(label: "d", anchor: CGRect(x: top.midX, y: top.midY, width: 40, height: 20)))
        let moved = try #require(OverlaySnapshot.searchBarFrame(bar, hints: covered, screenFrame: screen))
        #expect(moved.minY > frame.maxY)
        #expect(OverlaySnapshot.png(search: SearchBarState(query: ""), hints: HintOverlayState(labels: []),
                                    screenFrame: screen) != nil)
    }

    @Test func cursorIndicatorPNGs() throws {
        for style in [CursorIndicatorState.Style.normal, .buttonDown, .scrolling] {
            let data = try #require(OverlaySnapshot.png(cursorIndicator: CursorIndicatorState(cursor: CGPoint(x: 500, y: 400),
                                                                                              style: style)))
            #expect(NSBitmapImageRep(data: data)?.size == CGSize(width: 80, height: 76))
        }
        #expect(OverlaySnapshot.png(cursorIndicator: CursorIndicatorState(cursor: CGPoint(x: CGFloat.nan, y: 0)),
                                    screenFrame: screen, drawBackground: { _ in }) == nil)
    }

    @Test func emphasizedLabelDrawsLastWithSameLayout() {
        let anchors = (0..<6).map { CGRect(x: 40 + $0 * 90, y: 200, width: 80, height: 24) }
        let labels = LabelGenerator.labels(count: anchors.count, alphabet: "asdfjkl")
        var plain = HintOverlayState(labels: zip(labels, anchors).map { HintLabelModel(label: $0, anchor: $1) })
        let plainFrames = OverlaySnapshot.hintPillFrames(plain, screenFrame: screen)
        plain.labels[2].emphasized = true
        #expect(OverlaySnapshot.hintPillFrames(plain, screenFrame: screen) == plainFrames)

        let view = HintOverlayView(frame: CGRect(origin: .zero, size: screen.size))
        view.screenFrame = screen
        view.update(plain)
        #expect(view.pillFrames.last?.source == 2)
        #expect(OverlaySnapshot.png(hints: plain, screenFrame: screen) != nil)
    }

    @Test func emphasizedOutlineStaysOnScreen() {
        let view = CGRect(origin: .zero, size: screen.size)
        let free = CGRect(x: 100, y: 100, width: 80, height: 24)
        #expect(HintStyle.outlineRect(around: free, within: view) == free.insetBy(dx: -2, dy: -2))
        #expect(HintStyle.outlineRect(around: free) == free.insetBy(dx: -2, dy: -2))
        // A menu bar item at the top edge: the outline moves inside so its top side is drawn.
        let menu = CGRect(x: 148, y: 0, width: 44, height: 24)
        let r = HintStyle.outlineRect(around: menu, within: view)
        #expect(r.minY == 2.5)
        #expect(r.minX == menu.minX - 2 && r.maxX == menu.maxX + 2 && r.maxY == menu.maxY + 2)
        // Wholly off the view: left as is (nothing to clip to).
        let off = CGRect(x: -500, y: 10, width: 40, height: 20)
        #expect(HintStyle.outlineRect(around: off, within: view) == off.insetBy(dx: -2, dy: -2))
    }

    @Test func windowViewTypedUpdateKeepsCards() {
        let state = windows(5)
        let view = WindowOverlayView(frame: CGRect(origin: .zero, size: screen.size))
        view.screenFrame = screen
        view.update(state, labelIndices: Array(state.items.indices))
        let before = view.cardFrames.map(\.rect)
        #expect(view.visibleCount == 5)
        var typed = state
        typed.typed = state.items[1].label.uppercased()
        view.update(typed, labelIndices: Array(state.items.indices))
        #expect(view.cardFrames.map(\.rect) == before)
        #expect(view.visibleCount == 1)
        view.clear()
        #expect(view.cardFrames.isEmpty)
    }
}
