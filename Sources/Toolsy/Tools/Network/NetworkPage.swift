import SwiftUI

struct NetworkPage: View {
    @Environment(NetworkModel.self) private var model
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        PageScaffold(PanelTab.network.label) {
            PageColumns {
                SpeedPanel()
                ConnectionPanel()
            } trailing: {
                PortList()
                DeviceList()
            }
        }
        .background {
            PortObserver()
            DeviceObserver()
        }
        .task(id: model.canSample) { await model.watchConnection() }
        .onAppear { if !model.isSimulated { monitor.startShowing([.network]) } }
        .onDisappear { if !model.isSimulated { monitor.stopShowing([.network]) } }
    }
}

struct NetworkHeading: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 14, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

extension SpeedResult {
    @MainActor static func megabits(_ rate: Double) -> String {
        let value = rate / 1_000_000
        if value > 0 && value < 0.01 { return "<" + 0.01.formatted() }
        let places = value < 1 ? 2 : value < 100 ? 1 : 0
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0...places)))
    }

    @MainActor static var unit: String { String(localized: "Mbps") }
}

struct SpeedPlot: View {
    let values: [SpeedResult]
    let height: CGFloat

    var body: some View {
        TileChart(series: [ChartSeries(tint: .ink, values: values.map(\.download)),
                           ChartSeries(tint: .ink.opacity(0.48), values: values.map(\.upload))],
                  style: .area, min: 0, columns: 3, height: height, marksLatest: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Recent tests: \(values.count)"))
            .accessibilityValue(values.map {
                let down = Format.bitRate($0.download / 8), up = Format.bitRate($0.upload / 8)
                return String(localized: "Download \(down), upload \(up)")
            }.joined(separator: ". "))
    }
}

private struct SpeedPanel: View {
    @Environment(NetworkModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let results = model.history.results
        let busy = model.started != nil
        // What was measured before says nothing about the connection there is now.
        let stale = !busy && (model.offline || model.speedError != nil)
        Tile(padding: Metrics.gridTilePadding) {
            VStack(alignment: .leading, spacing: panel.isExpanded ? 16 : 12) {
                HStack {
                    NetworkHeading(title: ToolKind.speed.name, symbol: ToolKind.speed.symbol)
                    Spacer(minLength: 4)
                    if let started = model.started, model.canSample {
                        Text(started, style: .timer).font(.rowValue).tickingValue().frame(width: 60, alignment: .trailing)
                    } else if let result = results.last, !stale {
                        Text(result.date, format: .dateTime.day().month().hour().minute())
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if stale {
                    if model.offline {
                        Label(String(localized: "Connect to a network to measure speed."), systemImage: "network.slash")
                            .font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    } else if let message = model.speedError {
                        InlineBanner(message)
                    }
                    if let date = results.last?.date.formatted(.dateTime.day().month().hour().minute()) {
                        Text("Last test: \(date)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if busy {
                    LiveRates(measuring: true)
                    Text("Measuring… Showing current traffic on this Mac.").font(.rowLabel).foregroundStyle(.secondary)
                } else if let last = results.last {
                    SpeedPair(download: last.download, upload: last.upload)
                    if results.count > 1 {
                        SpeedPlot(values: results, height: panel.isExpanded ? 74 : 42)
                    }
                    if !stale { Text(last.meaning).font(.system(size: 15, weight: .semibold)) }
                    HStack(spacing: 12) {
                        fact(String(localized: "Idle latency"), value: last.idle)
                        fact(String(localized: "Responsiveness"), value: last.rpm)
                            .help(String(localized: "Round trips per minute under load. Higher is better."))
                    }
                } else if !model.offline {
                    Text("Check how fast you can download and upload.")
                        .font(.system(size: 21, weight: .semibold)).tracking(-0.4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let message = model.historyError { InlineBanner(message, kind: .warning) }
                Hairline()
                HStack(spacing: 12) {
                    Text(NetworkModel.dataUse)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    GlassButton(busy ? String(localized: "Cancel") : String(localized: "Measure"),
                                icon: busy ? "stop.fill" : "play.fill", kind: .prominent) {
                        if busy { model.cancel() } else { model.start() }
                    }
                    .fixedSize()
                    .disabled(!busy && (!model.loaded || model.offline))
                    .debugAnchor("network-measure")
                }
            }
        }
        .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: busy)
        .debugAnchor("network-speed")
    }

    private func fact(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            Readout(text: value, size: 21).frame(height: 26, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct SpeedPair: View {
    let download: Double?
    let upload: Double?
    @Environment(PanelState.self) private var panel

    var body: some View {
        HStack(spacing: 12) {
            figure(String(localized: "Download"), symbol: "arrow.down", value: download)
            figure(String(localized: "Upload"), symbol: "arrow.up", value: upload)
        }
    }

    private func figure(_ name: String, symbol: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(name, systemImage: symbol).font(.tileTitle).foregroundStyle(.secondary)
            Readout(text: value.map { "\(SpeedResult.megabits($0)) \(SpeedResult.unit)" } ?? "…",
                    size: panel.isExpanded ? 49 : 44)
                .frame(height: panel.isExpanded ? 54 : 48, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Only these readings depend on the system monitor's one-second tick.
private struct LiveRates: View {
    var measuring = false
    @Environment(NetworkModel.self) private var model
    @Environment(SystemMonitor.self) private var system
    @Environment(DashboardStore.self) private var dashboard

    var body: some View {
        let down = model.isSimulated ? (model.started == nil ? 3_650_000.0 : 37_200_000) : system.downloadRate
        let up = model.isSimulated ? (model.started == nil ? 318_000.0 : 11_480_000) : system.uploadRate
        if measuring {
            SpeedPair(download: down.map { $0 * 8 }, upload: up.map { $0 * 8 })
        } else {
            let unit = dashboard.layout.allWidgets.first { $0.id == .builtIn(.network) }?.rateUnit ?? .bytes
            HStack(spacing: 12) {
                rate(String(localized: "Download"), symbol: "arrow.down", value: down, unit: unit)
                rate(String(localized: "Upload"), symbol: "arrow.up", value: up, unit: unit)
            }
        }
    }

    private func rate(_ title: String, symbol: String, value: Double?, unit: RateUnit) -> some View {
        let text = value.map { Format.rate($0, in: unit) } ?? "…"
        return Readout(text: text, symbol: symbol, size: 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(title).accessibilityValue(text)
    }
}

private struct ConnectionPanel: View {
    @Environment(NetworkModel.self) private var model

    var body: some View {
        Tile(padding: Metrics.gridTilePadding) {
            VStack(alignment: .leading, spacing: 10) {
                if let connection = model.connection {
                    let route = connection.interface
                    copyRow(route.displayName, route.bsdName, anchor: "interface", symbol: route.isWiFi ? "wifi" : "network")
                    LiveRates()
                    Hairline()
                    VStack(spacing: 2) {
                        if let value = connection.ipv4 { copyRow("IPv4", value, anchor: "ipv4") }
                        if let value = connection.ipv6 { copyRow("IPv6", value, anchor: "ipv6") }
                        if let value = connection.router { copyRow(String(localized: "Router"), value, anchor: "router") }
                        ForEach(Array(connection.dns.enumerated()), id: \.offset) { index, address in
                            copyRow("DNS", address, anchor: "dns-\(index)")
                        }
                    }
                } else if model.connectionFailed {
                    InlineBanner(String(localized: "Can’t read network settings. Check Network in System Settings."))
                } else {
                    NetworkHeading(title: model.offline ? String(localized: "Not connected") : String(localized: "Checking connection…"),
                                   symbol: model.offline ? "network.slash" : "network")
                }
            }
        }
        .debugAnchor("network-connection")
    }

    private func copyRow(_ label: String, _ value: String, anchor: String, symbol: String? = nil) -> some View {
        let copied = model.copied == anchor
        return Button { model.copy(value, from: anchor) } label: {
            HStack(spacing: 8) {
                if let symbol {
                    NetworkHeading(title: label, symbol: symbol)
                } else {
                    Text(label).font(.rowLabel).foregroundStyle(.secondary).fixedSize()
                }
                Spacer(minLength: 0)
                Text(value).font(.rowValue).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11)).foregroundStyle(copied ? .green : .secondary).frame(width: 15)
            }
            .frame(minHeight: 23)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .help(String(localized: "Click to copy"))
        .accessibilityLabel(label).accessibilityValue(value).accessibilityHint(String(localized: "Copies the value"))
        .debugAnchor("network-copy-\(anchor)")
    }
}
