import XCTest

/// Drives the app into every visually interesting state and saves a screenshot
/// attachment per state (exported from the .xcresult for visual QA).
final class ScreenshotUITests: XCTestCase {

    override func setUp() { continueAfterFailure = true }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-silent", "--uitest-reset", "--uitest-seed", "7"] + args
        app.launch()
        _ = app.staticTexts["board_state"].firstMatch.waitForExistence(timeout: 5)
        return app
    }

    private func settle(_ s: TimeInterval) { Thread.sleep(forTimeInterval: s) }

    func testCaptureStates() {
        // 1. Fresh board ("Swipe to merge!" title), cat overlay visible.
        var app = launch([])
        settle(1.5)
        snap(app, "01_fresh_board")

        // 2. All eleven cats at once + charges on badges.
        let ladder = "2,4,8,16,32,64,128,256,512,1024,2048,2,4,8,16,0,0,0,0,0,0,0,0,0,0"
        app = launch(["--uitest-board", ladder, "--uitest-charges", "3,2,1",
                      "--uitest-score", "4520", "--uitest-best", "12000"])
        settle(1.2)
        snap(app, "02_all_cats_ladder")

        // 3. Kill targeting mode (dim + wiggle + hint).
        app.buttons["btn_kill"].firstMatch.tap()
        settle(0.6)
        snap(app, "03_targeting_mode")
        app.buttons["btn_kill"].firstMatch.tap()
        settle(0.4)

        // 4. New Game dialog.
        app.buttons["btn_newgame"].firstMatch.tap()
        settle(0.6)
        snap(app, "04_newgame_dialog")
        app.buttons["dialog_cancel"].firstMatch.tap()
        settle(0.5)

        // 5. Stats page (after some play so numbers are non-zero).
        app.buttons["btn_stats"].firstMatch.tap()
        settle(0.6)
        snap(app, "05_stats_page")
        app.buttons["btn_back"].firstMatch.tap()
        settle(0.4)

        // 6. Settings page + Clear Stats dialog.
        app.buttons["btn_settings"].firstMatch.tap()
        settle(0.6)
        snap(app, "06_settings_page")
        app.buttons["btn_clear_stats"].firstMatch.tap()
        settle(0.6)
        snap(app, "07_clearstats_dialog")
        app.buttons["dialog_cancel"].firstMatch.tap()
        settle(0.3)
        app.buttons["btn_back"].firstMatch.tap()
        settle(0.4)

        // 8. Title crossfade after first move + merge pop moment.
        let mergeBoard = "2,2,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0"
        app = launch(["--uitest-board", mergeBoard])
        let board = app.otherElements["board"].firstMatch
        let base = board.exists ? board : app.windows.firstMatch
        base.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.02,
                   thenDragTo: base.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.5)),
                   withVelocity: .fast, thenHoldForDuration: 0.05)
        settle(0.25)
        snap(app, "08_merge_moment")
        settle(1.0)
        snap(app, "09_after_merge_title")

        // 10. Charge earned moment (two 32s -> 64 grants an Undo charge).
        let chargeBoard = "32,32,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0"
        app = launch(["--uitest-board", chargeBoard])
        let b2 = app.otherElements["board"].firstMatch
        let base2 = b2.exists ? b2 : app.windows.firstMatch
        base2.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.02,
                   thenDragTo: base2.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.5)),
                   withVelocity: .fast, thenHoldForDuration: 0.05)
        settle(0.55)
        snap(app, "10_charge_earned_sparkle")

        // 11. Win banner: merge two 1024s.
        let winBoard = "1024,1024,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0"
        app = launch(["--uitest-board", winBoard])
        let b3 = app.otherElements["board"].firstMatch
        let base3 = b3.exists ? b3 : app.windows.firstMatch
        base3.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.02,
                   thenDragTo: base3.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.5)),
                   withVelocity: .fast, thenHoldForDuration: 0.05)
        settle(1.2)
        snap(app, "11_win_banner")

        // 12. Game over overlay.
        let dead = "8,16,32,16,32,64,2,8,2,8,2,16,2,16,2,4,8,32,8,32,4,2,8,2,8"
        app = launch(["--uitest-board", dead, "--uitest-charges", "1,0,0"])
        let b4 = app.otherElements["board"].firstMatch
        let base4 = b4.exists ? b4 : app.windows.firstMatch
        base4.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.02,
                   thenDragTo: base4.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.64)),
                   withVelocity: .fast, thenHoldForDuration: 0.05)
        _ = app.otherElements["gameover_overlay"].firstMatch.waitForExistence(timeout: 5)
        settle(0.8)
        snap(app, "12_gameover_overlay")
    }
}
