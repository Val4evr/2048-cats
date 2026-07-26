import XCTest
import CoreGraphics
@testable import Cats2048

/// Tests for the re-anchoring swipe state machine.
///
/// Every case drives the interpreter with a synthetic point stream (the same shape UIKit/SwiftUI
/// would deliver: one `began`, many `changed`, one `ended`) and asserts on the exact sequence of
/// emitted directions.
final class GestureInterpreterTests: XCTestCase {

    // MARK: - Helpers

    private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// Runs a whole stroke and returns every direction it emitted, in order.
    @discardableResult
    private func stroke(
        _ interpreter: inout GestureInterpreter,
        from start: CGPoint,
        through points: [CGPoint],
        allowedRect: CGRect? = nil,
        end: Bool = true
    ) -> [MoveDirection] {
        interpreter.began(at: start, allowedRect: allowedRect)
        var emitted: [MoveDirection] = []
        for p in points {
            if let direction = interpreter.changed(to: p) { emitted.append(direction) }
        }
        if end { interpreter.ended() }
        return emitted
    }

    /// Convenience for a one-off stroke on a default interpreter.
    private func directions(
        from start: CGPoint,
        through points: [CGPoint],
        allowedRect: CGRect? = nil,
        threshold: CGFloat = GestureInterpreter.defaultThreshold
    ) -> [MoveDirection] {
        var interpreter = GestureInterpreter(threshold: threshold)
        return stroke(&interpreter, from: start, through: points, allowedRect: allowedRect)
    }

    /// `count` points walking away from `start` by `step` each update.
    private func ramp(from start: CGPoint, step: CGPoint, count: Int) -> [CGPoint] {
        (1...count).map { i in
            CGPoint(x: start.x + step.x * CGFloat(i), y: start.y + step.y * CGFloat(i))
        }
    }

    /// The board rect used by the "stroke must start on the board" cases.
    private let boardRect = CGRect(x: 20, y: 180, width: 350, height: 350)

    // MARK: - Contract case: right-then-up compound stroke

    func testRightThenUpCompoundStrokeEmitsExactlyRightThenUp() {
        // One continuous finger: 30pt right (commit), then 30pt up (commit).
        let emitted = directions(
            from: pt(120, 300),
            through: [
                pt(130, 300),   // dx 10 — below threshold
                pt(140, 300),   // dx 20 — below threshold
                pt(150, 300),   // dx 30 — commits .right, re-anchors at (150, 300)
                pt(150, 290),   // dy -10
                pt(150, 280),   // dy -20
                pt(150, 270)    // dy -30 — commits .up
            ]
        )
        XCTAssertEqual(emitted, [.right, .up])
    }

    func testCompoundStrokeAroundAllFourSidesEmitsAllFourDirectionsInOrder() {
        let emitted = directions(
            from: pt(200, 300),
            through: [
                pt(220, 300), pt(240, 300),   // right 40 -> .right
                pt(240, 320), pt(240, 340),   // down 40 -> .down
                pt(220, 340), pt(200, 340),   // left 40 -> .left
                pt(200, 320), pt(200, 300)    // up 40 -> .up
            ]
        )
        XCTAssertEqual(emitted, [.right, .down, .left, .up])
    }

    // MARK: - Contract case: wobbling diagonal emits one move, not two

    func testWobblingDiagonalEmitsExactlyOneMove() {
        // Repeated (+6, +5) steps: after six updates the finger has travelled 36pt in x and 30pt in
        // y — BOTH axes are past the 28pt threshold — yet the dominant-axis rule plus re-anchoring
        // must yield a single .right, never a .right AND a .down.
        var interpreter = GestureInterpreter()
        let points = ramp(from: pt(100, 100), step: pt(6, 5), count: 6)

        XCTAssertEqual(points.last, pt(136, 130))
        XCTAssertGreaterThan(abs(points.last!.x - 100), interpreter.threshold)
        XCTAssertGreaterThan(abs(points.last!.y - 100), interpreter.threshold)

        let emitted = stroke(&interpreter, from: pt(100, 100), through: points)
        XCTAssertEqual(emitted, [.right])
    }

    func testWobblingDiagonalTowardUpLeftEmitsExactlyOneMove() {
        // Mirror of the above: dominant axis is vertical because |dy| > |dx|, and -y is up.
        let points = ramp(from: pt(300, 300), step: pt(-5, -6), count: 6)
        XCTAssertEqual(points.last, pt(270, 264))
        XCTAssertEqual(directions(from: pt(300, 300), through: points), [.up])
    }

    func testJitteryStrokeThatOscillatesAcrossTheAnchorEmitsNothing() {
        // Finger shakes around the touch-down point; nothing ever gets far enough.
        let emitted = directions(
            from: pt(200, 400),
            through: [
                pt(210, 405), pt(195, 412), pt(214, 414), pt(188, 392),
                pt(205, 421), pt(220, 386), pt(200, 400)
            ]
        )
        XCTAssertTrue(emitted.isEmpty)
    }

    // MARK: - Contract case: sub-threshold drift emits nothing

    func testSubThresholdDriftEmitsNothing() {
        let emitted = directions(
            from: pt(200, 400),
            through: [
                pt(210, 400),   // dx 10
                pt(228, 400),   // dx 28 — exactly the threshold, strictly-greater rule says no
                pt(172, 400),   // dx -28
                pt(200, 428),   // dy 28
                pt(200, 372),   // dy -28
                pt(214, 414),   // |dx| == |dy| == 14
                pt(227, 399)    // dx 27
            ]
        )
        XCTAssertTrue(emitted.isEmpty, "sub-threshold drift must never commit, got \(emitted)")
    }

    func testThresholdIsStrictlyGreaterThan() {
        var interpreter = GestureInterpreter()
        interpreter.began(at: .zero, allowedRect: nil)
        XCTAssertNil(interpreter.changed(to: pt(28, 0)), "exactly threshold must not commit")
        XCTAssertEqual(interpreter.changed(to: pt(28.5, 0)), .right, "just past threshold commits")
        interpreter.ended()
    }

    func testCustomThresholdIsRespected() {
        XCTAssertEqual(directions(from: .zero, through: [pt(11, 0)], threshold: 10), [.right])
        XCTAssertEqual(directions(from: .zero, through: [pt(10, 0)], threshold: 10), [])
        XCTAssertEqual(directions(from: .zero, through: [pt(99, 0)], threshold: 100), [])
        XCTAssertEqual(directions(from: .zero, through: [pt(101, 0)], threshold: 100), [.right])
    }

    // MARK: - Contract case: strokes starting outside allowedRect are inert forever

    func testStrokeStartingOutsideAllowedRectEmitsNothingEver() {
        // Finger goes down on a button below the board, then drags a long way in every direction —
        // across the board itself — and must stay silent for the whole stroke.
        var interpreter = GestureInterpreter()
        let buttonPoint = pt(200, 600)
        XCTAssertFalse(boardRect.contains(buttonPoint))

        let emitted = stroke(
            &interpreter,
            from: buttonPoint,
            through: [
                pt(200, 500), pt(200, 400), pt(200, 300), pt(200, 200),   // deep into the board
                pt(300, 200), pt(360, 200),                               // right
                pt(60, 200), pt(30, 200),                                 // left
                pt(30, 520), pt(200, 600)                                 // back down
            ],
            allowedRect: boardRect
        )
        XCTAssertTrue(emitted.isEmpty, "a stroke born outside the board must stay inert, got \(emitted)")
    }

    func testInertStrokeDoesNotPoisonTheNextStroke() {
        var interpreter = GestureInterpreter()
        let inert = stroke(
            &interpreter,
            from: pt(200, 600),
            through: [pt(200, 500), pt(200, 400)],
            allowedRect: boardRect
        )
        XCTAssertTrue(inert.isEmpty)

        let live = stroke(
            &interpreter,
            from: pt(200, 300),
            through: [pt(200, 340)],
            allowedRect: boardRect
        )
        XCTAssertEqual(live, [.down])
    }

    func testStrokeStartingInsideAllowedRectMayCommitAfterLeavingIt() {
        // Only the touch-down location is gated; the finger is free to leave the board mid-stroke.
        let emitted = directions(
            from: pt(200, 500),
            through: [pt(200, 620), pt(200, 700)],
            allowedRect: boardRect
        )
        XCTAssertEqual(emitted, [.down, .down])
    }

    func testNilAllowedRectAcceptsStrokesAnywhere() {
        XCTAssertEqual(directions(from: pt(-500, -500), through: [pt(-460, -500)]), [.right])
        XCTAssertEqual(directions(from: pt(9999, 9999), through: [pt(9999, 9959)]), [.up])
    }

    func testAllowedRectUsesContainsSemanticsOnItsEdges() {
        let rect = CGRect(x: 100, y: 100, width: 100, height: 100)
        // Min edges are inside...
        XCTAssertEqual(
            directions(from: pt(100, 100), through: [pt(140, 100)], allowedRect: rect),
            [.right]
        )
        // ...max edges are outside (CGRect.contains is half-open).
        XCTAssertEqual(
            directions(from: pt(200, 200), through: [pt(240, 200)], allowedRect: rect),
            []
        )
    }

    func testEmptyAllowedRectMakesEveryStrokeInert() {
        XCTAssertEqual(directions(from: .zero, through: [pt(80, 0)], allowedRect: .zero), [])
    }

    // MARK: - Contract case: a long straight drag re-commits the same direction

    func testLongStraightDragReCommitsSameDirectionMultipleTimes() {
        // 100pt of travel in 10pt updates: commits fire at 30, 30 and 30 points of displacement
        // measured from each successive anchor, so three moves, all .right.
        let emitted = directions(from: pt(50, 500), through: ramp(from: pt(50, 500), step: pt(10, 0), count: 10))
        XCTAssertEqual(emitted, [.right, .right, .right])
    }

    func testCoarseLongDragCommitsOncePerStepPastThreshold() {
        let emitted = directions(
            from: pt(50, 500),
            through: [pt(80, 500), pt(110, 500), pt(140, 500)]
        )
        XCTAssertEqual(emitted, [.right, .right, .right])
    }

    func testFineGrainedSixtyHertzDragCommitsAtRegularIntervals() {
        // 5pt per frame across 300pt: an anchor is cleared every 30pt -> exactly 10 commits.
        let points = ramp(from: pt(10, 250), step: pt(5, 0), count: 60)
        XCTAssertEqual(points.last, pt(310, 250))
        let emitted = directions(from: pt(10, 250), through: points)
        XCTAssertEqual(emitted.count, 10)
        XCTAssertTrue(emitted.allSatisfy { $0 == .right })
    }

    func testLongVerticalDragReCommitsDown() {
        let emitted = directions(from: pt(200, 100), through: ramp(from: pt(200, 100), step: pt(0, 15), count: 6))
        XCTAssertEqual(emitted, [.down, .down, .down])
    }

    func testSingleHugeJumpCommitsOnlyOnce() {
        // One update that overshoots by 7x the threshold must still be a single move; the leftover
        // distance is discarded by the re-anchor, not queued.
        var interpreter = GestureInterpreter()
        interpreter.began(at: .zero, allowedRect: nil)
        XCTAssertEqual(interpreter.changed(to: pt(200, 0)), .right)
        XCTAssertNil(interpreter.changed(to: pt(200, 0)), "re-anchored: no residual displacement")
        XCTAssertNil(interpreter.changed(to: pt(228, 0)), "28pt from the new anchor is not enough")
        XCTAssertEqual(interpreter.changed(to: pt(231, 0)), .right)
        interpreter.ended()
    }

    // MARK: - Direction mapping

    func testEachAxisMapsToTheExpectedDirection() {
        XCTAssertEqual(directions(from: pt(100, 100), through: [pt(140, 100)]), [.right])
        XCTAssertEqual(directions(from: pt(100, 100), through: [pt(60, 100)]), [.left])
        // Screen coordinates: increasing y is downward.
        XCTAssertEqual(directions(from: pt(100, 100), through: [pt(100, 140)]), [.down])
        XCTAssertEqual(directions(from: pt(100, 100), through: [pt(100, 60)]), [.up])
    }

    func testEqualMagnitudeDiagonalResolvesToHorizontal() {
        XCTAssertEqual(directions(from: .zero, through: [pt(40, 40)]), [.right])
        XCTAssertEqual(directions(from: .zero, through: [pt(40, -40)]), [.right])
        XCTAssertEqual(directions(from: .zero, through: [pt(-40, 40)]), [.left])
        XCTAssertEqual(directions(from: .zero, through: [pt(-40, -40)]), [.left])
    }

    func testDominantAxisWinsWhenOneComponentIsBarelyLarger() {
        XCTAssertEqual(directions(from: .zero, through: [pt(40, 41)]), [.down])
        XCTAssertEqual(directions(from: .zero, through: [pt(41, 40)]), [.right])
        XCTAssertEqual(directions(from: .zero, through: [pt(-40, -41)]), [.up])
    }

    func testDominantAxisIsBelowThresholdEvenThoughDistanceIsNot() {
        // Euclidean distance is ~35pt but neither axis clears 28, so nothing commits.
        XCTAssertEqual(directions(from: .zero, through: [pt(25, 25)]), [])
    }

    // MARK: - Contract case: ended() then a fresh began()

    func testEndedThenNewBeganWorksFresh() {
        var interpreter = GestureInterpreter()

        interpreter.began(at: pt(100, 100), allowedRect: nil)
        XCTAssertEqual(interpreter.changed(to: pt(140, 100)), .right)
        interpreter.ended()

        // Updates after ended() are ignored entirely.
        XCTAssertNil(interpreter.changed(to: pt(300, 100)))
        XCTAssertNil(interpreter.changed(to: pt(140, 400)))
        XCTAssertFalse(interpreter.isTracking)

        // A new stroke starts from a clean anchor: no leaked displacement from the old one.
        interpreter.began(at: pt(140, 100), allowedRect: nil)
        XCTAssertNil(interpreter.changed(to: pt(145, 100)))
        XCTAssertEqual(interpreter.changed(to: pt(145, 140)), .down)
        interpreter.ended()
    }

    func testChangedBeforeAnyBeganEmitsNothing() {
        var interpreter = GestureInterpreter()
        XCTAssertFalse(interpreter.isTracking)
        XCTAssertNil(interpreter.changed(to: pt(500, 500)))
        XCTAssertNil(interpreter.changed(to: pt(-500, -500)))
    }

    func testEndedMidStrokeStopsFurtherCommits() {
        var interpreter = GestureInterpreter()
        interpreter.began(at: .zero, allowedRect: nil)
        XCTAssertNil(interpreter.changed(to: pt(20, 0)))
        interpreter.ended()
        XCTAssertNil(interpreter.changed(to: pt(200, 0)))
    }

    func testBeganMidStrokeResetsTheAnchor() {
        var interpreter = GestureInterpreter()
        interpreter.began(at: .zero, allowedRect: nil)
        XCTAssertNil(interpreter.changed(to: pt(20, 0)))
        interpreter.began(at: pt(20, 0), allowedRect: nil)     // gesture restarted
        XCTAssertNil(interpreter.changed(to: pt(40, 0)), "the pre-restart 20pt must be discarded")
        XCTAssertEqual(interpreter.changed(to: pt(60, 0)), .right)
        interpreter.ended()
    }

    func testAnchorTracksCommitsAndClearsOnEnd() {
        var interpreter = GestureInterpreter()
        XCTAssertNil(interpreter.anchor)
        interpreter.began(at: pt(10, 20), allowedRect: nil)
        XCTAssertEqual(interpreter.anchor, pt(10, 20))
        XCTAssertNil(interpreter.changed(to: pt(20, 20)))
        XCTAssertEqual(interpreter.anchor, pt(10, 20), "a non-committing update must not re-anchor")
        XCTAssertEqual(interpreter.changed(to: pt(60, 20)), .right)
        XCTAssertEqual(interpreter.anchor, pt(60, 20), "a commit re-anchors at the current point")
        interpreter.ended()
        XCTAssertNil(interpreter.anchor)
    }

    // MARK: - Robustness

    func testNonFinitePointsAreIgnoredWithoutBreakingTheStroke() {
        var interpreter = GestureInterpreter()
        interpreter.began(at: pt(100, 100), allowedRect: nil)
        XCTAssertNil(interpreter.changed(to: pt(.nan, 100)))
        XCTAssertNil(interpreter.changed(to: pt(100, .infinity)))
        XCTAssertEqual(interpreter.changed(to: pt(140, 100)), .right, "anchor survived the bad updates")
        interpreter.ended()
    }

    func testNonFiniteBeganPointProducesAnInertStroke() {
        var interpreter = GestureInterpreter()
        interpreter.began(at: pt(.nan, .nan), allowedRect: nil)
        XCTAssertFalse(interpreter.isTracking)
        XCTAssertNil(interpreter.changed(to: pt(500, 0)))
        interpreter.ended()
        XCTAssertEqual(stroke(&interpreter, from: .zero, through: [pt(40, 0)]), [.right])
    }

    func testZeroLengthUpdatesNeverCommit() {
        var interpreter = GestureInterpreter()
        interpreter.began(at: pt(77, 88), allowedRect: nil)
        for _ in 0..<20 {
            XCTAssertNil(interpreter.changed(to: pt(77, 88)))
        }
        interpreter.ended()
    }

    func testInterpreterIsAValueTypeAndCopiesDoNotShareState() {
        var a = GestureInterpreter()
        a.began(at: .zero, allowedRect: nil)
        var b = a
        XCTAssertEqual(b.changed(to: pt(40, 0)), .right)
        XCTAssertEqual(b.anchor, pt(40, 0))
        XCTAssertEqual(a.anchor, .zero, "the copy must not have moved the original's anchor")
        XCTAssertEqual(a.changed(to: pt(40, 0)), .right)
    }

    func testDefaultThresholdIsTwentyEight() {
        XCTAssertEqual(GestureInterpreter().threshold, 28)
        XCTAssertEqual(GestureInterpreter.defaultThreshold, 28)
    }

    // MARK: - Realistic board-sized scenarios

    func testTypicalBoardSwipeEmitsOneMovePerFlick() {
        // A quick 70pt flick right across the board, sampled at 60Hz-ish granularity, then release.
        var interpreter = GestureInterpreter()
        let start = pt(120, 380)
        let emitted = stroke(
            &interpreter,
            from: start,
            through: [pt(126, 381), pt(139, 382), pt(158, 380), pt(178, 379), pt(190, 378)],
            allowedRect: boardRect
        )
        XCTAssertEqual(emitted, [.right, .right])
        XCTAssertFalse(interpreter.isTracking)
    }

    func testSeriesOfIndependentFlicksEmitsOneMoveEach() {
        var interpreter = GestureInterpreter()
        var all: [MoveDirection] = []
        let flicks: [(CGPoint, CGPoint)] = [
            (pt(200, 300), pt(240, 302)),
            (pt(200, 300), pt(160, 298)),
            (pt(200, 300), pt(202, 342)),
            (pt(200, 300), pt(198, 258))
        ]
        for (start, end) in flicks {
            all += stroke(&interpreter, from: start, through: [end], allowedRect: boardRect)
        }
        XCTAssertEqual(all, [.right, .left, .down, .up])
    }
}
