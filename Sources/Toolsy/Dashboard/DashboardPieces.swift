import SwiftUI

/// What a tile draws beside its reading.
enum TileVisual {
    /// Nothing to measure: the tile shows its symbol, large and faint.
    case none
    case chart([ChartSeries], style: ChartStyle, min: Double? = nil, max: Double? = nil, capacity: Int? = nil)
    /// How full something is, from 0 to 1.
    case gauge(Double, tint: Color, style: GaugeStyle)
}

/// The chart of a tile: the newest samples, more of them the wider the tile. Without a `height` it fills the room it has.
///
/// A line spans the tile from its first sample on and draws together as more come, until the tile holds as many as it
/// has room for: a panel is open for a few seconds, in which a chart of a fixed time would stay all but empty.
struct TileChart: View {
    let series: [ChartSeries]
    let style: ChartStyle
    var min: Double?
    var max: Double?
    /// How many samples span the chart, when the data says so (a mod's chart).
    var capacity: Int?
    let columns: Int
    var height: CGFloat?
    /// See `SeriesChart`.
    var corner: CGFloat = 0

    /// How many samples span a tile this wide: bars stand as close as the ticks of a scale, and on a small tile a line
    /// of all the samples there are would be a scribble.
    static func capacity(columns: Int, style: ChartStyle) -> Int {
        switch (columns, style) {
        case (1, .bar): 17
        case (1, _): 30
        case (2, .bar): 41
        default: 60
        }
    }

    /// The samples a line shows, and how many of them span it: a single one is a level line.
    nonisolated static func spanned(_ values: [[Double]], capacity: Int) -> (values: [[Double]], capacity: Int) {
        let shown = values.map { samples in samples.count == 1 ? [samples[0], samples[0]] : Array(samples.suffix(capacity)) }
        return (shown, Swift.min(Swift.max(shown.map(\.count).max() ?? 0, 2), capacity))
    }

    var body: some View {
        let capacity = capacity ?? Self.capacity(columns: columns, style: style)
        let values = series.map(\.values)
        let shown = style == .bar ? (values: values.map { Array($0.suffix(capacity)) }, capacity: capacity)
            : Self.spanned(values, capacity: capacity)
        SeriesChart(series: zip(series, shown.values).map { ChartSeries($0.label, tint: $0.tint, values: $1) },
                    style: style, min: min, max: max, capacity: shown.capacity, height: height, corner: corner,
                    showsReadout: false, isDecorative: true)
    }
}

/// The content of a widget's tile: a caption, its readings and what it draws, laid out for the columns and rows the tile
/// has. What is drawn is part of the tile rather than a picture on it: a line reaches from edge to edge, a gauge runs
/// along the edge or fills the tile. The grid cell around it makes it clickable, selectable or draggable.
struct TileFace: View {
    let title: String
    let symbol: String
    let readings: [Readout]
    /// What the reading is measured against ("of 16 GB"), where there is room for it.
    var note: String?
    let visual: TileVisual
    /// The colour of the symbol of a tile that draws nothing else.
    var tint: Color = .secondary
    let span: TileSpan

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
            .background { backdrop }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue((readings.map(\.text) + [note].compactMap(\.self)).joined(separator: ", "))
    }

    /// A dial needs the height of two rows.
    private var gaugeStyle: GaugeStyle? {
        guard case .gauge(_, _, let style) = visual else { return nil }
        return style == .dial && span.rows == 1 ? .scale : style
    }

    private var isNarrow: Bool { span.columns == 1 }
    private var isLow: Bool { span.rows == 1 }

    // MARK: Behind the readings

    @ViewBuilder
    private var backdrop: some View {
        switch visual {
        case .chart(_, let style, _, _, _) where style != .bar:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                chart(height: !isLow ? 100 : isNarrow && readings.count > 1 ? 22 : 31, corner: Metrics.tileRadius)
            }
        case .gauge(let fraction, let tint, _) where gaugeStyle == .edge:
            EdgeGauge(fraction: fraction, tint: tint)
        case .gauge(let fraction, let tint, _) where gaugeStyle == .level:
            GaugeFill(form: .level(isUpright: span.rows > span.columns), fraction: fraction, tint: tint)
                .clipShape(.rect(cornerRadius: Metrics.tileRadius, style: .continuous))
        case .none:
            TileMark(symbol: symbol, tint: tint, isLow: isLow)
        default:
            EmptyView()
        }
    }

    // MARK: Readings

    @ViewBuilder
    private var content: some View {
        if gaugeStyle == .edge {
            if isNarrow { framed } else { framedWide }
        } else {
            plain
        }
    }

    private var plain: some View {
        VStack(alignment: .leading, spacing: 0) {
            caption
            switch gaugeStyle {
            case .level:
                Spacer(minLength: 0)
                // The line the level ends in may be anywhere, so nothing stands at the end of the tile.
                if isLow {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        readouts(size: 27)
                        if !isNarrow { noteText }
                    }
                } else {
                    values
                }
            case .dial:
                dial
            default:
                values
                Spacer(minLength: 0)
                switch visual {
                case .chart(_, .bar, _, _, _): chart(height: !isLow ? 84 : isNarrow && readings.count > 1 ? 10 : 18)
                case .gauge(let fraction, let tint, _): LevelBar(fraction: fraction, tint: tint, height: isLow ? 13 : 30)
                default: EmptyView()
                }
            }
        }
        .padding(Metrics.gridTilePadding)
    }

    /// On a narrow tile whose gauge runs along its edge everything stands on its axis.
    private var framed: some View {
        VStack(spacing: isLow ? 1 : 0) {
            FittedText(title, size: 11).foregroundStyle(.secondary)
            if !isLow { Spacer(minLength: 0) }
            readouts(size: 25, isStacked: !isLow)
            if !isLow {
                Spacer(minLength: 0)
                // Its line is kept without a note too, so that figures side by side stand at one height.
                Color.clear.frame(height: 14).overlay {
                    if let note { FittedText(note, size: 11, weight: .regular).foregroundStyle(.secondary) } else { mark }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, EdgeGauge.room - 2)
        .padding(.vertical, EdgeGauge.room + (isLow ? 0 : 4))
    }

    private var framedWide: some View {
        VStack(alignment: .leading, spacing: 0) {
            caption
            if !isLow { Spacer(minLength: 0) }
            values
        }
        .padding(.horizontal, EdgeGauge.room + 4)
        .padding(.vertical, isLow ? EdgeGauge.room - 1 : EdgeGauge.room + 4)
        .frame(maxHeight: .infinity)
    }

    private var caption: some View {
        // Where both do not fit the title keeps its words and the symbol goes.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
                Spacer(minLength: 2)
                mark
            }
            FittedText(title, size: 11).frame(maxWidth: .infinity, alignment: .leading)
        }
        // One height whatever the symbol and however the title is set, so readings side by side share a baseline.
        .frame(height: 14)
        .foregroundStyle(.secondary)
    }

    /// The symbol beside the caption; a tile that shows it large has no second one, and one that fills up has no place.
    @ViewBuilder
    private var mark: some View {
        if case .none = visual {} else if gaugeStyle != .level {
            SymbolImage(symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).opacity(0.85)
        }
    }

    /// The readings with the note beside them, or under them on a tall tile.
    @ViewBuilder
    private var values: some View {
        if isNarrow, readings.count > 1 {
            // Side by side they have no room.
            VStack(alignment: .leading, spacing: isLow ? 0 : 4) {
                ForEach(Array(readings.enumerated()), id: \.offset) { _, reading in
                    Readout(text: reading.text, symbol: reading.symbol, tint: reading.tint, size: isLow ? 17 : 24)
                }
            }
            .padding(.top, 1)
        } else if isLow {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                readouts(size: 27)
                Spacer(minLength: 0)
                if !isNarrow { noteText }
            }
            .frame(height: 29)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                readouts(size: isNarrow ? 31 : 48)
                    .frame(height: isNarrow ? 38 : 54)
                noteText
            }
        }
    }

    private func readouts(size: CGFloat, isStacked: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            ForEach(Array(readings.enumerated()), id: \.offset) { _, reading in
                // Two readings share the room one would have.
                Readout(text: reading.text, symbol: reading.symbol, tint: reading.tint,
                        size: readings.count == 1 ? size : Swift.min(size, span.columns == 2 ? 22 : 34), isStacked: isStacked)
            }
        }
    }

    @ViewBuilder
    private var noteText: some View {
        if let note {
            FittedText(note, size: 11, weight: .regular).foregroundStyle(.secondary)
        }
    }

    // MARK: Drawings

    @ViewBuilder
    private func chart(height: CGFloat, corner: CGFloat = 0) -> some View {
        if case .chart(let series, let style, let min, let max, let capacity) = visual {
            TileChart(series: series, style: style, min: min, max: max, capacity: capacity, columns: span.columns,
                      height: height, corner: corner)
        }
    }

    /// A dial with the reading in it, or on a wide tile beside it.
    @ViewBuilder
    private var dial: some View {
        if case .gauge(let fraction, let tint, _) = visual {
            if isNarrow {
                Spacer(minLength: 4)
                GaugeFill(form: .dial(tick: 8), fraction: fraction, tint: tint)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { readouts(size: 21, isStacked: true).padding(.horizontal, 13) }
                Spacer(minLength: 4)
                // Its line is kept without a note too, so that dials side by side stand at one height.
                Color.clear.frame(height: 14).overlay { noteText }
            } else {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        readouts(size: 34)
                        noteText
                    }
                    Spacer(minLength: 0)
                    GaugeFill(form: .dial(tick: 10), fraction: fraction, tint: tint)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 116)
                }
                .padding(.top, 6)
            }
        }
    }
}

/// A gauge along the edge of the tile it is laid over: the tile is the instrument.
struct EdgeGauge: View {
    let fraction: Double
    let tint: Color

    /// Between the edge of the tile and the ticks, and how long the ticks are.
    private static let margin: CGFloat = 5.5
    private static let tick: CGFloat = 5
    /// What the content of the tile leaves free on every side.
    static let room: CGFloat = margin + tick + 7

    var body: some View {
        GaugeFill(form: .edge(tick: Self.tick, radius: Metrics.tileRadius - Self.margin + 2), fraction: fraction, tint: tint)
            .padding(Self.margin)
    }
}

/// The symbol of a tile with nothing to measure, large, faint and cut off by the tile's corner, as a mark pressed into it.
struct TileMark: View {
    let symbol: String
    let tint: Color
    let isLow: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SymbolImage(symbol, renderingMode: .monochrome)
            .font(.system(size: isLow ? 40 : 96, weight: .medium))
            .foregroundStyle(tint.opacity(colorScheme == .dark ? 0.3 : 0.32))
            .offset(x: isLow ? 4 : 12, y: isLow ? 12 : 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .clipShape(.rect(cornerRadius: Metrics.tileRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A caption-sized "label value" pair for detail views.
struct DetailFact: View, Equatable {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .tickingValue()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The chip, thermal state and uptime of the Mac, under its name in the header of the root page. Static hardware text is
/// separated from the dynamic thermal and uptime badges so changes to one never re-evaluate the others.
struct DeviceLine: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let device = monitor.device
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(device.chip)
            ThermalStatusBadge()
            UptimeBadge()
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .help(Text(verbatim: "\(device.model)\n\(device.system)"))
        .accessibilityElement(children: .combine)
    }
}

private struct ThermalStatusBadge: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        StatusLabel(thermalText, level: thermalLevel)
            .help(String(localized: "Thermal state"))
    }

    private var thermalText: String {
        switch monitor.thermalState {
        case .nominal: String(localized: "Cool")
        case .fair: String(localized: "Warm")
        case .serious: String(localized: "Hot")
        case .critical: String(localized: "Overheating")
        @unknown default: String(localized: "Unknown")
        }
    }

    private var thermalLevel: StatusLevel {
        switch monitor.thermalState {
        case .nominal: .ok
        case .fair: .warn
        case .serious, .critical: .error
        @unknown default: .off
        }
    }
}

private struct UptimeBadge: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        if let uptime = monitor.uptime {
            let text = Format.duration(uptime)
            Label(text, systemImage: "clock")
                .labelStyle(CompactLabelStyle())
                .help(String(localized: "Uptime"))
                .accessibilityLabel(String(localized: "Uptime"))
                .accessibilityValue(text)
        }
    }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 9, weight: .medium))
            configuration.title
        }
    }
}
