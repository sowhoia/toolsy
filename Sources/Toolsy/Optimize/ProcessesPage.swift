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

    /// `measure` is what the list is ranked by when the page opens, and `showing` the program that is unfolded then.
    init(by measure: ProcessMeasure, showing: ProcessGroup.ID?) {
        let measure = measure == .energy && !ProcessSampler.tellsEnergy ? .cpu : measure
        _listing = State(initialValue: ProcessListing(by: measure, count: Self.count, unfolded: showing))
    }

    var body: some View {
        PageScaffold(String(localized: "Processes")) {
            ProgramSearchField(query: Binding(get: { listing.query }, set: { query in
                // The panel is as tall as what is found.
                withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) { listing.search(query) }
            }))
            .debugAnchor("processes-search")
            SegmentedPicker(selection: Binding(get: { listing.measure }, set: { listing.rank(by: $0) }), options: Self.measures,
                            label: String(localized: "Ranked by"))
                .debugAnchor("processes-measure")
            ProgramTile(listing: listing,
                        actions: ProgramActions(monitor: monitor, control: control, overload: overload, panel: panel))
        }
        .background {
            ProcessSampleObserver { listing.take($0, animation: Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) }
        }
        .onAppear { monitor.start(for: listing.measure) }
        .onChange(of: listing.measure) { old, new in
            monitor.start(for: new)
            monitor.stop(for: old)
        }
        .onDisappear { monitor.stop(for: listing.measure) }
    }

    private static let measures = [
        PickerOption(value: ProcessMeasure.cpu, label: String(localized: "CPU")),
        PickerOption(value: ProcessMeasure.memory, label: String(localized: "Memory")),
    ] + (ProcessSampler.tellsEnergy ? [PickerOption(value: ProcessMeasure.energy, label: String(localized: "Energy"))] : [])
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
                            .transition(.opacity)
                    }
                    if listing.hasMore {
                        MoreProgramsRow(title: String(localized: "Show All (\(Int(listing.total)))")) { listing.showAll() }
                            .debugAnchor("processes-all")
                    }
                }
            }
        }
        .padding(Metrics.tilePadding)
        .frame(maxWidth: .infinity)
        .background { TallTileSurface() }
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
                RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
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
private struct ProgramSearchField: View {
    @Binding var query: String

    @FocusState private var isFocused: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "Search by name or folder"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFocused)
                .accessibilityLabel(String(localized: "Search by name or folder"))
            if !query.isEmpty {
                RowEndButton(label: String(localized: "Clear the search")) { query = "" }
                    .debugAnchor("processes-search-clear")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: Metrics.controlHeight)
        .background {
            // A well in the glass, as every text field of the panel.
            Capsule()
                .fill(Color.primary.opacity(isFocused ? 0.05 : isHovered ? 0.08 : 0.06)
                    .shadow(.inner(color: .black.opacity(0.14), radius: 1.2, y: 0.8)))
        }
        .overlay {
            Capsule().strokeBorder(Color.accentColor.opacity(isFocused ? 0.9 : 0), lineWidth: 1.5)
        }
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isFocused)
    }
}
