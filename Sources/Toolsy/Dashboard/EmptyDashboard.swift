import SwiftUI

/// A set can contain a tile already in use. Name every source before taking anything off another page.
struct EmptyDashboard: View {
    @Environment(DashboardStore.self) private var store
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(String(localized: "Start with a set"))
            EqualColumns(spacing: Metrics.tileSpacing) {
                ForEach(DashboardSet.allCases, id: \.self) { set in
                    Tile(padding: 10, action: { choose(set) }) {
                        VStack(spacing: 8) {
                            miniature(set)
                            Text(set.name)
                                .font(.tileTitle)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(height: 30, alignment: .top)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel(set.name)
                    .accessibilityHint(names(set))
                    .help(names(set))
                    .debugAnchor("page-set:\(set.rawValue)")
                }
            }
            if !store.isEditing {
                GlassButton(String(localized: "Choose tiles"), icon: "plus", fillsWidth: true) {
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) {
                        store.customise(in: panel)
                    }
                }
                .debugAnchor("choose-tiles")
            }
        }
    }

    private func miniature(_ set: DashboardSet) -> some View {
        let tiles = set.tiles
        let slots = GridPacking.pack(tiles.map { ($0.size ?? .small).span })
        let shape = GridShape(columns: 3, fills: true, spacing: 3)
        let rows = GridPacking.rowCount(slots)
        let grid = GridGeometry(width: 84, tileHeight: (72 + shape.spacing) / CGFloat(rows) - shape.spacing, shape: shape)
        return ZStack(alignment: .topLeading) {
            ForEach(tiles.indices, id: \.self) { index in
                let tile = tiles[index], frame = grid.frame(of: slots[index])
                Image(systemName: tile.id.tool?.kind.symbol ?? tile.id.metric?.widgetSymbol ?? "")
                    .font(.system(size: frame.height > 38 ? 15 : 10, weight: .medium))
                    .frame(width: frame.width, height: frame.height)
                    .cellSurface(radius: 5, isSelected: index == 0)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .frame(width: grid.width, height: grid.height(rows: rows), alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func name(_ tile: PlacedWidget) -> String {
        tile.id.tool?.title ?? tile.id.metric?.widgetName ?? ""
    }

    private func names(_ set: DashboardSet) -> String { set.tiles.map(name).joined(separator: ", ") }

    private func choose(_ set: DashboardSet) {
        let layout = store.layout
        let moves = set.tiles.compactMap { tile -> String? in
            guard let source = layout.page(containing: tile.id), source.id != store.page else { return nil }
            return String(localized: "\(name(tile)) from “\(layout.title(of: source))”")
        }
        let apply = { [store, reduceMotion] in
            withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) {
                store.apply(set, movingExisting: !moves.isEmpty)
            }
        }
        guard !moves.isEmpty else { return apply() }
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Use “\(set.name)” here?"),
            message: String(localized: "These tiles will move to this page and take the sizes shown in the set."),
            details: moves, icon: "square.grid.2x2", confirmTitle: String(localized: "Move tiles"), onConfirm: apply
        ))
    }
}
