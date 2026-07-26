import SwiftUI

// MARK: - Settings page (UI-PAGES)
//
// Volume sliders write to the store continuously (so music/sfx respond while you
// drag) and fire a short preview sample on release. Works either injected
// (`SettingsView(store:nav:)`) or from the environment (`SettingsView()`).

struct SettingsView: View {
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
            SettingsPage(store: injected.store, nav: injected.nav, showsBackground: showsBackground)
        } else {
            SettingsEnvironmentBridge(showsBackground: showsBackground)
        }
    }
}

private struct SettingsEnvironmentBridge: View {
    @EnvironmentObject private var store: GameStore
    @EnvironmentObject private var nav: Nav
    let showsBackground: Bool

    var body: some View {
        SettingsPage(store: store, nav: nav, showsBackground: showsBackground)
    }
}

// MARK: - Page

private struct SettingsPage: View {
    @ObservedObject var store: GameStore
    @ObservedObject var nav: Nav
    let showsBackground: Bool

    /// Brief confirmation flash after "Clear Game Progress" (no dialog for that one).
    @State private var progressCleared = false

    var body: some View {
        ZStack {
            if showsBackground {
                PaperBackground()
            }

            VStack(spacing: 16) {
                PageHeaderBar(title: "Settings") { nav.goBack() }

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 18) {
                        soundPanel
                        dataPanel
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
        .accessibilityIdentifier("settings_page")
    }

    // MARK: Sound

    private var soundPanel: some View {
        PageParchmentPanel {
            VStack(spacing: 4) {
                SettingsSectionTitle(text: "Sound")

                VolumeSliderRow(
                    title: "Music",
                    sliderIdentifier: "slider_music",
                    percentIdentifier: "label_music_pct",
                    value: Binding(
                        get: { store.musicVolume },
                        set: { store.musicVolume = $0 }
                    ),
                    onRelease: { store.previewSound() }
                )

                Rectangle()
                    .fill(Theme.gold.opacity(0.26))
                    .frame(height: 1)
                    .padding(.horizontal, 14)
                    .accessibilityHidden(true)

                VolumeSliderRow(
                    title: "Sounds",
                    sliderIdentifier: "slider_sounds",
                    percentIdentifier: "label_sounds_pct",
                    value: Binding(
                        get: { store.soundVolume },
                        set: { store.soundVolume = $0 }
                    ),
                    onRelease: { store.previewSound() }
                )
            }
            .padding(.vertical, 10)
        }
    }

    // MARK: Data

    private var dataPanel: some View {
        PageParchmentPanel {
            VStack(spacing: 14) {
                SettingsSectionTitle(text: "Game Data")

                VStack(spacing: 6) {
                    Button("Clear Game Progress") {
                        AudioManager.shared.play(.button)
                        store.clearProgress()
                        withAnimation(.easeOut(duration: 0.18)) { progressCleared = true }
                    }
                    .buttonStyle(ParchmentButtonStyle())
                    .accessibilityIdentifier("btn_clear_progress")

                    Text(progressCleared
                         ? "Board and score reset. Best score and stats kept."
                         : "Resets the board, score, and power-ups. Keeps your best score and stats.")
                        .font(Theme.labelFont(12))
                        .foregroundStyle(progressCleared ? Theme.ink : Theme.inkSoft.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 18)
                }

                VStack(spacing: 6) {
                    Button("Clear Stats") {
                        AudioManager.shared.play(.button)
                        nav.present(.clearStats)
                    }
                    .buttonStyle(ParchmentButtonStyle())
                    .accessibilityIdentifier("btn_clear_stats")

                    Text("Permanently resets your best score and every counter on the Stats page.")
                        .font(Theme.labelFont(12))
                        .foregroundStyle(Theme.inkSoft.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 18)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
        .task(id: progressCleared) {
            guard progressCleared else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) { progressCleared = false }
        }
    }
}

// MARK: - Pieces

private struct SettingsSectionTitle: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(Theme.labelFont(12))
            .kerning(1.6)
            .foregroundStyle(Theme.inkSoft.opacity(0.85))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct VolumeSliderRow: View {
    let title: String
    let sliderIdentifier: String
    let percentIdentifier: String
    @Binding var value: Double
    var onRelease: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text(title)
                    .font(Theme.labelFont(16))
                    .foregroundStyle(Theme.ink)

                Spacer(minLength: 8)

                Text(percentText)
                    .font(Theme.numberFont(15))
                    .foregroundStyle(Theme.inkSoft)
                    .monospacedDigit()
                    .accessibilityIdentifier(percentIdentifier)
            }

            HStack(spacing: 10) {
                Image(systemName: value <= 0.001 ? "speaker.slash" : "speaker")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkSoft.opacity(0.7))
                    .frame(width: 16)
                    .accessibilityHidden(true)

                Slider(
                    value: $value,
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing { onRelease() }
                    }
                )
                .tint(Theme.gold)
                .accessibilityIdentifier(sliderIdentifier)
                .accessibilityLabel(Text(title))

                Image(systemName: "speaker.wave.2")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkSoft.opacity(0.7))
                    .frame(width: 16)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var percentText: String {
        let clamped = min(max(value.isFinite ? value : 0, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }
}

#if DEBUG
#Preview("Settings") {
    SettingsView()
        .environmentObject(GameStore())
        .environmentObject(Nav())
}
#endif

// MARK: - UIKit appearance for slider thumbs (SwiftUI cannot restyle them)

enum ParchmentSliderStyle {
    /// Must run before the first UISlider is created (call from App.init).
    @MainActor static func apply() {
        let proxy = UISlider.appearance()
        proxy.setThumbImage(thumb, for: .normal)
        proxy.setThumbImage(thumb, for: .highlighted)
        proxy.maximumTrackTintColor = UIColor(Theme.gold.opacity(0.28))
    }

    private static let thumb: UIImage = {
        let d: CGFloat = 26
        let line: CGFloat = 2
        return UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { ctx in
            let rect = CGRect(x: line / 2, y: line / 2, width: d - line, height: d - line)
            UIColor(Theme.cardParchment).setFill()
            ctx.cgContext.fillEllipse(in: rect)
            UIColor(Theme.gold).setStroke()
            ctx.cgContext.setLineWidth(line)
            ctx.cgContext.strokeEllipse(in: rect)
        }
    }()
}
