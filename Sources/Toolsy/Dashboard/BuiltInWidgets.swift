import SwiftUI

// The built-in widgets: thin routers to faces (`BuiltInWidgetFaces.swift`) and details
// (`BuiltInWidgetDetails.swift`), plus shared tint helpers. Each view reads only the readings
// it shows, so a new sample re-renders only what changed.

/// The tile face of a built-in widget.
struct MetricFace: View {
    let metric: SystemMetric
    let span: TileSpan
    let style: WidgetStyle
    let rateUnit: RateUnit

    var body: some View {
        switch metric {
        case .cpu: CPUFace(span: span, style: style)
        case .memory: MemoryFace(span: span, style: style.gauge)
        case .battery: BatteryFace(span: span, style: style.gauge)
        case .network: NetworkFace(span: span, style: style.chart, unit: rateUnit)
        case .storage: StorageFace(span: span, style: style.gauge)
        case .gpu: GPUFace(span: span, style: style)
        case .disk: DiskFace(span: span, style: style.chart)
        }
    }
}

extension WidgetStyle {
    /// The chart it is, or the standard one: the detail of a widget drawn as a gauge has its chart all the same.
    var chart: ChartStyle {
        if case .chart(let style) = self { style } else { .area }
    }

    var gauge: GaugeStyle {
        if case .gauge(let style) = self { style } else { .capsule }
    }
}

/// The detail of a built-in widget, shown under its row.
struct MetricDetail: View {
    let metric: SystemMetric
    let chartStyle: ChartStyle
    let rateUnit: RateUnit

    var body: some View {
        Tile(padding: Metrics.gridTilePadding) {
            switch metric {
            case .cpu: CPUDetail(style: chartStyle)
            case .memory: MemoryDetail()
            case .battery: BatteryDetail()
            case .network: NetworkDetail(style: chartStyle, unit: rateUnit)
            case .storage: StorageDetail()
            case .gpu: GPUDetail(style: chartStyle)
            case .disk: DiskDetail(style: chartStyle)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(metric.widgetName)
    }
}

// MARK: Shared tints

// What is as it should be is drawn in the colour of the text. A colour says that something is not.

/// The second line of a chart, against the first in the colour of the text.
let secondLineTint = Color.primary.opacity(0.42)

func cpuTint(_ load: CPULoad?) -> Color {
    (load?.total ?? 0) > 0.85 ? .orange : .primary
}

func memoryTint(_ pressure: MemoryPressure?) -> Color {
    switch pressure {
    case .warning: .attention
    case .critical: .red
    case .normal, nil: .primary
    }
}

func batteryTint(_ battery: BatteryReading) -> Color {
    if battery.isCharging || battery.isOnAC { return .green }
    return battery.percent <= 10 ? .red : battery.percent <= 20 ? .orange : .primary
}

func storageTint(_ storage: StorageReading?) -> Color {
    guard let storage, storage.total > 0 else { return .primary }
    if storage.available < MacAlert.lowFreeSpace { return .red }
    return Double(storage.available) / Double(storage.total) < 0.1 ? .orange : .primary
}
