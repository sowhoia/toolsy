import SwiftUI

/// The same ranked rows and program actions as the compact list, with the measures side by side.
struct WorkspaceProcessTable: View {
    static let columnWidth: CGFloat = 80
    static let columnSpacing: CGFloat = 14

    let listing: ProcessListing
    let actions: ProgramActions
    let overview: Bool

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 10) {
                if overview {
                    Button { open(nil) } label: { WorkspaceHeading(tab: .processes) }
                        .buttonStyle(RowButtonStyle())
                        .debugAnchor("overview:processes")
                } else {
                    HStack {
                        ProgramSearchField(query: Binding(get: { listing.query }, set: { listing.search($0) }))
                            .frame(maxWidth: 360)
                            .debugAnchor("processes-search")
                        Spacer()
                        Text("Processes: \(Int(listing.total))")
                            .font(.rowValue)
                            .foregroundStyle(.secondary)
                    }
                }
                GeometryReader { proxy in
                    let showsEnergy = ProcessSampler.tellsEnergy && (proxy.size.width >= 486 || listing.measure == .energy)
                    VStack(spacing: 0) {
                        columns(energy: showsEnergy)
                            .frame(height: 28)
                        Hairline()
                        if overview {
                            rows(energy: showsEnergy)
                        } else {
                            ScrollViewReader { reader in
                                ScrollView {
                                    rows(energy: showsEnergy)
                                        .padding(.horizontal, 14)
                                }
                                .padding(.horizontal, -14)
                                .debugAnchor("scroll")
                                .onChange(of: listing.hasSamples, initial: true) { _, ready in
                                    if ready, let selected = listing.unfolded { reader.scrollTo(selected, anchor: .top) }
                                }
                                .onChange(of: listing.unfolded) { _, id in
                                    if let id { reader.scrollTo(id, anchor: .top) }
                                }
                                .onChange(of: listing.measure) { scrollToStart(reader) }
                                .onChange(of: listing.query) { scrollToStart(reader) }
                            }
                        }
                    }
                }
            }
            .frame(minHeight: overview ? 352 : 0, maxHeight: .infinity, alignment: .top)
        }
    }

    private func scrollToStart(_ reader: ScrollViewProxy) {
        if let first = listing.rows.first { reader.scrollTo(first.id, anchor: .top) }
    }

    private func open(_ id: ProcessGroup.ID?) {
        actions.panel.push(.processes(by: listing.measure, showing: id))
    }

    private func columns(energy: Bool) -> some View {
        HStack(spacing: Self.columnSpacing) {
            Text("Name")
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            column(String(localized: "CPU"), measure: .cpu)
            column(String(localized: "Memory"), measure: .memory)
            if energy { column(String(localized: "Energy"), measure: .energy) }
        }
        .font(.system(size: 12, weight: .medium))
    }

    private func column(_ name: String, measure: ProcessMeasure) -> some View {
        let selected = listing.measure == measure
        return Button {
            listing.rank(by: measure)
        } label: {
            HStack(spacing: 4) {
                if selected { Image(systemName: "arrow.down").imageScale(.small) }
                Text(name)
            }
            .frame(width: Self.columnWidth, height: 24, alignment: .trailing)
            .fontWeight(selected ? .semibold : .medium)
            .foregroundStyle(selected ? .primary : .secondary)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .debugAnchor("process-sort:\(measure)")
    }

    @ViewBuilder
    private func rows(energy: Bool) -> some View {
        if !listing.hasSamples {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if listing.rows.isEmpty {
            EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                       message: listing.measure == .cpu ? nil : String(localized: "Some parts of macOS are listed under CPU only."))
                .padding(.vertical, 32)
        } else {
            let slowed = Set(actions.control.slowed.map(\.id))
            LazyVStack(spacing: 0) {
                ForEach(Array(listing.rows.enumerated()), id: \.element.id) { index, row in
                    let selected = listing.unfolded == row.id
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            if overview { open(row.id) } else { listing.toggle(row.id) }
                        } label: {
                            WorkspaceProgram(row: row, measure: listing.measure, energy: energy,
                                             slowed: slowed.contains(row.id))
                        }
                        .buttonStyle(RowButtonStyle())
                        .contextMenu { if !row.hasEnded { ProgramMenu(group: row.group, actions: actions) } }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityHint(selected ? String(localized: "Hides details") : String(localized: "Shows details"))
                        .debugAnchor("process-row:\(index)")
                        if selected {
                            ProgramDetailView(detail: listing.detail, actions: actions, hasEnergyColumn: energy)
                                .padding(.leading, 28)
                                .padding(.bottom, 14)
                                .debugAnchor("process-detail")
                        }
                        if row.id != listing.rows.last?.id { Hairline().opacity(0.6) }
                    }
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: Metrics.cellRadius, style: .continuous)
                                .fill(Color.ink.opacity(0.08))
                                .padding(.horizontal, -8)
                        }
                    }
                    .id(row.id)
                }
                if !overview, listing.hasMore {
                    MoreProgramsRow(title: String(localized: "Show All (\(Int(listing.total)))")) { listing.showAll() }
                        .padding(.top, 10)
                        .debugAnchor("processes-all")
                }
            }
            .contentShape(.rect)
            .onHover { listing.isPointedAt = $0 }
            .debugAnchor("processes-list")
        }
    }
}

private struct WorkspaceProgram: View {
    let row: ProcessRow
    let measure: ProcessMeasure
    let energy: Bool
    let slowed: Bool

    var body: some View {
        HStack(spacing: WorkspaceProcessTable.columnSpacing) {
            ProgramLabel(row: row, isSlowed: slowed)
            Spacer(minLength: 0)
            number(.cpu)
            number(.memory)
            if energy { number(.energy) }
        }
        .frame(height: 39)
        .contentShape(.rect)
        .opacity(row.hasEnded ? 0.5 : 1)
        .accessibilityElement(children: .combine)
    }

    private func number(_ column: ProcessMeasure) -> some View {
        Text(column == measure ? row.value : row.hasEnded ? "—" : column.format(row.group))
            .font(.rowValue.weight(column == measure ? .semibold : .regular))
            .foregroundStyle(column == measure ? .primary : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: WorkspaceProcessTable.columnWidth, alignment: .trailing)
            .tickingValue()
            .overlay(alignment: .bottomTrailing) {
                if column == measure { ShareLine(share: row.share).offset(y: 5) }
            }
    }
}
