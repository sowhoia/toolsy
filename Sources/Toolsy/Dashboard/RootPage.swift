import SwiftUI

/// The page the panel opens on: an update when there is one, the dashboard and the lists of mods above and below it. In
/// Customise it is the same page with its tiles loose: they are dragged anywhere on it, and under them are the widgets that
/// can be added; or the look of all of them is chosen.
struct RootPage: View {
    @Environment(PanelState.self) private var panel
    @Environment(DashboardStore.self) private var dashboard
    @Environment(SystemMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var board = TileBoard()

    var body: some View {
        // The header names the Mac the panel is about; without the device info it names the app.
        let showsDevice = dashboard.layout.showsDeviceLine && !dashboard.isEditing
        PageScaffold(dashboard.isEditing ? String(localized: "Customise") : showsDevice ? monitor.device.shortModel : "Toolsy", board: board) {
            if dashboard.isEditing {
                EditedPartPicker()
                    .transition(.opacity)
            } else {
                UpdateBanner()
            }
            if dashboard.isEditing, dashboard.editedPart == .look {
                LookEditor()
                    .transition(.opacity)
            } else {
                if dashboard.isEditing {
                    ModsArrangement(place: .aboveDashboard).transition(.opacity)
                } else {
                    ModsSection(place: .aboveDashboard).transition(.opacity)
                }
                DashboardView()
                if dashboard.isEditing {
                    Group {
                        ModsArrangement(place: .belowDashboard)
                        WidgetGallery()
                        ResetDashboardButton()
                    }
                    .transition(.opacity)
                } else {
                    ModsSection(place: .belowDashboard).transition(.opacity)
                }
            }
        } details: {
            if showsDevice { DeviceLine() }
        } accessory: {
            if dashboard.isEditing {
                GlassButton(String(localized: "Done"), kind: .prominent) { setEditing(false) }
                    .keyboardShortcut(.defaultAction)
                    .debugAnchor("edit-done")
            } else {
                OptimizeButton()
                IconButton("square.grid.2x2", label: String(localized: "Customise")) { setEditing(true) }
                    .debugAnchor("edit-widgets")
                IconButton("gearshape", label: String(localized: "Settings")) { panel.push(.settings) }
                    .debugAnchor("settings")
            }
        }
        .onChange(of: dashboard.isEditing) { _, isEditing in
            guard !isEditing else { return }
            board.cancel()
            dashboard.editedPart = .arrangement
        }
    }

    private func setEditing(_ editing: Bool) {
        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { dashboard.isEditing = editing }
    }
}

/// What Customise changes: where the tiles are or how they look.
private struct EditedPartPicker: View {
    @Environment(DashboardStore.self) private var dashboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SegmentedPicker(selection: Binding(
            get: { dashboard.editedPart },
            set: { part in withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { dashboard.editedPart = part } }
        ), options: [
            PickerOption(value: .arrangement, label: String(localized: "Arrangement"), icon: "hand.draw"),
            PickerOption(value: .look, label: String(localized: "Look"), icon: "paintpalette"),
        ], label: String(localized: "Customise"))
        .debugAnchor("edited-part")
    }
}
