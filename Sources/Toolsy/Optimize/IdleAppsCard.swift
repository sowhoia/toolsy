import SwiftUI

/// Apps that are open but have not been used for a long time: to quit all together, or unfolded one by one.
struct IdleAppsCard: View {
    let severity: Advice.Severity
    let apps: [Advice.IdleApp]
    @Binding var isUnfolded: Bool
    @Environment(PanelState.self) private var panel
    @Environment(ProcessControl.self) private var control

    var body: some View {
        let quitting = AppQuitting.shared
        let one = apps.count == 1 ? apps[0].group.name : nil
        let title = one.map { String(localized: "Unused: \($0)") } ?? String(localized: "Unused apps (\(apps.count))")
        let label = one.map { String(localized: "Quit “\($0)”…") } ?? String(localized: "Quit All…")
        VStack(alignment: .leading, spacing: 8) {
            AdviceCard(title: title, words: .idle(apps), severity: severity,
                       disclosure: ($isUnfolded, "idle", String(localized: "Apps: \(apps.count)"))) {
                GlassButton(one == nil ? label : String(localized: "Quit…"), isBusy: quitting.isBusy) {
                    askToQuit(apps.map(\.group))
                }
                .accessibilityLabel(label)
                .debugAnchor("advice-action:idle")
            }
            if isUnfolded {
                VStack(spacing: 6) {
                    ForEach(apps) { app in
                        AdviceRow(
                            icon: app.group.icon, name: app.group.name, detail: AdviceWords.unused(app.lastUse),
                            memory: app.group.memory, process: app.group.applicationKey,
                            action: String(localized: "Quit “\(app.group.name)”…"),
                            isEnding: quitting.pending.contains(app.id),
                            anchor: "idle-quit:\(apps.firstIndex { $0.id == app.id } ?? 0)"
                        ) { askToQuit([app.group]) }
                        .equatable()
                        .transition(.opacity)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func askToQuit(_ apps: [ProcessGroup]) {
        guard let first = apps.first else { return }
        let isOne = apps.count == 1
        panel.confirm(ConfirmationRequest(
            title: isOne ? String(localized: "Quit “\(first.name)”?") : String(localized: "Quit these apps?"),
            message: isOne
                ? String(localized: "“\(first.name)” may ask you to save changes first. Nothing is forced to close.")
                : String(localized: "Each may ask you to save changes first. Nothing is forced to close."),
            details: isOne ? [] : AdviceWords.list(apps.map(\.name)),
            icon: "xmark.circle",
            iconTint: .orange,
            confirmTitle: isOne ? String(localized: "Quit") : String(localized: "Quit All"),
            onConfirm: { AppQuitting.shared.quit(apps, through: control) }
        ))
    }
}
