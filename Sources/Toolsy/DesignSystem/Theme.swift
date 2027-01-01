import SwiftUI

/// Layout constants. Spacing follows an 8-pt rhythm; radii are concentric: an inner shape's
/// radius is its container's radius minus the padding between them.
nonisolated enum Metrics {
    /// Outer width of the glass panel.
    static let panelWidth: CGFloat = 400
    /// Space between the window edge and the glass, so its rim and shadow are not clipped.
    static let panelInset: CGFloat = 8
    /// Space between the glass edge and the groups inside it.
    static let panelPadding: CGFloat = 10
    static let panelRadius: CGFloat = tileRadius + panelPadding
    static let tileSpacing: CGFloat = 8
    static let tileRadius: CGFloat = 22
    /// The padding of a group of rows.
    static let tilePadding: CGFloat = 14
    /// The padding of a tile of a grid, and how tall one row of a grid is at least.
    static let gridTilePadding: CGFloat = 13
    static let gridTileHeight: CGFloat = 100
    static let innerRadius: CGFloat = tileRadius - gridTilePadding
    static let rowMinHeight: CGFloat = 28
    static let headerHeight: CGFloat = 40
    /// The bar with the tabs at the bottom of the panel.
    static let tabBarHeight: CGFloat = 40
    static let badgeSize: CGFloat = 26
    static let controlHeight: CGFloat = 28
    static let iconButtonSize: CGFloat = 30
    /// What lies on a tile as a cell of its own (a fact, a row of facts).
    static let cellRadius: CGFloat = 11
}

extension TileSpan {
    /// How tall a tile is at least.
    @MainActor var minHeight: CGFloat {
        Metrics.gridTileHeight * CGFloat(rows) + Metrics.tileSpacing * CGFloat(rows - 1)
    }
}

extension Color {
    /// What Toolsy itself is drawn in: white on the dark panel, black on the light one. What is chosen, switched on or the
    /// one thing to do next is a surface of ink with the panel's own colour on it. Every other colour is a signal (something
    /// is on, needs attention or is wrong) or belongs to a mod.
    static let ink = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.96, alpha: 1) : NSColor(white: 0.1, alpha: 1)
    })

    /// Calls for attention, short of orange. The system's yellow all but vanishes on a white tile.
    static let attention = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemYellow
            : NSColor(srgbRed: 0.69, green: 0.48, blue: 0, alpha: 1)
    })

    /// The fill of the button that destroys something: a red its white label is read on in either appearance.
    static let destructive = Color(red: 0.8, green: 0.2, blue: 0.2)
}

/// Springs shared by every component, so the whole panel moves with one character.
enum Motion {
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.86)
    static let gentle = Animation.spring(response: 0.42, dampingFraction: 0.9)
    static let fade = Animation.easeInOut(duration: 0.18)
    /// The give of Liquid Glass: a thumb lifting into a lens and settling back, glass swelling under a press.
    static let liquid = Animation.spring(response: 0.3, dampingFraction: 0.58)
    /// A thumb or a selection travelling to its new place.
    static let travel = Animation.spring(response: 0.32, dampingFraction: 0.78)
    /// Light spreading over a tile.
    static let light = Animation.spring(response: 0.5, dampingFraction: 0.92)

    /// One tab taking the place of another, and the panel its height.
    static let tab = Animation.spring(response: 0.36, dampingFraction: 0.88)

    /// With Reduce Motion, movement becomes a short cross-fade-like ease.
    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? fade : animation
    }
}

/// The text styles of the panel (also the `style` values of a mod's `text` control).
enum TextStyle: String, CaseIterable, Sendable {
    case title, body, caption, mono

    var font: Font {
        switch self {
        case .title: .system(size: 15, weight: .semibold)
        case .body: .system(size: 13)
        case .caption: .system(size: 11)
        case .mono: .system(size: 12, design: .monospaced)
        }
    }
}

extension Font {
    static let rowLabel = Font.system(size: 13)
    static let rowValue = Font.system(size: 13).monospacedDigit()
    static let tileTitle = Font.system(size: 12, weight: .semibold)
    /// The title of a page.
    static let pageTitle = Font.system(size: 24, weight: .bold)
}

extension View {
    /// For text that changes by itself every second or so (a reading, a rate, a countdown): the new
    /// value simply replaces the old one. Morphing the glyphs (`.interpolate`, `.numericText`) redraws
    /// the text on the CPU for every frame of the transition, and with a few readings ticking each second
    /// the panel never stops animating.
    func tickingValue() -> some View {
        contentTransition(.identity)
    }
}
