import SwiftUI

// MARK: - Parchment dialogs (UI-PAGES)
//
// A reusable confirm/cancel card that scales-and-fades in over a dimmed, blurred
// backdrop. Both actions are one-shot: a double tap (or a tap on confirm while the
// dismissal animation is still running) can never fire the action twice.

struct ParchmentDialog: View {
    let title: String
    let note: String
    var cancelTitle: String
    let confirmTitle: String
    var onCancel: () -> Void
    var onConfirm: () -> Void

    @State private var appeared = false
    @State private var resolved = false

    init(
        title: String,
        note: String,
        cancelTitle: String = "Cancel",
        confirmTitle: String,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self.title = title
        self.note = note
        self.cancelTitle = cancelTitle
        self.confirmTitle = confirmTitle
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        ZStack {
            scrim
            card
        }
        // Once resolved the dialog is on its way out — it must stop intercepting
        // touches immediately so buttons underneath respond during the fade.
        .allowsHitTesting(!resolved)
        .transition(.opacity)
        .onAppear {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                appeared = true
            }
        }
    }

    // MARK: Backdrop

    private var scrim: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(Theme.dimOverlay)
            .ignoresSafeArea()
            .opacity(appeared ? 1 : 0)
            .contentShape(Rectangle())
            .onTapGesture { cancel() }
            .accessibilityHidden(true)
    }

    // MARK: Card

    private var card: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(Theme.titleFont(22))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dialog_title")
                .accessibilityAddTraits(.isHeader)

            Text(note)
                .font(Theme.labelFont(14))
                .foregroundStyle(Theme.inkSoft)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dialog_note")

            ornamentRule
                .padding(.top, 2)

            HStack(spacing: 12) {
                Button(cancelTitle) { cancel() }
                    .buttonStyle(ParchmentButtonStyle())
                    .accessibilityIdentifier("dialog_cancel")

                Button(confirmTitle) { confirm() }
                    .buttonStyle(ParchmentButtonStyle(prominent: true))
                    .accessibilityIdentifier("dialog_confirm")
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: 320)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.cardParchment)
                .shadow(color: Color.black.opacity(0.28), radius: 18, x: 0, y: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.gold, lineWidth: 1.6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.7)
                .padding(5)
        )
        .padding(.horizontal, 28)
        .scaleEffect(appeared ? 1 : 0.86)
        .opacity(appeared ? 1 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dialog_container")
    }

    /// Tiny gold rule with a diamond in the middle — keeps the card storybook-ish.
    private var ornamentRule: some View {
        HStack(spacing: 8) {
            rule
            Rectangle()
                .fill(Theme.gold.opacity(0.85))
                .frame(width: 5, height: 5)
                .rotationEffect(.degrees(45))
            rule
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var rule: some View {
        Rectangle()
            .fill(Theme.gold.opacity(0.45))
            .frame(height: 1)
    }

    // MARK: One-shot actions

    private func cancel() {
        guard !resolved else { return }
        resolved = true
        AudioManager.shared.play(.button)
        onCancel()
    }

    private func confirm() {
        guard !resolved else { return }
        resolved = true
        AudioManager.shared.play(.button)
        onConfirm()
    }
}

// MARK: - Concrete dialogs (copy is contract-exact)

extension ParchmentDialog {
    static func newGame(
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) -> ParchmentDialog {
        ParchmentDialog(
            title: "Start a new game?",
            note: "Your current board and score will be lost.",
            cancelTitle: "Cancel",
            confirmTitle: "New Game",
            onCancel: onCancel,
            onConfirm: onConfirm
        )
    }

    static func clearStats(
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) -> ParchmentDialog {
        ParchmentDialog(
            title: "Clear all stats?",
            note: "Scores, game history, and power-up totals will be permanently reset. Your current board will remain.",
            cancelTitle: "Cancel",
            confirmTitle: "Clear Stats",
            onCancel: onCancel,
            onConfirm: onConfirm
        )
    }
}

/// Convenience wrapper: `NewGameDialog(onCancel:onConfirm:)`.
struct NewGameDialog: View {
    var onCancel: () -> Void
    var onConfirm: () -> Void

    init(onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        ParchmentDialog.newGame(onCancel: onCancel, onConfirm: onConfirm)
    }
}

/// Convenience wrapper: `ClearStatsDialog(onCancel:onConfirm:)`.
struct ClearStatsDialog: View {
    var onCancel: () -> Void
    var onConfirm: () -> Void

    init(onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        ParchmentDialog.clearStats(onCancel: onCancel, onConfirm: onConfirm)
    }
}

// MARK: - Host

/// Renders whatever `nav.dialog` currently is and wires it to the store.
/// Apply ABOVE the screen switch so dialogs work on every page:
/// `MainView().appDialogOverlay(store: store, nav: nav)`
struct DialogHost: View {
    @ObservedObject var store: GameStore
    @ObservedObject var nav: Nav

    init(store: GameStore, nav: Nav) {
        self.store = store
        self.nav = nav
    }

    var body: some View {
        ZStack {
            if let dialog = nav.dialog {
                dialogView(dialog)
                    .id("\(dialog)#\(nav.dialogToken)")
            }
        }
        .animation(Nav.dialogAnimation, value: nav.dialog)
    }

    @ViewBuilder
    private func dialogView(_ dialog: AppDialog) -> some View {
        switch dialog {
        case .newGame:
            ParchmentDialog.newGame(
                onCancel: { nav.dismissDialog() },
                onConfirm: {
                    nav.dismissDialog()
                    store.newGame()
                }
            )
        case .clearStats:
            ParchmentDialog.clearStats(
                onCancel: { nav.dismissDialog() },
                onConfirm: {
                    nav.dismissDialog()
                    store.clearStats()
                }
            )
        }
    }
}

extension View {
    /// Overlays the app's dialog host. Put this on the outermost content view.
    func appDialogOverlay(store: GameStore, nav: Nav) -> some View {
        overlay(DialogHost(store: store, nav: nav))
    }
}

#if DEBUG
#Preview("New game dialog") {
    ZStack {
        PaperBackground()
        ParchmentDialog.newGame(onCancel: {}, onConfirm: {})
    }
}

#Preview("Clear stats dialog") {
    ZStack {
        PaperBackground()
        ParchmentDialog.clearStats(onCancel: {}, onConfirm: {})
    }
}
#endif
