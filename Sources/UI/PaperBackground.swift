import SwiftUI

// MARK: - Storybook parchment backdrop (UI-PAGES)
//
// Full-screen painted paper (falls back to a flat parchment wash when the art is
// missing) plus a hand-drawn feeling vector layer: a thin double-line frame,
// delicate corner curls, and a few small botanical sprigs along the edges.
// Everything here is decoration only — the whole stack is hit-testing-transparent
// and hidden from accessibility so it can never block or pollute content.

struct PaperBackground: View {
    /// Inset of the outer (heavier) frame line from the safe area.
    var outerInset: CGFloat = 12
    /// Inset of the inner (hairline) frame line from the safe area.
    var innerInset: CGFloat = 16
    /// Set false to draw only the paper surface (no frame / flourishes).
    var showsOrnaments: Bool = true

    init(outerInset: CGFloat = 12, innerInset: CGFloat = 16, showsOrnaments: Bool = true) {
        self.outerInset = outerInset
        self.innerInset = innerInset
        self.showsOrnaments = showsOrnaments
    }

    var body: some View {
        ZStack {
            PaperSurface()
                .ignoresSafeArea()
            if showsOrnaments {
                PaperOrnaments(outerInset: outerInset, innerInset: innerInset)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Paper surface

private struct PaperSurface: View {
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Theme.paperBase
                if let art = artImage(Theme.artPaperBackground) {
                    art
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    // Fallback wash: keeps the page warm and non-flat without art.
                    LinearGradient(
                        colors: [
                            Theme.cardParchment.opacity(0.85),
                            Theme.paperBase,
                            Theme.boardPanel.opacity(0.55)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                // Gentle vignette seats the frame into the paper.
                RadialGradient(
                    colors: [.clear, Theme.ink.opacity(0.10)],
                    center: .center,
                    startRadius: min(geo.size.width, geo.size.height) * 0.34,
                    endRadius: max(geo.size.width, geo.size.height) * 0.74
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: - Vector ornament layer

private struct PaperOrnaments: View {
    var outerInset: CGFloat
    var innerInset: CGFloat

    /// Real window safe-area insets.
    ///
    /// The ornament layer deliberately covers the whole screen (callers routinely
    /// wrap `PaperBackground` in `.ignoresSafeArea()`, which zeroes out anything
    /// `GeometryReader` would report), so the notch / home-indicator margins are
    /// read straight from the key window instead. Portrait-only iPhone, so they
    /// are stable for the life of the process; refreshed on appear and on
    /// activation in case the window was not laid out on the first body pass.
    @State private var safeArea: UIEdgeInsets = WindowSafeArea.current

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width - safeArea.left - safeArea.right, 1)
            let h = max(geo.size.height - safeArea.top - safeArea.bottom, 1)
            let corner = min(46, max(26, w * 0.115))

            ZStack {
                InsetFrameShape(inset: outerInset, radius: 16)
                    .stroke(Theme.gold.opacity(0.55), lineWidth: 1.4)
                InsetFrameShape(inset: innerInset, radius: 12)
                    .stroke(Theme.ink.opacity(0.20), lineWidth: 0.7)

                cornerFlourishes(width: w, height: h, side: corner)
                botanicals(width: w, height: h)
            }
            .frame(width: w, height: h)
            .offset(x: safeArea.left, y: safeArea.top)
        }
        .ignoresSafeArea()
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        let current = WindowSafeArea.current
        if current != safeArea { safeArea = current }
    }

    @ViewBuilder
    private func cornerFlourishes(width w: CGFloat, height h: CGFloat, side: CGFloat) -> some View {
        let m = innerInset + side / 2 + 1
        ForEach(0..<4, id: \.self) { i in
            CornerFlourish()
                .stroke(
                    Theme.gold.opacity(0.55),
                    style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round)
                )
                .frame(width: side, height: side)
                .rotationEffect(.degrees(Double(i) * 90))
                .position(
                    x: (i == 0 || i == 3) ? m : w - m,
                    y: (i == 0 || i == 1) ? m : h - m
                )
        }
    }

    @ViewBuilder
    private func botanicals(width w: CGFloat, height h: CGFloat) -> some View {
        let stroke = StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round)
        let tint = Theme.gold.opacity(0.42)
        Group {
            // Hanging from the top rule, centred.
            BotanicalSprig()
                .stroke(tint, style: stroke)
                .frame(width: 17, height: 46)
                .rotationEffect(.degrees(180))
                .position(x: w / 2, y: innerInset + 25)

            // Rising from the bottom rule, centred.
            BotanicalSprig()
                .stroke(tint, style: stroke)
                .frame(width: 17, height: 46)
                .position(x: w / 2, y: h - innerInset - 25)

            // Leaning in off the left rule, upper third.
            BotanicalSprig()
                .stroke(tint.opacity(0.82), style: stroke)
                .frame(width: 14, height: 38)
                .rotationEffect(.degrees(90))
                .position(x: innerInset + 21, y: h * 0.33)

            // Mirrored on the right rule, lower third.
            BotanicalSprig()
                .stroke(tint.opacity(0.82), style: stroke)
                .frame(width: 14, height: 38)
                .rotationEffect(.degrees(-90))
                .position(x: w - innerInset - 21, y: h * 0.67)
        }
    }
}

// MARK: - Window safe area

private enum WindowSafeArea {
    /// Key-window safe-area insets, or `.zero` before a window exists.
    @MainActor static var current: UIEdgeInsets {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return window?.safeAreaInsets ?? .zero
    }
}

// MARK: - Shapes

/// Rounded rectangle inset from the view bounds; the frame rules.
private struct InsetFrameShape: Shape {
    var inset: CGFloat
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 1, r.height > 1 else { return Path() }
        let radius = min(radius, min(r.width, r.height) / 2)
        return Path(roundedRect: r, cornerRadius: radius, style: .continuous)
    }
}

/// A small engraved curl for the top-leading corner. Rotate by 90/180/270 for the rest.
///
/// One corner-hugging sweep that springs off the top rule and lands on the leading
/// rule, a volute scrolling inward off its midpoint, and two tiny almond leaves
/// budding off the sweep. Everything is connected — no floating strokes.
private struct CornerFlourish: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        // Main sweep: rule → corner → rule.
        p.move(to: pt(1.00, 0.08))
        p.addCurve(to: pt(0.08, 1.00), control1: pt(0.46, 0.10), control2: pt(0.10, 0.46))

        // Volute: grows inward from the sweep's midpoint and spirals shut.
        p.move(to: pt(0.345, 0.345))
        p.addCurve(to: pt(0.74, 0.66), control1: pt(0.50, 0.40), control2: pt(0.70, 0.50))
        p.addCurve(to: pt(0.58, 0.78), control1: pt(0.80, 0.79), control2: pt(0.66, 0.85))
        p.addCurve(to: pt(0.65, 0.665), control1: pt(0.49, 0.73), control2: pt(0.55, 0.645))

        // Two leaves budding off the sweep, pointing into the page.
        appendLeaf(&p, base: pt(0.770, 0.111), tip: pt(0.95, 0.26), width: min(w, h) * 0.052)
        appendLeaf(&p, base: pt(0.111, 0.770), tip: pt(0.26, 0.95), width: min(w, h) * 0.052)

        return p
    }
}

/// Adds a slim closed almond (leaf) from `base` to `tip`, bulging `width` to each side.
private func appendLeaf(_ p: inout Path, base: CGPoint, tip: CGPoint, width: CGFloat) {
    let dx = tip.x - base.x
    let dy = tip.y - base.y
    let length = (dx * dx + dy * dy).squareRoot()
    guard length > 0.0001 else { return }
    let mid = CGPoint(x: (base.x + tip.x) / 2, y: (base.y + tip.y) / 2)
    // Unit normal to base→tip.
    let nx = -dy / length * width
    let ny = dx / length * width
    p.move(to: base)
    p.addQuadCurve(to: tip, control: CGPoint(x: mid.x + nx, y: mid.y + ny))
    p.addQuadCurve(to: base, control: CGPoint(x: mid.x - nx, y: mid.y - ny))
}

/// A slender stem with four alternating leaves, growing upward from the bottom edge.
private struct BotanicalSprig: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        // Stem.
        p.move(to: pt(0.50, 1.00))
        p.addQuadCurve(to: pt(0.54, 0.02), control: pt(0.33, 0.52))

        // Leaves: base on the stem, tip out to the side, drawn as a slim almond.
        func leaf(baseX: CGFloat, baseY: CGFloat, tipX: CGFloat, tipY: CGFloat, bow: CGFloat) {
            let base = pt(baseX, baseY)
            let tip = pt(tipX, tipY)
            let midX = (baseX + tipX) / 2
            let midY = (baseY + tipY) / 2
            p.move(to: base)
            p.addQuadCurve(to: tip, control: pt(midX + bow * 0.30, midY - bow * 0.55))
            p.addQuadCurve(to: base, control: pt(midX - bow * 0.30, midY + bow * 0.55))
        }

        leaf(baseX: 0.44, baseY: 0.80, tipX: 0.06, tipY: 0.68, bow: 0.22)
        leaf(baseX: 0.46, baseY: 0.62, tipX: 0.92, tipY: 0.52, bow: -0.22)
        leaf(baseX: 0.49, baseY: 0.42, tipX: 0.10, tipY: 0.30, bow: 0.20)
        leaf(baseX: 0.52, baseY: 0.24, tipX: 0.90, tipY: 0.15, bow: -0.20)

        // Small teardrop bud at the tip.
        p.move(to: pt(0.54, 0.02))
        p.addQuadCurve(to: pt(0.42, 0.11), control: pt(0.38, 0.01))
        p.addQuadCurve(to: pt(0.54, 0.02), control: pt(0.58, 0.13))

        return p
    }
}

// MARK: - Shared page chrome

/// Centred serif page title with a leading Back button. Used by StatsView / SettingsView.
struct PageHeaderBar: View {
    let title: String
    var backTitle: String = "Back"
    var backIdentifier: String = "btn_back"
    var onBack: () -> Void

    init(
        title: String,
        backTitle: String = "Back",
        backIdentifier: String = "btn_back",
        onBack: @escaping () -> Void
    ) {
        self.title = title
        self.backTitle = backTitle
        self.backIdentifier = backIdentifier
        self.onBack = onBack
    }

    var body: some View {
        ZStack {
            Text(title)
                .font(Theme.titleFont(28))
                .foregroundStyle(Theme.ink)
                .shadow(color: Theme.paperBase.opacity(0.8), radius: 0.5, x: 0, y: 1)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // Keeps a long title from sliding under the Back button.
                .padding(.horizontal, 92)
                .accessibilityAddTraits(.isHeader)

            HStack {
                Button(backTitle) {
                    AudioManager.shared.play(.button)
                    onBack()
                }
                .buttonStyle(ParchmentButtonStyle())
                .accessibilityIdentifier(backIdentifier)
                Spacer(minLength: 8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }
}

// MARK: - Shared page panel

/// Soft parchment card used to group rows on the Stats / Settings pages.
struct PageParchmentPanel<Content: View>: View {
    var cornerRadius: CGFloat = 18
    @ViewBuilder var content: Content

    init(cornerRadius: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.cardParchment.opacity(0.94))
                    .shadow(color: Theme.ink.opacity(0.16), radius: 8, x: 0, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.gold.opacity(0.75), lineWidth: 1.4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius - 4, style: .continuous)
                    .strokeBorder(Theme.ink.opacity(0.12), lineWidth: 0.6)
                    .padding(4)
            )
    }
}

#if DEBUG
#Preview("Paper background") {
    ZStack {
        PaperBackground()
        Text("2048 Cats!")
            .font(Theme.titleFont(34))
            .foregroundStyle(Theme.ink)
    }
}
#endif
