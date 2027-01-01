import SwiftUI

/// What runs slowed down, whoever did it, and the way back to full speed. Only there while something is.
struct SlowedDownSection: View {
    @Environment(ProcessControl.self) private var control
    @Environment(ProcessMonitor.self) private var processes
    @Environment(PanelState.self) private var panel

    var body: some View {
        let slowed = control.slowed
        let groups = processes.groups
        let help = String(localized: "What is slowed down goes on working, only slower. An app gets its full speed back as soon as you switch to it.")
        VStack(alignment: .leading, spacing: 10) {
            Text("Slowed down")
                .font(.rowLabel.weight(.semibold))
                .help(help)
                .accessibilityHint(help)
                .accessibilityAddTraits(.isHeader)
            ForEach(slowed) { program in
                Row(program: program, icon: groups.first { $0.id == program.id }?.icon,
                    anchor: "full-speed:\(slowed.firstIndex(of: program) ?? 0)") { restore([program]) }
                    .equatable()
            }
            if slowed.count > 1 {
                GlassButton(String(localized: "Full Speed for All"), icon: "hare.fill", fillsWidth: true) { restore(slowed) }
                    .debugAnchor("full-speed-all")
            }
        }
        .transition(.opacity)
        .debugAnchor("slowed")
    }

    private func restore(_ programs: [SlowedProgram]) {
        for program in programs { control.restore(program.id) }
        let left = programs.filter { program in control.slowed.contains { $0.id == program.id } }
        guard !left.isEmpty else { return }
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Still slowed down: \(Format.names(left.map(\.name)))"),
            message: String(localized: "macOS didn’t let Toolsy bring back full speed. Quitting and opening it again does."),
            confirmTitle: String(localized: "OK"), cancelTitle: nil
        ))
    }

    private struct Row: View, Equatable {
        let program: SlowedProgram
        let icon: NSImage?
        let anchor: String
        let onRestore: () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.program == rhs.program && lhs.icon === rhs.icon && lhs.anchor == rhs.anchor
        }

        var body: some View {
            HStack(spacing: 8) {
                ProgramIcon(image: icon)
                VStack(alignment: .leading, spacing: 1) {
                    Text(program.name)
                        .font(.rowLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(AdviceWords.slowed(program))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("\(program.name)\n\(AdviceWords.slowed(program))")
                .accessibilityElement(children: .combine)
                GlassButton(String(localized: "Full Speed"), action: onRestore)
                    .fixedSize()
                    .accessibilityLabel(String(localized: "Full Speed for “\(program.name)”"))
                    .debugAnchor(anchor)
            }
        }
    }
}
