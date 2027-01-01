import SwiftUI

/// Both directions, each with its arrow in the colour of its line.
private func dualRate(in incoming: Double?, out outgoing: Double?, tints: (in: Color, out: Color),
                      unit: RateUnit = .bytes) -> [Readout] {
    guard let incoming, let outgoing else { return [Readout(text: "—")] }
    return [Readout(text: Format.rate(incoming, in: unit), symbol: "arrow.down", tint: tints.in),
            Readout(text: Format.rate(outgoing, in: unit), symbol: "arrow.up", tint: tints.out)]
}

// MARK: CPU

struct CPUFace: View {
    let span: TileSpan
    let style: WidgetStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let load = monitor.cpu
        TileFace(title: String(localized: "CPU"), symbol: "cpu",
                 readings: [Readout(text: load.map { Format.percent($0.total) } ?? "—")],
                 note: String(localized: "Cores: \(Int(ProcessInfo.processInfo.processorCount))"),
                 facts: [TileFact(String(localized: "User"), load.map { Format.percent($0.user) }),
                         TileFact(String(localized: "System"), load.map { Format.percent($0.system) })],
                 coreLoads: load?.cores ?? [],
                 visual: style.visual(fraction: load?.total, tint: cpuTint(load),
                                      series: [ChartSeries(tint: cpuTint(load), values: monitor.cpuHistory.values)], max: 100),
                 span: span)
    }
}

// MARK: Memory

struct MemoryFace: View {
    let span: TileSpan
    let style: GaugeStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let memory = monitor.memory
        TileFace(title: String(localized: "Memory"), symbol: "memorychip",
                 readings: [Readout(text: memory.map { Format.briefMemory($0.used, isChanging: true) } ?? "—")],
                 note: memory.map { String(localized: "of \(Format.briefMemory($0.total))") },
                 facts: [TileFact(String(localized: "Apps"), memory.map { Format.briefMemory($0.app, isChanging: true) }),
                         TileFact(String(localized: "Swap"), memory.map { Format.briefMemory($0.swapUsed) })],
                 visual: .gauge(memory.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0, tint: memoryTint(memory?.pressure), style: style),
                 span: span)
    }
}

// MARK: Battery

struct BatteryFace: View {
    let span: TileSpan
    let style: GaugeStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let battery = monitor.battery
        TileFace(title: String(localized: "Battery"), symbol: battery.map(symbol) ?? "battery.100percent",
                 readings: [Readout(text: battery.map { Format.percent(Double($0.percent) / 100) } ?? "—")],
                 note: battery.flatMap(note),
                 facts: [TileFact(String(localized: "Power"), battery?.watts.map { Format.watts(abs($0)) }),
                         TileFact(String(localized: "Cycles"), battery?.cycleCount.map { "\($0)" })],
                 visual: .gauge(battery.map { Double($0.percent) / 100 } ?? 0, tint: battery.map(batteryTint) ?? .green, style: style),
                 span: span)
    }

    /// Where its power comes from; how much there is, the scale says.
    private func symbol(_ battery: BatteryReading) -> String {
        battery.isCharging ? "bolt.fill" : battery.isOnAC ? "powerplug.fill" : "minus.plus.batteryblock.fill"
    }

    /// The time until it is empty or full, while the battery knows it.
    private func note(_ battery: BatteryReading) -> String? {
        let minutes = battery.isCharging ? battery.minutesToFull : battery.isOnAC ? nil : battery.minutesToEmpty
        return minutes.map { Format.duration(Double($0) * 60) }
    }
}

// MARK: Network

struct NetworkFace: View {
    let span: TileSpan
    let style: ChartStyle
    let unit: RateUnit
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        TileFace(title: String(localized: "Network"), symbol: monitor.interface?.isWiFi == true ? "wifi" : "network",
                 readings: dualRate(in: monitor.downloadRate, out: monitor.uploadRate, tints: (.primary, secondLineTint), unit: unit),
                 note: monitor.interface?.displayName,
                 facts: [TileFact(String(localized: "Address"), monitor.interface?.address)],
                 visual: .chart([ChartSeries(String(localized: "Download"), tint: .primary, values: monitor.downloadHistory.values),
                                 ChartSeries(String(localized: "Upload"), tint: secondLineTint, values: monitor.uploadHistory.values)], style: style, min: 0),
                 span: span)
    }
}

// MARK: Storage

struct StorageFace: View {
    let span: TileSpan
    let style: GaugeStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let storage = monitor.storage
        TileFace(title: String(localized: "Free"), symbol: "internaldrive",
                 readings: [Readout(text: storage.map { Format.briefStorage($0.available) } ?? "—")],
                 note: storage.map { String(localized: "of \(Format.briefStorage($0.total))") },
                 facts: [TileFact(String(localized: "Used"), storage.map { Format.briefStorage($0.used) })],
                 // What is left, as the figure says, and as a battery shows it.
                 visual: .gauge(storage.map { Double($0.available) / Double(max($0.total, 1)) } ?? 0, tint: storageTint(storage), style: style),
                 span: span)
        .help(storage.map { String(localized: "free of \(Format.storage($0.total))") } ?? "")
    }
}

// MARK: GPU

struct GPUFace: View {
    let span: TileSpan
    let style: WidgetStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        TileFace(title: String(localized: "GPU"), symbol: "cube",
                 readings: [Readout(text: monitor.gpu.map { Format.percent($0.utilization) } ?? "—")],
                 facts: [TileFact(String(localized: "Rendering"), monitor.gpu?.renderer.map(Format.percent)),
                         TileFact(String(localized: "Tiling"), monitor.gpu?.tiler.map(Format.percent))],
                 visual: style.visual(fraction: monitor.gpu?.utilization, tint: .primary,
                                      series: [ChartSeries(tint: .primary, values: monitor.gpuHistory.values)], max: 100),
                 span: span)
    }
}

// MARK: Disk activity

struct DiskFace: View {
    let span: TileSpan
    let style: ChartStyle
    @Environment(SystemMonitor.self) private var monitor

    /// Reading and writing, in and out like Activity Monitor's "reads in" and "writes out" and the arrows of the
    /// network tile.
    var body: some View {
        TileFace(title: String(localized: "Disk"), symbol: "arrow.up.arrow.down",
                 readings: dualRate(in: monitor.disk?.readRate, out: monitor.disk?.writeRate, tints: (.primary, secondLineTint)),
                 facts: [TileFact(String(localized: "Read"), monitor.disk.map { Format.briefStorage(Int64(clamping: $0.totalRead)) }),
                         TileFact(String(localized: "Written"), monitor.disk.map { Format.briefStorage(Int64(clamping: $0.totalWritten)) })],
                 visual: .chart([ChartSeries(String(localized: "Read"), tint: .primary, values: monitor.diskReadHistory.values),
                                 ChartSeries(String(localized: "Write"), tint: secondLineTint, values: monitor.diskWriteHistory.values)], style: style, min: 0),
                 span: span)
    }
}
