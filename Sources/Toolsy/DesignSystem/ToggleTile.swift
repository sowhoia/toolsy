import SwiftUI

/// A switch as a tile, as in Control Center: a click anywhere on it switches it, and on it turns to ink, which runs over it
/// from its symbol. `help` says what does not fit on it.
struct ToggleTile: View {
    private let title: String
    private let symbol: String
    private let help: String
    private let note: String?
    @Binding private var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, symbol: String, help: String = "", note: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.symbol = symbol
        self.help = help
        self.note = note
        _isOn = isOn
    }

    var body: some View {
        let surface = TileSurface.choice(isOn)
        Tile(surface: surface, padding: Metrics.gridTilePadding, action: isEnabled ? { isOn.toggle() } : nil) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    SymbolImage(symbol, renderingMode: .monochrome)
                        .font(.system(size: 17, weight: .semibold))
                    if !isEnabled {
                        Spacer()
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .foregroundStyle(isOn && isEnabled ? .primary : .secondary)
                .frame(height: 22)
                Spacer(minLength: 6)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(note ?? (isOn ? String(localized: "On") : String(localized: "Off")))
                    .font(.system(size: 11))
                    .tileSecondary()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .onTile(surface)
        }
        .animation(Motion.fade, value: isOn)
        .help(help)
        .accessibilityRepresentation { Toggle(title, isOn: $isOn).accessibilityHint(help).disabled(!isEnabled) }
    }
}

/// Tiles side by side, all as tall as the tallest, `columns` to a row; those of a last row that is not full share it.
struct TileRows<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: Content

    var body: some View {
        Group(subviews: content) { tiles in
            VStack(spacing: Metrics.tileSpacing) {
                ForEach(Array(stride(from: 0, to: tiles.count, by: columns)), id: \.self) { start in
                    HStack(spacing: Metrics.tileSpacing) {
                        ForEach(tiles[start..<min(start + columns, tiles.count)]) { tile in
                            tile.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
