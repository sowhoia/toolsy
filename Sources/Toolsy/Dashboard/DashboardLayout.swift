import SwiftUI
import ToolsyShared

/// Names a widget in the saved layout: a built-in one by its metric (`cpu`), a mod's as
/// `mod:<modID>/<widgetID>`, and the tile of a mod itself as `mod:<modID>`. Any other text is kept as it is, so a layout naming a mod that is not
/// installed, or written by a newer Toolsy, survives being loaded and saved again.
struct WidgetID: Hashable, Codable, Sendable, RawRepresentable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static func builtIn(_ metric: SystemMetric) -> WidgetID {
        WidgetID(rawValue: metric.rawValue)
    }

    /// The id of the widget `widgetID` of the mod `modID` (a mod id never contains a slash).
    static func mod(_ modID: String, widget widgetID: String) -> WidgetID {
        WidgetID(rawValue: "mod:\(modID)/\(widgetID)")
    }

    /// The id of the tile of the mod `modID`, the one it has in the list of mods, when it is among the widgets.
    static func tile(ofMod modID: String) -> WidgetID {
        WidgetID(rawValue: "mod:\(modID)")
    }

    var metric: SystemMetric? {
        SystemMetric(rawValue: rawValue)
    }

    /// The mod whose tile it is.
    var modTile: String? {
        guard rawValue.hasPrefix("mod:"), !rawValue.contains("/"), rawValue.count > 4 else { return nil }
        return String(rawValue.dropFirst(4))
    }

    var modWidget: (modID: String, widgetID: String)? {
        guard rawValue.hasPrefix("mod:") else { return nil }
        let rest = rawValue.dropFirst(4)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let mod = rest[..<slash], widget = rest[rest.index(after: slash)...]
        guard !mod.isEmpty, !widget.isEmpty else { return nil }
        return (String(mod), String(widget))
    }
}

/// How much of a grid of three columns a tile takes: a widget's on the dashboard, or a mod's in the list of mods.
enum WidgetSize: String, Codable, CaseIterable, Sendable {
    case small, medium, wide
    /// Two rows: one column, and two.
    case tall, large

    var span: TileSpan {
        switch self {
        case .small: TileSpan(columns: 1)
        case .medium: TileSpan(columns: 2)
        case .wide: TileSpan(columns: 3)
        case .tall: TileSpan(columns: 1, rows: 2)
        case .large: TileSpan(columns: 2, rows: 2)
        }
    }

    init(_ size: ModWidget.Size) {
        switch size {
        case .small: self = .small
        case .medium: self = .medium
        case .wide: self = .wide
        }
    }
}

/// What a network rate is counted in.
enum RateUnit: String, Codable, CaseIterable, Sendable {
    case bytes, bits
}

extension ChartStyle: Codable {}

/// How a widget draws what it measures: its last samples as a chart, or how much it is now as a gauge.
enum WidgetStyle: Hashable, Sendable {
    case chart(ChartStyle)
    case gauge(GaugeStyle)

    static let charts = [ChartStyle.area, .line, .bar].map(WidgetStyle.chart)
    static let gauges = GaugeStyle.allCases.map(WidgetStyle.gauge)

    /// For a widget that can be drawn both ways: `series` runs from 0 to `max`, and `fraction` is its newest sample.
    func visual(fraction: Double?, tint: Color, series: [ChartSeries], max: Double) -> TileVisual {
        switch self {
        case .chart(let style): .chart(series, style: style, min: 0, max: max)
        case .gauge(let style): .gauge(fraction ?? 0, tint: tint, style: style)
        }
    }
}

/// A widget on the dashboard and the options the user chose for it. An option left nil follows the
/// widget's own default (for a mod widget, its manifest), so a mod update can change it.
struct PlacedWidget: Codable, Equatable, Identifiable, Sendable {
    var id: WidgetID
    var size: WidgetSize?
    /// Only for widgets that draw a chart.
    var chartStyle: ChartStyle?
    /// Only for widgets that draw a gauge. One that can draw both has this one if there is any.
    var gaugeStyle: GaugeStyle?
    /// Only for the network widget.
    var rateUnit: RateUnit?

    init(id: WidgetID, size: WidgetSize? = nil, chartStyle: ChartStyle? = nil, gaugeStyle: GaugeStyle? = nil, rateUnit: RateUnit? = nil) {
        self.id = id
        self.size = size
        self.chartStyle = chartStyle
        self.gaugeStyle = gaugeStyle
        self.rateUnit = rateUnit
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(WidgetID.self, forKey: .id)
        size = try container.decodeIfPresent(WidgetSize.self, forKey: .size)
        chartStyle = try container.decodeIfPresent(ChartStyle.self, forKey: .chartStyle)
        // A style that only a newer Toolsy knows is no choice, and costs nothing else.
        gaugeStyle = try? container.decodeIfPresent(GaugeStyle.self, forKey: .gaugeStyle)
        rateUnit = try container.decodeIfPresent(RateUnit.self, forKey: .rateUnit)
    }
}

/// The user's dashboard: the widgets in reading order, whether the device line is shown, and how figures and gauges look
/// on every tile, those of mods too.
struct DashboardLayout: Equatable, Sendable {
    var showsDeviceLine = true
    var widgets: [PlacedWidget]
    var figures = FigureStyle.wide
    /// How a gauge is drawn that has no style of its own.
    var gauges = GaugeStyle.edge

    /// The dashboard nobody has changed: a large tile for the CPU with the memory beside it, over a row of the others.
    static func standard(hasBattery: Bool) -> DashboardLayout {
        let others: [(SystemMetric, WidgetSize)] = hasBattery ? [(.network, .small), (.battery, .small), (.storage, .small)]
            : [(.network, .medium), (.storage, .small)]
        return DashboardLayout(widgets: ([(.cpu, .large), (.memory, .tall)] + others).map { PlacedWidget(id: .builtIn($0), size: $1) })
    }
}
