import SwiftUI

// MARK: - Storybook parchment theme. OWNED BY INTEGRATOR — shared by all UI code.

enum Theme {
    // Colors
    static let paperBase = Color(red: 0.93, green: 0.87, blue: 0.74)       // aged paper
    static let cardParchment = Color(red: 0.97, green: 0.93, blue: 0.84)   // lighter card
    static let boardPanel = Color(red: 0.87, green: 0.79, blue: 0.62)      // raised board panel
    static let cellColor = Color(red: 0.82, green: 0.73, blue: 0.55)       // empty cell
    static let ink = Color(red: 0.29, green: 0.21, blue: 0.13)             // dark brown text
    static let inkSoft = Color(red: 0.45, green: 0.36, blue: 0.26)         // softer label text
    static let gold = Color(red: 0.79, green: 0.63, blue: 0.29)            // golden borders
    static let goldBright = Color(red: 0.93, green: 0.78, blue: 0.42)      // shine / badges
    static let dimOverlay = ink.opacity(0.42)   // warm brown dim keeps the parchment cast

    // Fonts — storybook serif
    static func titleFont(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .serif) }
    static func labelFont(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .serif) }
    static func numberFont(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded) }

    // Art asset file names (loose PNGs in Resources/Art, load with Image(uiImage:) helper below)
    static let artPaperBackground = "paper_bg"
    static let artBannerLoaf = "banner_loaf"
    static let artIconUndo = "icon_undo"
    static let artIconKill = "icon_kill"
    static let artIconNuke = "icon_nuke"
    static func artCat(forValue value: Int) -> String { "cat_\(value)" }  // cat_2 ... cat_2048

    /// Dominant background colors matching each cat portrait (used as tile fallback / border tint).
    static func catColor(forValue value: Int) -> Color {
        switch value {
        case 2: return Color(red: 0.78, green: 0.78, blue: 0.80)
        case 4: return Color(red: 0.95, green: 0.72, blue: 0.42)
        case 8: return Color(red: 0.96, green: 0.75, blue: 0.80)
        case 16: return Color(red: 0.85, green: 0.70, blue: 0.48)
        case 32: return Color(red: 0.20, green: 0.24, blue: 0.32)
        case 64: return Color(red: 0.55, green: 0.36, blue: 0.24)
        case 128: return Color(red: 0.36, green: 0.32, blue: 0.55)
        case 256: return Color(red: 0.42, green: 0.55, blue: 0.36)
        case 512: return Color(red: 0.72, green: 0.30, blue: 0.30)
        case 1024: return Color(red: 0.85, green: 0.87, blue: 0.95)
        case 2048: return Color(red: 0.30, green: 0.20, blue: 0.50)
        default: return Color(red: 0.60, green: 0.52, blue: 0.40)
        }
    }
}

/// Loads loose PNG art from the bundle; falls back to nil if missing so UI can draw a styled placeholder.
func artImage(_ name: String) -> Image? {
    guard let ui = UIImage(named: name) ?? loadArtFile(name) else { return nil }
    return Image(uiImage: ui)
}

private func loadArtFile(_ name: String) -> UIImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
    return UIImage(contentsOfFile: url.path)
}

// MARK: - Board geometry

enum BoardMetrics {
    static let size = 5
    static let cellSpacing: CGFloat = 8
    static let panelPadding: CGFloat = 10

    static func cellSide(boardWidth: CGFloat) -> CGFloat {
        (boardWidth - 2 * panelPadding - CGFloat(size - 1) * cellSpacing) / CGFloat(size)
    }

    /// Center of a cell in the board panel's local coordinate space.
    static func cellCenter(_ coord: Coord, boardWidth: CGFloat) -> CGPoint {
        let side = cellSide(boardWidth: boardWidth)
        let x = panelPadding + CGFloat(coord.col) * (side + cellSpacing) + side / 2
        let y = panelPadding + CGFloat(coord.row) * (side + cellSpacing) + side / 2
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Shared button styles

struct ParchmentButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.labelFont(17))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(prominent ? Theme.goldBright.opacity(0.55) : Theme.cardParchment)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.gold, lineWidth: 1.5)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .brightness(configuration.isPressed ? -0.05 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
