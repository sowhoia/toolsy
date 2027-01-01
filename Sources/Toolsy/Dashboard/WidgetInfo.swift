import SwiftUI
import ToolsyEngine
import ToolsyShared

/// A widget the dashboard can show now: a metric this Mac measures, a tool, or a widget of an installed mod.
/// Names and colours of a mod widget come from templates, so they are read only where they are shown
/// (the gallery, the options), never by the grid itself.
struct WidgetInfo: Identifiable {
    enum Content {
        case metric(SystemMetric)
        case tool(Tool)
        /// A mod's widget, and how the user has the mod look.
        case mod(Mod, ModWidget, ModAppearance)
        /// The mod's own tile, which is among the widgets rather than in the list of mods, and its size.
        case modTile(Mod, ModAppearance, WidgetSize)
    }

    let id: WidgetID
    let content: Content

    /// The widgets of this Mac's metrics, the tools and the widgets of the installed mods, those in the user's order. Tools
    /// that need something chosen for them first are not among them.
    static func available(metrics: Set<SystemMetric>, mods: ModsModel) -> [WidgetInfo] {
        SystemMetric.allCases.filter(metrics.contains).map { WidgetInfo(id: .builtIn($0), content: .metric($0)) }
            + ToolKind.allCases.filter { !$0.needsArgument }.map { WidgetInfo(id: .tool($0), content: .tool(Tool(kind: $0))) }
            + mods.arrangedMods.flatMap { mod in
                let appearance = mods.appearance(of: mod)
                return mod.manifest.widgets.map { WidgetInfo(id: .mod(mod.id, widget: $0.id), content: .mod(mod, $0, appearance)) }
            }
    }

    /// What `id` names, unless it is a metric this Mac lacks or a widget of a mod that is not installed.
    static func resolve(_ id: WidgetID, metrics: Set<SystemMetric>, mods: ModsModel) -> WidgetInfo? {
        if let metric = id.metric {
            return metrics.contains(metric) ? WidgetInfo(id: id, content: .metric(metric)) : nil
        }
        if let tool = id.tool { return WidgetInfo(id: id, content: .tool(tool)) }
        if let mod = id.modTile.flatMap(mods.mod(id:)) {
            return WidgetInfo(id: id, content: .modTile(mod, mods.appearance(of: mod), mods.tileSize(of: mod)))
        }
        guard let (modID, widgetID) = id.modWidget, let mod = mods.mod(id: modID),
              let widget = mod.manifest.widgets.first(where: { $0.id == widgetID }) else { return nil }
        return WidgetInfo(id: id, content: .mod(mod, widget, mods.appearance(of: mod)))
    }

    var name: String {
        switch content {
        case .metric(let metric): metric.widgetName
        case .tool(let tool): tool.title
        case .mod(let mod, let widget, let appearance): ModInterface.widgetTitle(widget, of: mod, appearance: appearance)
        case .modTile(_, let appearance, _): appearance.name
        }
    }

    var symbol: String {
        switch content {
        case .metric(let metric): metric.widgetSymbol
        case .tool(let tool): tool.kind.symbol
        case .mod(let mod, let widget, let appearance): ModInterface.widgetSymbol(widget, of: mod, appearance: appearance)
        case .modTile(_, let appearance, _): appearance.symbol
        }
    }

    var tint: Color {
        switch content {
        case .metric, .tool: .ink
        case .mod(let mod, let widget, let appearance): ModInterface.widgetTint(widget, of: mod, appearance: appearance)
        case .modTile(_, let appearance, _): appearance.tint
        }
    }

    /// Where the widget comes from, for the gallery.
    var source: String {
        switch content {
        case .metric, .tool: String(localized: "Built-in")
        case .mod(_, _, let appearance), .modTile(_, let appearance, _): appearance.name
        }
    }

    var defaultSize: WidgetSize {
        switch content {
        case .metric(let metric): metric == .network || metric == .disk ? .medium : .small
        case .tool(let tool): tool.kind.defaultSize
        case .mod(_, let widget, _): WidgetSize(widget.size)
        case .modTile(_, _, let size): size
        }
    }

    /// The ways it can be drawn, its own first; none for a widget that only shows a text.
    var styles: [WidgetStyle] {
        switch content {
        // A share of something that changes from moment to moment is both a chart and a gauge.
        case .metric(.cpu), .metric(.gpu): WidgetStyle.charts + WidgetStyle.gauges
        case .metric(.network), .metric(.disk): WidgetStyle.charts
        case .metric: WidgetStyle.gauges
        case .mod(_, let widget, _): Self.styles(of: widget)
        case .tool, .modTile: []
        }
    }

    static func styles(of widget: ModWidget) -> [WidgetStyle] {
        if let chart = widget.chart {
            let own = WidgetStyle.chart(ChartStyle(rawValue: chart.style.rawValue) ?? .area)
            return [own] + WidgetStyle.charts.filter { $0 != own }
        }
        return widget.gauge == nil ? [] : WidgetStyle.gauges
    }

    /// How it is drawn as `placed`: as the user chose, or in its own way, which for a gauge is that of all (`gauges`).
    func style(of placed: PlacedWidget, gauges: GaugeStyle) -> WidgetStyle? {
        Self.style(chart: placed.chartStyle, gauge: placed.gaugeStyle, among: styles, gauges: gauges)
    }

    static func style(chart: ChartStyle?, gauge: GaugeStyle?, among styles: [WidgetStyle], gauges: GaugeStyle) -> WidgetStyle? {
        let chosen = [gauge.map(WidgetStyle.gauge), chart.map(WidgetStyle.chart)].compactMap(\.self).first(where: styles.contains)
        if case .gauge = styles.first { return chosen ?? .gauge(gauges) }
        return chosen ?? styles.first
    }

    var offersRateUnit: Bool {
        id == .builtIn(.network)
    }
}

extension SystemMetric {
    var widgetName: String {
        switch self {
        case .cpu: String(localized: "CPU")
        case .memory: String(localized: "Memory")
        case .battery: String(localized: "Battery")
        case .network: String(localized: "Network")
        case .storage: String(localized: "Storage")
        case .gpu: String(localized: "GPU")
        case .disk: String(localized: "Disk Activity")
        }
    }

    var widgetSymbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .battery: "battery.75percent"
        case .network: "network"
        case .storage: "internaldrive"
        case .gpu: "cube"
        case .disk: "arrow.up.arrow.down"
        }
    }
}
