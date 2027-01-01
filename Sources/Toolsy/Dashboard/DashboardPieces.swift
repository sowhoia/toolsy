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
    var marksLatest = false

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
                    showsReadout: false, isDecorative: true, marksLatest: marksLatest)
    }
}

/// Something a tile with room for it says besides its reading: "User 22 %".
struct TileFact: Equatable {
    let label: String
    let value: String

    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = value ?? "—"
    }
}

/// The content of a widget's tile: a caption, its readings and what it draws, laid out for the columns and rows the tile
/// has. The grid cell around it makes it clickable, selectable or draggable.
struct TileFace: View {
    let title: String
    let symbol: String
    let readings: [Readout]
    /// What the reading is measured against ("of 16 GB"), where there is room for it.
    var note: String?
    /// Shown by a tile of two rows, and by a wide one with a gauge.
    var facts: [TileFact] = []
    var coreLoads: [Double] = []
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
            .accessibilityValue(spokenValue)
    }

    private var spokenValue: String {
        var parts = readings.map(\.text)
        if readings.count > 1, case .chart(let series, _, _, _, _) = visual {
            for index in parts.indices where index < series.count {
                if let label = series[index].label { parts[index] = "\(label) \(parts[index])" }
            }
        }
        if let note { parts.append(note) }
        parts += shownFacts.map { "\($0.label) \($0.value)" }
        return parts.joined(separator: ", ")
    }

    /// A dial needs the height of two rows.
    private var gaugeStyle: GaugeStyle? {
        guard case .gauge(_, _, let style) = visual else { return nil }
        return style == .dial && span.rows == 1 ? .scale : style
    }

    private var isNarrow: Bool { span.columns == 1 }
    private var isLow: Bool { span.rows == 1 }

    private var shownFacts: [TileFact] {
        if !isLow, !isNarrow { return facts }
        switch gaugeStyle {
        case .capsule, .scale: return isLow && span.columns < 3 ? [] : facts
        case .edge, .level, .dial: return []
        case nil: return isLow ? [] : facts
        }
    }

    // MARK: Behind the readings

    @ViewBuilder
    private var backdrop: some View {
        switch visual {
        case .gauge(let fraction, let tint, _) where gaugeStyle == .edge:
            EdgeGauge(fraction: fraction, tint: tint)
        case .gauge(let fraction, let tint, _) where gaugeStyle == .level:
            GaugeFill(form: .level(isUpright: span.rows > span.columns), fraction: fraction, tint: tint)
                .clipShape(.rect(cornerRadius: Metrics.tileRadius, style: .continuous))
        case .none where !isLow:
            TileMark(symbol: symbol, tint: tint)
        default:
            EmptyView()
        }
    }

    // MARK: Readings

    @ViewBuilder
    private var content: some View {
        if case .chart(let series, let style, let min, let max, let capacity) = visual {
            VStack(alignment: .leading, spacing: 0) {
                caption
                if !isLow, !isNarrow, readings.count == 1 {
                    HStack(spacing: 8) {
                        readouts(size: 56)
                        Spacer(minLength: 0)
                        if !coreLoads.isEmpty {
                            CoreBarsCanvas(loads: coreLoads, tint: .primary, barWidth: 4, barSpacing: 4, barHeight: 36)
                                .frame(maxWidth: 86, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(height: 66)
                } else {
                    values
                        .padding(.top, isLow && readings.count > 1 && isNarrow ? 2 : 5)
                }
                TileChart(series: series, style: style, min: min, max: max, capacity: capacity, columns: span.columns,
                          marksLatest: true)
                    .padding(.top, isLow ? 3 : 5)
                if !shownFacts.isEmpty {
                    TileFacts(facts: shownFacts, stacked: isNarrow).padding(.top, isNarrow ? 7 : 10)
                }
            }
            .padding(Metrics.gridTilePadding)
        } else if gaugeStyle == .edge {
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
                    footer
                }
            case .dial:
                dial
            default:
                Spacer(minLength: 0).frame(maxHeight: isLow ? (gaugeStyle == nil ? nil : 5) : 8)
                values
                drawing
            }
        }
        .padding(Metrics.gridTilePadding)
    }

    @ViewBuilder
    private var drawing: some View {
        if case .gauge(let fraction, let tint, _) = visual {
            Spacer(minLength: isLow ? 0 : 6)
            if gaugeStyle == .scale {
                GaugeFill(form: .scale, fraction: fraction, tint: tint)
                    .frame(height: isLow ? 11 : isNarrow ? 18 : 26)
                    .padding(.top, isLow ? 5 : 0)
            } else {
                LevelBar(fraction: fraction, tint: tint, height: isLow ? 6 : 12)
                    .padding(.top, isLow ? 7 : 0)
            }
            if !isLow, !shownFacts.isEmpty {
                TileFacts(facts: shownFacts, stacked: isNarrow).padding(.top, 13)
            }
        }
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
            footer
        }
        .padding(.horizontal, EdgeGauge.room + 4)
        .padding(.vertical, isLow ? EdgeGauge.room - 1 : EdgeGauge.room + 4)
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var footer: some View {
        if !shownFacts.isEmpty {
            Spacer(minLength: 8)
            TileFacts(facts: shownFacts, stacked: false)
        }
    }

    private var caption: some View {
        // Where both do not fit the title keeps its words and the symbol goes.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                mark
                Text(title).font(.tileTitle).lineLimit(1).fixedSize()
                Spacer(minLength: 4)
                if hasNoteInCaption, let note {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                } else if case .none = visual, isLow {
                    // At the end of the line, clear of a reading that may take the whole width under it.
                    SymbolImage(symbol, renderingMode: .monochrome).font(.system(size: 13, weight: .medium)).foregroundStyle(tint)
                }
            }
            HStack(spacing: 6) {
                mark
                Text(title).font(.tileTitle).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
            }
            HStack(spacing: 5) {
                mark
                Text(title).font(.system(size: 12, weight: .medium).width(.condensed)).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
            }
            FittedText(title, size: 12).frame(maxWidth: .infinity, alignment: .leading)
        }
        // One height whatever the symbol and however the title is set, so readings side by side share a baseline.
        .frame(height: 16)
    }

    /// What is measured against something says so beside its reading; what only has a remark, a chart, at the top.
    private var hasNoteInCaption: Bool {
        if case .chart = visual { !isNarrow } else { false }
    }

    /// The symbol beside the caption; a tile that shows it large has no second one.
    @ViewBuilder
    private var mark: some View {
        if case .none = visual {} else if !isNarrow || !isLow {
            SymbolImage(symbol, renderingMode: .monochrome)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    /// The readings with the note beside them, or under them on a tall tile.
    @ViewBuilder
    private var values: some View {
        if isNarrow, readings.count > 1 {
            // Side by side they have no room.
            VStack(alignment: .leading, spacing: isLow ? 0 : 2) {
                ForEach(Array(readings.enumerated()), id: \.offset) { _, reading in
                    Readout(text: reading.text, symbol: reading.symbol, tint: reading.tint, size: isLow ? 16 : 20)
                        .frame(height: isLow ? 18 : 23)
                }
            }
            .padding(.top, 1)
        } else if isLow {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                readouts(size: 28)
                if !isNarrow, !hasNoteInCaption { noteText }
                Spacer(minLength: 0)
                if !shownFacts.isEmpty { FactLine(facts: shownFacts).layoutPriority(1) }
            }
            .frame(height: 30)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                readouts(size: isNarrow ? 34 : 46)
                    .frame(height: isNarrow ? 40 : 50)
                if !hasNoteInCaption { noteText }
            }
        }
    }

    private func readouts(size: CGFloat, isStacked: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            ForEach(Array(readings.enumerated()), id: \.offset) { _, reading in
                // Two readings share the room one would have.
                Readout(text: reading.text, symbol: reading.symbol, tint: reading.tint,
                        size: readings.count == 1 ? size : Swift.min(size, span.columns == 2 ? 24 : 32), isStacked: isStacked)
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

    /// A dial with the reading at its centre and, on a large tile, a legend beside it.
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
                HStack(spacing: 12) {
                    GaugeFill(form: .dial(tick: 10), fraction: fraction, tint: tint)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: shownFacts.isEmpty ? 150 : 126)
                        .overlay { readouts(size: 29, isStacked: true).padding(.horizontal, 15) }
                    if !shownFacts.isEmpty {
                        TileFacts(facts: shownFacts, stacked: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 6)
                noteText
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SymbolImage(symbol, renderingMode: .monochrome)
            .font(.system(size: 96, weight: .medium))
            .foregroundStyle(tint.opacity(colorScheme == .dark ? 0.22 : 0.2))
            .offset(x: 12, y: 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .clipShape(.rect(cornerRadius: Metrics.tileRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The last line of the legend sits on the same baseline on neighbouring tall and large tiles.
private struct TileFacts: View {
    let facts: [TileFact]
    let stacked: Bool

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7)) : AnyLayout(EqualColumns())
        layout {
            ForEach(facts, id: \.label) { fact in
                DetailFact(label: fact.label, value: fact.value)
            }
        }
    }
}

/// The facts of a tile of one row, beside its reading.
private struct FactLine: View {
    let facts: [TileFact]

    var body: some View {
        HStack(spacing: 12) { ForEach(facts, id: \.label) { FactPair(fact: $0) } }
    }
}

private struct FactPair: View {
    let fact: TileFact

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            FittedText(fact.label, size: 11, weight: .regular).foregroundStyle(.secondary)
            Text(fact.value)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .tickingValue()
        }
    }
}

/// One entry in the legend of a tile or a detail.
struct DetailFact: View, Equatable {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            FittedText(label, size: 11, weight: .regular).foregroundStyle(.secondary)
            FittedText(value, size: 15)
                .monospacedDigit()
                .tickingValue()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The chip, thermal state and uptime of the Mac, under its name in the header of the root page. Static hardware text is
/// separated from the dynamic thermal and uptime badges so changes to one never re-evaluate the others.
struct DeviceLine: View {
    var showsModel = false
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let device = monitor.device
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if showsModel { Text(device.shortModel) }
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
        HStack(spacing: 5) {
            Circle().fill(thermalLevel.color).frame(width: 7, height: 7)
            Text(thermalText)
        }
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
