import SwiftUI

/// Overload Protection: the switch, what it does and costs, what it is doing while it is on, and the programs it leaves alone.
struct OverloadProtectionSection: View {
    @Environment(OverloadGuard.self) private var overload
    @Environment(SystemAlerts.self) private var alerts

    var body: some View {
        let protected = overload.protected
        let title = String(localized: "Overload Protection")
        let explanation = String(localized: "When the Mac has far more to do than it can, Toolsy slows down heavy programs in the background until it has caught up. Their work takes longer.")
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.rowLabel)
                    Text("Slows heavy background tasks during overload.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
                Spacer(minLength: 0)
                GlassSwitch(isOn: Binding(get: { overload.isOn }, set: { overload.set(on: $0) }), label: title)
                    .accessibilityHint(explanation)
                    .debugAnchor("overload-switch")
            }
            .help(explanation)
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

    var body: some View {
        let label = String(localized: "Let it slow down “\(program.name)” again")
        HStack(spacing: 8) {
            Text(program.name)
                .font(.rowLabel)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            RowEndButton(label: label, action: onRemove)
                .debugAnchor(anchor)
        }
        .frame(minHeight: 24)
    }
}
