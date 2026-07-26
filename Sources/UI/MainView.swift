import SwiftUI
import Combine

/// Root view of the app: paper background, the current screen, the dialog
/// layer, and the little 3D cat wandering on top of everything.
struct MainView: View {
    @EnvironmentObject private var store: GameStore
    @EnvironmentObject private var nav: Nav

    /// Decaying screen shake (nuke).
    @State private var shake: CGFloat = 0
    /// Full-screen white flash (nuke).
    @State private var flash: Double = 0

    var body: some View {
        ZStack {
            PaperBackground()
                .ignoresSafeArea()

            screens
                .zIndex(0)

            Color.white
                .opacity(flash)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(5)

            // `Nav.dialog` is global state, so the single presenter lives here at
            // the root — UI-PAGES owns the dialog bodies and their wiring.
            DialogHost(store: store, nav: nav)
                .zIndex(10)

            if !CatOverlaySettings.disabled {
                // The cat must never block readability: it fades away while a
                // modal is up or when a text-heavy page (Stats/Settings) is
                // shown, and wanders freely over the game screen otherwise.
                let catHidden = nav.isPresentingDialog || nav.screen != .game
                    || store.isWinBannerShown || store.isGameOverShown
                CatOverlayView(isHidden: catHidden)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .opacity(catHidden ? 0 : 1)
                    .animation(.easeOut(duration: 0.3), value: catHidden)
                    .zIndex(20)
            }
        }
        .onAppear { Haptics.prepare() }
        .onReceive(store.events, perform: handle)
    }

    // MARK: - Screens

    private var screens: some View {
        ZStack {
            switch nav.screen {
            case .game:
                gameScreen
                    .transition(.appScreen)
            case .stats:
                // MainView already draws the paper; the pages skip their own copy.
                StatsView(showsBackground: false)
                    .transition(.appScreen)
            case .settings:
                SettingsView(showsBackground: false)
                    .transition(.appScreen)
            }
        }
        .animation(Nav.screenAnimation, value: nav.screen)
    }

    private var gameScreen: some View {
        GeometryReader { geo in
            let contentWidth = max(geo.size.width - HUDMetrics.hPadding * 2, 120)
            let bannerHeight = min(contentWidth * 0.40, 152)
            let available = geo.size.height - HUDMetrics.reservedHeight - bannerHeight
            let boardSide = max(min(contentWidth, available), 200)

            VStack(spacing: HUDMetrics.vGap) {
                BannerView(showTitle: store.hasMovedThisGame,
                           width: contentWidth,
                           height: bannerHeight)

                ScoreRow()

                PowerUpRow()

                BoardView(side: boardSide)
                    .frame(width: boardSide, height: boardSide)

                Spacer(minLength: 0)

                BottomBar()
            }
            .padding(.horizontal, HUDMetrics.hPadding)
            .padding(.top, HUDMetrics.topPadding)
            .padding(.bottom, HUDMetrics.bottomPadding)
            .frame(width: geo.size.width, height: geo.size.height)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("game_page")
            // Floats over the decorative loaf art: never covers the live
            // SCORE/BEST numbers or the power-up charge badges, and never
            // swallows board swipes during its ~3s.
            .overlay(alignment: .top) {
                winBanner(topInset: HUDMetrics.topPadding + max(bannerHeight * 0.25, 12))
            }
        }
        .modifier(ShakeEffect(amount: shake))
    }

    private func winBanner(topInset: CGFloat) -> some View {
        ZStack {
            if store.isWinBannerShown {
                WinBannerView()
                    .padding(.horizontal, 24)
                    .padding(.top, topInset)
                    .transition(.scale(scale: 0.82).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.72),
                   value: store.isWinBannerShown)
    }

    // MARK: - Global event reactions (haptics + screen-wide effects)

    private func handle(_ event: GameEvent) {
        switch event {
        case .invalidMove:
            Haptics.invalid()

        case .merged:
            Haptics.merge()
            CatOverlay.notifyMerge()

        case .chargeEarned:
            Haptics.charge()

        case .tileKilled:
            Haptics.kill()

        case .nukeBlast:
            Haptics.nuke()
            flash = 0.8
            shake = 1
            // Deferred one runloop turn so the off-values render before the
            // animated return (same pattern as pop/spawn/badge/shine fixes).
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.45)) { flash = 0 }
                withAnimation(.easeOut(duration: 0.55)) { shake = 0 }
            }

        case .win:
            Haptics.win()

        case .newGameSwept:
            Haptics.sweep()

        case .newBest, .scoreParticle:
            break
        }
    }
}
