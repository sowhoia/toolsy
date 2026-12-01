import SwiftUI

// The built-in widgets: thin routers to faces (`BuiltInWidgetFaces.swift`) and details
// (`BuiltInWidgetDetails.swift`), plus shared tint helpers. Each view reads only the readings
// it shows, so a new sample re-renders only what changed.

/// The tile face of a built-in widget.
struct MetricFace: View {
    let metric: SystemMetric
    let size: WidgetSize
    let chartStyle: ChartStyle
    let rateUnit: RateUnit

    var body: some View {
        switch metric {
        case .cpu: CPUFace(size: size, style: chartStyle)
        case .memory: MemoryFace()
        case .battery: BatteryFace()
        case .network: NetworkFace(size: size, style: chartStyle, unit: rateUnit)
        case .storage: StorageFace()
        case .gpu: GPUFace(size: size, style: chartStyle)
        case .disk: DiskFace(size: size, style: chartStyle)
        }
    }
}

/// The detail of a built-in widget, shown under its row.
struct MetricDetail: View {
    let metric: SystemMetric
    let chartStyle: ChartStyle
    let rateUnit: RateUnit

    var body: some View {
        Tile {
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
    }
}

// MARK: Shared tints

func cpuTint(_ load: CPULoad?) -> Color {
    (load?.total ?? 0) > 0.85 ? .orange : .blue
}

func memoryTint(_ pressure: MemoryPressure?) -> Color {
    switch pressure {
    case .warning: .yellow
    case .critical: .red
    case .normal, nil: .green
    }
}

func batteryTint(_ battery: BatteryReading) -> Color {
    if battery.isCharging || battery.isOnAC { return .green }
    return battery.percent <= 10 ? .red : battery.percent <= 20 ? .orange : .green
}

func storageTint(_ storage: StorageReading?) -> Color {
    guard let storage, storage.total > 0 else { return .blue }
    let free = Double(storage.available) / Double(storage.total)
    return free < 0.05 ? .red : free < 0.1 ? .orange : .blue
}
