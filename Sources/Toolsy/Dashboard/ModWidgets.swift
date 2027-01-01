import SwiftUI
import ToolsyEngine
import ToolsyShared

/// The tile face of a mod's widget, rendered like a built-in one: its caption, its `value` and its
/// chart or gauge, in the mod's colours. Dimmed while the mod is switched off, still with its last value.
struct ModWidgetFace: View {
    let mod: Mod
    let widget: ModWidget
    let appearance: ModAppearance
    let span: TileSpan
    /// Nil for a widget that only shows a text.
    let style: WidgetStyle?

    var body: some View {
        let tint = ModInterface.widgetTint(widget, of: mod, appearance: appearance)
        TileFace(
            title: ModInterface.widgetTitle(widget, of: mod, appearance: appearance),
            symbol: ModInterface.widgetSymbol(widget, of: mod, appearance: appearance),
            readings: [Readout(text: mod.render(widget.value))],
            visual: Self.visual(of: widget, mod: mod, tint: tint, columns: span.columns, style: style),
            tint: tint,
            span: span
        )
        .opacity(mod.hasSwitch && !mod.isEnabled ? 0.5 : 1)
    }

    /// The widget's chart or gauge with what the mod's state holds for it now, in `tint`.
    static func visual(of widget: ModWidget, mod: Mod, tint: Color, columns: Int, style: WidgetStyle?) -> TileVisual {
        if let chart = widget.chart {
            let chartStyle = style?.chart ?? .area
            let tileCapacity = TileChart.capacity(columns: columns, style: chartStyle)
            return .chart(ModInterface.chartSeries(chart.series, mod: mod, primaryTint: tint), style: chartStyle,
                          min: chart.min, max: chart.max,
                          capacity: ModInterface.chartCapacity(chart, tileCapacity: tileCapacity, state: mod.state))
        }
        if let gauge = widget.gauge {
            return .gauge(fraction(of: mod.state[gauge.bind]?.numberValue, in: gauge), tint: tint, style: style?.gauge ?? .capsule)
        }
        return .none
    }

    private static func fraction(of value: Double?, in gauge: ModWidget.Gauge) -> Double {
        guard let value, value.isFinite, gauge.max > gauge.min else { return 0 }
        return min(max((value - gauge.min) / (gauge.max - gauge.min), 0), 1)
    }
}

/// A mod widget's `detail` under its row, laid out like the mod's page, and a row that opens the page.
struct ModWidgetDetail: View {
    let mod: Mod
    let widget: ModWidget
    @Environment(PanelState.self) private var panel
    @Environment(ModsModel.self) private var model

    var body: some View {
        let appearance = model.appearance(of: mod)
        VStack(spacing: Metrics.tileSpacing) {
            ModControls(mod: mod, controls: widget.detail)
            SectionGroup {
                ListRow(String(localized: "Open “\(appearance.name)”"), icon: appearance.symbol, tint: appearance.tint) {
                    panel.push(.mod(mod.id))
                }
                .debugAnchor("widget-open:\(mod.id)")
            }
        }
        .environment(\.modControlPlace, .widgetDetail(widget.id))
        .environment(\.modTint, appearance.tint)
    }
}
