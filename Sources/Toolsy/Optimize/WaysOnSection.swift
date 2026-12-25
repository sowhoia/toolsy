import SwiftUI

/// The ways on from the Optimise page: to the pages with the details, and to what macOS itself settles.
struct WaysOnSection: View {
    @Environment(PanelState.self) private var panel
    @Environment(LoginItem.self) private var loginItem

    var body: some View {
        SectionGroup {
            ListRow(String(localized: "Processes"), subtitle: String(localized: "Everything that runs, and what it uses"),
                    icon: "list.bullet.rectangle.fill", tint: .blue) { panel.push(.processes()) }
                .debugAnchor("way:processes")
            ListRow(String(localized: "Clean Up"), subtitle: String(localized: "Caches and other files that can go"),
                    icon: "internaldrive.fill", tint: .teal) { panel.push(.cleanUp) }
                .debugAnchor("way:clean-up")
            ListRow(String(localized: "Login Items"), subtitle: String(localized: "What opens by itself, in System Settings"),
                    icon: "power", tint: .gray) { loginItem.openSystemSettings() }
                .debugAnchor("way:login-items")
        }
        .debugAnchor("ways-on")
    }
}
