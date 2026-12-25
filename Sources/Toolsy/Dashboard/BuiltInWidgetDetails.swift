import SwiftUI

// MARK: CPU

struct CPUDetail: View {
    let style: ChartStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CPUMetricsBody(style: style)
            ProcessList(title: String(localized: "Using the most CPU"), measure: .cpu, count: 4)
        }
    }
}

/// Observes only 1 Hz CPU samples and history so `ProcessList` is not re-evaluated every second.
private struct CPUMetricsBody: View {
    let style: ChartStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let load = monitor.cpu
        VStack(alignment: .leading, spacing: 10) {
            SeriesChart(String(localized: "Last minute"),
                        series: [ChartSeries(tint: cpuTint(load), values: monitor.cpuHistory.values)],
                        style: style, min: 0, max: 100, capacity: 60, height: 44,
                        format: { Format.percent($0 / 100) })
            HStack(alignment: .bottom, spacing: 12) {
                CoreBars(cores: load?.cores ?? [], kinds: monitor.device.coreKinds)
                Spacer(minLength: 8)
                if let load {
                    Text(String(localized: "User \(Format.percent(load.user)) · System \(Format.percent(load.system))"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .tickingValue()
                }
            }
        }
    }
}

// MARK: Battery

struct BatteryDetail: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BatteryMetrics()
            if ProcessSampler.tellsEnergy {
                ProcessList(title: String(localized: "Using the most energy"), measure: .energy, count: 3,
                            help: String(localized: "What the processor takes to run them. The display, Wi-Fi and the graphics are not counted."))
            }
        }
    }
}

/// Observes only the battery, so that its readings do not re-evaluate `ProcessList`.
private struct BatteryMetrics: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        if let battery = monitor.battery {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(state(battery))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(battery.percent <= 10 && !battery.isOnAC ? Color.red : Color.primary)
                    Spacer(minLength: 6)
                    Text(Format.percent(Double(battery.percent) / 100))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                LevelBar(fraction: Double(battery.percent) / 100, tint: batteryTint(battery), height: 6)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        DetailFact(label: timeLabel(battery), value: time(battery) ?? "—")
                        DetailFact(label: battery.watts.map { $0 >= 0 ? String(localized: "Charging power") : String(localized: "Power draw") }
                                       ?? String(localized: "Power draw"),
                                   value: battery.watts.map(Format.watts) ?? "—")
                    }
                    // The battery's health, where it reports it.
                    if battery.cycleCount != nil || battery.maximumCapacity != nil {
                        GridRow {
                            if let cycles = battery.cycleCount {
                                DetailFact(label: String(localized: "Cycles"), value: "\(cycles)")
                            }
                            // Not called "Maximum capacity": macOS works that figure out its own way, and the same
                            // name beside another number would read as a mistake.
                            if let capacity = battery.maximumCapacity {
                                DetailFact(label: String(localized: "Full charge"), value: String(localized: "\(Format.percent(capacity)) of design"))
                                    .help(String(localized: "What the battery reports it holds when full, as a share of what it was designed to hold. Battery Health in System Settings is worked out by macOS and can show another figure."))
                            }
                        }
                    }
                }
            }
        }
    }

    private func state(_ battery: BatteryReading) -> String {
        if battery.isCharged || (battery.isOnAC && battery.percent >= 100) { return String(localized: "Charged") }
        if battery.isCharging { return String(localized: "Charging") }
        if battery.isOnAC { return String(localized: "Not charging") }
        return String(localized: "On battery")
    }

    private func timeLabel(_ battery: BatteryReading) -> String {
        battery.isCharging ? String(localized: "Until full") : String(localized: "Time left")
    }

    private func time(_ battery: BatteryReading) -> String? {
        let minutes = battery.isCharging ? battery.minutesToFull : (battery.isOnAC ? nil : battery.minutesToEmpty)
        return minutes.map { Format.duration(Double($0) * 60) }
    }
}

// MARK: Network

struct NetworkDetail: View {
    let style: ChartStyle
    let unit: RateUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NetworkHistoryChart(style: style, unit: unit)
            NetworkInterfaceRow()
        }
    }
}

/// Observes only the 1 Hz download/upload histories so interface rows are not re-evaluated every second.
private struct NetworkHistoryChart: View {
    let style: ChartStyle
    let unit: RateUnit
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        SeriesChart(String(localized: "Last minute"),
                    series: [ChartSeries(String(localized: "Download"), tint: .cyan, values: monitor.downloadHistory.values),
                             ChartSeries(String(localized: "Upload"), tint: .orange, values: monitor.uploadHistory.values)],
                    style: style, min: 0, capacity: 60, height: 44, showsReadout: false,
                    // Not shown, but VoiceOver reads the newest values.
                    format: { Format.rate($0, in: unit) })
    }
}

/// Observes only `monitor.interface`, which refreshes every 10 seconds when changed.
private struct NetworkInterfaceRow: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        if let interface = monitor.interface {
            ValueRow(interface.displayName, value: interface.address ?? interface.bsdName,
                     icon: interface.isWiFi ? "wifi" : "network", copyable: interface.address != nil)
        } else {
            ValueRow(String(localized: "Network"), value: String(localized: "Not connected"), icon: "network.slash")
        }
    }
}

// MARK: Storage

struct StorageDetail: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let storage = monitor.storage {
                let used = Double(storage.used) / Double(max(storage.total, 1))
                HStack(spacing: 14) {
                    RingGauge(value: used * 100, text: Format.percent(used), tint: storageTint(storage), size: 56)
                        .accessibilityLabel(String(localized: "Used"))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(storage.volumeName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 12) {
                            DetailFact(label: String(localized: "Free"), value: Format.storage(storage.available))
                            DetailFact(label: String(localized: "Used"), value: Format.storage(storage.used))
                            DetailFact(label: String(localized: "Capacity"), value: Format.storage(storage.total))
                        }
                    }
                }
            }
            StorageCleanUpRow()
        }
    }
}

/// The way to the Clean Up page, with what it would free if a scan has been made. Observes only the clean-up.
private struct StorageCleanUpRow: View {
    @Environment(CleanUpModel.self) private var cleanUp
    @Environment(PanelState.self) private var panel

    var body: some View {
        let recommended = cleanUp.recentEstimate()?.recommended ?? 0
        ListRow(String(localized: "Clean Up"), value: recommended > 0 ? Format.storage(recommended) : nil) {
            panel.push(.cleanUp)
        }
        .debugAnchor("storage-cleanup")
    }
}

// MARK: GPU

struct GPUDetail: View {
    let style: ChartStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let gpu = monitor.gpu
        VStack(alignment: .leading, spacing: 10) {
            SeriesChart(monitor.gpuModel ?? String(localized: "Last minute"),
                        series: [ChartSeries(tint: .purple, values: monitor.gpuHistory.values)],
                        style: style, min: 0, max: 100, capacity: 60, height: 44,
                        format: { Format.percent($0 / 100) })
            HStack(spacing: 12) {
                DetailFact(label: String(localized: "Rendering"), value: gpu?.renderer.map(Format.percent) ?? "—")
                DetailFact(label: String(localized: "Tiling"), value: gpu?.tiler.map(Format.percent) ?? "—")
                // Unified memory: in the binary units of every other memory figure, not the decimal ones of disks.
                DetailFact(label: String(localized: "Memory in use"), value: gpu?.memoryInUse.map { Format.memory(UInt64(clamping: $0)) } ?? "—")
            }
        }
    }
}

// MARK: Disk activity

struct DiskDetail: View {
    let style: ChartStyle
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let disk = monitor.disk
        VStack(alignment: .leading, spacing: 10) {
            SeriesChart(String(localized: "Last minute"),
                        series: [ChartSeries(String(localized: "Read"), tint: .teal, values: monitor.diskReadHistory.values),
                                 ChartSeries(String(localized: "Write"), tint: .pink, values: monitor.diskWriteHistory.values)],
                        style: style, min: 0, capacity: 60, height: 44, format: Format.rate)
            HStack(spacing: 12) {
                DetailFact(label: String(localized: "Read in total"), value: disk.map { Format.storage(Int64(clamping: $0.totalRead)) } ?? "—")
                DetailFact(label: String(localized: "Written in total"), value: disk.map { Format.storage(Int64(clamping: $0.totalWritten)) } ?? "—")
            }
        }
    }
}
