import SwiftUI

/// One ranked list, including what quitting apps came to even when the last app has left the list.
struct AdviceSection: View {
    let list: AdviceList

    var body: some View {
        let quitting = AppQuitting.shared
        if !list.cards.isEmpty {
            SectionTitle(String(localized: "What would help"))
                .transition(.opacity)
        }
        if !list.cards.isEmpty || quitting.phase != .idle {
            SectionGroup {
                ForEach(list.cards) { advice in
                    card(advice)
                        .transition(.opacity)
                        .debugAnchor("advice:\(advice.id)")
                }
                if let message = OptimizationMessage(quitting: quitting.phase, total: ProcessInfo.processInfo.physicalMemory) {
                    MacReport(message: message, anchor: "quit", onDismiss: quitting.dismissResult)
                }
            }
            .transition(.opacity)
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
    @Environment(MacConditionModel.self) private var condition

    var body: some View {
        let isTheTrouble = if case .diskNearlyFull = condition.condition { true } else { false }
        AdviceCard(title: String(localized: "Low disk space"), words: .disk(disk, found: cleanUp.recentEstimate()),
                   severity: severity) {
            GlassButton(String(localized: "Clean Up…"), kind: isTheTrouble ? .prominent : .normal) { panel.push(.cleanUp) }
                .debugAnchor("advice-action:disk")
        }
    }
}

/// The programs that hold the most memory. A click on one leads to it among the processes, where it can be quit.
private struct MemoryCard: View {
    let severity: Advice.Severity
    let largest: [ProcessGroup]
    @Environment(PanelState.self) private var panel
    @Environment(ProcessControl.self) private var control

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AdviceCard(title: String(localized: "High memory use"), words: .memory, severity: severity) {
                GlassButton(String(localized: "Processes")) { panel.push(.processes(by: .memory)) }
                    .accessibilityLabel(String(localized: "Show Processes by Memory"))
                    .debugAnchor("advice-action:memory")
            }
            if !largest.isEmpty {
                let maximum = largest.map { ProcessMeasure.memory.value(of: $0) }.max()
                let slowed = Set(control.slowed.map(\.id))
                VStack(spacing: ProgramRow.spacing) {
                    ForEach(largest) { group in
                        let row = ProcessRow(group, measure: .memory, highest: maximum)
                        ProgramRow(row: row, isSlowed: slowed.contains(group.id)) {
                            panel.push(.processes(by: .memory, showing: group.id))
                        }
                        .equatable()
                        .debugAnchor("advice-memory:\(largest.firstIndex { $0.id == group.id } ?? 0)")
                    }
                }
                .animation(nil, value: largest.map(\.id))
            }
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
        let words = AdviceWords.busy(cpu: cpu, cores: ProcessInfo.processInfo.activeProcessorCount,
                                     hasEfficiencyCores: system.device.coreKinds?.contains(.efficiency) == true)
        AdviceCard(title: group.name, words: words, severity: severity) {
            GlassButton(String(localized: "Slow Down")) {
                ProgramActions(monitor: monitor, control: control, overload: overload, panel: panel).slowDown(group)
            }
            .accessibilityLabel(String(localized: "Slow down “\(group.name)”"))
            .debugAnchor("advice-action:busy")
        }
    }
}
