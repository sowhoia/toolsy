import SwiftUI

/// Only metrics with a sampled history can be compared over time.
enum ActivityMetric: String, CaseIterable {
    case cpu, gpu, network, disk

    var metric: SystemMetric {
        switch self {
        case .cpu: .cpu
        case .gpu: .gpu
        case .network: .network
        case .disk: .disk
        }
    }

    var title: String { self == .disk ? String(localized: "Disk") : metric.widgetName }

    func format(_ value: Double, unit: RateUnit) -> String {
        switch self {
        case .cpu, .gpu: Format.percent(value / 100)
        case .network: Format.rate(value, in: unit)
        case .disk: Format.rate(value)
        }
    }

    func readings(from system: SystemMonitor, seconds: Int) -> ActivityReadings {
        switch self {
        case .cpu:
            ActivityReadings(system.cpuHistory, title, seconds: seconds)
        case .gpu:
            ActivityReadings(system.gpuHistory, title, seconds: seconds)
        case .network:
            ActivityReadings(system.downloadHistory, String(localized: "Download"), seconds: seconds,
                             second: system.uploadHistory, label: String(localized: "Upload"))
        case .disk:
            ActivityReadings(system.diskReadHistory, String(localized: "Read"), seconds: seconds,
                             second: system.diskWriteHistory, label: String(localized: "Write"))
        }
    }

    /// Give the line some headroom, but keep its axis still through small changes.
    func ceiling(for peak: Double) -> Double {
        switch self {
        case .cpu, .gpu: return min(100, max(25, ceil(peak / 25) * 25))
        case .network, .disk:
            let size = max(peak, 1_000)
            let unit = pow(10.0, floor(log10(size)))
            return ceil(size / unit) * unit
        }
    }

    static func sample(at fraction: CGFloat?, count: Int) -> Int? {
        guard let fraction, fraction.isFinite, count > 0 else { return nil }
        return Int((min(max(fraction, 0), 1) * CGFloat(count - 1)).rounded())
    }
}

/// A paused plot keeps the values as well as their timestamps while sampling continues for other views.
struct ActivityReadings {
    let dates: [Date]
    let lines: [ChartSeries]

    init(_ first: SampleHistory, _ title: String, seconds: Int, second: SampleHistory? = nil, label: String? = nil) {
        let start = first.dates.last?.addingTimeInterval(-TimeInterval(seconds)) ?? .distantPast
        let recent = first.dates.drop { $0 < start }
        dates = Array(recent)
        var lines = [ChartSeries(title, tint: .ink, values: first.values.suffix(recent.count))]
        if let second {
            lines.append(ChartSeries(label, tint: secondLineTint, values: second.values.suffix(recent.count)))
        }
        self.lines = lines
    }
}

struct WorkspaceActivity: View {
    let compact: Bool
    @Environment(SystemMonitor.self) private var system
    @Environment(DashboardStore.self) private var dashboard
    @State private var metric = ActivityMetric.cpu
    @State private var seconds = 60

    var body: some View {
        let options = ActivityMetric.allCases.filter { system.availableMetrics.contains($0.metric) }
        let unit = dashboard.layout.allWidgets.first { $0.id == .builtIn(.network) }?.rateUnit ?? .bytes
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("Activity")
                        .font(.system(size: 17, weight: .bold))
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    SegmentedPicker(selection: $metric, options: options.map { PickerOption(value: $0, label: $0.title) },
                                    label: String(localized: "Activity"))
                        .frame(minWidth: 0, maxWidth: 300)
                        .debugAnchor("activity-metric")
                }
                ActivityPlot(metric: metric, unit: unit, compact: compact, seconds: $seconds)
                    .id(metric)
            }
        }
        .onChange(of: metric) { system.wantsInterfaceUpdates = metric == .network }
        .onDisappear { system.wantsInterfaceUpdates = false }
        .debugAnchor("activity")
    }
}

/// The crosshair is indexed by the pointer's position, so it stays on a real sample as the plot fills.
private struct ActivityPlot: View {
    let metric: ActivityMetric
    let unit: RateUnit
    let compact: Bool
    @Binding var seconds: Int
    @Environment(SystemMonitor.self) private var system
    @State private var pointer: CGFloat?
    @State private var paused: ActivityReadings?
    @FocusState private var inspecting: Bool

    var body: some View {
        let readings = paused ?? metric.readings(from: system, seconds: seconds)
        let lines = readings.lines
        let values = lines.first?.values ?? []
        let selected = ActivityMetric.sample(at: pointer, count: values.count)
        let upper = metric.ceiling(for: lines.compactMap { $0.values.max() }.max() ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                ForEach(lines.indices, id: \.self) { index in
                    let line = lines[index]
                    let value = selected.flatMap { line.values.indices.contains($0) ? line.values[$0] : nil } ?? line.values.last
                    VStack(alignment: .leading, spacing: 0) {
                        if lines.count > 1 {
                            HStack(spacing: 6) {
                                Capsule().fill(line.tint).frame(width: 16, height: 3)
                                Text(line.label ?? "").foregroundStyle(.secondary)
                            }
                            .font(.tileTitle)
                        }
                        Readout(text: value.map(format) ?? "—", size: lines.count == 1 ? 48 : 30)
                    }
                    .frame(height: 56)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(line.label ?? "")
                    .accessibilityValue(value.map(format) ?? "—")
                }
                Spacer(minLength: 0)
                if let selected {
                    Text(readings.dates[selected].formatted(date: .omitted, time: .standard))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize()
                        .tickingValue()
                        .debugAnchor("activity-time")
                } else if metric == .cpu, let cores = system.cpu?.cores {
                    ViewThatFits(in: .horizontal) {
                        CoreBars(cores: cores, kinds: system.device.coreKinds).fixedSize()
                        EmptyView()
                    }
                }
                IconButton(paused == nil ? "pause.fill" : "play.fill",
                           label: paused == nil ? String(localized: "Pause Chart") : String(localized: "Resume Live Chart"),
                           isOn: paused != nil) {
                    if paused == nil {
                        hold(readings, at: 1)
                    } else {
                        resume()
                    }
                }
                .disabled(values.isEmpty)
                .debugAnchor(paused == nil ? "activity-pause" : "activity-resume")
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 8) {
                    plot(readings, upper: upper, selected: selected)
                    timeAxis(readings.dates)
                }
                VStack(alignment: .trailing, spacing: 0) {
                    Text(format(upper))
                    Spacer(minLength: 0)
                    Text(format(upper / 2))
                    Spacer(minLength: 0)
                    Text(verbatim: "0")
                }
                .padding(.vertical, -7)
                .padding(.bottom, 22)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)
            }
            .frame(minHeight: 74)
            .padding(.vertical, 4)
            HStack(spacing: 10) {
                SegmentedPicker(selection: $seconds, options: [60, 300].map {
                    PickerOption(value: $0, label: Format.duration(TimeInterval($0)))
                }, label: String(localized: "Chart interval"))
                    .frame(width: 118)
                    .onChange(of: seconds) { resume() }
                    .debugAnchor("activity-range")
                if let selected {
                    Text("Reading \(Int(selected + 1)) of \(values.count)")
                        .debugAnchor("activity-reading:\(selected)")
                } else {
                    Text("Readings: \(values.count)")
                }
                Spacer(minLength: 0)
                if lines.count == 1, let peak = values.max() {
                    if !compact {
                        Text("Average \(format(values.reduce(0, +) / Double(values.count)))")
                    }
                    Text("Peak \(format(peak))")
                } else if metric == .network, let interface = system.interface {
                    Text(interface.displayName)
                }
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .tickingValue()
        }
    }

    /// The axis names actual samples, even when a newly opened window has only a few seconds of history.
    private func timeAxis(_ dates: [Date]) -> some View {
        HStack(spacing: 0) {
            if dates.count > 1, let first = dates.first {
                Text(first.formatted(date: .omitted, time: .standard))
            }
            Spacer(minLength: 0)
            if let last = dates.last {
                Text(last.formatted(date: .omitted, time: .standard))
            }
        }
        .overlay {
            if dates.count > 2 {
                GeometryReader { proxy in
                    let middle = dates.count / 2
                    Text(dates[middle].formatted(date: .omitted, time: .standard))
                        .fixedSize()
                        .position(x: proxy.size.width * CGFloat(middle) / CGFloat(dates.count - 1), y: proxy.size.height / 2)
                }
            }
        }
        .frame(height: 14)
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .tickingValue()
        .accessibilityHidden(true)
    }

    private func format(_ value: Double) -> String {
        metric.format(value, unit: unit)
    }

    private func hold(_ readings: ActivityReadings, at fraction: CGFloat) {
        guard !readings.dates.isEmpty else { return }
        paused = readings
        pointer = fraction
        inspecting = true
    }

    private func resume() {
        paused = nil
        pointer = nil
    }

    private func readingDescription(_ readings: ActivityReadings, at index: Int) -> String {
        guard readings.dates.indices.contains(index) else { return String(localized: "No data yet") }
        let time = readings.dates[index].formatted(date: .omitted, time: .standard)
        let labels = readings.lines.compactMap { line -> String? in
            guard line.values.indices.contains(index) else { return nil }
            return [line.label, format(line.values[index])].compactMap { $0 }.joined(separator: " ")
        }
        return ([time] + labels).joined(separator: ", ")
    }

    private func plot(_ readings: ActivityReadings, upper: Double, selected: Int?) -> some View {
        let lines = readings.lines
        let count = readings.dates.count
        let point = selected ?? count - 1
        func move(_ step: Int) {
            hold(readings, at: CGFloat(point + step) / CGFloat(max(1, count - 1)))
        }
        return GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    Hairline()
                    Spacer(minLength: 0)
                    Hairline()
                    Spacer(minLength: 0)
                    Hairline()
                }
                .opacity(0.72)
                if count == 0 {
                    Text("No data yet")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if count > 1 {
                    TileChart(series: lines, style: .line, min: 0, max: upper, capacity: count, columns: 4)
                }
                if count > 0 {
                    let x = count > 1 ? size.width * CGFloat(point) / CGFloat(count - 1) : size.width
                    if selected != nil {
                        Rectangle()
                            .fill(Color.ink.opacity(0.55))
                            .frame(width: 1)
                            .offset(x: x)
                    }
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        if line.values.indices.contains(point) {
                            Circle()
                                .fill(line.tint)
                                .overlay { Circle().stroke(.background, lineWidth: 1.5) }
                                .frame(width: selected == nil ? 8 : 10, height: selected == nil ? 8 : 10)
                                .position(x: x, y: size.height * (1 - line.values[point] / upper))
                        }
                    }
                }
            }
            .contentShape(.rect)
            .onTapGesture { point in hold(readings, at: point.x / max(size.width, 1)) }
            .onContinuousHover { phase in
                guard paused == nil else { return }
                switch phase {
                case .active(let point): pointer = point.x / max(size.width, 1)
                case .ended: pointer = nil
                }
            }
        }
        .focusable(count > 0, interactions: .edit)
        .focused($inspecting)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            move(press.key == .leftArrow ? -1 : 1)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.title)
        .accessibilityValue(readingDescription(readings, at: point))
        .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
        .help(String(localized: "Click a reading to pause. Use the arrow keys to inspect it."))
        .debugAnchor("activity-plot")
    }
}
