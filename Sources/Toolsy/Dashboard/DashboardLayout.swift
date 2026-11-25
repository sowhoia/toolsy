import ToolsyShared

/// Names a widget in the saved layout: a built-in one by its metric (`cpu`), a mod's as
/// `mod:<modID>/<widgetID>`. Any other text is kept as it is, so a layout naming a mod that is not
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

    var metric: SystemMetric? {
        SystemMetric(rawValue: rawValue)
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

/// How many of the three columns of a grid a tile takes: a widget's on the dashboard, or a mod's in the list of mods.
enum WidgetSize: String, Codable, CaseIterable, Sendable {
    case small, medium, wide

    var columns: Int {
        switch self {
        case .small: 1
        case .medium: 2
        case .wide: 3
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

/// A widget on the dashboard and the options the user chose for it. An option left nil follows the
/// widget's own default (for a mod widget, its manifest), so a mod update can change it.
struct PlacedWidget: Codable, Equatable, Identifiable, Sendable {
    var id: WidgetID
    var size: WidgetSize?
    /// Only for widgets that draw a chart.
    var chartStyle: ChartStyle?
    /// Only for the network widget.
    var rateUnit: RateUnit?
}

/// The user's dashboard: the widgets in reading order and whether the device line is shown.
struct DashboardLayout: Codable, Equatable, Sendable {
    var showsDeviceLine = true
    var widgets: [PlacedWidget]

    /// What the dashboard showed before it could be customised: three small tiles over network and
    /// storage, or, without a battery, CPU, memory and storage over a full-width network tile.
    static func standard(hasBattery: Bool) -> DashboardLayout {
        let metrics: [SystemMetric] = hasBattery ? [.cpu, .memory, .battery, .network, .storage] : [.cpu, .memory, .storage, .network]
        return DashboardLayout(widgets: metrics.map {
            PlacedWidget(id: .builtIn($0), size: $0 == .network ? .medium : nil)
        })
    }
}
