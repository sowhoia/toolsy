import SwiftUI

struct SpeedFace: View {
    let span: TileSpan
    var isLive = false
    @Environment(NetworkModel.self) private var model

    private var narrow: Bool { span.columns == 1 }
    private var tall: Bool { span.rows > 1 }

    var body: some View {
        let results = model.history.results
        let busy = model.started != nil
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                if !busy, let error = model.speedError ?? model.historyError {
                    Label(String(localized: "Failed"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).help(error).accessibilityLabel(error)
                } else {
                    Text(narrow ? String(localized: "Speed") : ToolKind.speed.name)
                }
                Spacer(minLength: 0)
            }
            .font(.tileTitle).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.trailing, 22)
            .frame(height: 20)
            Spacer(minLength: 0)
            if let started = model.started, model.canSample {
                Text(started, style: .timer).font(.system(size: 22, weight: .semibold).monospacedDigit()).tickingValue()
                Text("Measuring…").font(.tileTitle).foregroundStyle(.secondary)
            } else if let last = results.last {
                HStack(spacing: 8) {
                    if narrow {
                        VStack(alignment: .leading, spacing: 8) {
                            rate(last.download, down: true)
                            if tall { rate(last.upload, down: false) }
                        }
                    } else {
                        rate(last.download, down: true)
                        rate(last.upload, down: false)
                        if span.columns >= 3, results.count > 1 {
                            SpeedPlot(values: results, height: 38).frame(maxWidth: .infinity)
                        }
                    }
                }
                if tall {
                    if results.count > 1 {
                        Spacer(minLength: 0)
                        SpeedPlot(values: results, height: narrow ? 28 : 44)
                    }
                    Spacer(minLength: 0)
                    HStack {
                        Text(last.idle)
                        if !narrow { Spacer(); Text(last.rpm) }
                    }
                    .font(.tileTitle.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else {
                if tall || !narrow { Image(systemName: ToolKind.speed.symbol).font(.system(size: tall ? 30 : 18)) }
                Text("Measure").font(.system(size: 14, weight: .semibold))
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .overlay(alignment: .topTrailing) {
            if isLive {
                SymbolButton(symbol: busy ? "stop.fill" : "play.fill",
                             label: busy ? String(localized: "Cancel") : String(localized: "Measure")) {
                    if busy { model.cancel() } else { model.askToMeasure() }
                }
                .disabled(!model.loaded)
                .debugAnchor("network-tile-measure")
                .padding(9)
            }
        }
    }

    private func rate(_ value: Double, down: Bool) -> some View {
        let text = "\(SpeedResult.megabits(value)) \(SpeedResult.unit)"
        return VStack(alignment: .leading, spacing: 1) {
            if !narrow {
                Label(down ? String(localized: "Download") : String(localized: "Upload"),
                      systemImage: down ? "arrow.down" : "arrow.up").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Readout(text: text, symbol: narrow ? (down ? "arrow.down" : "arrow.up") : nil, size: tall && !narrow ? 32 : 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(down ? String(localized: "Download") : String(localized: "Upload"))
        .accessibilityValue(text)
    }
}

struct PortsFace: View {
    let span: TileSpan
    var isLive = false
    @Environment(NetworkModel.self) private var model
    @State private var visible = false

    var body: some View {
        let ports = model.ports ?? []
        let small = span.columns == 1 && span.rows == 1
        let limit = span.rows == 1 ? 2 : (span.columns == 1 ? 4 : 6)
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(ToolKind.ports.name).font(.tileTitle)
                Spacer(minLength: 0)
                if small {
                    Image(systemName: ToolKind.ports.symbol).font(.system(size: 12)).foregroundStyle(.secondary)
                } else if model.ports != nil {
                    Text(verbatim: String(ports.count)).font(.tileTitle.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if small || ports.isEmpty {
                Readout(text: model.ports == nil ? "…" : String(ports.count), size: 32)
                if !ports.isEmpty {
                    let count = ports.filter { !$0.binding.localOnly }.count
                    Text("On network: \(count)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            } else {
                ForEach(ports.prefix(limit)) { port in
                    HStack(spacing: 5) {
                        if span.columns > 1 { ProgramIcon(image: port.group.icon, role: port.group.role) }
                        Text(verbatim: String(port.number)).font(.tileTitle.monospacedDigit()).frame(width: 40, alignment: .leading)
                        if span.columns > 1 {
                            Text(port.group.name).font(.system(size: 12)).lineLimit(1).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if span.columns >= 3 {
                            Text(port.scope).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Image(systemName: port.binding.localOnly ? "lock" : "network")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .accessibilityLabel(port.scope)
                    }
                    if span.columns == 1 {
                        Text(port.group.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .background { if visible && isLive { PortObserver() } }
    }
}

struct DevicesFace: View {
    let span: TileSpan
    var isLive = false
    @Environment(DevicesModel.self) private var model
    @State private var visible = false

    var body: some View {
        let devices = model.report?.devices ?? []
        let small = span.columns == 1 && span.rows == 1
        VStack(alignment: .leading, spacing: 4) {
            if small, let device = devices.first, let level = device.levels.min(by: { $0.percent < $1.percent }) {
                Text(device.name).font(.tileTitle).lineLimit(1)
                Spacer(minLength: 0)
                Readout(text: level.text, size: 30).foregroundStyle(level.tint)
                if let part = level.label {
                    Text(part).font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    LevelBar(fraction: Double(device.lowest) / 100, tint: level.tint)
                }
            } else {
                Text(ToolKind.devices.name).font(.tileTitle)
                Spacer(minLength: 0)
                if devices.isEmpty {
                    Text(model.report == nil ? "…" : model.report?.incomplete == true ? String(localized: "Failed")
                         : String(localized: "Not connected")).font(.tileTitle).foregroundStyle(.secondary)
                } else if span.columns >= 3, devices.count <= 4 {
                    HStack(spacing: 12) {
                        ForEach(devices) { device in
                            VStack(spacing: 8) {
                                reading(device, named: false)
                                LevelBar(fraction: Double(device.lowest) / 100, tint: tint(of: device), height: 4)
                            }
                        }
                    }
                } else if span.rows == 1 {
                    let columns = span.columns >= 3 ? 3 : 2
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 6) {
                        ForEach(devices.prefix(2 * columns)) { device in
                            reading(device, named: false)
                        }
                    }
                } else {
                    ForEach(devices.prefix(span.columns == 1 ? 4 : 5)) { device in
                        reading(device, named: span.columns > 1)
                        if span.columns == 1 {
                            LevelBar(fraction: Double(device.lowest) / 100, tint: tint(of: device), height: 4)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .background { if visible && isLive { DeviceObserver() } }
    }

    private func tint(of device: DeviceBattery) -> Color {
        device.levels.min(by: { $0.percent < $1.percent })?.tint ?? .ink
    }

    private func reading(_ device: DeviceBattery, named: Bool) -> some View {
        let percent = Format.percent(Double(device.lowest) / 100)
        return HStack(spacing: 6) {
            Image(systemName: device.symbol).font(.system(size: 14)).frame(width: 20)
            if named {
                Text(device.name).font(.rowLabel).lineLimit(1)
                if let part = device.levels.min(by: { $0.percent < $1.percent })?.label {
                    Text(part).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                }
            }
            Spacer(minLength: 0)
            Text(percent).font(.rowValue.weight(.semibold)).foregroundStyle(tint(of: device)).fixedSize()
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(device.name).accessibilityValue(percent)
    }
}
