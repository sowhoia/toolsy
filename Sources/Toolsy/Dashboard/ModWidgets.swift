import SwiftUI
import ToolsyEngine
import ToolsyShared

/// The tile face of a mod's widget, rendered like a built-in one: its caption, its `value` and its
/// chart or gauge, in the mod's colours. Dimmed while the mod is switched off, still with its last value.
struct ModWidgetFace: View {
    let mod: Mod
    let widget: ModWidget
    let appearance: ModAppearance
    let size: WidgetSize
    let chartStyle: ChartStyle

    var body: some View {
        let tint = ModInterface.widgetTint(widget, of: mod, appearance: appearance)
        TileFace(
            title: ModInterface.widgetTitle(widget, of: mod, appearance: appearance),
            symbol: ModInterface.widgetSymbol(widget, of: mod, appearance: appearance),
            value: mod.render(widget.value)
        ) {
            if let chart = widget.chart {
                Sparkline(
                    series: ModInterface.chartSeries(chart.series, mod: mod, primaryTint: tint),
                    style: chartStyle,
                    min: chart.min,
                    max: chart.max,
                    size: size,
                    capacity: ModInterface.chartCapacity(chart, tileCapacity: Sparkline.capacity(size), state: mod.state)
                )
            } else if let gauge = widget.gauge {
                MiniBar(fraction: fraction(of: mod.state[gauge.bind]?.numberValue, in: gauge), tint: tint)
            }
        }
        .opacity(mod.hasSwitch && !mod.isEnabled ? 0.5 : 1)
    }

    private func fraction(of value: Double?, in gauge: ModWidget.Gauge) -> Double {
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
