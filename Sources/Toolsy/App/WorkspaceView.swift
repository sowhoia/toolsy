import SwiftUI

/// Leave room for a pair of readable columns even in a small window or a tiled Space.
struct WorkspaceLayout: Equatable {
    let showsLabels: Bool
    let inset: CGFloat
    let sidebarWidth: CGFloat
    let contentWidth: CGFloat

    init(width: CGFloat) {
        showsLabels = width >= 1020
        inset = showsLabels ? 32 : 20
        sidebarWidth = showsLabels ? 214 : 70
        contentWidth = max(0, min(width - sidebarWidth - 2 * inset, 1480))
    }
}

struct WorkspaceView<Content: View>: View {
    let search: () -> Void
    @ViewBuilder let content: Content
    @Environment(PanelState.self) private var panel
    @Environment(DashboardStore.self) private var dashboard
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let layout = WorkspaceLayout(width: proxy.size.width)
            HStack(spacing: 0) {
                WorkspaceSidebar(labels: layout.showsLabels, height: proxy.size.height, search: search)
                    .frame(width: layout.sidebarWidth)
                    .background(Color.ink.opacity(scheme == .dark ? 0.045 : 0.038))
                    .overlay(alignment: .trailing) { Divider() }
                VStack(spacing: 0) {
                    header
                        .frame(height: 38)
                        .padding(.bottom, 12)
                    content
                        .frame(maxWidth: isDetail ? 760 : .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(width: layout.contentWidth)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(scheme == .dark ? Color(white: 0.04) : Color(white: 0.928))
            .onChange(of: panel.currentPage) { _, page in
                if page != .widgets, dashboard.isEditing {
                    dashboard.isEditing = false
                    dashboard.editedPart = .arrangement
                }
            }
        }
    }

    /// The header of a particular mod, with its switch and version, belongs to the page itself.
    private var isDetail: Bool { panel.currentPage.tab == nil && panel.currentPage != .settings }

    private var header: some View {
        HStack(spacing: 12) {
            Text(panel.workspaceTitle)
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.4)
                .padding(.leading, Metrics.gridTilePadding)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            if panel.currentPage == .root {
                TimelineView(.everyMinute) { date in
                    Text(date.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                        .foregroundStyle(.secondary)
                        .font(.rowLabel)
                }
            }
            Spacer(minLength: 0)
            if panel.currentPage == .widgets {
                if dashboard.isEditing {
                    EditedPartPicker()
                        .frame(maxWidth: 280)
                    GlassButton(String(localized: "Done"), kind: dashboard.isChoosing ? .normal : .prominent) { dashboard.isEditing = false }
                        .keyboardShortcut(dashboard.isChoosing ? nil : .defaultAction)
                        .debugAnchor("edit-done")
                } else {
                    GlassButton(String(localized: "Customise"), icon: "slider.horizontal.3") { dashboard.isEditing = true }
                        .debugAnchor("edit-widgets")
                }
            }
            IconButton("arrow.down.right.and.arrow.up.left", label: String(localized: "Return to Panel"), action: panel.returnToPanel)
                .keyboardShortcut("0", modifiers: .command)
                .debugAnchor("collapse-dashboard")
        }
    }
}

extension PanelState {
    var workspaceTitle: String {
        switch currentPage {
        case .settings: String(localized: "Settings")
        case .mod, .modAppearance: String(localized: "Mods")
        #if DEBUG
        case .gallery: String(localized: "Component gallery")
        #endif
        default: tabPage.tab?.label ?? "Toolsy"
        }
    }
}

private struct WorkspaceSidebar: View {
    let labels: Bool
    let height: CGFloat
    let search: () -> Void
    @Environment(PanelState.self) private var panel
    @Environment(SystemMonitor.self) private var system
    @Environment(ProcessControl.self) private var control
    @Environment(ProtectionModel.self) private var protection
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(DashboardStore.self) private var dashboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tight = height < 660
        // The title bar is already outside the proposal. Reserve the device, search, separators and gaps.
        let rowCount = CGFloat(PanelTab.allCases.count + 1)
        let rowHeight = min(39, max(28, ((height - (tight ? 154 : 220)) / rowCount).rounded(.down)))
        VStack(spacing: tight ? 2 : 3) {
            let device = dashboard.layout.showsDeviceLine
            let description = device ? "\(system.device.model)\n\(system.device.system)" : "Toolsy"
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                if labels {
                    if device {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(system.device.shortModel).font(.system(size: 15, weight: .bold))
                            Text(system.device.chip).font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                    } else {
                        Text(verbatim: "Toolsy").font(.system(size: 18, weight: .bold))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: labels ? .leading : .center)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: description))
            .help(Text(verbatim: description))
            .padding(.leading, labels ? 5 : 0)
            .padding(.bottom, tight ? 6 : 12)
            Button(action: search) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").frame(width: 20)
                    if labels {
                        Text("Search").lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: "⌘K").shortcutLabel()
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
            }
            .buttonStyle(WorkspaceRowStyle())
            .background(Color.ink.opacity(0.055), in: .rect(cornerRadius: Metrics.cellRadius))
            .keyboardShortcut("k", modifiers: .command)
            .accessibilityLabel(String(localized: "Search Toolsy"))
            .help(String(localized: "Search Toolsy"))
            .debugAnchor("workspace-search")
            .padding(.bottom, tight ? 6 : 14)
            ScrollView {
                VStack(spacing: tight ? 2 : 3) {
                    ForEach(PanelTab.allCases, id: \.self) { tab in
                        // The tools and what is the user's own are groups of their own.
                        if tab == .clipboard || tab == .subscriptions {
                            Hairline().padding(.horizontal, 9).padding(.vertical, tight ? 4 : 9)
                        }
                        WorkspaceLink(title: tab.label, symbol: tab.symbol, labels: labels, selected: selected == tab,
                                      height: rowHeight, digit: tab.digit, notice: notice(for: tab)) {
                            tab.select(in: panel, dashboard: dashboard, reduceMotion: reduceMotion)
                        }
                            .keyboardShortcut(tab.digit.map { KeyboardShortcut(KeyEquivalent(Character("\($0)")), modifiers: .command) })
                            .debugAnchor("workspace:\(tab.name)")
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            WorkspaceLink(title: String(localized: "Settings"), symbol: "gearshape", labels: labels,
                          selected: panel.path.contains(.settings), height: rowHeight) { panel.show(.settings) }
                .keyboardShortcut(",", modifiers: .command)
                .debugAnchor("settings")
        }
        .padding(.top, tight ? 10 : 16)
        .padding(.bottom, tight ? 10 : 20)
        .padding(.horizontal, labels ? 12 : 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Pages"))
    }

    private var selected: PanelTab? {
        if panel.path.contains(.settings) { return nil }
        switch panel.currentPage {
        case .mod, .modAppearance: return .widgets
        default: return panel.tabPage.tab
        }
    }

    private func notice(for tab: PanelTab) -> String? {
        switch tab {
        case .mac where !control.slowed.isEmpty:
            return String(localized: "Programs are slowed down")
        case .protection where (protection.report?.findings.count ?? 0) > 0:
            return String(localized: "Review detections")
        case .subscriptions:
            let today = subscriptions.today
            return subscriptions.subscriptions.contains { $0.nextPayment(from: today) == today }
                ? String(localized: "Payment due today") : nil
        default: return nil
        }
    }
}

private struct WorkspaceLink: View {
    let title: String
    let symbol: String
    let labels: Bool
    let selected: Bool
    let height: CGFloat
    var digit: Int?
    var notice: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SymbolImage(symbol, renderingMode: .monochrome)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 20, height: 20)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .overlay(alignment: .topTrailing) {
                        if !labels && notice != nil { warning.offset(x: 8, y: -5) }
                    }
                if labels {
                    Text(title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if notice != nil {
                        warning
                    } else if let digit {
                        Text(verbatim: "⌘\(digit)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: height)
        }
        .buttonStyle(WorkspaceRowStyle())
        .background {
            if selected { RoundedRectangle(cornerRadius: Metrics.cellRadius).fill(Color.ink.opacity(0.13)) }
        }
        .accessibilityLabel(title)
        .accessibilityValue(notice ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help([title, digit.map { "⌘\($0)" }, notice].compactMap { $0 }.joined(separator: "  "))
    }

    private var warning: some View {
        Image(systemName: "exclamationmark.circle.fill")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(StatusLevel.warn.color)
            .accessibilityHidden(true)
    }
}

/// A single selected row on the glass, shared by navigation, search and the calendar.
struct WorkspaceRowStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected)
    }

    private struct Row: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Metrics.cellRadius, style: .continuous)
            configuration.label
                .background {
                    shape.fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovered && enabled ? 0.075 : 0))
                }
                .onTile(.choice(selected))
                .background { if selected { shape.fill(Color.ink) } }
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .onHover { hovered = $0 }
                .animation(Motion.fade, value: hovered)
        }
    }
}
