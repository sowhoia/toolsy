import SwiftUI

/// What would help the Mac now: a card for each suggestion, and what quitting apps came to. When there is nothing to say,
/// it is not there.
struct AdviceSection: View {
    let list: AdviceList

    var body: some View {
        let quitting = AppQuitting.shared
        if !list.cards.isEmpty || quitting.phase != .idle {
            Text("What would help")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Metrics.tilePadding)
                .padding(.top, 6)
                .transition(.opacity)
            ForEach(list.cards) { advice in
                card(advice)
                    .transition(.opacity)
                    .debugAnchor("advice:\(advice.id)")
            }
            // Below the card of the apps, and apart from it: when the last of them has quit, that card is gone.
            if let message = OptimizationMessage(quitting: quitting.phase, total: ProcessInfo.processInfo.physicalMemory) {
                Tile {
                    OptimizationStatus(message: message, anchor: "quit", onDismiss: quitting.dismissResult)
                        .padding(.vertical, -8)
                }
                .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func card(_ advice: Advice) -> some View {
        switch advice.kind {
        case .diskNearlyFull(let disk): DiskCard(severity: advice.severity, disk: disk)
        case .memoryShort(_, let largest): MemoryCard(severity: advice.severity, largest: largest)
        case .busyInBackground(let group, let cpu): BusyCard(severity: advice.severity, group: group, cpu: cpu)
        case .leftRunning(let programs):
            LeftRunningCard(severity: advice.severity, programs: programs, isUnfolded: isUnfolded(advice.id),
                            onEnded: list.remove)
        case .idleApps(let apps): IdleAppsCard(severity: advice.severity, apps: apps, isUnfolded: isUnfolded(advice.id))
        case .slowedDown: EmptyView()
        }
    }

    private func isUnfolded(_ id: Advice.ID) -> Binding<Bool> {
        Binding {
            list.unfolded.contains(id)
        } set: { isUnfolded in
            if isUnfolded { list.unfolded.insert(id) } else { list.unfolded.remove(id) }
        }
    }
}

/// The way to Clean Up, with the amount if a scan has been made.
private struct DiskCard: View {
    let severity: Advice.Severity
    let disk: StorageReading
    @Environment(PanelState.self) private var panel
    @Environment(CleanUpModel.self) private var cleanUp

    var body: some View {
        AdviceCard(String(localized: "Make room on the startup disk"), text: AdviceWords.disk(disk, found: cleanUp.recentEstimate()),
                   symbol: "internaldrive.fill", severity: severity) {
            GlassButton(String(localized: "Clean Up…"), fillsWidth: true) { panel.push(.cleanUp) }
                .debugAnchor("advice-action:disk")
        }
    }
}

/// The programs that hold the most memory. A click on one leads to it among the processes, where it can be quit.
private struct MemoryCard: View {
    let severity: Advice.Severity
    let largest: [ProcessGroup]
    @Environment(PanelState.self) private var panel

    var body: some View {
        AdviceCard(String(localized: "Quit what holds the most memory"), text: AdviceWords.memory, symbol: "memorychip.fill",
                   severity: severity) {
            if !largest.isEmpty {
                VStack(spacing: 6) {
                    ForEach(largest) { group in
                        Row(group: group) { panel.push(.processes(by: .memory, showing: group.id)) }
                            .equatable()
                            .debugAnchor("advice-memory:\(largest.firstIndex { $0.id == group.id } ?? 0)")
                    }
                }
            }
            GlassButton(String(localized: "Show Processes by Memory"), fillsWidth: true) { panel.push(.processes(by: .memory)) }
                .debugAnchor("advice-action:memory")
        }
    }

    private struct Row: View, Equatable {
        let group: ProcessGroup
        let action: () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.group.id == rhs.group.id && lhs.group.name == rhs.group.name && lhs.group.icon === rhs.group.icon
                && ProcessMeasure.memory.format(lhs.group) == ProcessMeasure.memory.format(rhs.group)
        }

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    ProgramIcon(image: group.icon)
                    Text(group.name)
                        .font(.rowLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(ProcessMeasure.memory.format(group))
                        .font(.rowValue)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .tickingValue()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .frame(minHeight: 24)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(RowButtonStyle())
        }
    }
}

/// A program that works hard in the background, to slow down. One click undoes it, so it does not ask.
private struct BusyCard: View {
    let severity: Advice.Severity
    let group: ProcessGroup
    let cpu: Double
    @Environment(PanelState.self) private var panel
    @Environment(ProcessMonitor.self) private var monitor
    @Environment(ProcessControl.self) private var control
    @Environment(OverloadGuard.self) private var overload
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        AdviceCard(String(localized: "Slow down “\(group.name)”"),
                   text: AdviceWords.busy(cpu: cpu, cores: ProcessInfo.processInfo.activeProcessorCount,
                                          hasEfficiencyCores: system.device.coreKinds?.contains(.efficiency) == true),
                   symbol: "tortoise.fill", severity: severity) {
            GlassButton(String(localized: "Slow Down"), icon: "tortoise.fill", fillsWidth: true) {
                ProgramActions(monitor: monitor, control: control, overload: overload, panel: panel).slowDown(group)
            }
            .accessibilityLabel(String(localized: "Slow down “\(group.name)”"))
                .debugAnchor("advice-action:busy")
        }
    }
}
