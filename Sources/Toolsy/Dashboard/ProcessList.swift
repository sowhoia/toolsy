import SwiftUI

/// What a process list ranks the apps by.
enum ProcessMeasure {
    case memory, cpu, energy

    func value(of group: ProcessGroup) -> Double {
        value(memory: group.memory, cpu: group.cpu, power: group.power) ?? 0
    }

    func value(of member: ProcessMember) -> Double {
        value(memory: member.memory, cpu: member.cpu, power: member.power) ?? 0
    }

    /// Nil where it is not told.
    private func value(memory: UInt64?, cpu: Double, power: Double?) -> Double? {
        switch self {
        case .memory: memory.map(Double.init)
        case .cpu: cpu
        case .energy: power
        }
    }

    /// Those of `groups` for which this is told, the highest first and equal ones by name: most of what runs is at rest.
    func ranked(_ groups: [ProcessGroup]) -> [ProcessGroup] {
        groups.compactMap { group in
            value(memory: group.memory, cpu: group.cpu, power: group.power)
                .map { (group: group, value: $0, name: group.name.lowercased()) }
        }
        .sorted { $0.value != $1.value ? $0.value > $1.value : $0.name < $1.name }
        .map(\.group)
    }

    /// How much more than the row above it a row must have to move above it. Smaller differences are
    /// the drift of a few seconds, and following them would swap rows back and forth.
    func reorderMargin(above value: Double) -> Double {
        switch self {
        case .memory: value * 0.05
        // CPU use jumps from sample to sample; 2 is 2 % of one core.
        case .cpu: max(value * 0.25, 2)
        // Watts follow CPU use; 0.1 is the last digit shown.
        case .energy: max(value * 0.25, 0.1)
        }
    }

    private static let cpuPercent0: FloatingPointFormatStyle<Double>.Percent = .percent.precision(.fractionLength(0))
    private static let cpuPercent1: FloatingPointFormatStyle<Double>.Percent = .percent.precision(.fractionLength(1))
    private static let watts: Measurement<UnitPower>.FormatStyle = .measurement(
        width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))
    )

    /// Memory as Activity Monitor shows it; CPU in its unit too, 100 % being one core, with a decimal
    /// below 10 % so that light use does not all read "0 %"; energy in watts.
    func format(_ group: ProcessGroup) -> String {
        switch self {
        case .memory: group.memory.map(Format.memory) ?? "—"
        case .cpu: Self.formatCPU(group.cpu)
        case .energy: group.power.map(Self.formatPower) ?? "—"
        }
    }

    static func formatCPU(_ cpu: Double) -> String {
        // From 9.95 % on a decimal would read “10.0 %”.
        (cpu / 100).formatted(cpu < 9.95 ? cpuPercent1 : cpuPercent0)
    }

    /// Always in watts, so that values compare at a glance, and to a tenth: most programs take thousandths, which are as good
    /// as nothing and differ with every sample.
    static func formatPower(_ power: Double) -> String {
        let isNoticeable = power >= 0.05
        let value = Measurement(value: isNoticeable ? power : 0.1, unit: UnitPower.watts).formatted(watts)
        return isNoticeable ? value : "<" + value
    }
}

/// One app of a process list, ready to show.
struct ProcessRow: Identifiable, Equatable {
    let group: ProcessGroup
    let value: String
    /// "×3" beside the name of an app that runs several processes.
    let processCount: String?
    /// Only the memory list offers to quit: that is where quitting an app is the answer.
    let offersQuit: Bool
    /// It no longer runs, and is still there because the list holds still.
    let hasEnded: Bool
    /// Its value as a part of the highest one, 0...1, for the line beside it. In steps too small to see, so that the noise of
    /// a program at rest draws nothing anew.
    let share: Double

    var id: String { group.id }

    /// What stands beside the name in small print: "node ×3" for a program that Node runs in three processes.
    var caption: String? {
        let parts = [group.interpreter, processCount].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// `highest` is the highest value there is; nil where rows are not compared.
    init(_ group: ProcessGroup, measure: ProcessMeasure, highest: Double? = nil, hasEnded: Bool = false) {
        self.group = group
        self.hasEnded = hasEnded
        let part = hasEnded ? 0 : measure.value(of: group) / max(highest ?? .infinity, .leastNonzeroMagnitude)
        share = (min(part, 1) * 100).rounded() / 100
        value = hasEnded ? "—" : measure.format(group)
        processCount = group.processCount > 1 && !hasEnded ? "×\(group.processCount)" : nil
        offersQuit = measure == .memory && group.canQuit && !hasEnded
    }

    /// The groups a list of `count` rows shows, given `ranked` (every candidate, highest first) and the ids
    /// it showed before: the highest ones, except that a row already shown keeps its place in the list
    /// until the group that would replace it has noticeably more (`ProcessMeasure.reorderMargin`). Without
    /// this the last row of a list changes with every sample: on an idle Mac the fourth and fifth busiest
    /// apps are a fraction of a percent apart.
    static func members(of ranked: [ProcessGroup], count: Int, previous: [String], by measure: ProcessMeasure) -> [ProcessGroup] {
        var members = Array(ranked.prefix(count))
        let shown = Set(previous)
        // Shown before and now just outside, strongest first; each may hold on against the weakest newcomer.
        for incumbent in ranked.dropFirst(count) where shown.contains(incumbent.id) {
            guard let weakest = members.lastIndex(where: { !shown.contains($0.id) }) else { break }
            let held = measure.value(of: incumbent)
            guard measure.value(of: members[weakest]) <= held + measure.reorderMargin(above: held) else { break }
            members[weakest] = incumbent
        }
        return members
    }

    /// The order a list shows `top` (the groups that belong in it, highest first) in, given the ids it
    /// showed before: rows keep their places until one has noticeably more than a row above it
    /// (`ProcessMeasure.reorderMargin`), which it then passes together with the rows between them that have
    /// less; rows new to the list start below the others and rise in the same way.
    static func order(_ top: [ProcessGroup], previous: [String], by measure: ProcessMeasure) -> [ProcessGroup] {
        let shownAt = Dictionary(previous.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let placed = top.enumerated()
            .map { (group: $1, value: measure.value(of: $1), place: (shownAt[$1.id] ?? Int.max, $0)) }
            .sorted { $0.place < $1.place }
        var rows: [(group: ProcessGroup, value: Double)] = []
        for row in placed {
            var place = rows.count, above = rows.count - 1
            while above >= 0, rows[above].value < row.value {
                if row.value > rows[above].value + measure.reorderMargin(above: rows[above].value) { place = above }
                above -= 1
            }
            rows.insert((row.group, row.value), at: place)
        }
        return rows.map(\.group)
    }
}

/// The apps that hold the most memory, use the most CPU or take the most energy, for the details of the dashboard. A row leads
/// to its program on the Processes page, and the last one to all of them. Processes are sampled only while a list is on
/// screen. The list is as tall as `count` rows from its first frame on, so the panel keeps its height while the first sample
/// is taken and as rows come and go.
struct ProcessList: View {
    @Environment(ProcessMonitor.self) private var monitor
    @Environment(ProcessControl.self) private var control
    @Environment(OverloadGuard.self) private var overload
    @Environment(PanelState.self) private var panel
    @State private var listing: ProcessListing

    private let title: String
    private let help: String?
    private let measure: ProcessMeasure
    private let count: Int

    /// `help` says what must be known about the numbers when the pointer rests on the title.
    init(title: String, measure: ProcessMeasure, count: Int, help: String? = nil) {
        self.title = title
        self.help = help
        self.measure = measure
        self.count = count
        _listing = State(initialValue: ProcessListing(by: measure, count: count))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.tileTitle)
                .foregroundStyle(.secondary)
                .help(help ?? "")
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(help ?? "")
            VStack(spacing: ProgramRow.spacing) {
                if listing.hasSamples {
                    let actions = ProgramActions(monitor: monitor, control: control, overload: overload, panel: panel)
                    let slowed = Set(control.slowed.map(\.id))
                    ForEach(listing.rows) { row in
                        program(row, isSlowed: slowed.contains(row.id), actions: actions)
                    }
                } else {
                    ForEach(0..<count, id: \.self) { PlaceholderRow(index: $0) }
                }
            }
            .frame(height: CGFloat(count) * ProgramRow.height + CGFloat(count - 1) * ProgramRow.spacing, alignment: .top)
            .contentShape(.rect)
            .onHover { listing.isPointedAt = $0 }
            .debugAnchor("process-list:\(measure)")
            MoreProgramsRow(title: String(localized: "All Processes"), isLink: true) { panel.push(.processes(by: measure)) }
                .debugAnchor("process-list-all:\(measure)")
        }
        .background {
            ProcessSampleObserver(onSample: listing.take)
        }
        .onAppear { monitor.start(for: measure) }
        .onDisappear { monitor.stop(for: measure) }
    }

    private func program(_ row: ProcessRow, isSlowed: Bool, actions: ProgramActions) -> some View {
        HStack(spacing: 8) {
            ProgramRow(row: row, isSlowed: isSlowed) { panel.push(.processes(by: measure, showing: row.id)) }
                .equatable()
                .debugAnchor("process-open:\(measure):\(listing.rows.firstIndex(of: row) ?? 0)")
            // Beside the row's button rather than inside it, so a click on it is not one on the row.
            if row.offersQuit {
                RowEndButton(label: String(localized: "Quit “\(row.group.name)”…")) { actions.quit(row.group) }
                    .debugAnchor("process-quit:\(listing.rows.filter(\.offersQuit).firstIndex(of: row) ?? 0)")
            } else if measure == .memory {
                // Keeps the values of rows without a quit control in line with those that have one.
                Color.clear.frame(width: RowEndButton.size, height: RowEndButton.size)
            }
        }
        .contextMenu {
            if !row.hasEnded { ProgramMenu(group: row.group, actions: actions) }
        }
    }
}

/// Observes `monitor.groups` in its own zero-layout view, so that a new sample reaches the listing without first
/// evaluating a list with the rows of the last one.
struct ProcessSampleObserver: View {
    @Environment(ProcessMonitor.self) private var monitor
    let onSample: ([ProcessGroup]) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: monitor.groups, initial: true) { _, groups in onSample(groups) }
    }
}
