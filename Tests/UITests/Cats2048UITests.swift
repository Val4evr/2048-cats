import XCTest

/// E2E tests. Board state is read through the hidden `board_state` element whose label
/// is the engine's 25 committed values, row-major, comma-separated.
final class Cats2048UITests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - Helpers

    private func launch(board: String? = nil, seed: UInt64 = 42, charges: String? = nil,
                        score: Int? = nil, best: Int? = nil, reset: Bool = true,
                        extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        var args = ["--uitest-silent", "--uitest-no-cat", "--uitest-seed", "\(seed)"]
        if reset { args.append("--uitest-reset") }
        if let board { args += ["--uitest-board", board] }
        if let charges { args += ["--uitest-charges", charges] }
        if let score { args += ["--uitest-score", "\(score)"] }
        if let best { args += ["--uitest-best", "\(best)"] }
        app.launchArguments = args + extra
        app.launch()
        return app
    }

    private func boardState(_ app: XCUIApplication) -> [Int] {
        let element = app.staticTexts["board_state"].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), "board_state element missing")
        return element.label.split(separator: ",").compactMap { Int($0) }
    }

    private func waitForBoardState(_ app: XCUIApplication, timeout: TimeInterval = 5,
                                   _ predicate: @escaping ([Int]) -> Bool) -> [Int] {
        let deadline = Date().addingTimeInterval(timeout)
        var last: [Int] = []
        while Date() < deadline {
            last = boardState(app)
            if predicate(last) { return last }
            usleep(200_000)
        }
        return last
    }

    private func scoreValue(_ app: XCUIApplication) -> Int {
        Int(app.staticTexts["score_value"].firstMatch.label) ?? -1
    }

    /// Short drag: crosses the ~28pt re-anchor threshold exactly once, so it commits
    /// exactly ONE move (long drags intentionally commit several — that's a feature).
    private func swipeBoard(_ app: XCUIApplication, _ direction: String) {
        let board = app.otherElements["board"].firstMatch
        let base = board.exists ? board : app.windows.firstMatch
        let center = base.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let offset: CGVector
        switch direction {
        case "up": offset = CGVector(dx: 0.5, dy: 0.36)
        case "down": offset = CGVector(dx: 0.5, dy: 0.64)
        case "left": offset = CGVector(dx: 0.36, dy: 0.5)
        default: offset = CGVector(dx: 0.64, dy: 0.5)
        }
        let target = base.coordinate(withNormalizedOffset: offset)
        center.press(forDuration: 0.02, thenDragTo: target,
                     withVelocity: .fast, thenHoldForDuration: 0.05)
    }

    private func settle(_ seconds: TimeInterval = 0.8) {
        Thread.sleep(forTimeInterval: seconds)
    }

    // MARK: - Four swipes with asserted board transitions

    func testFourSwipesMoveTiles() {
        // Single tile of 2 in the middle; every swipe must push it to the matching edge.
        var board = Array(repeating: 0, count: 25)
        board[12] = 2 // row 2, col 2
        let app = launch(board: board.map(String.init).joined(separator: ","))

        XCTAssertEqual(boardState(app)[12], 2)

        swipeBoard(app, "right")
        var state = waitForBoardState(app) { $0[12] == 0 }
        // Original tile must now be in column 4 of row 2; a spawn added one more tile.
        XCTAssertEqual(state[14], 2, "tile should be at right edge, got \(state)")
        XCTAssertEqual(state.filter { $0 > 0 }.count, 2, "exactly one spawn expected")

        swipeBoard(app, "up")
        state = waitForBoardState(app) { st in (0..<5).contains(where: { st[20 + $0] == 0 }) || st[4] > 0 }
        // The value-2 tile from (2,4) must reach row 0 col 4 (unless a spawn blocked it — impossible: spawns happen before this swipe, at most 2 tiles on board)
        XCTAssertTrue(state[4] > 0, "tile should reach top edge, got \(state)")

        swipeBoard(app, "left")
        settle()
        state = boardState(app)
        XCTAssertTrue(state[0] > 0, "tile should reach top-left, got \(state)")

        swipeBoard(app, "down")
        settle()
        state = boardState(app)
        XCTAssertTrue(state[20] > 0, "tile should reach bottom-left, got \(state)")
    }

    // MARK: - Merge increases score

    func testMergeIncreasesScore() {
        var board = Array(repeating: 0, count: 25)
        board[10] = 2; board[11] = 2 // row 2: [2,2,_,_,_]
        let app = launch(board: board.map(String.init).joined(separator: ","))
        XCTAssertEqual(scoreValue(app), 0)

        swipeBoard(app, "right")
        let state = waitForBoardState(app) { $0[14] == 4 }
        XCTAssertEqual(state[14], 4, "tiles should merge to 4 at right edge, got \(state)")

        // Displayed score ticks up; wait for it to reach 4.
        let deadline = Date().addingTimeInterval(4)
        var score = -1
        while Date() < deadline {
            score = scoreValue(app)
            if score == 4 { break }
            usleep(150_000)
        }
        XCTAssertEqual(score, 4, "score should tick up to 4")
    }

    // MARK: - Persistence across relaunch

    func testPersistenceAcrossRelaunch() {
        var board = Array(repeating: 0, count: 25)
        board[0] = 2; board[1] = 2; board[5] = 4
        let app = launch(board: board.map(String.init).joined(separator: ","),
                         charges: "2,1,3", score: 100, best: 500)
        swipeBoard(app, "right")
        _ = waitForBoardState(app) { $0[4] == 4 }
        settle(1.0)

        let stateBefore = boardState(app)
        let scoreBefore = scoreValue(app)
        XCTAssertEqual(app.staticTexts["badge_undo"].firstMatch.label, "2")

        app.terminate()
        // Relaunch WITHOUT reset/injection: must restore persisted state.
        let app2 = XCUIApplication()
        app2.launchArguments = ["--uitest-silent", "--uitest-no-cat"]
        app2.launch()

        let stateAfter = boardState(app2)
        XCTAssertEqual(stateAfter, stateBefore, "board must survive relaunch")
        // Score display may tick from 0; wait for it to reach persisted value.
        let deadline = Date().addingTimeInterval(4)
        var scoreAfter = -1
        while Date() < deadline {
            scoreAfter = Int(app2.staticTexts["score_value"].firstMatch.label) ?? -1
            if scoreAfter == scoreBefore { break }
            usleep(150_000)
        }
        XCTAssertEqual(scoreAfter, scoreBefore, "score must survive relaunch")
        XCTAssertEqual(app2.staticTexts["badge_undo"].firstMatch.label, "2", "charges must survive relaunch")
        XCTAssertEqual(app2.staticTexts["badge_kill"].firstMatch.label, "1")
        XCTAssertEqual(app2.staticTexts["badge_nuke"].firstMatch.label, "3")
    }

    // MARK: - Dialog copy honored

    func testNewGameCancelChangesNothing() {
        var board = Array(repeating: 0, count: 25)
        board[3] = 8; board[7] = 16
        let app = launch(board: board.map(String.init).joined(separator: ","), score: 64)
        let before = boardState(app)

        app.buttons["btn_newgame"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Start a new game?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Your current board and score will be lost."].exists)
        app.buttons["dialog_cancel"].firstMatch.tap()
        settle(0.5)

        XCTAssertEqual(boardState(app), before, "Cancel must not change the board")
        XCTAssertEqual(scoreValue(app), 64, "Cancel must not change the score")
    }

    func testClearStatsZeroesStatsKeepsBoard() {
        var board = Array(repeating: 0, count: 25)
        board[6] = 32; board[8] = 2
        let app = launch(board: board.map(String.init).joined(separator: ","))
        // Make some stats: one move.
        swipeBoard(app, "left")
        settle(1.0)
        let boardBefore = boardState(app)

        app.buttons["btn_settings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["btn_clear_stats"].waitForExistence(timeout: 3))
        app.buttons["btn_clear_stats"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Clear all stats?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Scores, game history, and power-up totals will be permanently reset. Your current board will remain."].exists)
        app.buttons["dialog_confirm"].firstMatch.tap()
        settle(0.5)

        // Check stats page shows zeros.
        app.buttons["btn_back"].firstMatch.tap()
        settle(0.3)
        app.buttons["btn_stats"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["stat_total_moves"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["stat_total_moves"].firstMatch.label, "0")
        XCTAssertEqual(app.staticTexts["stat_games_started"].firstMatch.label, "0")
        XCTAssertEqual(app.staticTexts["stat_best_score"].firstMatch.label, "0")
        app.buttons["btn_back"].firstMatch.tap()
        settle(0.3)

        XCTAssertEqual(boardState(app), boardBefore, "board must remain after Clear Stats")
    }

    // MARK: - Near-game-over board shows overlay

    func testGameOverOverlayAppears() {
        // Full board; only col 0 can merge (4+4 via down swipe). After the merge the single
        // empty cell is (0,0) whose neighbors are 16 (right) and 8 (below), so whatever
        // spawns there (2 or 4) the board is full with no adjacent pairs -> game over.
        let board = "8,16,32,16,32,64,2,8,2,8,2,16,2,16,2,4,8,32,8,32,4,2,8,2,8"
        let app = launch(board: board)
        XCTAssertFalse(app.otherElements["gameover_overlay"].exists)

        swipeBoard(app, "down")
        let overlay = app.otherElements["gameover_overlay"].firstMatch
        XCTAssertTrue(overlay.waitForExistence(timeout: 6), "game-over overlay should appear")
        XCTAssertTrue(app.buttons["btn_gameover_newgame"].firstMatch.exists)

        // New Game from the overlay resets the board.
        app.buttons["btn_gameover_newgame"].firstMatch.tap()
        let state = waitForBoardState(app) { $0.filter { $0 > 0 }.count == 2 }
        XCTAssertEqual(state.filter { $0 > 0 }.count, 2, "fresh board has two starters")
    }

    // MARK: - Undo rescues a lost game from the overlay

    func testUndoOnGameOverOverlay() {
        let board = "8,16,32,16,32,64,2,8,2,8,2,16,2,16,2,4,8,32,8,32,4,2,8,2,8"
        let app = launch(board: board, charges: "1,0,0")
        let before = boardState(app)
        swipeBoard(app, "down")
        XCTAssertTrue(app.otherElements["gameover_overlay"].firstMatch.waitForExistence(timeout: 6))
        let undoBtn = app.buttons["btn_gameover_undo"].firstMatch
        XCTAssertTrue(undoBtn.exists, "undo should be offered with a charge available")
        undoBtn.tap()
        settle(0.8)
        XCTAssertFalse(app.otherElements["gameover_overlay"].exists, "overlay dismissed by undo")
        XCTAssertEqual(boardState(app), before, "undo must restore the pre-move board")
    }

    // MARK: - Abuse pass

    func testAbusePass() {
        var board = Array(repeating: 0, count: 25)
        board[0] = 2; board[1] = 2; board[5] = 4; board[6] = 4
        let app = launch(board: board.map(String.init).joined(separator: ","), charges: "9,9,9")

        // Kill targeting first, while injected charges are alive (New Game resets
        // charges to 0 by design): enter (retry if a tap lands mid-animation),
        // swipe (must be ignored), cancel.
        let hint = app.staticTexts["Tap a cat to remove it"].firstMatch
        for _ in 0..<3 where !hint.exists {
            app.buttons["btn_kill"].firstMatch.tap()
            if hint.waitForExistence(timeout: 1.0) { break }
        }
        XCTAssertTrue(hint.exists, "targeting mode should engage")
        let stateBeforeSwipe = boardState(app)
        swipeBoard(app, "right")
        settle(0.8)
        XCTAssertEqual(boardState(app), stateBeforeSwipe, "swipes must be disabled while targeting")
        app.buttons["btn_kill"].firstMatch.tap() // cancel targeting
        settle(0.5)

        // Mash power-ups during animations + swipes.
        for i in 0..<6 {
            swipeBoard(app, i % 2 == 0 ? "left" : "up")
            app.buttons["btn_nuke"].firstMatch.tap()
        }
        settle(2.0)

        // Spam New Game dialog open/cancel rapidly.
        for _ in 0..<3 {
            app.buttons["btn_newgame"].firstMatch.tap()
            if app.buttons["dialog_cancel"].waitForExistence(timeout: 2) {
                let cancel = app.buttons["dialog_cancel"].firstMatch
                cancel.tap()
                if cancel.exists { cancel.tap() } // double-tap attempt
            }
        }
        // Confirm dialog double-tap: open, hammer confirm twice.
        app.buttons["btn_newgame"].firstMatch.tap()
        if app.buttons["dialog_confirm"].waitForExistence(timeout: 2) {
            let confirm = app.buttons["dialog_confirm"].firstMatch
            confirm.tap()
            if confirm.exists { confirm.tap() }
        }
        settle(1.0)
        var state = boardState(app)
        XCTAssertEqual(state.filter { $0 > 0 }.count, 2, "exactly one new game started, got \(state)")

        // Rapid swipes in all directions.
        for i in 0..<8 {
            swipeBoard(app, ["up", "right", "down", "left"][i % 4])
        }
        settle(2.0)

        // App must still be alive and consistent (board non-empty, all values powers of two).
        XCTAssertEqual(app.state, .runningForeground)
        state = boardState(app)
        XCTAssertFalse(state.filter { $0 > 0 }.isEmpty, "board must never be empty")
        for v in state where v > 0 {
            XCTAssertEqual(v & (v - 1), 0, "tile values must be powers of two, got \(v)")
        }
    }

    // MARK: - Stats page content

    func testStatsPageShowsAllRows() {
        let app = launch()
        app.buttons["btn_stats"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Your Stats"].waitForExistence(timeout: 3))
        for id in ["stat_games_started", "stat_games_won", "stat_games_lost", "stat_win_rate",
                   "stat_best_score", "stat_highest_tile", "stat_total_moves", "stat_total_merges",
                   "stat_undo_uses", "stat_kill_uses", "stat_nuke_uses"] {
            XCTAssertTrue(app.staticTexts[id].firstMatch.exists, "missing \(id)")
        }
        app.buttons["btn_back"].firstMatch.tap()
    }

    // MARK: - Soak: ~50 swipes stays alive and consistent

    func testFiftySwipeSoak() {
        let app = launch()
        for i in 0..<50 {
            swipeBoard(app, ["up", "right", "down", "left"][i % 4])
            if i % 10 == 9 { settle(0.6) }
        }
        settle(2.0)
        XCTAssertEqual(app.state, .runningForeground, "app must survive 50 rapid swipes")
        let state = boardState(app)
        XCTAssertFalse(state.filter { $0 > 0 }.isEmpty)
        for v in state where v > 0 {
            XCTAssertEqual(v & (v - 1), 0, "tile values must be powers of two")
        }
    }
}
