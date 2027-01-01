import SwiftUI

/// The bar at the bottom of the panel, the same on every page: settings, the tabs and the way to the window. While the
/// dashboard is customised it has what that needs instead: what to change, and the way out.
struct PanelBar: View {
    @Environment(PanelState.self) private var panel
    @Environment(DashboardStore.self) private var dashboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isEditing = dashboard.isEditing && panel.currentPage == .root
        ZStack {
            if isEditing {
                HStack(spacing: 10) {
                    EditedPartPicker()
                    GlassButton(String(localized: "Done"), kind: dashboard.isChoosing ? .normal : .prominent) {
                        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { dashboard.isEditing = false }
                    }
                        .fixedSize()
                        .keyboardShortcut(dashboard.isChoosing ? nil : .defaultAction)
                        .debugAnchor("edit-done")
                }
                .padding(.horizontal, 4)
                .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    IconButton("gearshape", label: String(localized: "Settings"), isOn: panel.path.contains(.settings)) { panel.push(.settings) }
                        .keyboardShortcut(",", modifiers: .command)
                        .debugAnchor("settings")
                    Spacer(minLength: 8)
                    TabCapsule()
                    Spacer(minLength: 8)
                    IconButton("arrow.up.left.and.arrow.down.right", label: String(localized: "Open Full Screen"), action: panel.expand)
                        .keyboardShortcut("f", modifiers: [.control, .command])
                        .debugAnchor("expand-dashboard")
                }
                .padding(.horizontal, 5)
                .transition(.opacity)
            }
        }
        .frame(height: Metrics.tabBarHeight)
        .animation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion), value: isEditing)
    }
}

extension PanelTab {
    func select(in panel: PanelState, dashboard: DashboardStore, reduceMotion: Bool) {
        if self == .home, panel.tabPage == .root {
            withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) {
                dashboard.show(page: DashboardPage.home)
            }
        }
        panel.select(self)
    }

    var label: String {
        switch self {
        case .home: String(localized: "Overview")
        case .mac: String(localized: "Mac Health")
        case .processes: String(localized: "Processes")
        case .cleanUp: String(localized: "Clean Up")
        case .protection: String(localized: "Antivirus")
        case .clipboard: ToolKind.clipboard.name
        case .shelf: ToolKind.shelf.name
        case .notes: ToolKind.notes.name
        case .network: String(localized: "Network")
        case .subscriptions: String(localized: "Subscriptions")
        case .widgets: String(localized: "Widgets & Mods")
        }
    }

    var symbol: String {
        switch self {
        case .home: "square.grid.2x2.fill"
        case .mac: "gauge.with.dots.needle.67percent"
        case .processes: "list.bullet"
        case .cleanUp: "sparkles"
        case .protection: "shield.lefthalf.filled"
        case .clipboard: ToolKind.clipboard.symbol
        case .shelf: ToolKind.shelf.symbol
        case .notes: ToolKind.notes.symbol
        case .network: "network"
        case .subscriptions: "calendar.badge.clock"
        case .widgets: "square.grid.3x2"
        }
    }

    /// As scripts and launch arguments call its page.
    var name: String {
        switch self {
        case .home: "root"
        case .mac: "optimize"
        case .processes: "processes"
        case .cleanUp: "clean-up"
        case .protection: "protection"
        case .clipboard: "clipboard"
        case .shelf: "shelf"
        case .notes: "notes"
        case .network: "network"
        case .subscriptions: "subscriptions"
        case .widgets: "widgets"
        }
    }
}

/// The tabs in a capsule, symbols but for the open one, which says its name. A lighter capsule lies under it and travels to
/// the next.
private struct TabCapsule: View {
    @Environment(PanelState.self) private var panel
    @Environment(DashboardStore.self) private var dashboard
    @Environment(ProcessControl.self) private var control
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection

    var body: some View {
        // A page on top of a tab still belongs to it, but the settings are nobody's.
        let selected = panel.path.contains(.settings) ? nil : panel.tabPage.tab
        HStack(spacing: 0) {
            ForEach(Array(PanelTab.compact.enumerated()), id: \.element) { index, tab in
                TabButton(tab: tab, isSelected: tab == selected, hasMark: tab == .mac && !control.slowed.isEmpty) {
                    tab.select(in: panel, dashboard: dashboard, reduceMotion: reduceMotion)
                }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .background {
                        if tab == selected {
                            Capsule()
                                .fill(Color.primary.opacity(0.15))
                                .matchedGeometryEffect(id: "selection", in: selection)
                        }
                    }
                    .debugAnchor("tab:\(tab.name)")
            }
        }
        .padding(3)
        .background { GlassChip(shape: Capsule()) }
        .animation(Motion.resolve(Motion.travel, reduceMotion: reduceMotion), value: selected)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Pages"))
    }
}

private struct TabButton: View {
    let tab: PanelTab
    let isSelected: Bool
    /// Something goes on there that the user should know of: programs are slowed down.
    let hasMark: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                SymbolImage(tab.symbol, renderingMode: .monochrome)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 20)
                    .overlay(alignment: .topTrailing) {
                        if hasMark {
                            Circle()
                                .fill(StatusLevel.warn.color)
                                .frame(width: 7, height: 7)
                                .offset(x: 4, y: -3)
                                .transition(.opacity)
                        }
                    }
                if isSelected {
                    Text(tab.label)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .foregroundStyle(isSelected || isHovered ? .primary : .secondary)
            .padding(.leading, isSelected ? 11 : 13)
            .padding(.trailing, isSelected ? 15 : 13)
            .frame(height: Metrics.tabBarHeight - 6)
            .clipShape(.capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, .capsule)
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
        .animation(Motion.fade, value: hasMark)
        .help(tab.label)
        .accessibilityLabel(tab.label)
        .accessibilityValue(hasMark ? String(localized: "Programs are slowed down") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// What Customise changes: where the tiles are or how they look.
struct EditedPartPicker: View {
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
