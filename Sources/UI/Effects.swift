import SwiftUI

// MARK: - Transient effect payloads
//
// Lightweight value types the board keeps in @State for the ~1s a micro-effect
// lives. Nothing here allocates a particle system — a handful of SwiftUI shapes
// with a single onAppear animation each.

/// A floating "+N" that rises out of a merge cell.
struct FloatingScoreItem: Identifiable, Equatable {
    let id = UUID()
    let amount: Int
    let coord: Coord
}

/// A dust puff left behind by a destroyed tile.
struct DustPuffItem: Identifiable, Equatable {
    let id = UUID()
    let coord: Coord
    /// Slightly bigger, darker puff for nuke blasts.
    var strong: Bool = false
}

// MARK: - Floating "+N"

struct FloatingScoreLabel: View {
    let amount: Int
    var size: CGFloat = 20
    /// How far the label rises. Callers clamp it so a top-row merge cannot
    /// fly out of the board panel. Defaults to the full arc.
    var travel: CGFloat? = nil

    @State private var rise: CGFloat = 0
    @State private var scale: CGFloat = 0.55
    @State private var opacity: Double = 0

    var body: some View {
        Text(verbatim: "+\(amount)")
            .font(Theme.numberFont(size))
            .foregroundStyle(Theme.goldBright)
            // Tight dark ring + soft drop shadow: keeps the gilded fill
            // readable against pale parchment and pale tiles alike.
            .shadow(color: Theme.ink.opacity(0.95), radius: 0.8, x: 0, y: 0)
            .shadow(color: Theme.ink.opacity(0.7), radius: 2.5, x: 0, y: 1.5)
            .scaleEffect(scale)
            .offset(y: rise)
            .opacity(opacity)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.55)) {
                    scale = 1
                    opacity = 1
                }
                withAnimation(.easeOut(duration: 0.85)) {
                    rise = -(travel ?? size * 2.4)
                }
                withAnimation(.easeIn(duration: 0.32).delay(0.5)) {
                    opacity = 0
                    scale = 0.85
                }
            }
    }
}

// MARK: - Dust puff (kill / nuke)

struct DustPuffView: View {
    var strong: Bool = false
    var tint: Color = Theme.inkSoft

    @State private var progress: CGFloat = 0

    private var motes: Int { strong ? 9 : 6 }

    var body: some View {
        ZStack {
            ForEach(0..<motes, id: \.self) { i in
                let angle = (Double(i) / Double(motes)) * 2 * .pi + (strong ? 0.3 : 0)
                let spread = (strong ? 34.0 : 24.0) * Double(progress)
                Circle()
                    .fill(tint.opacity(0.5))
                    .frame(width: strong ? 11 : 8, height: strong ? 11 : 8)
                    .scaleEffect(0.45 + progress * 1.1)
                    .offset(x: CGFloat(cos(angle) * spread), y: CGFloat(sin(angle) * spread))
                    .opacity(Double(1 - progress))
            }
            Circle()
                .strokeBorder(tint.opacity(0.35), lineWidth: 2)
                .frame(width: strong ? 60 : 44, height: strong ? 60 : 44)
                .scaleEffect(0.3 + progress)
                .opacity(Double(1 - progress))
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeOut(duration: strong ? 0.65 : 0.5)) { progress = 1 }
        }
    }
}

// MARK: - Sparkle

/// A soft four-point star used for charge-earned bursts.
struct SparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        let w = r * 0.20
        p.move(to: CGPoint(x: c.x, y: c.y - r))
        p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y - w))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + w, y: c.y + w))
        p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y + w))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - w, y: c.y - w))
        p.closeSubpath()
        return p
    }
}

struct SparkleBurst: View {
    var radius: CGFloat = 20
    var count: Int = 5
    var tint: Color = Theme.goldBright

    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            SparkleShape()
                .fill(Color.white.opacity(0.9))
                .frame(width: 16, height: 16)
                .scaleEffect(0.4 + progress * 1.3)
                .opacity(Double(1 - progress))

            ForEach(0..<count, id: \.self) { i in
                let angle = (Double(i) / Double(count)) * 2 * .pi - .pi / 2
                SparkleShape()
                    .fill(tint)
                    .frame(width: 9, height: 9)
                    .rotationEffect(.degrees(Double(progress) * 90))
                    .offset(x: CGFloat(cos(angle)) * radius * progress,
                            y: CGFloat(sin(angle)) * radius * progress)
                    .opacity(Double(1 - progress) * 0.95)
                    .scaleEffect(0.5 + Double(1 - progress) * 0.8)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeOut(duration: 0.7)) { progress = 1 }
        }
    }
}

// MARK: - Screen shake

/// Decaying shake driven by `amount` animating 1 → 0.
struct ShakeEffect: GeometryEffect {
    var amount: CGFloat
    var travel: CGFloat = 11
    var shakes: CGFloat = 3.5

    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard amount > 0 else { return ProjectionTransform(.identity) }
        let dx = sin(amount * .pi * shakes * 2) * travel * amount
        let dy = cos(amount * .pi * shakes * 2.6) * travel * 0.55 * amount
        return ProjectionTransform(CGAffineTransform(translationX: dx, y: dy))
    }
}

// MARK: - Golden shine sweep

struct GoldenShineModifier: ViewModifier {
    var trigger: Int
    var cornerRadius: CGFloat = 14

    @State private var phase: CGFloat = -1.5
    @State private var glow: Double = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0),
                            Theme.goldBright.opacity(0.26),
                            Color.white.opacity(0.40),
                            Theme.goldBright.opacity(0.26),
                            Color.white.opacity(0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.6, height: geo.size.height * 2.4)
                    .rotationEffect(.degrees(18))
                    // Soft alphas + blur keep plusLighter from clipping to a
                    // hard white wedge; reads as a sheen, not a torn patch.
                    .blur(radius: 12)
                    .offset(x: phase * geo.size.width, y: -geo.size.height * 0.7)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .blendMode(.plusLighter)
                .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.goldBright, lineWidth: 2)
                    .opacity(glow)
                    .allowsHitTesting(false)
            }
            .onChange(of: trigger) { _, _ in
                phase = -1.5
                glow = 1
                // Deferred so the reset frame is presented first: animating
                // from a value SwiftUI never rendered is a no-op, which is why
                // the glow ring never showed and the sweep only played once.
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.9)) { phase = 1.5 }
                    withAnimation(.easeOut(duration: 1.0)) { glow = 0 }
                }
            }
    }
}

extension View {
    /// Golden shimmer sweep — bump `trigger` to replay it.
    func goldenShine(trigger: Int, cornerRadius: CGFloat = 14) -> some View {
        modifier(GoldenShineModifier(trigger: trigger, cornerRadius: cornerRadius))
    }
}

// MARK: - Wiggle (kill targeting)

struct WiggleModifier: ViewModifier {
    let active: Bool
    var amplitude: Double = 3.5
    var period: Double = 0.17

    @State private var rotation: Double = 0

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(rotation))
            .onAppear { if active { start() } }
            .onChange(of: active) { _, isActive in
                if isActive { start() } else { stop() }
            }
    }

    private func start() {
        rotation = -amplitude
        // Deferred a runloop turn so the -amplitude extreme renders first —
        // coalesced writes would wiggle 0…+amplitude at half travel.
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: period).repeatForever(autoreverses: true)) {
                rotation = amplitude
            }
        }
    }

    private func stop() {
        withAnimation(.easeOut(duration: 0.14)) { rotation = 0 }
    }
}

extension View {
    /// Small repeating rotation used for "tap me" targeting mode.
    func wiggling(_ active: Bool, amplitude: Double = 3.5, period: Double = 0.17) -> some View {
        modifier(WiggleModifier(active: active, amplitude: amplitude, period: period))
    }
}

// MARK: - Sweep band (new game)

/// A soft light band that wipes across the board when a new game starts.
struct SweepBand: View {
    var phase: CGFloat
    var cornerRadius: CGFloat = 20

    var body: some View {
        GeometryReader { geo in
            LinearGradient(
                colors: [
                    Color.white.opacity(0),
                    Color.white.opacity(0.55),
                    Theme.goldBright.opacity(0.35),
                    Color.white.opacity(0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: geo.size.width * 0.42, height: geo.size.height * 2.2)
            .rotationEffect(.degrees(14))
            .offset(x: phase * geo.size.width, y: -geo.size.height * 0.6)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}
