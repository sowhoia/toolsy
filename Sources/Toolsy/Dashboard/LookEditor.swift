import SwiftUI
import ToolsyEngine

/// How all the tiles look: the face of the figures, the style of the gauges, the finish of the mods' tiles and what the
/// header names, under a few of the user's own tiles that follow every choice.
struct LookEditor: View {
    var showsPreview = true
    @Environment(DashboardStore.self) private var store
    @Environment(ModsModel.self) private var mods
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        let layout = store.layout
        let mod = mods.arrangedMods.first { !mods.preferences.isHidden($0.id) }
        if showsPreview { LookPreview(mod: mod) }
        SectionTitle(String(localized: "Figures"))
        EqualColumns(spacing: 6) {
            ForEach(FigureStyle.allCases, id: \.self) { style in
                ChoiceCell(isSelected: style == layout.figures, label: style.label) {
                    withAnimation(motion) { store.setFigures(style) }
                } content: {
                    VStack(spacing: 4) {
                        Text(verbatim: "24")
                            .font(style.font(34))
                            .tracking(style.tracking(34))
                            .frame(height: 40)
                        ChoiceLabel(style.label, isSelected: style == layout.figures)
                    }
                    .padding(.vertical, 10)
                }
                .debugAnchor("figures:\(style.rawValue)")
            }
        }
        SectionTitle(String(localized: "Gauges"))
        EqualColumns(spacing: 6) {
            ForEach(GaugeStyle.allCases, id: \.self) { style in
                let label = WidgetStyle.gauge(style).label
                ChoiceCell(isSelected: style == layout.gauges, label: label) {
                    withAnimation(motion) { store.setGauges(style) }
                } content: {
                    VStack(spacing: 6) {
                        StyleGlyph(style: .gauge(style), tint: .primary)
                            .frame(width: 46, height: 38)
                        ChoiceLabel(label, isSelected: style == layout.gauges)
                    }
                    .padding(.vertical, 10)
                }
                .debugAnchor("gauges:\(style.rawValue)")
            }
        }
        if let mod = mod ?? mods.arrangedMods.first {
            SectionTitle(String(localized: "Mod Tiles"))
            FinishPicker(selection: mods.preferences.tileFinish, tint: mods.appearance(of: mod).tint) { finish in
                withAnimation(motion) { mods.preferences.tileFinish = finish ?? .quiet }
            }
        }
        SectionGroup {
            SwitchRow(String(localized: "Device Info"), icon: "info.circle", isOn: Binding(
                get: { layout.showsDeviceLine },
                set: { shows in withAnimation(motion) { store.setShowsDeviceLine(shows) } }
            ))
            .debugAnchor("device-line")
            SwitchRow(String(localized: "How the Mac Is Doing"), icon: PanelTab.mac.symbol, isOn: Binding(
                get: { layout.showsCondition },
                set: { shows in withAnimation(motion) { store.setShowsCondition(shows) } }
            ))
            .debugAnchor("condition-line")
        }
    }
}

extension FigureStyle {
    var label: String {
        switch self {
        case .wide: String(localized: "Extended")
        case .plain: String(localized: "Plain")
        case .rounded: String(localized: "Rounded")
        case .mono: String(localized: "Mono")
        case .serif: String(localized: "Serif")
        }
    }
}

/// Two of the user's widgets, one with a gauge and one with a chart where there are such, and the tile of the first mod, as
/// they are now. Only to be looked at.
private struct LookPreview: View {
    let mod: Mod?
    @Environment(DashboardStore.self) private var store
    @Environment(SystemMonitor.self) private var monitor
    @Environment(ModsModel.self) private var mods
    @State private var width: CGFloat = 0

    var body: some View {
        let geometry = GridGeometry(width: width, tileHeight: Metrics.gridTileHeight)
        let widgets = widgets
        let count = widgets.count + (mod == nil ? 0 : 1)
        // The dial needs two rows. Give its preview the same room as a tall tile even on a dashboard of small ones.
        HStack(spacing: Metrics.tileSpacing) {
            if let first = widgets.first {
                let span = count == 1 ? WidgetSize.large.span : WidgetSize.tall.span
                WidgetFaceView(widget: first, span: span)
                    .groupSurface()
                    .frame(width: count == 1 ? width : geometry.columnWidth)
            }
            if widgets.count > 1 || mod != nil {
                let span = TileSpan(columns: widgets.isEmpty ? 3 : 2, rows: count == 2 ? 2 : 1)
                VStack(spacing: Metrics.tileSpacing) {
                    ForEach(widgets.dropFirst()) { widget in
                        WidgetFaceView(widget: widget, span: span)
                            .groupSurface()
                    }
                    if let mod {
                        let surface = mods.surface(of: mod).keySurface
                        ModTileFace(mod: mod, span: span)
                            .onTile(surface)
                            .groupSurface(surface)
                            .environment(\.modTint, mods.appearance(of: mod).tint)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .debugAnchor("look-preview")
    }

    private var widgets: [ShownWidget] {
        let all = store.layout.allWidgets.compactMap { placed in
            WidgetInfo.resolve(placed.id, metrics: monitor.availableMetrics, mods: mods).map {
                ShownWidget(placed: placed, info: $0, gauges: store.layout.gauges)
            }
        }
        func first(_ isWanted: (WidgetStyle) -> Bool) -> ShownWidget? { all.first { $0.style.map(isWanted) == true } }
        let gauge = first { if case .gauge = $0 { true } else { false } }, chart = first { if case .chart = $0 { true } else { false } }
        let found = [gauge, chart].compactMap(\.self)
        // Without a mod the row is filled with widgets.
        return mod == nil ? found + all.filter { widget in widget.style != nil && !found.contains { $0.id == widget.id } }.prefix(3 - found.count) : found
    }
}
