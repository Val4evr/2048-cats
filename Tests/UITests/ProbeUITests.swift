import XCTest

/// Temporary bisect probes.
final class ProbeUITests: XCTestCase {

    private func boardState(_ app: XCUIApplication) -> [Int] {
        app.staticTexts["board_state"].firstMatch.label
            .split(separator: ",").compactMap { Int($0) }
    }

    private func shortSwipeRight(_ app: XCUIApplication) {
        let board = app.otherElements["board"].firstMatch
        let base = board.exists ? board : app.windows.firstMatch
        let from = base.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = base.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.05)
    }

    func testSingleConfirmStartsNewGame() {
        let app = XCUIApplication()
        var board = Array(repeating: 0, count: 25)
        board[0] = 2; board[1] = 2; board[5] = 4; board[6] = 4
        app.launchArguments = ["--uitest-silent", "--uitest-no-cat", "--uitest-reset",
                               "--uitest-board", board.map(String.init).joined(separator: ",")]
        app.launch()

        app.buttons["btn_newgame"].firstMatch.tap()
        XCTAssertTrue(app.buttons["dialog_confirm"].waitForExistence(timeout: 3))
        app.buttons["dialog_confirm"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)

        let state = boardState(app)
        XCTAssertEqual(state.filter { $0 > 0 }.count, 2, "confirm must start a fresh game, got \(state)")
    }

    func testUndoWorksAcrossRelaunch() {
        var board = Array(repeating: 0, count: 25)
        board[10] = 2; board[11] = 2 // row 2: [2,2,_,_,_]
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-silent", "--uitest-no-cat", "--uitest-reset",
                               "--uitest-seed", "42",
                               "--uitest-board", board.map(String.init).joined(separator: ","),
                               "--uitest-charges", "1,0,0"]
        app.launch()
        _ = app.staticTexts["board_state"].firstMatch.waitForExistence(timeout: 5)

        shortSwipeRight(app)
        Thread.sleep(forTimeInterval: 1.2)
        let afterMove = boardState(app)
        XCTAssertEqual(afterMove[14], 4, "merge should land at right edge, got \(afterMove)")

        app.terminate()
        let app2 = XCUIApplication()
        app2.launchArguments = ["--uitest-silent", "--uitest-no-cat"]
        app2.launch()
        _ = app2.staticTexts["board_state"].firstMatch.waitForExistence(timeout: 5)
        XCTAssertEqual(boardState(app2), afterMove, "board must survive relaunch")

        app2.buttons["btn_undo"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.0)
        let reverted = boardState(app2)
        XCTAssertEqual(reverted[10], 2, "undo after relaunch must restore the pre-move board, got \(reverted)")
        XCTAssertEqual(reverted[11], 2)
        XCTAssertEqual(reverted.filter { $0 > 0 }.count, 2)
    }

    func testTargetingBlocksSwipe() {
        let app = XCUIApplication()
        var board = Array(repeating: 0, count: 25)
        board[0] = 8; board[1] = 8; board[4] = 4; board[5] = 4; board[8] = 2
        app.launchArguments = ["--uitest-silent", "--uitest-no-cat", "--uitest-reset",
                               "--uitest-board", board.map(String.init).joined(separator: ","),
                               "--uitest-charges", "0,9,0"]
        app.launch()
        _ = app.staticTexts["board_state"].firstMatch.waitForExistence(timeout: 5)

        app.buttons["btn_kill"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.4)
        let hintVisible = app.staticTexts["Tap a cat to remove it"].exists
        let before = boardState(app)

        shortSwipeRight(app)
        Thread.sleep(forTimeInterval: 0.9)
        let after = boardState(app)
        let hintAfter = app.staticTexts["Tap a cat to remove it"].exists

        XCTAssertTrue(hintVisible, "targeting hint should be visible after Kill tap")
        XCTAssertEqual(after, before, "swipe must not move the board during targeting (hint before: \(hintVisible), after: \(hintAfter))")
    }
}
