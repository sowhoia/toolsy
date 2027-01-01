import SwiftUI

/// Programs that whatever started them has left behind: to stop all together, or unfolded one process at a time, as each can
/// work in another folder.
struct LeftRunningCard: View {
    let severity: Advice.Severity
    let programs: [Advice.LeftRunning]
    @Binding var isUnfolded: Bool
    /// Called with the processes this card has ended, before the next sample misses them.
    let onEnded: (Set<ProcessKey>) -> Void
    @Environment(PanelState.self) private var panel
    @Environment(ProcessControl.self) private var control
    @State private var stopping: Set<ProcessKey> = []
    @State private var showsAll = false
    /// Where the processes work, read once for each when it is listed.
    @State private var folders: [ProcessKey: String] = [:]

    /// More rows than this are shown only when the user asks for them.
    private static let mostRows = 10

    /// One process, with the program it belongs to.
    struct Process: Identifiable, Equatable {
        let group: ProcessGroup
        let member: ProcessMember

        var id: ProcessKey { member.key }
    }

    var body: some View {
        let all = Self.processes(of: programs)
        let shown = showsAll ? all : Array(all.prefix(Self.mostRows))
        let one = all.count == 1 ? all[0].group.name : nil
        let title = one.map { String(localized: "Left running: \($0)") } ?? String(localized: "Left running (\(all.count))")
        let label = one.map { String(localized: "Stop “\($0)”…") } ?? String(localized: "Stop All…")
        VStack(alignment: .leading, spacing: 8) {
            AdviceCard(title: title, words: .leftRunning(programs), severity: severity,
                       disclosure: ($isUnfolded, "left-running", String(localized: "Processes: \(all.count)"))) {
                GlassButton(one == nil ? label : String(localized: "Stop…"), isBusy: !stopping.isEmpty) { askToStop(all) }
                    .accessibilityLabel(label)
                    .debugAnchor("advice-action:left-running")
            }
            if isUnfolded {
                VStack(spacing: 6) {
                    ForEach(shown) { process in
                        AdviceRow(
                            icon: process.group.icon, name: process.group.name,
                            detail: AdviceWords.whereabouts(folder: folders[process.id], started: process.member.started),
                            help: shortPath(of: process) ?? "",
                            memory: process.member.memory, process: process.id,
                            action: String(localized: "Stop “\(process.group.name)”…"),
                            isEnding: stopping.contains(process.id),
                            anchor: "left-stop:\(shown.firstIndex { $0.id == process.id } ?? 0)"
                        ) { askToStop([process]) }
                        .equatable()
                        .transition(.opacity)
                    }
                    if shown.count < all.count {
                        GlassButton(String(localized: "Show All"), fillsWidth: true) { showsAll = true }
                            .debugAnchor("left-show-all")
                    }
                }
                .transition(.opacity)
                .onChange(of: shown.map(\.id), initial: true) { _, keys in readFolders(of: keys) }
            }
        }
    }

    /// The processes to list, program by program as the card names them. Those of one program stand in the order they
    /// started: the memory they hold changes all the time, and no row is to move for that.
    static func processes(of programs: [Advice.LeftRunning]) -> [Process] {
        programs.flatMap { program in
            program.members.sorted { ($0.key.start, $0.key.pid) < ($1.key.start, $1.key.pid) }
                .map { Process(group: program.group, member: $0) }
        }
    }

    private func readFolders(of keys: [ProcessKey]) {
        for key in keys where folders[key] == nil { folders[key] = ProcessFacts.workingDirectory(of: key.pid) }
    }

    private func shortPath(of process: Process) -> String? {
        folders[process.id].map { ($0 as NSString).abbreviatingWithTildeInPath }
    }

    // MARK: Stopping

    private func askToStop(_ processes: [Process]) {
        guard let first = processes.first else { return }
        let isOne = processes.count == 1
        // Several of one program are told apart by where they work.
        readFolders(of: processes.map(\.id))
        let names = processes.map { process in
            let folder = folders[process.id].flatMap { AdviceWords.folderName($0) }
            return [process.group.name, folder].compactMap(\.self).joined(separator: " · ")
        }
        panel.confirm(ConfirmationRequest(
            title: isOne ? String(localized: "Stop “\(first.group.name)”?") : String(localized: "Stop these programs?"),
            message: String(localized: "A program can finish what it is doing before it ends. What it hasn’t saved then is lost."),
            details: isOne ? [shortPath(of: first)].compactMap(\.self) : AdviceWords.list(names),
            icon: "stop.circle",
            iconTint: .orange,
            confirmTitle: isOne ? String(localized: "Stop") : String(localized: "Stop All"),
            onConfirm: { stop(processes) }
        ))
    }

    private func stop(_ processes: [Process], force: Bool = false) {
        let keys = Set(processes.map(\.id))
        stopping.formUnion(keys)
        // All at once: one that takes its time must not hold up the others.
        let tasks = Dictionary(grouping: processes, by: \.group.id).values.map { ofProgram in
            Task { await control.stop(ofProgram.map(\.member), of: ofProgram[0].group, force: force) }
        }
        Task {
            var running: Set<ProcessKey> = []
            for task in tasks { running.formUnion(await task.value.map(\.key)) }
            stopping.subtract(keys)
            let ended = keys.subtracting(running)
            onEnded(ended)
            // Nobody to tell with the panel closed; when it opens again, what still runs is still listed.
            guard panel.isVisible else { return }
            if running.isEmpty {
                VoiceOver.announce(String(localized: "Processes stopped: \(ended.count)"))
            } else {
                tellRunning(processes.filter { running.contains($0.id) }, wasForced: force)
            }
        }
    }

    private func tellRunning(_ processes: [Process], wasForced: Bool) {
        // The answer to one question must not become that to another. What still runs is still listed.
        guard panel.isPresented, panel.dialog == nil else { return }
        let names = Format.names(processes.map(\.group.name))
        if wasForced {
            panel.confirm(ConfirmationRequest(
                title: String(localized: "Still running: \(names)"),
                message: String(localized: "It may be waiting for a disk or the network, and ends as soon as that answers."),
                confirmTitle: String(localized: "OK"), cancelTitle: nil
            ))
        } else {
            panel.confirm(ConfirmationRequest(
                title: String(localized: "Still running: \(names)"),
                message: String(localized: "It didn’t end when it was asked to. Force Stop ends it at once, without letting it finish."),
                warning: String(localized: "What isn’t saved is lost."),
                confirmTitle: String(localized: "Force Stop"), isDestructive: true,
                onConfirm: { stop(processes, force: true) }
            ))
        }
    }
}
