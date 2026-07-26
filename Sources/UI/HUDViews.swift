import SwiftUI
import Combine

// MARK: - Shared main-screen metrics

enum HUDMetrics {
    static let hPadding: CGFloat = 20
    static let vGap: CGFloat = 10
    static let topPadding: CGFloat = 4
    /// Matches hPadding so the bottom bar clears PaperBackground's 16pt inner
    /// frame rule instead of chopping it into fragments.
    static let bottomPadding: CGFloat = 20

    static let scoreCardHeight: CGFloat = 62
    static let powerCardHeight: CGFloat = 74
    /// Head-room above the power-up cards so the count badges are not clipped.
    static let powerBadgeInset: CGFloat = 6
    static let bottomBarHeight: CGFloat = 44

    /// Everything the game screen spends other than the banner and the board:
    /// three fixed-height rows, the five inter-row gaps (banner|score|power|
    /// board|spacer|bar) and the outer vertical padding.
    static var reservedHeight: CGFloat {
        scoreCardHeight
            + powerCardHeight + powerBadgeInset
            + bottomBarHeight
            + vGap * 5
            + topPadding + bottomPadding
    }
}

// MARK: - Score / Best

struct ScoreRow: View {
    @EnvironmentObject private var store: GameStore
    @State private var shineTrigger = 0

    var body: some View {
        HStack(spacing: 12) {
            ScoreCard(label: "SCORE", value: store.displayScore, identifier: "score_value")
            ScoreCard(label: "BEST", value: store.best, identifier: "best_value")
                .goldenShine(trigger: shineTrigger, cornerRadius: 14)
        }
        .frame(height: HUDMetrics.scoreCardHeight)
        .onReceive(store.events) { event in
            if case .newBest = event { shineTrigger += 1 }
        }
    }
}

struct ScoreCard: View {
    let label: String
    let value: Int
    let identifier: String

    var body: some View {
        VStack(spacing: 1) {
            Text(label)
                .font(Theme.labelFont(11))
                .tracking(1.6)
                .foregroundStyle(Theme.inkSoft)
            Text(verbatim: "\(value)")
                .font(Theme.numberFont(24))
                .monospacedDigit()
                .contentTransition(.numericText())
                // Must not exceed the store's ~25ms tick step, or successive
                // transitions overlap and the digits smear into an illegible
                // double-exposure for the whole count-up.
                .animation(.linear(duration: 0.02), value: value)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.cardParchment)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.gold, lineWidth: 1.5)
        )
        .shadow(color: Theme.ink.opacity(0.14), radius: 3, x: 0, y: 2)
    }
}

// MARK: - Power-ups

struct PowerUpRow: View {
    @EnvironmentObject private var store: GameStore

    @State private var bounce: [PowerUpKind: Int] = [:]
    /// Per-kind burst token: a fresh value per award gives each SparkleBurst a
    /// fresh view identity so back-to-back awards each sparkle.
    @State private var sparkTokens: [PowerUpKind: Int] = [:]
    @State private var sparkSeq = 0

    var body: some View {
        HStack(spacing: 10) {
            card(.undo, title: "Undo", art: Theme.artIconUndo, symbol: "wand.and.stars") {
                Haptics.select()
                store.undo()
            }
            card(.kill, title: "Kill", art: Theme.artIconKill, symbol: "scope") {
                Haptics.select()
                store.toggleTargeting()
            }
            card(.nuke, title: "Nuke", art: Theme.artIconNuke, symbol: "flame.fill") {
                Haptics.select()
                store.nuke()
            }
        }
        .frame(height: HUDMetrics.powerCardHeight)
        .padding(.top, HUDMetrics.powerBadgeInset)
        .onReceive(store.events) { event in
            guard case .chargeEarned(let kind) = event else { return }
            bounce[kind, default: 0] += 1
            sparkSeq += 1
            let token = sparkSeq
            sparkTokens[kind] = token
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                if sparkTokens[kind] == token { sparkTokens[kind] = nil }
            }
        }
    }

    private func count(_ kind: PowerUpKind) -> Int { store.charges[kind] ?? 0 }

    @ViewBuilder
    private func card(_ kind: PowerUpKind,
                      title: String,
                      art: String,
                      symbol: String,
                      action: @escaping () -> Void) -> some View {
        let available = count(kind)
        // Kill/nuke go dormant at 0 charges and while the game-over overlay is
        // up (the store refuses them there). Undo follows `canUndo` — the
        // affordability the store actually enforces (snapshot balance, so a
        // charge earned by the undone move can't pay for its own undo) —
        // otherwise the card sits lit-but-inert for one move after every
        // charge-earning merge from a 0 balance. The badge still shows the
        // raw count per the contract.
        let blocked = store.isGameOverShown && kind != .undo
        let fireable = (kind == .undo) ? store.canUndo : available > 0
        let active = fireable && !blocked
        let highlighted = (kind == .kill && store.isTargeting)

        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                VStack(spacing: 3) {
                    icon(art: art, symbol: symbol)
                        .frame(height: HUDMetrics.powerCardHeight * 0.46)
                    Text(title)
                        .font(Theme.labelFont(13))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(PowerUpCardStyle(highlighted: highlighted))
            .disabled(!active)
            .accessibilityIdentifier("btn_\(kind.rawValue)")

            ZStack {
                ChargeBadge(kind: kind, count: available, bounce: bounce[kind] ?? 0)
                if let token = sparkTokens[kind] {
                    SparkleBurst(radius: 22)
                        .id(token)
                }
            }
            .offset(x: 7, y: -7)
            .allowsHitTesting(false)
        }
        .saturation(active ? 1 : 0)
        .opacity(active ? 1 : 0.5)
        .animation(.easeOut(duration: 0.22), value: active)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func icon(art: String, symbol: String) -> some View {
        if let image = artImage(art) {
            image
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(Theme.inkSoft)
                .padding(2)
        }
    }
}

/// Golden circular count badge pinned to a power-up card's top-right corner.
struct ChargeBadge: View {
    let kind: PowerUpKind
    let count: Int
    let bounce: Int

    @State private var scale: CGFloat = 1

    var body: some View {
        Text(verbatim: "\(count)")
            .font(Theme.numberFont(13))
            .monospacedDigit()
            .foregroundStyle(Theme.ink)
            .frame(width: 24, height: 24)
            .background(
                Circle().fill(
                    LinearGradient(colors: [Theme.goldBright, Theme.gold],
                                   startPoint: .top,
                                   endPoint: .bottom)
                )
            )
            .overlay(Circle().strokeBorder(Theme.ink.opacity(0.35), lineWidth: 1))
            .shadow(color: Theme.ink.opacity(0.28), radius: 2, x: 0, y: 1)
            .scaleEffect(scale)
            .accessibilityIdentifier("badge_\(kind.rawValue)")
            // Two animated legs across separate runloop turns: setting 1.5 and
            // restoring 1 in one handler leaves the rendered value unchanged,
            // so no spring would ever run.
            .onChange(of: bounce) { _, _ in
                withAnimation(.spring(response: 0.18, dampingFraction: 0.5)) { scale = 1.5 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.38)) { scale = 1 }
                }
            }
    }
}

struct PowerUpCardStyle: ButtonStyle {
    var highlighted: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(highlighted ? Theme.goldBright.opacity(0.55) : Theme.cardParchment)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlighted ? Theme.goldBright : Theme.gold,
                                  lineWidth: highlighted ? 2.5 : 1.5)
            )
            .shadow(color: Theme.ink.opacity(0.14), radius: 3, x: 0, y: 2)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .brightness(configuration.isPressed ? -0.05 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.22), value: highlighted)
    }
}

// MARK: - Bottom bar

struct BottomBar: View {
    @EnvironmentObject private var store: GameStore
    @EnvironmentObject private var nav: Nav

    var body: some View {
        HStack(spacing: 10) {
            Button("New Game") {
                press()
                nav.present(.newGame)
            }
            .accessibilityIdentifier("btn_newgame")

            Button("Stats") {
                press()
                nav.go(to: .stats)
            }
            .accessibilityIdentifier("btn_stats")

            Button("Settings") {
                press()
                nav.go(to: .settings)
            }
            .accessibilityIdentifier("btn_settings")
        }
        .buttonStyle(ParchmentButtonStyle())
        .frame(height: HUDMetrics.bottomBarHeight)
    }

    private func press() {
        Haptics.select()
        AudioManager.shared.play(.button)
    }
}

// MARK: - Game over

struct GameOverOverlay: View {
    @EnvironmentObject private var store: GameStore
    var cornerRadius: CGFloat = 20

    var body: some View {
        ZStack {
            // Warm sepia stack instead of a cold grey slab: the blurred
            // losing board stays faintly readable underneath.
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.thinMaterial)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Theme.paperBase.opacity(0.45))
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Theme.ink.opacity(0.18))

            VStack(spacing: 6) {
                Text("Game Over")
                    .font(Theme.titleFont(34))
                    .foregroundStyle(Theme.ink)
                    .shadow(color: Theme.cardParchment.opacity(0.8), radius: 3, x: 0, y: 1)

                Text(verbatim: "Score \(store.displayScore)")
                    .font(Theme.labelFont(15))
                    .foregroundStyle(Theme.inkSoft)
                    .padding(.bottom, 10)

                HStack(spacing: 10) {
                    Button("New Game") {
                        Haptics.select()
                        store.newGame()
                    }
                    .buttonStyle(ParchmentButtonStyle(prominent: true))
                    .accessibilityIdentifier("btn_gameover_newgame")

                    // `canUndo`, not the charge count: a restored dead board has
                    // charges but no snapshot, and the button would be inert.
                    if store.canUndo {
                        Button("Undo") {
                            Haptics.select()
                            store.undo()
                        }
                        .buttonStyle(ParchmentButtonStyle())
                        .accessibilityIdentifier("btn_gameover_undo")
                    }
                }
            }
            .padding(20)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gameover_overlay")
    }
}

// MARK: - Win banner

struct WinBannerView: View {
    @EnvironmentObject private var store: GameStore

    @State private var glow: CGFloat = 0.9

    var body: some View {
        VStack(spacing: 6) {
            Text("You made 2048!")
                .font(Theme.titleFont(26))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("Keep going for a bigger cat.")
                .font(Theme.labelFont(13))
                .foregroundStyle(Theme.inkSoft)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.cardParchment)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.goldBright, lineWidth: 2.5)
        )
        .shadow(color: Theme.goldBright.opacity(0.75), radius: 18 * glow, x: 0, y: 0)
        .shadow(color: Theme.ink.opacity(0.3), radius: 8, x: 0, y: 6)
        .overlay(alignment: .topLeading) { SparkleBurst(radius: 26).offset(x: -4, y: -2) }
        .overlay(alignment: .topTrailing) { SparkleBurst(radius: 22).offset(x: 4, y: 6) }
        .overlay(alignment: .bottomTrailing) { SparkleBurst(radius: 24).offset(x: -2, y: 4) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("win_banner")
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {
            Haptics.select()
            store.dismissWinBanner()
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                glow = 0.35
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { store.dismissWinBanner() }
        }
    }
}
