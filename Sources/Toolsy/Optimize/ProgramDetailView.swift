import SwiftUI

/// What the Processes page shows under the row of an unfolded program: its numbers, what it is, its processes and what can be
/// done to it.
struct ProgramDetailView: View {
    /// Nil once it has ended.
    let detail: ProgramDetail?
    let actions: ProgramActions
    var hasEnergyColumn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let detail {
                let group = detail.group
                Hairline()
                if !actions.panel.isExpanded || (ProcessSampler.tellsEnergy && !hasEnergyColumn) {
                    EqualColumns(spacing: 12) {
                        fact(String(localized: "CPU"), .cpu, of: group)
                        fact(String(localized: "Memory"), .memory, of: group)
                        if ProcessSampler.tellsEnergy { fact(String(localized: "Energy"), .energy, of: group) }
                    }
                }
                if let about = detail.about() {
                    DetailNote(text: about)
                        .help(detail.only?.place.path ?? "")
                }
                if detail.only == nil {
                    ProgramProcesses(detail: detail, actions: actions)
                        .padding(.trailing, hasEnergyColumn ? WorkspaceProcessTable.columnWidth + WorkspaceProcessTable.columnSpacing : 0)
                }
                if group.role.isControllable {
                    ProgramButtons(group: group, actions: actions)
                }
            } else {
                DetailNote(text: String(localized: "It no longer runs."))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func fact(_ label: String, _ measure: ProcessMeasure, of group: ProcessGroup) -> some View {
        let value = measure.format(group)
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Readout(text: value, size: 19)
                .frame(height: 23)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

/// A sentence or two in quiet small print.
private struct DetailNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Some processes of a program, each with where it runs and what it uses, and the others in one line.
private struct ProgramProcesses: View {
    let detail: ProgramDetail
    let actions: ProgramActions

    /// Those that were asked to end, and are waited for.
    @State private var stopping: Set<ProcessKey> = []

    var body: some View {
        let stoppable = Set(detail.group.stoppableMembers.map(\.key))
        let table = actions.panel.isExpanded
        Grid(alignment: .trailing, horizontalSpacing: table ? WorkspaceProcessTable.columnSpacing : 10, verticalSpacing: 6) {
            ForEach(detail.lines) { line in
                GridRow {
                    HStack {
                        name(of: line)
                        if table { stop(line, allowed: stoppable.contains(line.id)) }
                    }
                    numbers(memory: line.member.memory, cpu: line.member.cpu)
                    if !table { stop(line, allowed: stoppable.contains(line.id)) }
                }
            }
            if let others = detail.others {
                GridRow {
                    Text(String(localized: "Others: \(others.count)"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    numbers(memory: others.memory, cpu: others.cpu)
                }
            }
        }
        .font(.system(size: 12))
    }

    @ViewBuilder
    private func stop(_ line: ProgramDetail.Line, allowed: Bool) -> some View {
        if stopping.contains(line.id) {
            ProgressView()
                .controlSize(.small)
                .frame(width: RowEndButton.size, height: RowEndButton.size)
        } else if allowed {
            RowEndButton(label: String(localized: "Stop “\(line.place.name)”…")) {
                Task {
                    await actions.stop(line.member, of: detail.group) { isWaiting in
                        if isWaiting { stopping.insert(line.id) } else { stopping.remove(line.id) }
                    }
                }
            }
            .debugAnchor("process-stop:\(detail.lines.firstIndex(of: line) ?? 0)")
        }
    }

    private func name(of line: ProgramDetail.Line) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(line.place.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(line.place.path)
            if line.member.isLeftRunning {
                Text("left running")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(String(localized: "What started it has ended, such as a terminal window that was closed."))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func numbers(memory: UInt64?, cpu: Double) -> some View {
        number(ProcessMeasure.formatCPU(cpu))
        number(memory.map(Format.memory) ?? "—")
    }

    private func number(_ text: String) -> some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .frame(width: actions.panel.isExpanded ? WorkspaceProcessTable.columnWidth : nil, alignment: .trailing)
            .tickingValue()
    }
}

/// Slowing a program down and ending it, with a menu for what is rarely needed, and a line on what the first of them means.
private struct ProgramButtons: View {
    let group: ProcessGroup
    let actions: ProgramActions

    /// Its processes were asked to end, and are waited for.
    @State private var isStopping = false

    var body: some View {
        let pace = actions.pace(of: group)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                EqualColumns {
                    // In front there is no button, and the line below says why.
                    if pace != .inFront {
                        let isAtFullSpeed = pace == .full
                        GlassButton(isAtFullSpeed ? String(localized: "Slow Down") : String(localized: "Full Speed"), fillsWidth: true) {
                            isAtFullSpeed ? actions.slowDown(group) : actions.restore(group)
                        }
                        .help(String(localized: "Its use of the disk and the network gives way too. Full Speed takes it back, and so does quitting Toolsy."))
                        .debugAnchor("process-pace")
                    }
                    switch group.ending {
                    case .quit:
                        GlassButton(String(localized: "Quit"), isBusy: actions.control.reopening.contains(group.id), fillsWidth: true) {
                            actions.quit(group)
                        }
                        .debugAnchor("process-end")
                    case .stop:
                        GlassButton(String(localized: "Stop"), isBusy: isStopping, fillsWidth: true) {
                            Task { await actions.stop(of: group) { isStopping = $0 } }
                        }
                        .debugAnchor("process-end")
                    case nil:
                        EmptyView()
                    }
                }
                IconMenu("ellipsis", label: String(localized: "More")) {
                    ProgramMenu(group: group, actions: actions, isBesideButtons: true)
                }
                .debugAnchor("process-more")
            }
            DetailNote(text: actions.note(on: group))
        }
        .padding(.top, 2)
    }
}
