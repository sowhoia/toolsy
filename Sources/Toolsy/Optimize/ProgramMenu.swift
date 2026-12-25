import SwiftUI

/// What can be done to a program, as the items of a menu: of the Processes page's More button and of the context menu of a
/// row, there and in the lists of the dashboard's details. Without items for what is not the user's to change.
struct ProgramMenu: View {
    let group: ProcessGroup
    let actions: ProgramActions
    /// Beside the page's buttons it leaves out what they do.
    var isBesideButtons = false

    var body: some View {
        if group.role.isControllable {
            let ending = group.ending, offersProtection = actions.offersProtection(of: group)
            if !isBesideButtons {
                if case .slowed = actions.pace(of: group) {
                    Button(String(localized: "Full Speed"), systemImage: "hare") { actions.restore(group) }
                } else {
                    // In front it cannot be slowed down, and choosing it says so.
                    Button(String(localized: "Slow Down"), systemImage: "tortoise") { actions.slowDown(group) }
                }
                switch ending {
                case .quit: Button(String(localized: "Quit…"), systemImage: "xmark.circle") { actions.quit(group) }
                case .stop: Button(String(localized: "Stop…"), systemImage: "stop.circle") { Task { await actions.stop(of: group) } }
                case nil: EmptyView()
                }
                Divider()
            }
            switch ending {
            case .quit:
                Button(String(localized: "Force Quit…"), systemImage: "exclamationmark.octagon", role: .destructive) {
                    actions.forceQuit(group)
                }
            case .stop:
                Button(String(localized: "Force Stop…"), systemImage: "exclamationmark.octagon", role: .destructive) {
                    Task { await actions.forceStop(group) }
                }
            case nil:
                EmptyView()
            }
            if group.canReopen {
                Button(String(localized: "Reopen…"), systemImage: "arrow.clockwise") { actions.reopen(group) }
                    .disabled(actions.control.reopening.contains(group.id))
            }
            if offersProtection {
                Section(String(localized: "Overload Protection")) {
                    Toggle(String(localized: "Never Slow Down"), isOn: Binding(
                        get: { actions.isProtected(group) }, set: { actions.setProtected($0, group) }
                    ))
                }
            }
            if ending != nil || offersProtection { Divider() }
            Button(String(localized: "Show in Finder"), systemImage: "folder") { actions.showInFinder(group) }
        }
    }
}
