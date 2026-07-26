import Combine
import SwiftUI

// MARK: - App navigation (UI-PAGES)
//
// One tiny observable object owns "which screen" and "which modal dialog".
// MainView switches on `nav.screen` with a gentle crossfade and hosts the
// dialog overlay (see `DialogHost` / `.appDialogOverlay(store:nav:)`).

enum AppScreen: String, CaseIterable, Hashable, Identifiable {
    case game
    case stats
    case settings

    var id: String { rawValue }
}

enum AppDialog: String, CaseIterable, Hashable, Identifiable {
    case newGame
    case clearStats

    var id: String { rawValue }
}

final class Nav: ObservableObject {
    @Published var screen: AppScreen = .game
    @Published var dialog: AppDialog?
    /// Increments per presentation so a rapidly re-presented dialog never inherits
    /// the outgoing view's @State (one-shot `resolved` guard) via a matching .id.
    private(set) var dialogToken = 0

    init(screen: AppScreen = .game, dialog: AppDialog? = nil) {
        self.screen = screen
        self.dialog = dialog
    }

    /// Gentle crossfade used when swapping full screens.
    static let screenAnimation = Animation.easeInOut(duration: 0.28)
    /// Scale-and-fade used when presenting/dismissing a parchment dialog.
    static let dialogAnimation = Animation.spring(response: 0.34, dampingFraction: 0.82)

    var isPresentingDialog: Bool { dialog != nil }

    func go(to screen: AppScreen) {
        guard self.screen != screen else { return }
        withAnimation(Nav.screenAnimation) { self.screen = screen }
    }

    func goBack() {
        go(to: .game)
    }

    func present(_ dialog: AppDialog) {
        guard self.dialog != dialog else { return }
        dialogToken &+= 1
        withAnimation(Nav.dialogAnimation) { self.dialog = dialog }
    }

    func dismissDialog() {
        guard dialog != nil else { return }
        withAnimation(Nav.dialogAnimation) { dialog = nil }
    }
}

// MARK: - Screen transition helper

extension AnyTransition {
    /// The crossfade MainView applies when swapping between game / stats / settings.
    static var appScreen: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.985, anchor: .center))
    }
}
