import SwiftUI

/// Top-of-screen banner: the long bread-loaf cat with the app-rendered title
/// painted onto its body. The text crossfades from the first-run hint to the
/// app name once the player has made a move.
struct BannerView: View {
    /// `store.hasMovedThisGame` — false shows the hint, true shows the title.
    let showTitle: Bool
    let width: CGFloat
    let height: CGFloat

    private var titleText: String {
        showTitle ? "2048 Cats!" : "Swipe to merge!"
    }

    private var titleSize: CGFloat {
        min(max(height * 0.30, 20), 34)
    }

    var body: some View {
        ZStack {
            loaf
            title
        }
        .frame(width: width, height: height)
        .accessibilityElement(children: .contain)
    }

    // MARK: Loaf art

    @ViewBuilder
    private var loaf: some View {
        if let art = artImage(Theme.artBannerLoaf) {
            art
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipped()
                .shadow(color: Theme.ink.opacity(0.18), radius: 6, x: 0, y: 4)
        } else {
            loafPlaceholder
        }
    }

    /// Vector stand-in so the screen still reads correctly if the art is missing.
    private var loafPlaceholder: some View {
        let bodyHeight = height * 0.62
        let bread = Color(red: 0.85, green: 0.70, blue: 0.45)
        let crust = Color(red: 0.68, green: 0.50, blue: 0.28)
        return ZStack {
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [bread.opacity(0.98), crust.opacity(0.85)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(Capsule(style: .continuous).strokeBorder(crust, lineWidth: 2))
                .frame(width: width * 0.94, height: bodyHeight)
                .shadow(color: Theme.ink.opacity(0.18), radius: 5, x: 0, y: 4)

            // Little face at the left end.
            HStack(spacing: bodyHeight * 0.14) {
                Circle().fill(Theme.ink).frame(width: bodyHeight * 0.09, height: bodyHeight * 0.09)
                Circle().fill(Theme.ink).frame(width: bodyHeight * 0.09, height: bodyHeight * 0.09)
            }
            .offset(x: -width * 0.36, y: -bodyHeight * 0.06)

            // Sprout.
            Capsule()
                .fill(Color(red: 0.42, green: 0.58, blue: 0.34))
                .frame(width: bodyHeight * 0.07, height: bodyHeight * 0.24)
                .offset(x: -width * 0.35, y: -bodyHeight * 0.62)
        }
        .frame(width: width, height: height)
    }

    // MARK: Title text (rendered ON the loaf)

    private var title: some View {
        Text(titleText)
            .font(Theme.titleFont(titleSize))
            .foregroundStyle(Theme.ink)
            .shadow(color: Color.white.opacity(0.7), radius: 1, x: 0, y: 1)
            .shadow(color: Theme.ink.opacity(0.18), radius: 3, x: 0, y: 2)
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.45), value: showTitle)
            .accessibilityIdentifier("title_text")
            .frame(width: width * 0.66)
            // The loaf's face + paws live at the left end; nudge the words right
            // so they sit on the clear part of the body.
            .offset(x: width * 0.09, y: height * 0.02)
    }
}
