import Combine
import Foundation
import XCTest
@testable import Cats2048

// MARK: - Helpers

/// Records every `GameEvent` the store publishes. Deliberately not actor-isolated:
/// the subject fires synchronously on the main actor, so plain appends are safe.
private final class EventLog {
    private(set) var events: [GameEvent] = []
    private var cancellable: AnyCancellable?

    @MainActor
    init(_ store: GameStore) {
        cancellable = store.events.sink { [weak self] event in
            self?.events.append(event)
        }
    }

    func count(of event: GameEvent) -> Int {
        events.filter { $0 == event }.count
    }

    func contains(_ event: GameEvent) -> Bool {
        events.contains(event)
    }

    var chargeKinds: [PowerUpKind] {
        events.compactMap { event -> PowerUpKind? in
            if case let .chargeEarned(kind) = event { return kind }
            return nil
        }
    }

    var scoreParticleAmounts: [Int] {
        events.compactMap { event -> Int? in
            if case let .scoreParticle(amount, _) = event { return amount }
            return nil
        }
    }

    var killedTiles: [Tile] {
        events.compactMap { event -> Tile? in
            if case let .tileKilled(tile) = event { return tile }
            return nil
        }
    }

    var nukeBlasts: [[Tile]] {
        events.compactMap { event -> [Tile]? in
            if case let .nukeBlast(tiles) = event { return tiles }
            return nil
        }
    }
}

final class GameStoreTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "dev.valprok.cats2048.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: Fixtures

    /// Board with a single pair of 32s at the top-left: one left swipe creates a 64 (+1 undo charge).
    private static let pairOf32s: [Int] = {
        var board = [Int](repeating: 0, count: 25)
        board[0] = 32
        board[1] = 32
        return board
    }()

    /// Board with a single pair of 64s: one left swipe creates a 128 (+1 kill charge).
    private static let pairOf64s: [Int] = {
        var board = [Int](repeating: 0, count: 25)
        board[0] = 64
        board[1] = 64
        return board
    }()

    /// One left swipe merges the two 1024s into 2048 — the win.
    private static let pairOf1024s: [Int] = {
        var board = [Int](repeating: 0, count: 25)
        board[0] = 1024
        board[1] = 1024
        return board
    }()

    private static let pairOf2s: [Int] = {
        var board = [Int](repeating: 0, count: 25)
        board[0] = 2
        board[1] = 2
        return board
    }()

    /// Row of four 2s — every left swipe keeps scoring.
    private static let rowOfFour2s: [Int] = {
        var board = [Int](repeating: 0, count: 25)
        board[0] = 2; board[1] = 2; board[2] = 2; board[3] = 2
        return board
    }()

    private static let singleTile: [Int] = {
        var board = [Int](repeating: 0, count: 25)
        board[0] = 2
        return board
    }()

    /// Two 2s and a 4 — nuke must remove exactly the two 2s.
    private static let twoLowsAndAHigh: [Int] = {
        var board = [Int](repeating: 0, count: 25)
        board[0] = 2; board[1] = 4; board[2] = 2
        return board
    }()

    /// Full board except (4,4); the only legal move is `.down` (column 4 shifts),
    /// after which the forced spawn at (0,4) leaves no adjacent equal pair → game over.
    private static let deadAfterDown: [Int] = [
        2, 4, 8, 16, 8,
        4, 8, 16, 2, 16,
        8, 16, 2, 4, 32,
        16, 2, 4, 8, 64,
        2, 4, 8, 16, 0
    ]

    /// Same layout, completely full and with no adjacent equal pair: already over.
    private static let alreadyDead: [Int] = [
        2, 4, 8, 16, 8,
        4, 8, 16, 2, 16,
        8, 16, 2, 4, 32,
        16, 2, 4, 8, 64,
        2, 4, 8, 16, 128
    ]

    // MARK: Store construction

    @MainActor
    private func makeStore(board: [Int]? = nil,
                           seed: UInt64? = 42,
                           charges: (undo: Int, kill: Int, nuke: Int)? = nil,
                           score: Int? = nil,
                           best: Int? = nil,
                           resetDefaults: Bool = false) -> GameStore {
        var config = LaunchConfig()
        config.resetDefaults = resetDefaults
        config.disableAudio = true
        config.disableCatOverlay = true
        config.seed = seed
        config.board = board
        config.charges = charges
        config.score = score
        config.best = best
        return GameStore(defaults: defaults, launchConfig: config)
    }

    /// Waits until every animation, score tick and delayed overlay has finished.
    @MainActor
    private func settle(_ store: GameStore,
                        timeout: TimeInterval = 4,
                        file: StaticString = #filePath,
                        line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if store.isSettled { return }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTFail("Store never settled", file: file, line: line)
    }

    @MainActor
    private func assertDisplayMatchesEngine(_ store: GameStore,
                                            file: StaticString = #filePath,
                                            line: UInt = #line) {
        let engineTiles = store.engineTiles.sorted { $0.id < $1.id }
        let display = store.displayTiles.sorted { $0.id < $1.id }
        XCTAssertEqual(display.count, engineTiles.count, "tile count", file: file, line: line)
        guard display.count == engineTiles.count else { return }
        for (d, t) in zip(display, engineTiles) {
            XCTAssertEqual(d.id, t.id, file: file, line: line)
            XCTAssertEqual(d.value, t.value, "value for id \(t.id)", file: file, line: line)
            XCTAssertEqual(d.coord, t.coord, "coord for id \(t.id)", file: file, line: line)
        }
    }

    private func nonZero(_ values: [Int]) -> [Int] { values.filter { $0 != 0 } }

    // MARK: - Launch / fresh install

    @MainActor
    func testFreshInstallStartsNewGame() async {
        let store = makeStore()
        XCTAssertEqual(store.displayTiles.count, 2)
        XCTAssertEqual(store.engineTiles.count, 2)
        XCTAssertEqual(store.stats.gamesStarted, 1)
        XCTAssertEqual(store.score, 0)
        XCTAssertEqual(store.displayScore, 0)
        XCTAssertFalse(store.hasMovedThisGame)
        XCTAssertFalse(store.isGameOverShown)
        XCTAssertEqual(store.charge(.undo), 0)
        XCTAssertEqual(store.charge(.kill), 0)
        XCTAssertEqual(store.charge(.nuke), 0)
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testSeededLaunchConfigIsDeterministic() async {
        let first = makeStore(seed: 7)
        let boardA = first.boardValues
        // resetDefaults wipes the freshly saved game so the second store starts over.
        let second = makeStore(seed: 7, resetDefaults: true)
        XCTAssertEqual(boardA, second.boardValues)
        XCTAssertEqual(second.stats.gamesStarted, 1)
    }

    @MainActor
    func testBoardStateStringMatchesBoardValues() async {
        let store = makeStore(board: Self.pairOf2s)
        XCTAssertEqual(store.boardStateString, store.boardValues.map(String.init).joined(separator: ","))
        XCTAssertEqual(store.boardValues[0], 2)
        XCTAssertEqual(store.boardValues[1], 2)
    }

    // MARK: - Move pipeline

    @MainActor
    func testInvalidMoveEmitsEventAndKeepsCounters() async {
        let store = makeStore(board: Self.singleTile)
        let log = EventLog(store)

        XCTAssertTrue(store.handleSwipe(.left), "invalid moves still consume the gesture")
        XCTAssertTrue(log.contains(.invalidMove(.left)))
        XCTAssertEqual(store.stats.totalMoves, 0)
        XCTAssertEqual(store.pendingAnimations, 0)
        XCTAssertFalse(store.hasMovedThisGame)
        XCTAssertEqual(nonZero(store.boardValues), [2])
    }

    @MainActor
    func testMoveCommitsScoreStatsAndSyncsDisplay() async {
        let store = makeStore(board: Self.pairOf2s)
        let log = EventLog(store)

        XCTAssertTrue(store.handleSwipe(.left))
        // Committed synchronously.
        XCTAssertEqual(store.score, 4)
        XCTAssertEqual(store.stats.totalMoves, 1)
        XCTAssertEqual(store.stats.totalMerges, 1)
        XCTAssertEqual(store.stats.highestTile, 4)
        XCTAssertTrue(store.hasMovedThisGame)
        XCTAssertEqual(store.pendingAnimations, 1)

        await settle(store)
        XCTAssertEqual(store.displayScore, 4)
        XCTAssertEqual(store.engineTiles.count, 2, "merge result + spawn")
        assertDisplayMatchesEngine(store)
        XCTAssertTrue(log.contains(.merged))
        XCTAssertEqual(log.scoreParticleAmounts, [4])
    }

    @MainActor
    func testQueueCapAcceptsExactlyThreePendingMoves() async {
        // Sparse board: every one of these directions moves something.
        var board = [Int](repeating: 0, count: 25)
        board[11] = 2   // (2,1)
        board[13] = 4   // (2,3)
        let store = makeStore(board: board)

        let directions: [MoveDirection] = [.left, .up, .right, .down, .left, .up]
        let accepted = directions.map { store.handleSwipe($0) }

        XCTAssertEqual(accepted, [true, true, true, false, false, false])
        XCTAssertEqual(store.pendingAnimations, GameStore.maxPendingAnimations)
        XCTAssertEqual(store.stats.totalMoves, 3, "dropped swipes must not reach the engine")

        await settle(store)
        XCTAssertEqual(store.pendingAnimations, 0)
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testBestUpdatesLiveAndEmitsNewBestOnce() async {
        let store = makeStore(board: Self.rowOfFour2s, best: 0)
        let log = EventLog(store)

        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        XCTAssertEqual(store.best, store.score)
        XCTAssertEqual(log.count(of: .newBest), 1)

        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        XCTAssertEqual(store.best, store.score)
        XCTAssertEqual(log.count(of: .newBest), 1, "newBest fires only the first time this game")
    }

    // MARK: - Charges

    @MainActor
    func testMergeAwardsChargeAndEmitsEvent() async {
        let store = makeStore(board: Self.pairOf64s)
        let log = EventLog(store)

        XCTAssertTrue(store.handleSwipe(.left))
        XCTAssertEqual(store.charge(.kill), 1)
        XCTAssertEqual(store.charge(.undo), 0)
        XCTAssertEqual(log.chargeKinds, [.kill])
        await settle(store)
    }

    @MainActor
    func testChargeAwardCapsAtNine() async {
        let store = makeStore(board: Self.pairOf32s, charges: (undo: 9, kill: 0, nuke: 0))
        let log = EventLog(store)

        XCTAssertTrue(store.handleSwipe(.left))
        XCTAssertEqual(store.charge(.undo), GameStore.maxCharges)
        XCTAssertTrue(log.chargeKinds.isEmpty, "no award (and no chime) at the cap")
        await settle(store)
    }

    // MARK: - Undo

    @MainActor
    func testUndoRestoresBoardScoreAndRevertsEarnedCharge() async {
        let store = makeStore(board: Self.pairOf32s, charges: (undo: 2, kill: 3, nuke: 4))
        let before = store.boardValues

        XCTAssertTrue(store.handleSwipe(.left))
        XCTAssertEqual(store.charge(.undo), 3, "64 merge awards an undo charge")
        await settle(store)
        XCTAssertEqual(store.score, 64)

        store.undo()

        XCTAssertEqual(store.boardValues, before)
        XCTAssertEqual(store.score, 0)
        XCTAssertEqual(store.displayScore, 0)
        // 2 (pre-move) minus 1 spent — the earned charge is gone, no farming.
        XCTAssertEqual(store.charge(.undo), 1)
        XCTAssertEqual(store.charge(.kill), 3)
        XCTAssertEqual(store.charge(.nuke), 4)
        XCTAssertEqual(store.stats.undoUses, 1)
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testSecondUndoWithoutMoveIsNoOp() async {
        let store = makeStore(board: Self.pairOf32s, charges: (undo: 5, kill: 0, nuke: 0))
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)

        store.undo()
        let board = store.boardValues
        let charges = store.charges
        store.undo()

        XCTAssertEqual(store.boardValues, board)
        XCTAssertEqual(store.charges, charges)
        XCTAssertEqual(store.stats.undoUses, 1, "one-level undo only")
    }

    @MainActor
    func testUndoCannotBePaidByTheChargeTheUndoneMoveEarned() async {
        // Pre-move balance 0; the 32+32 merge awards an undo charge — but that
        // charge must not be able to pay for undoing the move that earned it
        // (zero-clamped restore would make the undo free: infinite spawn
        // re-rolls on any charge-earning move).
        let store = makeStore(board: Self.pairOf32s, charges: (undo: 0, kill: 0, nuke: 0))
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        XCTAssertEqual(store.charge(.undo), 1)
        let board = store.boardValues
        let score = store.score

        store.undo()

        XCTAssertEqual(store.boardValues, board, "undo is unaffordable from a pre-move balance of 0")
        XCTAssertEqual(store.score, score)
        XCTAssertEqual(store.charge(.undo), 1)
        XCTAssertEqual(store.stats.undoUses, 0)
    }

    @MainActor
    func testUndoAtZeroChargesIsNoOp() async {
        // A 2+2 merge awards nothing, so the store really is at zero undo charges.
        let store = makeStore(board: Self.pairOf2s, charges: (undo: 0, kill: 0, nuke: 0))
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        let board = store.boardValues
        let score = store.score

        store.undo()

        XCTAssertEqual(store.boardValues, board)
        XCTAssertEqual(store.score, score)
        XCTAssertEqual(store.charge(.undo), 0)
        XCTAssertEqual(store.stats.undoUses, 0)
    }

    @MainActor
    func testUndoWorksOnGameOverOverlay() async {
        let store = makeStore(board: Self.deadAfterDown, charges: (undo: 1, kill: 0, nuke: 0))
        XCTAssertTrue(store.handleSwipe(.down))
        await settle(store)
        XCTAssertTrue(store.isGameOverShown)

        store.undo()

        XCTAssertFalse(store.isGameOverShown)
        XCTAssertEqual(store.boardValues, Self.deadAfterDown)
        XCTAssertTrue(store.handleSwipe(.down), "playable again after undo")
        await settle(store)
    }

    @MainActor
    func testUndoRestoringADeadBoardShowsTheOverlayAgain() async {
        // A kill taken inside the 0.5s pre-overlay window snapshots the game-over
        // position and re-opens the board, so the snapshot itself is a lost game.
        let store = makeStore(board: Self.deadAfterDown, charges: (undo: 1, kill: 1, nuke: 0))
        XCTAssertTrue(store.handleSwipe(.down))
        XCTAssertFalse(store.isGameOverShown, "the overlay is still 0.5s away")
        XCTAssertEqual(store.stats.gamesLost, 1)

        guard let victim = store.engineTiles.first else { return XCTFail("no tile to kill") }
        store.toggleTargeting()
        XCTAssertTrue(store.isTargeting)
        store.killTile(id: victim.id)
        await settle(store)
        XCTAssertFalse(store.isGameOverShown, "the board is playable again")
        let deadBoard = store.boardValues

        store.undo()

        XCTAssertNotEqual(store.boardValues, deadBoard)
        XCTAssertTrue(store.isGameOver, "the restored position has no legal move")
        XCTAssertTrue(store.isGameOverShown, "so the overlay must come back with it")
        XCTAssertEqual(store.stats.gamesLost, 1, "still the same lost game")
        XCTAssertFalse(store.handleSwipe(.up))
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testBestSurvivesCancelledAnimations() async {
        // The committed score is durable the moment the move is legal; dropping the
        // animation driver must not drop the best score it was going to record.
        let store = makeStore(board: Self.rowOfFour2s, charges: (undo: 1, kill: 0, nuke: 0), best: 0)
        XCTAssertTrue(store.handleSwipe(.left))
        let committed = store.score
        XCTAssertEqual(committed, 8, "[2,2,2,2] → left → [4,4]")

        // Undo before the merge beat ever runs — the driver dies mid-flight.
        store.undo()

        XCTAssertEqual(store.best, committed, "best keeps the peak the player reached")
        XCTAssertGreaterThanOrEqual(store.best, store.score)
        store.saveNow()
        await settle(store)

        let relaunched = makeStore()
        XCTAssertEqual(relaunched.best, committed, "and it is on disk")
    }

    @MainActor
    func testBestSurvivesNewGameDuringAnimation() async {
        let store = makeStore(board: Self.rowOfFour2s, best: 0)
        XCTAssertTrue(store.handleSwipe(.left))
        let committed = store.score

        store.newGame()

        XCTAssertEqual(store.best, committed)
        XCTAssertEqual(store.score, 0)
        await settle(store)
    }

    // MARK: - Win accounting

    @MainActor
    func testWinIsCountedOnceAcrossUndoAndRewin() async {
        let store = makeStore(board: Self.pairOf1024s, charges: (undo: 1, kill: 0, nuke: 0))
        let log = EventLog(store)

        XCTAssertTrue(store.handleSwipe(.left))
        XCTAssertEqual(store.stats.gamesWon, 1)
        await settle(store)
        XCTAssertTrue(store.isWinBannerShown)

        store.undo()
        XCTAssertFalse(store.isWinBannerShown)
        XCTAssertEqual(store.boardValues, Self.pairOf1024s)

        XCTAssertTrue(store.handleSwipe(.left), "win the same 2048 again")
        await settle(store)

        XCTAssertEqual(store.stats.gamesWon, 1, "a win counts once per game, undo cannot farm it")
        XCTAssertEqual(log.count(of: .win), 2, "the banner may celebrate again")
        XCTAssertTrue(store.isWinBannerShown)
        store.dismissWinBanner()
        XCTAssertFalse(store.isWinBannerShown)
    }

    @MainActor
    func testWinCountIsPersistedAcrossLaunches() async {
        let store = makeStore(board: Self.pairOf1024s, charges: (undo: 1, kill: 0, nuke: 0))
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        XCTAssertEqual(store.stats.gamesWon, 1)
        // Undo the winning move; `winCounted` stays set and is written to disk.
        store.undo()
        store.saveNow()

        // Relaunch on the restored pre-win board and win the same 2048 again.
        let relaunched = makeStore()
        XCTAssertEqual(relaunched.boardValues, Self.pairOf1024s)
        XCTAssertEqual(relaunched.stats.gamesWon, 1)

        XCTAssertTrue(relaunched.handleSwipe(.left))
        await settle(relaunched)
        XCTAssertTrue(relaunched.isWinBannerShown)
        XCTAssertEqual(relaunched.stats.gamesWon, 1, "winCounted survives relaunch")
    }

    // MARK: - Kill

    @MainActor
    func testKillTileConsumesChargeAndRespawnsEmptyBoard() async {
        let store = makeStore(board: Self.singleTile, charges: (undo: 0, kill: 1, nuke: 0))
        let log = EventLog(store)
        guard let target = store.displayTiles.first else { return XCTFail("no tile to kill") }

        store.toggleTargeting()
        XCTAssertTrue(store.isTargeting)
        store.killTile(id: target.id)

        XCTAssertFalse(store.isTargeting)
        XCTAssertEqual(store.charge(.kill), 0)
        XCTAssertEqual(store.stats.killUses, 1)
        XCTAssertEqual(log.killedTiles.map(\.id), [target.id])

        await settle(store)
        XCTAssertEqual(store.engineTiles.count, 1, "emptied board respawns one tile")
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testTargetingBlocksSwipesAndNeedsCharges() async {
        let store = makeStore(board: Self.pairOf2s, charges: (undo: 0, kill: 0, nuke: 0))
        store.toggleTargeting()
        XCTAssertFalse(store.isTargeting, "no kill charges → no targeting")

        let armed = makeStore(board: Self.pairOf2s, charges: (undo: 0, kill: 1, nuke: 0), resetDefaults: true)
        armed.toggleTargeting()
        XCTAssertTrue(armed.isTargeting)
        XCTAssertFalse(armed.handleSwipe(.left), "swipes are dropped while targeting")
        XCTAssertEqual(armed.stats.totalMoves, 0)

        armed.cancelTargeting()
        XCTAssertFalse(armed.isTargeting)
        XCTAssertTrue(armed.handleSwipe(.left))
        await settle(armed)
    }

    @MainActor
    func testKillOutsideTargetingIsIgnored() async {
        let store = makeStore(board: Self.singleTile, charges: (undo: 0, kill: 2, nuke: 0))
        guard let target = store.displayTiles.first else { return XCTFail("no tile") }
        store.killTile(id: target.id)
        XCTAssertEqual(store.charge(.kill), 2)
        XCTAssertEqual(store.stats.killUses, 0)
        XCTAssertEqual(nonZero(store.boardValues), [2])
    }

    // MARK: - Nuke

    @MainActor
    func testNukeRemovesEveryLowestValueTile() async {
        let store = makeStore(board: Self.twoLowsAndAHigh, charges: (undo: 0, kill: 0, nuke: 1))
        let log = EventLog(store)

        store.nuke()

        XCTAssertEqual(store.charge(.nuke), 0)
        XCTAssertEqual(store.stats.nukeUses, 1)
        XCTAssertEqual(nonZero(store.boardValues), [4])
        XCTAssertEqual(log.nukeBlasts.count, 1)
        XCTAssertEqual(log.nukeBlasts.first?.map(\.value), [2, 2])

        await settle(store)
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testNukeOnLastTileRespawns() async {
        let store = makeStore(board: Self.singleTile, charges: (undo: 0, kill: 0, nuke: 1))
        store.nuke()
        await settle(store)
        XCTAssertEqual(store.engineTiles.count, 1)
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testNukeIsBlockedWhileGameOverOverlayIsUp() async {
        let store = makeStore(board: Self.deadAfterDown, charges: (undo: 0, kill: 0, nuke: 1))
        XCTAssertTrue(store.handleSwipe(.down))
        await settle(store)
        XCTAssertTrue(store.isGameOverShown)
        let board = store.boardValues

        store.nuke()

        XCTAssertEqual(store.boardValues, board, "the board must not change under the overlay")
        XCTAssertEqual(store.charge(.nuke), 1, "the charge must not be burned")
        XCTAssertEqual(store.stats.nukeUses, 0)
        XCTAssertTrue(store.isGameOverShown, "and the overlay stays consistent with the board")
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testNukeWithoutChargesIsNoOp() async {
        let store = makeStore(board: Self.twoLowsAndAHigh, charges: (undo: 0, kill: 0, nuke: 0))
        store.nuke()
        XCTAssertEqual(nonZero(store.boardValues), [2, 4, 2])
        XCTAssertEqual(store.stats.nukeUses, 0)
    }

    // MARK: - Game over

    @MainActor
    func testGameOverShownAfterDelayAndCountedOnce() async {
        let store = makeStore(board: Self.deadAfterDown)
        XCTAssertFalse(store.isGameOverShown)

        XCTAssertTrue(store.handleSwipe(.down))
        XCTAssertFalse(store.isGameOverShown, "overlay waits ~0.5s after detection")
        XCTAssertEqual(store.stats.gamesLost, 1, "the loss is booked at detection")

        await settle(store)
        XCTAssertTrue(store.isGameOverShown)
        XCTAssertTrue(store.isGameOver)
        XCTAssertEqual(store.stats.gamesLost, 1)
        XCTAssertFalse(store.handleSwipe(.up), "swipes are dropped once the overlay is up")
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testRestoredDeadBoardShowsOverlayImmediatelyAndCountsOneLoss() async {
        let store = makeStore(board: Self.alreadyDead)
        XCTAssertTrue(store.isGameOverShown)
        XCTAssertEqual(store.stats.gamesLost, 1)
        store.saveNow()

        let relaunched = makeStore()
        XCTAssertTrue(relaunched.isGameOverShown)
        XCTAssertEqual(relaunched.stats.gamesLost, 1, "the same lost game is not counted twice")
    }

    // MARK: - New game / clear progress / clear stats

    @MainActor
    func testNewGameSweepsResetsChargesAndCountsAStart() async {
        let store = makeStore(board: Self.pairOf32s, charges: (undo: 1, kill: 2, nuke: 3))
        let log = EventLog(store)
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        let startsBefore = store.stats.gamesStarted

        store.newGame()

        XCTAssertTrue(log.contains(.newGameSwept))
        XCTAssertEqual(store.stats.gamesStarted, startsBefore + 1)
        XCTAssertEqual(store.engineTiles.count, 2)
        XCTAssertEqual(store.score, 0)
        XCTAssertEqual(store.displayScore, 0)
        XCTAssertFalse(store.hasMovedThisGame)
        XCTAssertEqual(store.charge(.undo), 0)
        XCTAssertEqual(store.charge(.kill), 0)
        XCTAssertEqual(store.charge(.nuke), 0)
        XCTAssertEqual(store.pendingAnimations, 0)
        assertDisplayMatchesEngine(store)
    }

    @MainActor
    func testNewGameGivesStarterTilesUnusedDisplayIDs() async {
        // SwiftUI diffs ForEach(displayTiles) on id: a starter reusing an id that is
        // still on screen would be retained and morph instead of sweeping + popping.
        let store = makeStore(board: Self.pairOf32s)
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        let before = Set(store.displayTiles.map(\.id))
        XCTAssertFalse(before.isEmpty)

        store.newGame()

        let after = Set(store.displayTiles.map(\.id))
        XCTAssertEqual(after.count, 2)
        XCTAssertTrue(before.isDisjoint(with: after), "display identities never repeat across games")
        assertDisplayMatchesEngine(store)

        // The rebased engine keeps handing out unique ids for its own spawns.
        store.handleSwipe(.left)
        store.handleSwipe(.up)
        await settle(store)
        assertDisplayMatchesEngine(store)
        XCTAssertEqual(Set(store.engineTiles.map(\.id)).count, store.engineTiles.count)
    }

    @MainActor
    func testClearProgressKeepsBestAndStats() async {
        let store = makeStore(board: Self.pairOf32s,
                              charges: (undo: 1, kill: 2, nuke: 3),
                              score: 100,
                              best: 500)
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        let stats = store.stats

        store.clearProgress()

        XCTAssertEqual(store.best, 500)
        XCTAssertEqual(store.stats.totalMoves, stats.totalMoves)
        XCTAssertEqual(store.stats.totalMerges, stats.totalMerges)
        XCTAssertEqual(store.stats.highestTile, stats.highestTile)
        XCTAssertEqual(store.stats.gamesStarted, stats.gamesStarted + 1)
        XCTAssertEqual(store.score, 0)
        XCTAssertEqual(store.displayScore, 0)
        XCTAssertEqual(store.engineTiles.count, 2)
        XCTAssertEqual(store.charge(.kill), 0)
    }

    @MainActor
    func testClearStatsZeroesStatsAndBestButKeepsBoard() async {
        let store = makeStore(board: Self.pairOf32s,
                              charges: (undo: 1, kill: 2, nuke: 3),
                              score: 100,
                              best: 500)
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        let board = store.boardValues
        let score = store.score
        let charges = store.charges

        store.clearStats()

        XCTAssertEqual(store.stats, Stats())
        XCTAssertEqual(store.best, 0)
        XCTAssertEqual(store.boardValues, board)
        XCTAssertEqual(store.score, score)
        XCTAssertEqual(store.displayScore, score)
        XCTAssertEqual(store.charges, charges)
    }

    // MARK: - Persistence

    @MainActor
    func testPersistenceRoundTripAcrossStores() async {
        let store = makeStore(board: Self.pairOf32s,
                              charges: (undo: 1, kill: 2, nuke: 3),
                              score: 100,
                              best: 500)
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        store.saveNow()

        let expectedBoard = store.boardValues
        let expectedScore = store.score
        let expectedStats = store.stats
        let expectedCharges = store.charges

        let relaunched = makeStore()

        XCTAssertEqual(relaunched.boardValues, expectedBoard)
        XCTAssertEqual(relaunched.score, expectedScore)
        XCTAssertEqual(relaunched.displayScore, expectedScore)
        XCTAssertEqual(relaunched.best, 500)
        XCTAssertEqual(relaunched.stats, expectedStats)
        XCTAssertEqual(relaunched.charges, expectedCharges)
        XCTAssertTrue(relaunched.hasMovedThisGame)
        assertDisplayMatchesEngine(relaunched)
    }

    @MainActor
    func testVolumeDefaultsAndPersistence() async {
        let store = makeStore(board: Self.pairOf2s)
        XCTAssertEqual(store.musicVolume, 0.5, accuracy: 0.0001)
        XCTAssertEqual(store.soundVolume, 0.7, accuracy: 0.0001)

        store.musicVolume = 0.25
        store.soundVolume = 0.9
        store.saveNow()

        let relaunched = makeStore()
        XCTAssertEqual(relaunched.musicVolume, 0.25, accuracy: 0.0001)
        XCTAssertEqual(relaunched.soundVolume, 0.9, accuracy: 0.0001)
    }

    @MainActor
    func testVolumesAreClampedToUnitRange() async {
        let store = makeStore(board: Self.pairOf2s)
        store.musicVolume = 2.5
        store.soundVolume = -1
        XCTAssertEqual(store.musicVolume, 1, accuracy: 0.0001)
        XCTAssertEqual(store.soundVolume, 0, accuracy: 0.0001)
    }

    @MainActor
    func testResetDefaultsWipesSavedGame() async {
        let store = makeStore(board: Self.pairOf32s, best: 900)
        XCTAssertTrue(store.handleSwipe(.left))
        await settle(store)
        store.saveNow()

        let wiped = makeStore(resetDefaults: true)
        XCTAssertEqual(wiped.best, 0)
        XCTAssertEqual(wiped.stats.gamesStarted, 1)
        XCTAssertEqual(wiped.engineTiles.count, 2)
        XCTAssertFalse(wiped.hasMovedThisGame)
    }
}
