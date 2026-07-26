import SwiftUI
import UIKit

/// Thin, crash-safe wrapper around `UIFeedbackGenerator`.
///
/// Every call is a no-op on the simulator (UIKit itself swallows it) and when
/// `enabled` is false, so UI tests never depend on haptic hardware.
@MainActor
enum Haptics {
    /// Master switch (integrator may flip this off for UI tests).
    static var enabled = true

    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let notification = UINotificationFeedbackGenerator()
    private static let selection = UISelectionFeedbackGenerator()

    /// Warm the Taptic engine up so the first buzz isn't late.
    static func prepare() {
        guard enabled else { return }
        light.prepare()
        rigid.prepare()
        selection.prepare()
    }

    /// Merge landed — the most frequent, gentlest tap.
    static func merge() {
        guard enabled else { return }
        light.impactOccurred(intensity: 0.7)
        light.prepare()
    }

    /// Swipe that changed nothing — a short, hard "nope".
    static func invalid() {
        guard enabled else { return }
        rigid.impactOccurred(intensity: 0.9)
        rigid.prepare()
    }

    /// First 2048 of the game.
    static func win() {
        guard enabled else { return }
        notification.notificationOccurred(.success)
    }

    /// Any button / card press.
    static func select() {
        guard enabled else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    /// A power-up charge was earned.
    static func charge() {
        guard enabled else { return }
        soft.impactOccurred(intensity: 0.55)
    }

    /// Kill power-up removed a tile.
    static func kill() {
        guard enabled else { return }
        soft.impactOccurred(intensity: 0.8)
    }

    /// Nuke power-up went off.
    static func nuke() {
        guard enabled else { return }
        heavy.impactOccurred(intensity: 1.0)
    }

    /// Board wiped for a new game.
    static func sweep() {
        guard enabled else { return }
        soft.impactOccurred(intensity: 0.7)
    }
}
