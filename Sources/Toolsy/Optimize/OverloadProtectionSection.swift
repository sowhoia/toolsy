import SwiftUI

/// Overload Protection: the switch, what it does and costs, what it is doing while it is on, and the programs it leaves alone.
struct OverloadProtectionSection: View {
    @Environment(OverloadGuard.self) private var overload
    @Environment(SystemAlerts.self) private var alerts

    var body: some View {
        let protected = overload.protected
        SectionGroup {
            VStack(alignment: .leading, spacing: 4) {
                SwitchRow(String(localized: "Overload Protection"), icon: "shield.lefthalf.filled", isOn: Binding(
                    get: { overload.isOn },
                    set: { overload.set(on: $0) }
                ))
                .debugAnchor("overload-switch")
                Text("When the Mac has far more to do than it can, Toolsy slows down heavy programs in the background until it has caught up. Their work takes longer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if overload.isOn {
                status
                    .debugAnchor("overload-status")
                if alerts.notificationsRefused {
                    Text("Toolsy may not show notifications. Allow them in System Settings → Notifications.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !protected.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Never slowed down by it")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(protected) { program in
                        ProtectedRow(program: program, anchor: "unprotect:\(protected.firstIndex(of: program) ?? 0)") {
                            overload.unprotect(program.id)
                        }
                    }
                }
            }
        }
        .debugAnchor("overload")
        // Permission can change in System Settings while Toolsy runs.
        .task(id: overload.isOn) { await alerts.refreshPermission() }
    }

    @ViewBuilder
    private var status: some View {
        switch overload.status {
        case .off, .watching:
            StatusLabel(String(localized: "Watching. It isn’t slowing anything down now."), level: .ok)
        case .easing(let since, _):
            StatusLabel(String(localized: "Slowing programs down since \(Format.moment(since))"), level: .warn)
        }
    }
}

private struct ProtectedRow: View {
    let program: ProtectedProgram
    let anchor: String
    let onRemove: () -> Void
    @State private var isHovered = false

    var body: some View {
        let label = String(localized: "Let it slow down “\(program.name)” again")
        HStack(spacing: 8) {
            Text(program.name)
                .font(.rowLabel)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 20, height: 20)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(isHovered ? .secondary : .tertiary)
            .onHover { isHovered = $0 }
            .animation(Motion.fade, value: isHovered)
            .help(label)
            .accessibilityLabel(label)
            .debugAnchor(anchor)
        }
        .frame(minHeight: 24)
    }
}
