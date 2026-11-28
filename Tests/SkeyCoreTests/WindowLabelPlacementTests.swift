import CoreGraphics
import Foundation
import Testing
@testable import SkeyCore

private let laptop = CGRect(x: 0, y: 0, width: 1728, height: 1117)

private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func visible(_ point: CGPoint) -> WindowAnchor { WindowAnchor(point: point, covered: false) }
private func covered(_ point: CGPoint) -> WindowAnchor { WindowAnchor(point: point, covered: true) }

/// Deterministic pseudo-random numbers for property tests.
private struct LCG {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(bound))
    }
}

@Suite("Window label placement")
struct WindowLabelPlacementTests {
    @Test func singleWindowGetsItsCenter() {
        #expect(WindowLabelPlacement.anchors(frames: [r(100, 100, 800, 600)], screens: [laptop])
                == [visible(CGPoint(x: 500, y: 400))])
        #expect(WindowLabelPlacement.anchors(frames: [], screens: [laptop]) == [])
    }

    @Test func partlyOffScreenUsesTheOnScreenPart() {
        #expect(WindowLabelPlacement.anchors(frames: [r(-200, 100, 800, 600)], screens: [laptop])
                == [visible(CGPoint(x: 300, y: 400))])
        #expect(WindowLabelPlacement.anchors(frames: [r(1500, 1000, 500, 500)], screens: [laptop])
                == [visible(CGPoint(x: 1614, y: 1058.5))])
    }

    @Test func entirelyOffScreenIsCoveredAndClampedOntoTheNearestScreen() {
        #expect(WindowLabelPlacement.anchors(frames: [r(2000, 100, 400, 300)], screens: [laptop])
                == [covered(CGPoint(x: 1727, y: 250))])
        let screens = [laptop, r(-1920, -200, 1920, 1080)]
        #expect(WindowLabelPlacement.anchors(frames: [r(-2500, 2000, 100, 100)], screens: screens)
                == [covered(CGPoint(x: -1920, y: 879))])
    }

    @Test func coveredPartIsSubtracted() {
        let frames = [r(0, 0, 500, 1000), r(0, 0, 1000, 1000)]
        #expect(WindowLabelPlacement.anchors(frames: frames, screens: [laptop])
                == [visible(CGPoint(x: 250, y: 500)), visible(CGPoint(x: 750, y: 500))])
    }

    @Test func fullyCoveredWindowIsCoveredAtItsCenter() {
        let frames = [laptop, r(100, 100, 400, 300)]
        #expect(WindowLabelPlacement.anchors(frames: frames, screens: [laptop])
                == [visible(CGPoint(x: 864, y: 558.5)), covered(CGPoint(x: 300, y: 250))])
        // Partly off screen and covered: the center of the on-screen part.
        let offset = [laptop, r(-300, 100, 400, 300)]
        #expect(WindowLabelPlacement.anchors(frames: offset, screens: [laptop])[1] == covered(CGPoint(x: 50, y: 250)))
    }

    @Test func holeInTheMiddleUsesTheLargestStrip() {
        // Visible: top 1000×200, bottom 1000×400, left and right 300×1000 → the bottom strip.
        let frames = [r(300, 200, 400, 400), r(0, 0, 1000, 1000)]
        let anchors = WindowLabelPlacement.anchors(frames: frames, screens: [laptop])
        #expect(anchors[1] == visible(CGPoint(x: 500, y: 800)))
    }

    @Test func lShapedVisiblePart() {
        // Visible: bottom 1000×500 (500k) beats the right strip 400×1000 (400k).
        let frames = [r(0, 0, 600, 500), r(0, 0, 1000, 1000)]
        #expect(WindowLabelPlacement.anchors(frames: frames, screens: [laptop])[1] == visible(CGPoint(x: 500, y: 750)))
    }

    @Test func onlyWindowsInFrontCount() {
        let frames = [r(100, 100, 400, 300), r(0, 0, 1000, 1000)]
        let anchors = WindowLabelPlacement.anchors(frames: frames, screens: [laptop])
        #expect(anchors[0] == visible(CGPoint(x: 300, y: 250)))      // the big window behind does not matter
        #expect(anchors[1] == visible(CGPoint(x: 500, y: 700)))      // bottom strip 1000×600
    }

    @Test func equalAreasPreferTheOneNearestTheWindowCenter() {
        // A centered front window leaves four strips: left/right 200×1000 and top/bottom 1000×200 … all equal.
        // The front window is 1 pt right of center, so the left strip (201 wide) is the largest.
        let frames = [r(201, 200, 600, 600), r(0, 0, 1000, 1000)]
        #expect(WindowLabelPlacement.anchors(frames: frames, screens: [laptop])[1]
                == visible(CGPoint(x: 100.5, y: 500)))
        // Exactly equal pieces (left and right of a band): the one nearest to the given point wins.
        let bounds = r(0, 0, 1000, 1000)
        let band = [r(400, 0, 200, 1000)]
        #expect(WindowLabelPlacement.largestRectangle(in: bounds, include: [bounds], exclude: band,
                                                      near: CGPoint(x: 900, y: 500)) == r(600, 0, 400, 1000))
        #expect(WindowLabelPlacement.largestRectangle(in: bounds, include: [bounds], exclude: band,
                                                      near: CGPoint(x: 100, y: 500)) == r(0, 0, 400, 1000))
    }

    @Test func identicalStack() {
        let frame = r(100, 100, 800, 600)
        #expect(WindowLabelPlacement.anchors(frames: [frame, frame, frame], screens: [laptop])
                == [visible(CGPoint(x: 500, y: 400)), covered(CGPoint(x: 500, y: 400)), covered(CGPoint(x: 500, y: 400))])
    }

    @Test func hairlinesDoNotCount() {
        let frames = [r(0, 0, 999.5, 1000), r(0, 0, 1000, 1000)]
        #expect(WindowLabelPlacement.anchors(frames: frames, screens: [laptop])[1].covered)
        let onePoint = [r(0, 0, 999, 1000), r(0, 0, 1000, 1000)]
        #expect(WindowLabelPlacement.anchors(frames: onePoint, screens: [laptop])[1] == visible(CGPoint(x: 999.5, y: 500)))
    }

    @Test func noScreensMeansNoClipping() {
        #expect(WindowLabelPlacement.anchors(frames: [r(-500, -500, 200, 200)], screens: [])
                == [visible(CGPoint(x: -400, y: -400))])
        #expect(WindowLabelPlacement.anchors(frames: [r(-500, -500, 200, 200)], screens: [.zero, .null])
                == [visible(CGPoint(x: -400, y: -400))])
    }

    @Test func degenerateFrames() {
        let anchors = WindowLabelPlacement.anchors(
            frames: [r(100, 100, 0, 50), .null, r(.nan, 0, 10, 10), r(300, 300, -200, -100)], screens: [laptop])
        #expect(anchors[0] == covered(CGPoint(x: 100, y: 125)))
        #expect(anchors[1].covered && anchors[2].covered)
        #expect(anchors[3] == visible(CGPoint(x: 200, y: 250)))      // standardized
    }

    @Test func screensSideBySide() {
        let screens = [r(0, 0, 1000, 800), r(1000, 0, 1000, 800)]
        #expect(WindowLabelPlacement.anchors(frames: [r(500, 100, 1000, 400)], screens: screens)
                == [visible(CGPoint(x: 1000, y: 300))])
    }

    @Test func screensOfDifferentHeights() {
        // The union is an L: 1000×800 across both screens beats B's 500×1100 part.
        let screens = [r(0, 0, 1000, 800), r(1000, 0, 1000, 1200)]
        #expect(WindowLabelPlacement.anchors(frames: [r(500, 0, 1000, 1100)], screens: screens)
                == [visible(CGPoint(x: 1000, y: 400))])
    }

    @Test func gapBetweenScreens() {
        let screens = [r(0, 0, 1000, 800), r(1200, 0, 1000, 800)]
        #expect(WindowLabelPlacement.anchors(frames: [r(850, 100, 400, 200)], screens: screens)
                == [visible(CGPoint(x: 925, y: 200))])
        #expect(WindowLabelPlacement.anchors(frames: [r(1010, 100, 150, 200)], screens: screens)
                == [covered(CGPoint(x: 999, y: 200))])
    }

    @Test func screenAboveThePrimary() {
        let screens = [laptop, r(0, -800, 1000, 800)]
        #expect(WindowLabelPlacement.anchors(frames: [r(100, -300, 400, 600)], screens: screens)
                == [visible(CGPoint(x: 300, y: 0))])
    }

    @Test func mirroredScreensCountOnce() {
        #expect(WindowLabelPlacement.anchors(frames: [r(100, 100, 800, 600)], screens: [laptop, laptop])
                == [visible(CGPoint(x: 500, y: 400))])
    }

    @Test func anchorsAreVisibleAndCoveredMeansNothingIsVisible() {
        // Integer coordinates on a small board, compared with a brute force over unit cells.
        var rng = LCG(state: 7)
        let size = 14
        for _ in 0 ..< 300 {
            func randomRect() -> CGRect {
                let x = rng.next(size), y = rng.next(size)
                return r(CGFloat(x), CGFloat(y), CGFloat(1 + rng.next(size - x)), CGFloat(1 + rng.next(size - y)))
            }
            let screens = (0 ... rng.next(2)).map { _ in randomRect() }
            let frames = (0 ... rng.next(5)).map { _ in randomRect() }
            let anchors = WindowLabelPlacement.anchors(frames: frames, screens: screens)
            #expect(anchors.count == frames.count)
            for (i, frame) in frames.enumerated() {
                func cellVisible(_ x: Int, _ y: Int) -> Bool {
                    let center = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                    return frame.contains(center) && screens.contains { $0.contains(center) }
                        && !frames[..<i].contains { $0.contains(center) }
                }
                // Brute-force largest all-visible rectangle of unit cells.
                var best = 0
                for x0 in 0 ..< size { for y0 in 0 ..< size {
                    var maxWidth = size - x0
                    for y1 in y0 ..< size {
                        var w = 0
                        while w < maxWidth, cellVisible(x0 + w, y1) { w += 1 }
                        maxWidth = w
                        if maxWidth == 0 { break }
                        best = max(best, maxWidth * (y1 - y0 + 1))
                    }
                } }
                let anchor = anchors[i]
                #expect(anchor.covered == (best == 0), "window \(i) \(frame) screens \(screens) front \(frames[..<i])")
                if !anchor.covered {
                    let p = anchor.point
                    #expect(frame.contains(p))
                    #expect(screens.contains { $0.contains(p) })
                    #expect(!frames[..<i].contains { $0.contains(p) })
                    let onScreen = screens.map { $0.intersection(frame) }.filter { !$0.isEmpty }
                    let largest = WindowLabelPlacement.largestRectangle(
                        in: frame, include: onScreen,
                        exclude: frames[..<i].map { $0.intersection(frame) }.filter { !$0.isEmpty },
                        near: CGPoint(x: frame.midX, y: frame.midY))
                    #expect(largest.map { Int(($0.width * $0.height).rounded()) } == best)
                    #expect(largest.map { CGPoint(x: $0.midX, y: $0.midY) } == p)
                } else {
                    #expect(screens.contains { $0.contains(anchor.point) })
                }
            }
        }
    }

    @Test func manyWindowsAreFast() {
        var rng = LCG(state: 99)
        let screens = [laptop, r(1728, -200, 2560, 1440)]
        let frames: [CGRect] = (0 ..< 80).map { _ in
            r(CGFloat(rng.next(3800)) - 200, CGFloat(rng.next(1300)) - 250,
              CGFloat(200 + rng.next(1500)), CGFloat(150 + rng.next(900)))
        }
        let start = Date()
        let anchors = WindowLabelPlacement.anchors(frames: frames, screens: screens)
        let elapsed = Date().timeIntervalSince(start)
        #expect(anchors.count == 80)
        #expect(!anchors[0].covered)
        #expect(elapsed < 1.0, "\(elapsed) s for 80 windows (debug build)")
    }
}
