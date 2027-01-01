import SwiftUI
import ToolsyEngine
import ToolsyShared

struct ValueControl: View {
    let mod: Mod
    let value: ModControl.Value

    var body: some View {
        ValueRow(
            mod.render(value.label),
            value: mod.render(value.value),
            icon: value.icon,
            tint: Tint.resolve(value.tint.map(mod.render)),
            copyable: value.copyable
        )
        .equatable()
    }
}

struct StatControl: View {
    let mod: Mod
    let stat: ModControl.Stat

    var body: some View {
        StatView(
            mod.render(stat.label),
            value: mod.render(stat.value),
            icon: stat.icon,
            tint: Tint.resolve(stat.tint.map(mod.render))
        )
        .equatable()
    }
}

struct TextControl: View {
    let mod: Mod
    let text: ModControl.Text

    var isHeadline = false

    var body: some View {
        let value = mod.render(text.text)
        let tint = Tint.resolve(text.tint.map(mod.render))
        if isHeadline {
            Text(value)
                .font(.system(size: 40, weight: .bold).monospacedDigit())
                .tracking(-0.8)
                .foregroundStyle(tint ?? .primary)
                .tickingValue()
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            StyledText(value, style: TextStyle(rawValue: text.style.rawValue) ?? .body, tint: tint)
                .equatable()
        }
    }
}

struct GaugeControl: View {
    let mod: Mod
    let gauge: ModControl.Gauge
    @Environment(\.modTint) private var modTint

    var body: some View {
        let value = mod.state[gauge.bind]?.numberValue
        let format = ModInterface.valueFormat(gauge.format, of: mod)
        let text = value.map { format?.string(for: $0) ?? formatNumber($0, unit: gauge.unit) } ?? "—"
        let tint = Tint.resolve(gauge.tint.map(mod.render)) ?? modTint
        let label = mod.render(gauge.label)
        switch gauge.style {
        case .bar:
            BarGauge(label, icon: gauge.icon, value: value ?? gauge.min, in: gauge.min...gauge.max, text: text,
                     tint: tint, updatesOften: true)
                .equatable()
        case .ring:
            RingGauge(value: value ?? gauge.min, in: gauge.min...gauge.max, text: text, tint: tint, size: 56,
                      label: label, updatesOften: true)
                .equatable()
                .frame(maxWidth: .infinity)
        }
    }
}

struct ChartControl: View {
    let mod: Mod
    let chart: ModControl.Chart
    @Environment(\.modTint) private var tint

    var body: some View {
        SeriesChart(
            chart.label.map(mod.render),
            series: ModInterface.chartSeries(chart.series, mod: mod, primaryTint: tint),
            style: ChartStyle(rawValue: chart.style.rawValue) ?? .line,
            min: chart.min, max: chart.max, unit: chart.unit,
            capacity: ModInterface.chartCapacity(chart, state: mod.state),
            format: ModInterface.valueFormat(chart.format, of: mod).map { format in format.string(for:) }
        )
    }
}

/// The rows of a `list`, separated like the rows of the group around it.
struct ListControl: View {
    let mod: Mod
    let list: ModControl.List
    @Environment(ModsModel.self) private var model

    var body: some View {
        let items = Array(ModListItem.items(from: mod.state[list.bind]).prefix(list.limit ?? .max))
        if items.isEmpty {
            if let empty = list.empty, !empty.isEmpty {
                Text(empty)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
                    .multilineTextAlignment(.center)
            }
        } else {
            // One view with its own separators, so it lays out the same whatever wraps it.
            VStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    if index > 0 { Hairline() }
                    ListRow(item.title, subtitle: item.subtitle, value: item.value, icon: item.icon, tint: Tint.resolve(item.tint),
                            action: list.command.map { command in
                                { model.run(command, key: list.bind, value: .string(item.id), of: mod) }
                            })
                        .padding(.top, index == 0 ? 0 : 7)
                        .padding(.bottom, index == items.count - 1 ? 0 : 7)
                }
            }
        }
    }
}
