import XCTest
@testable import Cats2048

/// Deterministic unit tests for `GameEngine`.
///
/// Every test drives the engine through an injected `SeededRNG`, so spawn positions and values
/// are reproducible. Board layouts are asserted while *excluding the tile spawned by the move*,
/// which keeps slide/merge expectations exact regardless of where the spawn landed.
final class EngineTests: XCTestCase {

    // MARK: - Helpers

    private static let size = GameEngine.size

    /// Builds an engine from 5 rows of 5 values (`0` = empty). Ids are row-major from 0.
    private func makeEngine(_ rows: [[Int]], score: Int = 0, hasWon: Bool = false) -> GameEngine {
        precondition(rows.count == Self.size && rows.allSatisfy { $0.count == Self.size })
        return GameEngine(boardValues: rows.flatMap { $0 }, score: score, hasWon: hasWon)
    }

    private func rng(_ seed: UInt64) -> any RandomSource {
        SeededRNG(seed: seed)
    }

    /// Board values ignoring the tile spawned by `result` — i.e. the pure slide/merge outcome.
    private func layoutExcludingSpawn(_ engine: GameEngine, _ result: MoveResult) -> [Int] {
        var values = [Int](repeating: 0, count: Self.size * Self.size)
        for tile in engine.tiles where tile.id != result.spawned?.id {
            values[tile.coord.row * Self.size + tile.coord.col] = tile.value
        }
        return values
    }

    private func rowValues(_ layout: [Int], row: Int) -> [Int] {
        Array(layout[(row * Self.size)..<((row + 1) * Self.size)])
    }

    private func columnValues(_ layout: [Int], column: Int) -> [Int] {
        (0..<Self.size).map { layout[$0 * Self.size + column] }
    }

    /// Structural invariants that must hold after any engine operation.
    private func assertInvariants(_ engine: GameEngine,
                                 file: StaticString = #filePath,
                                 line: UInt = #line) {
        XCTAssertLessThanOrEqual(engine.tiles.count, Self.size * Self.size, file: file, line: line)
        let coords = Set(engine.tiles.map(\.coord))
        XCTAssertEqual(coords.count, engine.tiles.count, "duplicate coordinates", file: file, line: line)
        let ids = Set(engine.tiles.map(\.id))
        XCTAssertEqual(ids.count, engine.tiles.count, "duplicate ids", file: file, line: line)
        for tile in engine.tiles {
            XCTAssertTrue((0..<Self.size).contains(tile.coord.row), file: file, line: line)
            XCTAssertTrue((0..<Self.size).contains(tile.coord.col), file: file, line: line)
            XCTAssertGreaterThan(tile.value, 0, file: file, line: line)
            XCTAssertEqual(tile.value & (tile.value - 1), 0, "value not a power of two", file: file, line: line)
        }
    }

    // MARK: - Merge rules

    /// `[2,2,2,2,2]` swiped right → `[_,_,2,4,4]`, and every moved/consumed tile is reported.
    func testMergeOnceRuleRowOfTwosSwipedRight() {
        var engine = makeEngine([
            [2, 2, 2, 2, 2],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(4242)
        guard let result = engine.move(.right, rng: &random) else {
            return XCTFail("swipe right must move")
        }

        // Layout: merge-once, resolved from the swipe side.
        XCTAssertEqual(rowValues(layoutExcludingSpawn(engine, result), row: 0), [0, 0, 2, 4, 4])

        // Score: each merge adds the value it creates (4 + 4).
        // NOTE: the test list in CONTRACTS.md says "scoreDelta 12" for this case, which
        // contradicts the authoritative rule "Merges add created value to score"
        // (two 2+2 merges create 4 + 4 = 8). The authoritative rule is implemented.
        XCTAssertEqual(result.scoreDelta, 8)
        XCTAssertEqual(engine.score, 8)

        // Merges: two fresh 4s, at the two right-most cells, with fresh ids (5, 6).
        XCTAssertEqual(result.merges, [
            MergeEvent(resultTile: Tile(id: 5, value: 4, coord: Coord(0, 4)), consumed: [4, 3]),
            MergeEvent(resultTile: Tile(id: 6, value: 4, coord: Coord(0, 3)), consumed: [2, 1]),
        ])

        // Changes: both consumed tiles of each merge (with mergedInto + merge cell as `to`),
        // plus the lone survivor that slid inwards. Nothing else.
        XCTAssertEqual(result.changes, [
            TileChange(id: 4, from: Coord(0, 4), to: Coord(0, 4), mergedInto: 5),
            TileChange(id: 3, from: Coord(0, 3), to: Coord(0, 4), mergedInto: 5),
            TileChange(id: 2, from: Coord(0, 2), to: Coord(0, 3), mergedInto: 6),
            TileChange(id: 1, from: Coord(0, 1), to: Coord(0, 3), mergedInto: 6),
            TileChange(id: 0, from: Coord(0, 0), to: Coord(0, 2), mergedInto: nil),
        ])

        // Consumed tiles are gone; merge results are on the board.
        XCTAssertNil(engine.tiles.first { [1, 2, 3, 4].contains($0.id) })
        XCTAssertEqual(engine.tile(at: Coord(0, 4))?.id, 5)
        XCTAssertEqual(engine.tile(at: Coord(0, 3))?.id, 6)
        XCTAssertEqual(engine.tile(at: Coord(0, 2))?.id, 0)
        XCTAssertFalse(result.isFirstWin)
        assertInvariants(engine)
    }

    /// Same rule mirrored: `[2,2,2,2,2]` swiped left → `[4,4,2,_,_]`.
    func testMergeOnceRuleRowOfTwosSwipedLeft() {
        var engine = makeEngine([
            [2, 2, 2, 2, 2],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(11)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertEqual(rowValues(layoutExcludingSpawn(engine, result), row: 0), [4, 4, 2, 0, 0])
        XCTAssertEqual(result.scoreDelta, 8)
        XCTAssertEqual(result.merges.map(\.resultTile.coord), [Coord(0, 0), Coord(0, 1)])
        assertInvariants(engine)
    }

    /// Vertical mirror of the merge-once rule: a full column swiped up.
    func testMergeOnceRuleColumnOfTwosSwipedUp() {
        var engine = makeEngine([
            [0, 0, 2, 0, 0],
            [0, 0, 2, 0, 0],
            [0, 0, 2, 0, 0],
            [0, 0, 2, 0, 0],
            [0, 0, 2, 0, 0],
        ])
        var random = rng(12)
        guard let result = engine.move(.up, rng: &random) else {
            return XCTFail("swipe up must move")
        }
        XCTAssertEqual(columnValues(layoutExcludingSpawn(engine, result), column: 2), [4, 4, 2, 0, 0])
        XCTAssertEqual(result.scoreDelta, 8)
        assertInvariants(engine)
    }

    /// `[4,4,8,8,_]` swiped left → `[8,16,_,_,_]`.
    func testTwoPairsMergeLeft() {
        var engine = makeEngine([
            [4, 4, 8, 8, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(7)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertEqual(rowValues(layoutExcludingSpawn(engine, result), row: 0), [8, 16, 0, 0, 0])
        XCTAssertEqual(result.scoreDelta, 24)          // 8 + 16
        XCTAssertEqual(engine.score, 24)
        XCTAssertEqual(result.merges.count, 2)
        XCTAssertEqual(result.merges[0].consumed, [0, 1])
        XCTAssertEqual(result.merges[1].consumed, [2, 3])
        XCTAssertEqual(result.changes.count, 4)        // all four tiles were consumed
        XCTAssertTrue(result.changes.allSatisfy { $0.mergedInto != nil })
        assertInvariants(engine)
    }

    /// A merged tile cannot merge again in the same move, even if its neighbour matches.
    func testMergeResultDoesNotChainInSameMove() {
        var engine = makeEngine([
            [2, 2, 4, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(3)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertEqual(rowValues(layoutExcludingSpawn(engine, result), row: 0), [4, 4, 0, 0, 0])
        XCTAssertEqual(result.scoreDelta, 4)
        XCTAssertEqual(result.merges.count, 1)
        assertInvariants(engine)
    }

    /// Tiles that neither move nor get consumed appear in no change list.
    func testStationaryTilesAreNotReportedAsChanges() {
        var engine = makeEngine([
            [2, 4, 0, 0, 0],     // already packed left: no movement
            [0, 0, 8, 0, 0],     // slides to (1,0)
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(5)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertEqual(result.merges, [])
        XCTAssertEqual(result.changes, [
            TileChange(id: 2, from: Coord(1, 2), to: Coord(1, 0), mergedInto: nil),
        ])
        XCTAssertEqual(result.scoreDelta, 0)
        XCTAssertEqual(engine.tile(at: Coord(0, 0))?.id, 0)
        XCTAssertEqual(engine.tile(at: Coord(0, 1))?.id, 1)
        assertInvariants(engine)
    }

    // MARK: - No-op moves

    func testNoOpSwipeReturnsNilAndChangesNothing() {
        var engine = makeEngine([
            [2, 0, 0, 0, 0],
            [4, 0, 0, 0, 0],
            [8, 0, 0, 0, 0],
            [16, 0, 0, 0, 0],
            [32, 0, 0, 0, 0],
        ], score: 120)
        let before = engine
        var random = rng(1)
        XCTAssertNil(engine.move(.left, rng: &random))
        XCTAssertEqual(engine.tiles, before.tiles)
        XCTAssertEqual(engine.score, 120)
        XCTAssertEqual(engine.boardValues, before.boardValues)
        XCTAssertFalse(engine.hasWon)
    }

    /// A rejected move must not consume randomness or tile ids either.
    func testNoOpSwipeConsumesNoRandomnessOrIDs() {
        let rows = [[2, 0, 0, 0, 0],
                    [0, 0, 0, 0, 0],
                    [0, 0, 0, 0, 0],
                    [0, 0, 0, 0, 0],
                    [0, 0, 0, 0, 0]]

        var engineA = makeEngine(rows)
        var randomA = rng(99)
        XCTAssertNil(engineA.move(.left, rng: &randomA))       // already at the left wall
        XCTAssertNil(engineA.move(.up, rng: &randomA))         // already at the top wall
        let resultA = engineA.move(.right, rng: &randomA)

        var engineB = makeEngine(rows)
        var randomB = rng(99)
        let resultB = engineB.move(.right, rng: &randomB)

        XCTAssertNotNil(resultA?.spawned)
        XCTAssertEqual(resultA?.spawned, resultB?.spawned)
        XCTAssertEqual(engineA.tiles, engineB.tiles)
    }

    func testMoveOnEmptyBoardReturnsNil() {
        var engine = GameEngine(tiles: [], score: 0, hasWon: false, nextID: 0)
        var random = rng(2)
        for direction in MoveDirection.allCases {
            XCTAssertNil(engine.move(direction, rng: &random))
        }
        XCTAssertTrue(engine.tiles.isEmpty)
        XCTAssertEqual(engine.maxValue, 0)
    }

    // MARK: - Spawning

    func testNewGameSpawnsTwoStarterTiles() {
        var random = rng(12345)
        let engine = GameEngine.newGame(rng: &random)
        XCTAssertEqual(engine.tiles.count, 2)
        XCTAssertEqual(engine.score, 0)
        XCTAssertFalse(engine.hasWon)
        XCTAssertNotEqual(engine.tiles[0].coord, engine.tiles[1].coord)
        XCTAssertNotEqual(engine.tiles[0].id, engine.tiles[1].id)
        for tile in engine.tiles { XCTAssertTrue(tile.value == 2 || tile.value == 4) }
        assertInvariants(engine)

        // Same seed → identical board (determinism).
        var repeatRandom = rng(12345)
        let again = GameEngine.newGame(rng: &repeatRandom)
        XCTAssertEqual(engine.tiles, again.tiles)
    }

    /// With exactly one free cell after the slide, the spawn must land there.
    func testSpawnOnlyLandsInEmptyCells() {
        var engine = makeEngine([
            [2, 2, 4, 8, 16],    // only movable row under .left
            [4, 2, 4, 2, 4],
            [2, 4, 2, 4, 2],
            [4, 2, 4, 2, 4],
            [2, 4, 2, 4, 2],
        ])
        var random = rng(808)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertEqual(rowValues(layoutExcludingSpawn(engine, result), row: 0), [4, 4, 8, 16, 0])
        XCTAssertEqual(result.spawned?.coord, Coord(0, 4))
        XCTAssertEqual(engine.tile(at: Coord(0, 4))?.id, result.spawned?.id)
        XCTAssertFalse(engine.boardValues.contains(0))
        assertInvariants(engine)
    }

    /// Across a long seeded game every spawn lands on a cell that was free after the slide.
    func testEverySpawnLandsOnAFreeCell() {
        var random = rng(2026)
        var engine = GameEngine.newGame(rng: &random)
        let directions = MoveDirection.allCases

        for step in 0..<300 {
            let direction = directions[step % directions.count]
            guard let result = engine.move(direction, rng: &random) else { continue }
            if let spawned = result.spawned {
                let occupiedByOthers = engine.tiles
                    .filter { $0.id != spawned.id }
                    .map(\.coord)
                XCTAssertFalse(occupiedByOthers.contains(spawned.coord))
                XCTAssertTrue(spawned.value == 2 || spawned.value == 4)
            } else {
                XCTAssertFalse(engine.boardValues.contains(0))
            }
            assertInvariants(engine)
            if engine.isGameOver { break }
        }
    }

    /// Spawn values follow a 90/10 split over many seeded draws.
    func testSpawnValueDistributionIs90To10() {
        var random = rng(20260726)
        var twos = 0
        var fours = 0
        for _ in 0..<3000 {
            let engine = GameEngine.newGame(rng: &random)   // two independent spawns each
            for tile in engine.tiles {
                switch tile.value {
                case 2: twos += 1
                case 4: fours += 1
                default: XCTFail("illegal spawn value \(tile.value)")
                }
            }
        }
        let total = twos + fours
        XCTAssertEqual(total, 6000)
        let fourShare = Double(fours) / Double(total)
        XCTAssertGreaterThan(fourShare, 0.07, "4s far below the 10% target: \(fours)/\(total)")
        XCTAssertLessThan(fourShare, 0.13, "4s far above the 10% target: \(fours)/\(total)")
    }

    /// Position is drawn *before* value: with a single free cell the position draw is still
    /// consumed, so the value comes from the second draw of the sequence.
    func testSpawnDrawsPositionBeforeValue() {
        // Reference sequence taken straight from the RNG.
        var reference = rng(555)
        let positionDraw = reference.next(upperBound: 1)     // single empty cell
        let valueDraw = reference.next(upperBound: 10)
        XCTAssertEqual(positionDraw, 0)
        let expectedValue = valueDraw == 0 ? 4 : 2

        // Board with 24 tiles: one merge on the top row frees a cell, then the spawn refills it.
        var engine = makeEngine([
            [2, 2, 4, 8, 16],
            [4, 2, 4, 2, 4],
            [2, 4, 2, 4, 2],
            [4, 2, 4, 2, 4],
            [2, 4, 2, 4, 2],
        ])
        var random = rng(555)
        let result = engine.move(.left, rng: &random)
        XCTAssertEqual(result?.spawned?.value, expectedValue)
        XCTAssertEqual(result?.spawned?.coord, Coord(0, 4))
    }

    // MARK: - Game over

    func testFullBoardWithAdjacentPairIsNotGameOver() {
        // Horizontal pair at (2,2)/(2,3).
        let horizontal = makeEngine([
            [2, 4, 8, 16, 32],
            [4, 8, 16, 32, 2],
            [8, 16, 4, 4, 8],
            [16, 32, 2, 4, 8],
            [32, 2, 4, 8, 16],
        ])
        XCTAssertFalse(horizontal.boardValues.contains(0))
        XCTAssertFalse(horizontal.isGameOver)

        // Vertical pair at (0,0)/(1,0).
        let vertical = makeEngine([
            [2, 4, 8, 16, 32],
            [2, 8, 16, 32, 2],
            [8, 16, 32, 2, 4],
            [16, 32, 2, 4, 8],
            [32, 2, 4, 8, 16],
        ])
        XCTAssertFalse(vertical.boardValues.contains(0))
        XCTAssertFalse(vertical.isGameOver)
    }

    func testFullBoardWithoutPairIsGameOver() {
        var engine = makeEngine([
            [2, 4, 8, 16, 32],
            [4, 8, 16, 32, 2],
            [8, 16, 32, 2, 4],
            [16, 32, 2, 4, 8],
            [32, 2, 4, 8, 16],
        ])
        XCTAssertTrue(engine.isGameOver)

        var random = rng(6)
        for direction in MoveDirection.allCases {
            XCTAssertNil(engine.move(direction, rng: &random), "\(direction) must be impossible")
        }
    }

    func testBoardWithEmptyCellIsNeverGameOver() {
        let engine = makeEngine([
            [2, 4, 8, 16, 32],
            [4, 8, 16, 32, 2],
            [8, 16, 32, 2, 4],
            [16, 32, 2, 4, 8],
            [32, 2, 4, 8, 0],
        ])
        XCTAssertFalse(engine.isGameOver)
        XCTAssertFalse(GameEngine(tiles: [], score: 0, hasWon: false, nextID: 0).isGameOver)
    }

    // MARK: - Winning

    func testIsFirstWinFiresExactlyOnce() {
        var engine = makeEngine([
            [1024, 1024, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [512, 512, 512, 512, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        XCTAssertFalse(engine.hasWon)

        var random = rng(31337)
        guard let first = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertTrue(first.isFirstWin)
        XCTAssertTrue(engine.hasWon)
        XCTAssertEqual(engine.maxValue, 2048)
        XCTAssertEqual(first.scoreDelta, 2048 + 1024 + 1024)
        XCTAssertEqual(engine.tile(at: Coord(0, 0))?.value, 2048)

        // Second 2048 later in the same game must NOT report a first win.
        guard let second = engine.move(.left, rng: &random) else {
            return XCTFail("the two 1024s must merge")
        }
        XCTAssertTrue(second.merges.contains { $0.resultTile.value == 2048 })
        XCTAssertFalse(second.isFirstWin)
        XCTAssertTrue(engine.hasWon)
        assertInvariants(engine)
    }

    func testWinFlagIsNotSetByOrdinaryMerges() {
        var engine = makeEngine([
            [512, 512, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(8)
        let result = engine.move(.left, rng: &random)
        XCTAssertEqual(result?.merges.first?.resultTile.value, 1024)
        XCTAssertEqual(result?.isFirstWin, false)
        XCTAssertFalse(engine.hasWon)
    }

    /// A restored game that already won never re-reports a win.
    func testRestoredWonGameDoesNotWinAgain() {
        var engine = makeEngine([
            [1024, 1024, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ], hasWon: true)
        var random = rng(9)
        let result = engine.move(.left, rng: &random)
        XCTAssertEqual(result?.merges.first?.resultTile.value, 2048)
        XCTAssertEqual(result?.isFirstWin, false)
    }

    // MARK: - Scoring

    func testMultiMergeScoreArithmetic() {
        var engine = makeEngine([
            [2, 2, 4, 4, 0],       // → 4 + 8   = 12
            [8, 8, 8, 8, 0],       // → 16 + 16 = 32
            [0, 0, 0, 0, 0],
            [16, 16, 0, 0, 0],     // → 32      = 32
            [0, 0, 0, 0, 0],
        ], score: 100)

        var random = rng(77)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }

        XCTAssertEqual(result.merges.count, 5)
        XCTAssertEqual(result.scoreDelta, 76)
        XCTAssertEqual(engine.score, 176)
        XCTAssertEqual(result.merges.map(\.resultTile.value).reduce(0, +), result.scoreDelta)

        let layout = layoutExcludingSpawn(engine, result)
        XCTAssertEqual(rowValues(layout, row: 0), [4, 8, 0, 0, 0])
        XCTAssertEqual(rowValues(layout, row: 1), [16, 16, 0, 0, 0])
        XCTAssertEqual(rowValues(layout, row: 3), [32, 0, 0, 0, 0])
        assertInvariants(engine)
    }

    func testScoreAccumulatesAcrossMoves() {
        var engine = makeEngine([
            [2, 2, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [4, 4, 0, 0, 0],
        ])
        var random = rng(4)
        let first = engine.move(.left, rng: &random)
        XCTAssertEqual(first?.scoreDelta, 4 + 8)
        XCTAssertEqual(engine.score, 12)

        // Whatever the follow-up move does, score only ever grows by that move's delta.
        let scoreBefore = engine.score
        if let second = engine.move(.down, rng: &random) {
            XCTAssertEqual(engine.score, scoreBefore + second.scoreDelta)
        }
    }

    // MARK: - Power-ups

    func testRemoveTileDestroysTargetOnly() {
        var engine = makeEngine([
            [2, 4, 0, 0, 0],
            [0, 0, 8, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        let target = engine.tile(at: Coord(1, 2))!
        var random = rng(13)
        guard let result = engine.removeTile(id: target.id, rng: &random) else {
            return XCTFail("known id must be removable")
        }
        XCTAssertEqual(result.removed, [target])
        XCTAssertNil(result.spawned)
        XCTAssertEqual(engine.tiles.count, 2)
        XCTAssertNil(engine.tile(at: Coord(1, 2)))
        XCTAssertEqual(engine.boardValues.filter { $0 > 0 }, [2, 4])
        assertInvariants(engine)
    }

    func testRemoveTileWithUnknownIDReturnsNil() {
        var engine = makeEngine([
            [2, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        let before = engine.tiles
        var random = rng(14)
        XCTAssertNil(engine.removeTile(id: 9999, rng: &random))
        XCTAssertEqual(engine.tiles, before)
    }

    func testRemoveTileEmptyingBoardRespawns() {
        var engine = makeEngine([
            [64, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        let only = engine.tiles[0]
        var random = rng(15)
        guard let result = engine.removeTile(id: only.id, rng: &random) else {
            return XCTFail("known id must be removable")
        }
        XCTAssertEqual(result.removed, [only])
        guard let spawned = result.spawned else {
            return XCTFail("emptying the board must respawn a tile")
        }
        XCTAssertEqual(engine.tiles, [spawned])
        XCTAssertNotEqual(spawned.id, only.id)
        XCTAssertTrue(spawned.value == 2 || spawned.value == 4)
        assertInvariants(engine)
    }

    func testNukeRemovesExactlyAllMinimumValueTiles() {
        var engine = makeEngine([
            [2, 4, 2, 0, 0],
            [0, 8, 0, 2, 0],
            [16, 0, 0, 0, 0],
            [0, 0, 4, 0, 0],
            [0, 0, 0, 0, 2],
        ])
        var random = rng(16)
        guard let result = engine.nuke(rng: &random) else {
            return XCTFail("non-empty board must nuke")
        }
        XCTAssertEqual(result.removed.count, 4)
        XCTAssertTrue(result.removed.allSatisfy { $0.value == 2 })
        // Row-major ordering of the removed tiles.
        XCTAssertEqual(result.removed.map(\.coord),
                       [Coord(0, 0), Coord(0, 2), Coord(1, 3), Coord(4, 4)])
        XCTAssertNil(result.spawned)
        XCTAssertFalse(engine.tiles.contains { $0.value == 2 })
        XCTAssertEqual(engine.boardValues.filter { $0 > 0 }.sorted(), [4, 4, 8, 16])
        XCTAssertEqual(engine.maxValue, 16)
        assertInvariants(engine)
    }

    func testNukeOnUniformBoardEmptiesItAndRespawns() {
        var engine = makeEngine([
            [4, 4, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 4, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(17)
        guard let result = engine.nuke(rng: &random) else {
            return XCTFail("non-empty board must nuke")
        }
        XCTAssertEqual(result.removed.count, 3)
        XCTAssertNotNil(result.spawned)
        XCTAssertEqual(engine.tiles.count, 1)
        XCTAssertEqual(engine.tiles.first, result.spawned)
        XCTAssertFalse(result.removed.map(\.id).contains(result.spawned!.id))
        assertInvariants(engine)
    }

    func testNukeOnEmptyBoardReturnsNil() {
        var engine = GameEngine(tiles: [], score: 0, hasWon: false, nextID: 0)
        var random = rng(18)
        XCTAssertNil(engine.nuke(rng: &random))
        XCTAssertTrue(engine.tiles.isEmpty)
    }

    func testPowerUpsDoNotChangeScoreOrWinFlag() {
        var engine = makeEngine([
            [2, 4, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ], score: 500)
        var random = rng(19)
        _ = engine.nuke(rng: &random)
        XCTAssertEqual(engine.score, 500)
        XCTAssertFalse(engine.hasWon)
        _ = engine.removeTile(id: engine.tiles[0].id, rng: &random)
        XCTAssertEqual(engine.score, 500)
    }

    // MARK: - Tile identity

    func testMovingTileKeepsIDAndMergeResultGetsFreshID() {
        var engine = makeEngine([
            [0, 0, 0, 0, 2],
            [2, 2, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        let slider = engine.tile(at: Coord(0, 4))!
        let pairIDs = [engine.tile(at: Coord(1, 0))!.id, engine.tile(at: Coord(1, 1))!.id]
        var random = rng(20)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }

        // The lone tile slid and kept its id.
        XCTAssertEqual(engine.tile(at: Coord(0, 0))?.id, slider.id)
        XCTAssertEqual(engine.tile(at: Coord(0, 0))?.value, 2)

        // The merge result is a brand new id, distinct from both consumed ones.
        guard let mergeEvent = result.merges.first else {
            return XCTFail("the pair must merge")
        }
        XCTAssertFalse(pairIDs.contains(mergeEvent.resultTile.id))
        XCTAssertNotEqual(mergeEvent.resultTile.id, slider.id)
        XCTAssertEqual(Set(mergeEvent.consumed), Set(pairIDs))
        XCTAssertNil(engine.tiles.first { pairIDs.contains($0.id) })
        assertInvariants(engine)
    }

    /// Ids are never reused: over a long seeded game every newly created tile id is unseen,
    /// and every tile reported as "moved but not consumed" survives at its destination.
    func testTileIDsAreStableAndNeverReused() {
        var random = rng(2718281828)
        var engine = GameEngine.newGame(rng: &random)
        var seen = Set(engine.tiles.map(\.id))
        XCTAssertEqual(seen.count, engine.tiles.count)

        let directions = MoveDirection.allCases
        var appliedMoves = 0

        for step in 0..<400 {
            let direction = directions[(step * 3) % directions.count]
            guard let result = engine.move(direction, rng: &random) else {
                if engine.isGameOver { break } else { continue }
            }
            appliedMoves += 1

            for merge in result.merges {
                XCTAssertTrue(seen.insert(merge.resultTile.id).inserted,
                              "merge reused id \(merge.resultTile.id)")
                XCTAssertEqual(engine.tile(at: merge.resultTile.coord)?.id, merge.resultTile.id)
                for consumedID in merge.consumed {
                    XCTAssertNil(engine.tiles.first { $0.id == consumedID },
                                 "consumed tile \(consumedID) survived")
                }
            }
            if let spawned = result.spawned {
                XCTAssertTrue(seen.insert(spawned.id).inserted, "spawn reused id \(spawned.id)")
            }
            for change in result.changes where change.mergedInto == nil {
                guard let moved = engine.tiles.first(where: { $0.id == change.id }) else {
                    XCTFail("moved tile \(change.id) vanished")
                    continue
                }
                XCTAssertEqual(moved.coord, change.to)
                XCTAssertNotEqual(change.from, change.to)
                XCTAssertTrue(seen.contains(change.id))
            }
            // Every tile on the board is either untouched, moved, a merge result or the spawn.
            XCTAssertTrue(engine.tiles.allSatisfy { seen.contains($0.id) })
            assertInvariants(engine)
            if engine.isGameOver { break }
        }

        XCTAssertGreaterThan(appliedMoves, 25, "the seeded game should run for a while")
    }

    // MARK: - Construction & persistence

    func testInitFromBoardValuesAssignsRowMajorIDs() {
        let engine = makeEngine([
            [2, 0, 0, 0, 4],
            [0, 0, 0, 0, 0],
            [0, 0, 8, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 16],
        ], score: 42, hasWon: true)

        XCTAssertEqual(engine.tiles.map(\.id), [0, 1, 2, 3])
        XCTAssertEqual(engine.tiles.map(\.coord),
                       [Coord(0, 0), Coord(0, 4), Coord(2, 2), Coord(4, 4)])
        XCTAssertEqual(engine.tiles.map(\.value), [2, 4, 8, 16])
        XCTAssertEqual(engine.score, 42)
        XCTAssertTrue(engine.hasWon)
        XCTAssertEqual(engine.maxValue, 16)
        XCTAssertEqual(engine.tile(at: Coord(2, 2))?.value, 8)
        XCTAssertNil(engine.tile(at: Coord(1, 1)))
        XCTAssertEqual(engine.boardValues.count, 25)
        XCTAssertEqual(engine.boardValues[4], 4)
    }

    /// Ids assigned after an injected board must not collide with the injected ones.
    func testInjectedBoardContinuesIDsAfterExistingTiles() {
        var engine = makeEngine([
            [2, 2, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0],
        ])
        var random = rng(21)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertEqual(result.merges.first?.resultTile.id, 2)
        XCTAssertEqual(result.spawned?.id, 3)
    }

    func testCodableRoundTripPreservesStateAndIDCounter() throws {
        var random = rng(4649)
        var engine = GameEngine.newGame(rng: &random)
        for direction in [MoveDirection.left, .up, .right, .down, .left] {
            _ = engine.move(direction, rng: &random)
        }

        let data = try JSONEncoder().encode(engine)
        var restored = try JSONDecoder().decode(GameEngine.self, from: data)

        XCTAssertEqual(restored.tiles, engine.tiles)
        XCTAssertEqual(restored.score, engine.score)
        XCTAssertEqual(restored.hasWon, engine.hasWon)

        // The internal id counter survived: next ids match those of the un-encoded engine.
        var randomA: any RandomSource = SeededRNG(seed: 1001)
        var randomB: any RandomSource = SeededRNG(seed: 1001)
        var live = engine
        var resultLive: MoveResult?
        var resultRestored: MoveResult?
        for direction in MoveDirection.allCases where resultLive == nil {
            resultLive = live.move(direction, rng: &randomA)
            resultRestored = restored.move(direction, rng: &randomB)
        }
        XCTAssertNotNil(resultLive)
        XCTAssertEqual(resultLive?.spawned, resultRestored?.spawned)
        XCTAssertEqual(resultLive?.merges, resultRestored?.merges)
        XCTAssertEqual(live.tiles, restored.tiles)
    }

    /// Restoring a hand-built state must never hand out an id that is already on the board.
    func testDesignatedInitProtectsIDUniqueness() {
        var engine = GameEngine(tiles: [
            Tile(id: 7, value: 2, coord: Coord(0, 0)),
            Tile(id: 9, value: 2, coord: Coord(0, 1)),
        ], score: 0, hasWon: false, nextID: 0)      // deliberately stale counter

        var random = rng(22)
        guard let result = engine.move(.left, rng: &random) else {
            return XCTFail("swipe left must move")
        }
        XCTAssertGreaterThan(result.merges[0].resultTile.id, 9)
        XCTAssertEqual(Set(engine.tiles.map(\.id)).count, engine.tiles.count)
    }

    func testMaxValueAndBoardValues() {
        var engine = GameEngine(tiles: [], score: 0, hasWon: false, nextID: 0)
        XCTAssertEqual(engine.maxValue, 0)
        XCTAssertEqual(engine.boardValues, [Int](repeating: 0, count: 25))

        var random = rng(23)
        engine = GameEngine.newGame(rng: &random)
        XCTAssertTrue(engine.maxValue == 2 || engine.maxValue == 4)
        XCTAssertEqual(engine.boardValues.filter { $0 > 0 }.count, 2)
    }
}
