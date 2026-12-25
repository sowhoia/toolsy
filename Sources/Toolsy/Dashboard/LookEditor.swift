import SwiftUI
import ToolsyEngine

/// How all the tiles look: the face of the figures, the style of the gauges, the finish of the mods' tiles and what the
/// header names, under a few of the user's own tiles that follow every choice.
struct LookEditor: View {
    @Environment(DashboardStore.self) private var store
    @Environment(ModsModel.self) private var mods
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        let layout = store.layout
        LookPreview()
        SectionGroup(String(localized: "Figures")) {
            HStack(spacing: 6) {
                ForEach(FigureStyle.allCases, id: \.self) { style in
                    ChoiceCell(isSelected: style == layout.figures, label: style.label) {
                        withAnimation(motion) { store.setFigures(style) }
                    } content: {
                        VStack(spacing: 3) {
                            Text(verbatim: "24")
                                .font(style.font(23))
                                .tracking(style.tracking(23))
                                .frame(height: 30)
                            ChoiceLabel(style.label, isSelected: style == layout.figures)
                        }
                        .padding(.vertical, 6)
                    }
                    .debugAnchor("figures:\(style.rawValue)")
                }
            }
            .padding(.vertical, 2)
        }
        SectionGroup(String(localized: "Gauges")) {
            HStack(spacing: 6) {
                ForEach(GaugeStyle.allCases, id: \.self) { style in
                    let label = WidgetStyle.gauge(style).label
                    ChoiceCell(isSelected: style == layout.gauges, label: label) {
                        withAnimation(motion) { store.setGauges(style) }
                    } content: {
                        VStack(spacing: 5) {
                            StyleGlyph(style: .gauge(style), tint: style == layout.gauges ? .accentColor : .primary.opacity(0.6))
                                .frame(width: 44, height: 32)
                            ChoiceLabel(label, isSelected: style == layout.gauges)
                        }
                        .padding(.top, 7)
                        .padding(.bottom, 6)
                    }
                    .debugAnchor("gauges:\(style.rawValue)")
                }
            }
            .padding(.vertical, 2)
        }
        if !mods.store.mods.isEmpty {
            SectionGroup(String(localized: "Mod Tiles")) {
                FinishPicker(selection: mods.preferences.tileFinish, tint: .accentColor) { finish in
                    withAnimation(motion) { mods.preferences.tileFinish = finish ?? .quiet }
                }
                .padding(.vertical, 2)
            }
        }
        SectionGroup {
            SwitchRow(String(localized: "Device Info"), icon: "info.circle", isOn: Binding(
                get: { layout.showsDeviceLine },
                set: { shows in withAnimation(motion) { store.setShowsDeviceLine(shows) } }
            ))
            .debugAnchor("device-line")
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
    @Environment(DashboardStore.self) private var store
    @Environment(SystemMonitor.self) private var monitor
    @Environment(ModsModel.self) private var mods
    @State private var width: CGFloat = 0

    var body: some View {
        let geometry = GridGeometry(width: width, tileHeight: Metrics.gridTileHeight)
        HStack(spacing: Metrics.tileSpacing) {
            ForEach(widgets) { widget in
                WidgetFaceView(widget: widget, span: TileSpan(columns: 1))
                    .groupSurface()
                    .frame(width: geometry.columnWidth)
            }
            if let mod {
                let surface = mods.surface(of: mod), span = TileSpan(columns: 3 - widgets.count)
                ModTileFace(mod: mod, span: span)
                    .onTile(surface)
                    .groupSurface(surface)
                    .environment(\.modTint, mods.appearance(of: mod).tint)
                    .frame(width: geometry.width(ofSpan: span.columns))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .debugAnchor("look-preview")
    }

    private var mod: Mod? {
        mods.arrangedMods.first { !mods.preferences.isHidden($0.id) }
    }

    private var widgets: [ShownWidget] {
        let all = store.layout.widgets.compactMap { placed in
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
