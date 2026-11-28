import CoreGraphics
import Testing
import SkeyCore
@testable import SkeyPlatform

/// Mouse event construction and the cursor parking rules. Events are created in memory and inspected; nothing is
/// posted and the cursor never moves.
@Suite struct InputMouseControllerTests {
    typealias Edge = MouseController.ScreenEdge

    static let laptop = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    // MARK: parkPoint

    @Test func singleScreenParksOnTheRightEdge() {
        let point = MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [], dockEdge: .bottom)
        #expect(point == CGPoint(x: 1727, y: 558.5))
    }

    @Test func dockEdgeIsSkipped() {
        #expect(MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [], dockEdge: .right)
                == CGPoint(x: 864, y: 1116))
        #expect(MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [], dockEdge: .left)
                == CGPoint(x: 1727, y: 558.5))
    }

    @Test func edgesTouchingAnotherScreenAreSkipped() {
        let right = CGRect(x: 1728, y: -200, width: 2560, height: 1440)
        #expect(MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [right], dockEdge: .bottom)
                == CGPoint(x: 1, y: 558.5))
        // Dock on the left as well: no edge left (never the top).
        #expect(MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [right], dockEdge: .left)
                == CGPoint(x: 864, y: 1116))
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        #expect(MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [left, right], dockEdge: .bottom)
                == nil)
    }

    @Test func screenBelowBlocksTheBottomEdge() {
        let below = CGRect(x: 200, y: 1117, width: 1920, height: 1080)
        #expect(MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [below], dockEdge: .right)
                == CGPoint(x: 1, y: 558.5))
        // Seen from the lower screen, the laptop above touches its top edge, which is never used anyway.
        #expect(MouseController.parkPoint(screenFrame: below, otherScreens: [Self.laptop], dockEdge: .bottom)
                == CGPoint(x: 2119, y: 1657))
    }

    @Test func screensMeetingAtACornerDoNotTouch() {
        let diagonal = CGRect(x: 1728, y: 1117, width: 1920, height: 1080)
        #expect(MouseController.parkPoint(screenFrame: Self.laptop, otherScreens: [diagonal], dockEdge: .bottom)
                == CGPoint(x: 1727, y: 558.5))
        #expect(!MouseController.touches(diagonal, Self.laptop, along: .right))
        #expect(!MouseController.touches(diagonal, Self.laptop, along: .bottom))
    }

    @Test func secondaryScreenWithNegativeOrigin() {
        let external = CGRect(x: -2560, y: -400, width: 2560, height: 1440)
        // The laptop touches its right edge.
        #expect(MouseController.parkPoint(screenFrame: external, otherScreens: [Self.laptop], dockEdge: .bottom)
                == CGPoint(x: -2559, y: 320))
    }

    @Test func touchesAllowsRoundingSlack() {
        let almost = CGRect(x: 1728.5, y: 0, width: 100, height: 100)
        #expect(MouseController.touches(almost, Self.laptop, along: .right))
        let gap = CGRect(x: 1740, y: 0, width: 100, height: 100)
        #expect(!MouseController.touches(gap, Self.laptop, along: .right))
        let above = CGRect(x: 100, y: -900, width: 1600, height: 900)
        #expect(MouseController.touches(above, Self.laptop, along: .top))
        #expect(!MouseController.touches(above, Self.laptop, along: .bottom))
    }

    @Test func degenerateScreensDoNotPark() {
        #expect(MouseController.parkPoint(screenFrame: .zero, otherScreens: [], dockEdge: .bottom) == nil)
        #expect(MouseController.parkPoint(screenFrame: CGRect(x: 0, y: 0, width: 2, height: 900), otherScreens: [],
                                          dockEdge: .bottom) == nil)
    }

    @Test func parkingNeverUsesTheTopEdge() {
        #expect(!MouseController.parkEdgeOrder.contains(.top))
        #expect(MouseController.parkEdgeOrder == [.right, .bottom, .left])
    }

    @Test func dockOrientation() {
        #expect(MouseController.dockEdge(orientation: nil) == .bottom)
        #expect(MouseController.dockEdge(orientation: "bottom") == .bottom)
        #expect(MouseController.dockEdge(orientation: "left") == .left)
        #expect(MouseController.dockEdge(orientation: "right") == .right)
        #expect(MouseController.dockEdge(orientation: "weird") == .bottom)
        // Reading the real preference is read-only and always gives an edge the parker can skip.
        #expect(Edge.allCases.contains(MouseController.dockEdge()))
    }

    // MARK: event numbers, click state, deltas

    @Test func eventNumbersCountUpAndWrap() {
        let first = MouseController.firstEventNumber
        #expect(MouseController.eventNumber(after: first) == first + 1)
        #expect(MouseController.eventNumber(after: Int64(Int32.max)) == first)
        #expect(MouseController.eventNumber(after: 0) == first)
    }

    @Test func clickPairsShareAnEventNumber() throws {
        let mouse = MouseController()
        let events = mouse.clickEvents(at: CGPoint(x: 10, y: 20), button: .left, count: 2, modifiers: [.command])
        #expect(events.map(\.type) == [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        let numbers = events.map { $0.getIntegerValueField(.mouseEventNumber) }
        #expect(numbers[1] == numbers[2])
        #expect(numbers[3] == numbers[4])
        #expect(numbers[1] != numbers[3])
        #expect(numbers[1] >= MouseController.firstEventNumber)
        #expect(events.dropFirst().map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2])
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == SyntheticEventMarker.value })
        #expect(events.allSatisfy { $0.flags.contains(.maskCommand) })
    }

    @Test func otherButtonsUseTheirButtonNumbers() {
        let mouse = MouseController()
        let events = mouse.clickEvents(at: .zero, button: .back, count: 1, modifiers: [])
        #expect(events.map(\.type) == [.mouseMoved, .otherMouseDown, .otherMouseUp])
        #expect(events.dropFirst().map { $0.getIntegerValueField(.mouseEventButtonNumber) } == [3, 3])
    }

    @Test func draggedEventsCarryNumberClickStateAndDelta() throws {
        let mouse = MouseController()
        let event = try #require(mouse.mouseEvent(.leftMouseDragged, at: CGPoint(x: 100, y: 50), button: .left,
                                                  flags: [.maskShift], clickState: 2, eventNumber: 32_123,
                                                  delta: CGVector(dx: 3.5, dy: -2)))
        #expect(event.type == .leftMouseDragged)
        #expect(event.location == CGPoint(x: 100, y: 50))
        #expect(event.getIntegerValueField(.mouseEventNumber) == 32_123)
        #expect(event.getIntegerValueField(.mouseEventClickState) == 2)
        #expect(event.getIntegerValueField(.mouseEventButtonNumber) == 0)
        // Integer fields: rounded (free mode carries the fractions, see `wholeDelta`).
        #expect(event.getIntegerValueField(.mouseEventDeltaX) == 4)
        #expect(event.getIntegerValueField(.mouseEventDeltaY) == -2)
        #expect(event.flags.contains(.maskShift))
    }

    @Test func movedEventsLeaveTheNumberAlone() throws {
        let mouse = MouseController()
        let event = try #require(mouse.mouseEvent(.mouseMoved, at: .zero, button: .left, flags: [], clickState: 0))
        #expect(event.getIntegerValueField(.mouseEventNumber) == 0)
        #expect(event.getIntegerValueField(.mouseEventDeltaX) == 0)
    }

    @Test func fractionalDeltasAddUpOverEvents() {
        var remainder = CGVector.zero
        var sum = CGVector.zero
        for _ in 0..<10 {
            let step = MouseController.wholeDelta(CGVector(dx: 0.3, dy: -0.25), remainder: &remainder)
            #expect(step.dx == step.dx.rounded() && step.dy == step.dy.rounded())
            sum.dx += step.dx
            sum.dy += step.dy
        }
        #expect(abs(sum.dx + remainder.dx - 3) < 1e-9)
        #expect(abs(sum.dy + remainder.dy + 2.5) < 1e-9)
        #expect(abs(remainder.dx) <= 0.5 && abs(remainder.dy) <= 0.5)
        var reset = CGVector(dx: 0.4, dy: 0)
        #expect(MouseController.wholeDelta(CGVector(dx: CGFloat.infinity, dy: 0), remainder: &reset) == .zero)
        #expect(reset == .zero)
        #expect(MouseController.deltaFieldValue(1e12) == 100_000)
    }

    @Test func dragStepCountIsBounded() {
        #expect(MouseController.dragStepCount(duration: 0.15) == 9)
        #expect(MouseController.dragStepCount(duration: 0.05) == 8)
        #expect(MouseController.dragStepCount(duration: 0) == 8)
        #expect(MouseController.dragStepCount(duration: -1) == 8)
        #expect(MouseController.dragStepCount(duration: .nan) == 8)
        #expect(MouseController.dragStepCount(duration: .infinity) == 8)
        // A hand-edited config: at most `maxDragDuration` (no overflow, no button held for minutes).
        let maxSteps = Int(MouseController.maxDragDuration * 60)
        #expect(MouseController.dragStepCount(duration: 600) == maxSteps)
        #expect(MouseController.dragStepCount(duration: 1e300) == maxSteps)
        #expect(MouseController.dragStepCount(duration: Double.greatestFiniteMagnitude) == maxSteps)
    }

    @Test func nonFiniteDeltasAreIgnored() throws {
        let mouse = MouseController()
        let event = try #require(mouse.mouseEvent(.mouseMoved, at: .zero, button: .left, flags: [], clickState: 0,
                                                  delta: CGVector(dx: CGFloat.nan, dy: 1)))
        #expect(event.getIntegerValueField(.mouseEventDeltaX) == 0)
    }
}
