import XCTest

/// Drives a leisurely, human-paced play session for the deliverable video.
/// Not part of the QA suite — run explicitly while `simctl io recordVideo` runs.
final class DemoUITests: XCTestCase {

    func testDemoSession() {
        let app = XCUIApplication()
        // Fresh, deterministic, but REAL app: cat overlay on, audio on.
        // Board seeds quick merges: two 32s (one merge from a Kill charge... at 64),
        // plus low tiles to play with; one Undo/Kill/Nuke charge each to show off.
        let board = "32,32,4,2,0,2,4,2,0,0,4,2,0,0,0,2,0,0,0,0,0,0,0,0,0"
        app.launchArguments = ["--uitest-reset", "--uitest-seed", "99",
                               "--uitest-board", board,
                               "--uitest-charges", "1,1,1"]
        app.launch()
        pause(2.5) // title, banner, wandering cat

        // A few swipes with merges (left merges the 32s -> 64 -> +1 Undo sparkle).
        swipe("left"); pause(1.6)
        swipe("down"); pause(1.2)
        swipe("right"); pause(1.2)
        swipe("up"); pause(1.2)
        swipe("left"); pause(1.4)
        swipe("down"); pause(1.4)

        // A compound stroke: right then up without lifting.
        compoundRightUp(); pause(1.8)

        // Kill: enter targeting (wiggle), kill a tile.
        app.buttons["btn_kill"].firstMatch.tap()
        pause(1.6)
        if let target = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'tile_'")).allElementsBoundByIndex.first {
            target.tap()
        }
        pause(1.6)

        // Nuke: flash + shake + pops.
        app.buttons["btn_nuke"].firstMatch.tap()
        pause(2.0)

        // Undo the nuke.
        app.buttons["btn_undo"].firstMatch.tap()
        pause(1.6)

        // A couple more swipes.
        swipe("left"); pause(1.0)
        swipe("up"); pause(1.4)

        // Stats page.
        app.buttons["btn_stats"].firstMatch.tap()
        pause(2.4)
        app.buttons["btn_back"].firstMatch.tap()
        pause(0.8)

        // Settings: drag the music slider, sample plays, then back.
        app.buttons["btn_settings"].firstMatch.tap()
        pause(1.4)
        let slider = app.sliders["slider_music"].firstMatch
        if slider.exists { slider.adjust(toNormalizedSliderPosition: 0.25); pause(1.0)
                           slider.adjust(toNormalizedSliderPosition: 0.75) }
        pause(1.2)
        app.buttons["btn_back"].firstMatch.tap()
        pause(1.0)

        // New game: dialog -> confirm -> sweep + starters.
        app.buttons["btn_newgame"].firstMatch.tap()
        pause(1.6)
        app.buttons["dialog_confirm"].firstMatch.tap()
        pause(2.0)

        // Fresh-board swipes to close.
        swipe("up"); pause(1.0)
        swipe("left"); pause(1.0)
        swipe("down"); pause(2.5)
    }

    // MARK: helpers

    private func pause(_ s: TimeInterval) { Thread.sleep(forTimeInterval: s) }

    private func swipe(_ direction: String) {
        let app = XCUIApplication()
        let board = app.otherElements["board"].firstMatch
        let base = board.exists ? board : app.windows.firstMatch
        let center = base.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let offset: CGVector
        switch direction {
        case "up": offset = CGVector(dx: 0.5, dy: 0.34)
        case "down": offset = CGVector(dx: 0.5, dy: 0.66)
        case "left": offset = CGVector(dx: 0.34, dy: 0.5)
        default: offset = CGVector(dx: 0.66, dy: 0.5)
        }
        center.press(forDuration: 0.03, thenDragTo: base.coordinate(withNormalizedOffset: offset),
                     withVelocity: .default, thenHoldForDuration: 0.05)
    }

    /// One continuous stroke: right, then curve upward — commits two moves.
    private func compoundRightUp() {
        let app = XCUIApplication()
        let board = app.otherElements["board"].firstMatch
        let base = board.exists ? board : app.windows.firstMatch
        let start = base.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.6))
        let mid = base.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.58))
        let end = base.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: mid, withVelocity: .slow, thenHoldForDuration: 0.02)
        mid.press(forDuration: 0.01, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
    }
}
