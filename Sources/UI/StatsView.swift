import SwiftUI

// MARK: - Stats page (UI-PAGES)
//
// Read-only ledger of everything the store tracks. Works either injected
// (`StatsView(store:nav:)`) or from the environment (`StatsView()`).

struct StatsView: View {
    private let injected: (store: GameStore, nav: Nav)?
    private let showsBackground: Bool

    init(store: GameStore, nav: Nav, showsBackground: Bool = true) {
        self.injected = (store, nav)
        self.showsBackground = showsBackground
    }

    init(showsBackground: Bool = true) {
        self.injected = nil
        self.showsBackground = showsBackground
    }

    var body: some View {
        if let injected {
            StatsPage(store: injected.store, nav: injected.nav, showsBackground: showsBackground)
        } else {
            StatsEnvironmentBridge(showsBackground: showsBackground)
        }
    }
}

private struct StatsEnvironmentBridge: View {
    @EnvironmentObject private var store: GameStore
    @EnvironmentObject private var nav: Nav
    let showsBackground: Bool

    var body: some View {
        StatsPage(store: store, nav: nav, showsBackground: showsBackground)
    }
}

// MARK: - Page

private struct StatsPage: View {
    @ObservedObject var store: GameStore
    @ObservedObject var nav: Nav
    let showsBackground: Bool

    var body: some View {
        ZStack {
            if showsBackground {
                PaperBackground()
            }

            VStack(spacing: 16) {
                PageHeaderBar(title: "Your Stats") { nav.goBack() }

                ScrollView(.vertical, showsIndicators: false) {
                    PageParchmentPanel {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    Rectangle()
                                        .fill(Theme.gold.opacity(0.26))
                                        .frame(height: 1)
                                        .padding(.horizontal, 14)
                                        .accessibilityHidden(true)
                                }
                                StatsRow(item: item)
                            }
                        }
                        .padding(.vertical, 7)
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            // Keeps the page clear of the PaperBackground rules and corner flourishes.
            .padding(.horizontal, 30)
            .padding(.top, 46)
            .padding(.bottom, 58)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stats_page")
    }

    private var items: [StatItem] {
        let stats = store.stats
        return [
            StatItem(id: "stat_games_started", label: "Games started", value: "\(stats.gamesStarted)"),
            StatItem(id: "stat_games_won", label: "Games won", value: "\(stats.gamesWon)"),
            StatItem(id: "stat_games_lost", label: "Games lost", value: "\(stats.gamesLost)"),
            StatItem(id: "stat_win_rate", label: "Win rate", value: Self.percentText(stats.winRate)),
            StatItem(id: "stat_best_score", label: "Best score", value: "\(store.best)"),
            StatItem(id: "stat_highest_tile", label: "Highest tile", value: "\(stats.highestTile)"),
            StatItem(id: "stat_total_moves", label: "Total moves", value: "\(stats.totalMoves)"),
            StatItem(id: "stat_total_merges", label: "Total merges", value: "\(stats.totalMerges)"),
            StatItem(id: "stat_undo_uses", label: "Undo uses", value: "\(stats.undoUses)"),
            StatItem(id: "stat_kill_uses", label: "Kill uses", value: "\(stats.killUses)"),
            StatItem(id: "stat_nuke_uses", label: "Nuke uses", value: "\(stats.nukeUses)")
        ]
    }

    /// 0...1 fraction → whole-percent string. No games played reads "0%".
    static func percentText(_ fraction: Double) -> String {
        guard fraction.isFinite, fraction > 0 else { return "0%" }
        let clamped = min(max(fraction, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }
}

// MARK: - Row

private struct StatItem: Identifiable {
    /// Doubles as the value's accessibility identifier.
    let id: String
    let label: String
    let value: String
}

private struct StatsRow: View {
    let item: StatItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(item.label)
                .font(Theme.labelFont(16))
                .foregroundStyle(Theme.inkSoft)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Spacer(minLength: 8)

            Text(item.value)
                .font(Theme.numberFont(17))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // Label deliberately left as the raw value string so UI tests can
                // read the number straight off `app.staticTexts[id].label`.
                .accessibilityIdentifier(item.id)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

#if DEBUG
#Preview("Stats") {
    StatsView()
        .environmentObject(GameStore())
        .environmentObject(Nav())
}
#endif
