import SwiftUI

/// Every app and program that runs, the heaviest first: what each uses, what it is, and what can be done about it.
struct ProcessesPage: View {
    /// How many programs are listed until the user asks for all of them.
    static let count = 12

    @Environment(ProcessMonitor.self) private var monitor
    @Environment(ProcessControl.self) private var control
    @Environment(OverloadGuard.self) private var overload
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var listing: ProcessListing
    private let overview: Bool

    /// `measure` is what the list is ranked by when the page opens, and `showing` the program that is unfolded then.
    init(by measure: ProcessMeasure, showing: ProcessGroup.ID?, overview: Bool = false) {
        let measure = measure == .energy && !ProcessSampler.tellsEnergy ? .cpu : measure
        self.overview = overview
        _listing = State(initialValue: ProcessListing(by: measure, count: overview ? 7 : Self.count, unfolded: showing))
    }

    var body: some View {
        let actions = ProgramActions(monitor: monitor, control: control, overload: overload, panel: panel)
        Group {
            if panel.isExpanded {
                VStack(spacing: 16) {
                    if !overview { MeasureTiles(listing: listing) }
                    WorkspaceProcessTable(listing: listing, actions: actions, overview: overview)
                }
            } else {
                PageScaffold(String(localized: "Processes")) {
                    ProgramSearchField(query: Binding(get: { listing.query }, set: { query in
                        // The panel is as tall as what is found.
                        withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) { listing.search(query) }
                    }))
                    .debugAnchor("processes-search")
                    MeasureTiles(listing: listing)
                    ProgramTile(listing: listing, actions: actions)
                }
            }
        }
        .background {
            ProcessSampleObserver(onSample: listing.take)
        }
        .onAppear { monitor.start(for: listing.measure) }
        .onChange(of: listing.measure) { old, new in
            monitor.start(for: new)
            monitor.stop(for: old)
        }
        .onDisappear { monitor.stop(for: listing.measure) }
    }
}

/// What the list can be ranked by, each with what all programs use of it together. A click on one ranks the list by it.
private struct MeasureTiles: View {
    let listing: ProcessListing
    @Environment(SystemMonitor.self) private var system

    private static let metrics: Set<SystemMetric> = [.cpu, .memory]

    var body: some View {
        EqualColumns(spacing: Metrics.tileSpacing) {
            tile(.cpu, String(localized: "CPU"), symbol: "cpu") { ProcessorTotal() }
            tile(.memory, String(localized: "Memory"), symbol: "memorychip") { MemoryTotal() }
            if ProcessSampler.tellsEnergy {
                tile(.energy, String(localized: "Energy"), symbol: "bolt.fill") { EnergyTotal() }
            }
        }
        .onAppear { system.startShowing(Self.metrics) }
        .onDisappear { system.stopShowing(Self.metrics) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Ranked by"))
        .debugAnchor("processes-measure")
    }

    private func tile(_ measure: ProcessMeasure, _ title: String, symbol: String, @ViewBuilder total: () -> some View) -> some View {
        let isSelected = listing.measure == measure
        let surface = TileSurface.choice(isSelected)
        return Tile(surface: surface, padding: Metrics.gridTilePadding, action: { listing.rank(by: measure) }) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 14)
                    FittedText(title, size: 12)
                }
                .tileSecondary()
                total()
            }
            .onTile(surface)
        }
        .animation(Motion.fade, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .debugAnchor("processes-measure:\(measure)")
    }
}

// Each follows only its own reading.

private struct ProcessorTotal: View {
    @Environment(SystemMonitor.self) private var system

    var body: some View { MeasureTotal(text: system.cpu.map { Format.percent($0.total) } ?? "—") }
}

private struct MemoryTotal: View {
    @Environment(SystemMonitor.self) private var system

    var body: some View { MeasureTotal(text: system.memory.map { Format.memory($0.used) } ?? "—") }
}

private struct EnergyTotal: View {
    @Environment(ProcessMonitor.self) private var monitor

    var body: some View {
        let powers = monitor.groups.compactMap(\.power)
        MeasureTotal(text: powers.isEmpty ? "—" : ProcessMeasure.formatPower(powers.reduce(0, +)))
            .help(String(localized: "What the programs’ work on the processor takes. The screen and radios are not counted."))
    }
}

private struct MeasureTotal: View {
    let text: String

    var body: some View {
        Readout(text: text, size: 24)
            .frame(height: 28)
            .tickingValue()
    }
}

/// The list itself.
private struct ProgramTile: View {
    let listing: ProcessListing
    let actions: ProgramActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if !listing.hasSamples {
                VStack(spacing: ProgramRow.spacing) {
                    ForEach(0..<ProcessesPage.count, id: \.self) { PlaceholderRow(index: $0) }
                    // Where Show All will be.
                    Color.clear.frame(height: ProgramRow.height)
                }
            } else if listing.rows.isEmpty {
                EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                           message: listing.measure == .cpu ? nil : String(localized: "Some parts of macOS are listed under CPU only."))
            } else {
                let slowed = Set(actions.control.slowed.map(\.id))
                // Lazily: all of them are hundreds, a screenful is about twenty.
                LazyVStack(spacing: ProgramRow.spacing) {
                    ForEach(listing.rows) { row in
                        program(row, isSlowed: slowed.contains(row.id))
                    }
                    if listing.hasMore {
                        MoreProgramsRow(title: String(localized: "Show All (\(Int(listing.total)))")) { listing.showAll() }
                            .debugAnchor("processes-all")
                    }
                }
                // The panel can change height while filtering, but rows may never pass through each other.
                .animation(nil, value: listing.query)
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity)
        // The stretched strip of the surface reaches far beyond the tile and is only clipped to it where it is drawn: it would
        // take the clicks on what is above.
        .background { TallTileSurface().allowsHitTesting(false) }
        .contentShape(.rect)
        .onHover { listing.isPointedAt = $0 }
        .debugAnchor("processes-list")
        // The program the page opens with, as soon as it is there.
        .task(id: listing.hasSamples) { reveal() }
    }

    /// Scrolls to the unfolded program if some of it is out of view.
    private func reveal() {
        if let row = listing.rowRevealingUnfolded { actions.panel.scrollTarget = row }
    }

    private func program(_ row: ProcessRow, isSlowed: Bool) -> some View {
        let isUnfolded = listing.unfolded == row.id
        return VStack(spacing: 8) {
            ProgramRow(row: row, isSlowed: isSlowed, isUnfolded: isUnfolded) {
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) {
                    listing.toggle(row.id)
                } completion: {
                    // Only now: a scroll to what is still unfolding goes nowhere.
                    reveal()
                }
            }
            .equatable()
            .contextMenu {
                if !row.hasEnded { ProgramMenu(group: row.group, actions: actions) }
            }
            .debugAnchor("process-row:\(listing.rows.firstIndex { $0.id == row.id } ?? 0)")
            if isUnfolded {
                ProgramDetailView(detail: listing.detail, actions: actions)
                    .padding(.bottom, 6)
                    .transition(.opacity)
                    .debugAnchor("process-detail")
            }
        }
        .background {
            if isUnfolded {
                RoundedRectangle(cornerRadius: Metrics.tileRadius - 5, style: .continuous)
                    .fill(Color.primary.opacity(0.065))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -4)
                    .transition(.opacity)
                    .onGeometryChange(for: UnfoldedFrame?.self) { proxy in
                        proxy.bounds(of: .scrollView).map {
                            UnfoldedFrame(height: proxy.size.height, top: $0.minY, bottom: $0.maxY)
                        }
                    } action: { frame in
                        // The one folded meanwhile is still on its way out.
                        if listing.unfolded == row.id { listing.frame = frame }
                    }
            }
        }
        .padding(.vertical, isUnfolded ? 4 : 0)
    }
}

/// The surface of a tile, for one that can be hundreds of rows tall. The light on the rim of a tile is a picture as large as the
/// tile, drawn anew whenever its height changes: with every program listed that is with every sample, and took a third of a
/// core. Here the ends are pictures of their own, and the straight sides between them a strip of the same, stretched.
private struct TallTileSurface: View {
    /// A tile up to twice as tall as this is drawn in one piece.
    private static let end: CGFloat = 240

    var body: some View {
        GeometryReader { proxy in
            let middle = proxy.size.height - 2 * Self.end
            if middle > 0 {
                VStack(spacing: 0) {
                    part(.top, height: Self.end)
                    part(.center, height: 1)
                        .scaleEffect(y: middle)
                        .frame(height: middle)
                    part(.bottom, height: Self.end)
                }
            } else {
                Color.clear.groupSurface()
            }
        }
    }

    private func part(_ alignment: Alignment, height: CGFloat) -> some View {
        Color.clear
            .frame(height: 2 * Self.end)
            .groupSurface()
            .frame(height: height, alignment: alignment)
            .clipped()
    }
}

/// The field above the list. It searches with every letter, where a mod's text field waits for Return.
struct ProgramSearchField: View {
    @Binding var query: String
    var prompt = String(localized: "Search by name or folder")

    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isFocused: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $query, prompt: Text(verbatim: ""))
                .textFieldStyle(.plain)
                .placeholder(prompt, shown: query.isEmpty)
                .tint(.ink)
                .font(.system(size: 13))
                .focused($isFocused)
                .accessibilityLabel(prompt)
            if !query.isEmpty {
                RowEndButton(label: String(localized: "Clear the search")) { query = "" }
                    .debugAnchor("processes-search-clear")
            }
        }
        .padding(.leading, Metrics.gridTilePadding)
        .padding(.trailing, 6)
        .frame(height: 32)
        .background {
            // A well in the glass, as every text field of the panel.
            Capsule()
                .fill(Color.primary.opacity(isFocused ? 0.05 : isHovered ? 0.08 : 0.06)
                    .shadow(.inner(color: .black.opacity(0.14), radius: 1.2, y: 0.8)))
        }
        .overlay {
            Capsule().strokeBorder(Color.ink.opacity(isFocused ? 0.45 : 0), lineWidth: contrast == .increased ? 2 : 1)
        }
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isFocused)
        .animation(Motion.fade, value: isHovered)
    }
}
