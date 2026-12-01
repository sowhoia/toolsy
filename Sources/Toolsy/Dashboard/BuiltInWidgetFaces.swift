import SwiftUI

/// Both directions side by side (`↓ …  ↑ …`), or their sum in a one-column tile where both do not fit.
private func dualRate(in incoming: Double, out outgoing: Double, size: WidgetSize, unit: RateUnit = .bytes) -> String {
    if size == .small { return Format.rate(incoming + outgoing, in: unit) }
    return "↓\u{2009}\(Format.rate(incoming, in: unit))  ↑\u{2009}\(Format.rate(outgoing, in: unit))"
}

// MARK: CPU

struct CPUFace: View {
    let size: WidgetSize
    let style: ChartStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let load = monitor.cpu
        TileFace(title: String(localized: "CPU"), symbol: "cpu", value: load.map { Format.percent($0.total) } ?? "—") {
            Sparkline(series: [ChartSeries(tint: cpuTint(load), values: monitor.cpuHistory.values)],
                      style: style, min: 0, max: 100, size: size)
        }
    }
}

// MARK: Memory

struct MemoryFace: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let memory = monitor.memory
        TileFace(title: String(localized: "Memory"), symbol: "memorychip", value: memory.map { Format.memory($0.used) } ?? "—") {
            MiniBar(fraction: memory.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0,
                    tint: memoryTint(memory?.pressure))
        }
    }
}

// MARK: Battery

struct BatteryFace: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let battery = monitor.battery
        TileFace(title: String(localized: "Battery"), symbol: battery.map(symbol) ?? "battery.100percent",
                 value: battery.map { Format.percent(Double($0.percent) / 100) } ?? "—") {
            MiniBar(fraction: battery.map { Double($0.percent) / 100 } ?? 0, tint: battery.map(batteryTint) ?? .green)
        }
    }

    private func symbol(_ battery: BatteryReading) -> String {
        if battery.isCharging { return "battery.100percent.bolt" }
        if battery.isOnAC { return "powerplug" }
        switch battery.percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

// MARK: Network

struct NetworkFace: View {
    let size: WidgetSize
    let style: ChartStyle
    let unit: RateUnit
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        TileFace(title: String(localized: "Network"), symbol: monitor.interface?.displayName == "Wi-Fi" ? "wifi" : "network",
                 value: value) {
            Sparkline(series: [ChartSeries(tint: .cyan, values: monitor.downloadHistory.values),
                               ChartSeries(tint: .orange, values: monitor.uploadHistory.values)],
                      style: style, min: 0, size: size)
        }
    }

    /// Both directions, or in a one-column tile, where they do not fit side by side, their sum.
    private var value: String {
        guard let down = monitor.downloadRate, let up = monitor.uploadRate else { return "—" }
        return dualRate(in: down, out: up, size: size, unit: unit)
    }
}

// MARK: Storage

struct StorageFace: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let storage = monitor.storage
        TileFace(title: String(localized: "Free"), symbol: "internaldrive", value: storage.map { Format.storage($0.available) } ?? "—") {
            MiniBar(fraction: storage.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0, tint: storageTint(storage))
        }
        .help(storage.map { String(localized: "free of \(Format.storage($0.total))") } ?? "")
    }
}

// MARK: GPU

struct GPUFace: View {
    let size: WidgetSize
    let style: ChartStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        TileFace(title: String(localized: "GPU"), symbol: "cube", value: monitor.gpu.map { Format.percent($0.utilization) } ?? "—") {
            Sparkline(series: [ChartSeries(tint: .purple, values: monitor.gpuHistory.values)],
                      style: style, min: 0, max: 100, size: size)
        }
    }
}

// MARK: Disk activity

struct DiskFace: View {
    let size: WidgetSize
    let style: ChartStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        TileFace(title: String(localized: "Disk"), symbol: "arrow.up.arrow.down", value: value) {
            Sparkline(series: [ChartSeries(tint: .teal, values: monitor.diskReadHistory.values),
                               ChartSeries(tint: .pink, values: monitor.diskWriteHistory.values)],
                      style: style, min: 0, size: size)
        }
    }

    /// Reading and writing, in and out like Activity Monitor's "reads in" and "writes out" and the
    /// arrows of the network tile; in a one-column tile their sum.
    private var value: String {
        guard let disk = monitor.disk else { return "—" }
        return dualRate(in: disk.readRate, out: disk.writeRate, size: size)
    }
}
