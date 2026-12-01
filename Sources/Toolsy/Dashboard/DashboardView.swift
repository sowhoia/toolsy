import SwiftUI
import ToolsyEngine

/// A widget of the layout that can be shown now, with its options resolved.
struct ShownWidget: Identifiable {
    let placed: PlacedWidget
    let info: WidgetInfo
    /// In edit mode a mod widget whose `when` is false is shown dimmed, so it can still be arranged.
    var isConditionHidden = false

    var id: WidgetID { placed.id }
    var size: WidgetSize { placed.size ?? info.defaultSize }
    var chartStyle: ChartStyle { placed.chartStyle ?? info.defaultChartStyle ?? .line }
    var rateUnit: RateUnit { placed.rateUnit ?? .bytes }

    /// A mod widget without `detail` opens the mod's page instead.
    var hasDetail: Bool {
        if case .mod(_, let widget, _) = info.content { !widget.detail.isEmpty } else { true }
    }
}

/// A brief summary of the Mac at the top of the root page: a device line and the grid of widgets the
/// user arranged. Clicking a tile opens its details right under its row; clicking it again (or another
/// tile) closes them. Every tile reads only the readings it shows, so a new sample re-renders only what
/// changed, and details that are closed cost nothing. In edit mode the tiles are moved by dragging,
/// selected for their options and removed.
struct DashboardView: View {
    @Environment(SystemMonitor.self) private var monitor
    @Environment(PanelState.self) private var panel
    @Environment(DashboardStore.self) private var store
    @Environment(ModsModel.self) private var mods
    @State private var expanded: WidgetID?
    @State private var selected: WidgetID?

    var body: some View {
        let widgets = shownWidgets
        VStack(spacing: Metrics.tileSpacing) {
            if store.layout.showsDeviceLine {
                DeviceLine()
                    .transition(.opacity)
            }
            if widgets.isEmpty {
                EmptyDashboard()
            } else {
                WidgetGrid(widgets: widgets, expanded: $expanded, selected: $selected)
            }
        }
        .onChange(of: panel.isVisible) { _, visible in
            if !visible { expanded = nil }  // every opening starts collapsed
        }
        .onChange(of: expanded) { _, id in
            monitor.wantsInterfaceUpdates = id == .builtIn(.network)
        }
        // Another page takes this view's place and its `expanded` with it.
        .onDisappear { monitor.wantsInterfaceUpdates = false }
        .onChange(of: store.isEditing) {
            expanded = nil
            selected = nil
        }
        .onChange(of: Set(widgets.compactMap(\.id.metric)), initial: true) { _, metrics in
            monitor.shownMetrics = metrics
        }
    }

    /// The widgets the layout shows now, reading `mod.hiddenWidgets` rather than `mod.state` so
    /// 1 Hz live patches never invalidate the grid unless a widget's `when` boolean actually flips.
    private var shownWidgets: [ShownWidget] {
        store.layout.widgets.compactMap { placed in
            guard let info = WidgetInfo.resolve(placed.id, metrics: monitor.availableMetrics, mods: mods) else { return nil }
            var widget = ShownWidget(placed: placed, info: info)
            if case .mod(let mod, let modWidget, _) = info.content, mod.hiddenWidgets.contains(modWidget.id) {
                guard store.isEditing else { return nil }
                widget.isConditionHidden = true
            }
            return widget
        }
    }
}

/// What the dashboard shows once every widget was removed.
private struct EmptyDashboard: View {
    @Environment(DashboardStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Tile {
            if store.isEditing {
                EmptyState(String(localized: "No widgets"), symbol: "square.grid.2x2",
                           message: String(localized: "Add widgets from the list below."))
            } else {
                EmptyState(String(localized: "No widgets"), symbol: "square.grid.2x2",
                           actionTitle: String(localized: "Customise")) {
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { store.isEditing = true }
                }
            }
        }
    }
}

/// The widgets in the grid. Out of edit mode a click on a tile opens its details under its row, or the page of a mod
/// whose widget has none; in edit mode tiles are dragged into another place, selected for their options and removed.
private struct WidgetGrid: View {
    let widgets: [ShownWidget]
    @Binding var expanded: WidgetID?
    @Binding var selected: WidgetID?

    @Environment(DashboardStore.self) private var store
    @Environment(PanelState.self) private var panel
    @Environment(ModsModel.self) private var mods
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        TileGrid(widgets, span: \.size.columns, isEditing: store.isEditing, accessoryID: store.isEditing ? $selected : $expanded,
                 editHint: String(localized: "Shows its options"),
                 onMove: { id, position, among in store.move(id, toPosition: position, among: among) }) { widget, _ in
            cell(widget)
        } accessory: { widget in
            accessory(widget)
        } lifted: { widget, _ in
            WidgetFaceView(widget: widget)
                .padding(10)
        } editActions: { widget in
            Button(String(localized: "Remove")) { remove(widget) }
        }
    }

    // MARK: Tiles

    @ViewBuilder
    private func cell(_ widget: ShownWidget) -> some View {
        if store.isEditing {
            WidgetFaceView(widget: widget)
                .environment(\.tileCaptionInset, 14)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .groupSurface(tint: selected == widget.id ? .accentColor : nil)
                .opacity(widget.isConditionHidden ? 0.5 : 1)
                .overlay(alignment: .topTrailing) {
                    RemoveBadge(name: widget.info.name) { remove(widget) }
                        .debugAnchor("widget-remove:\(widget.id.rawValue)")
                }
                .debugAnchor("widget:\(widget.id.rawValue)")
        } else {
            let isExpanded = expanded == widget.id
            Tile(tint: isExpanded ? .accentColor : nil, padding: 10, action: { activate(widget) }) {
                WidgetFaceView(widget: widget)
            }
            .accessibilityHint(!widget.hasDetail ? String(localized: "Opens the mod")
                : isExpanded ? String(localized: "Hides details") : String(localized: "Shows details"))
            .accessibilityAddTraits(isExpanded ? .isSelected : [])
            .contextMenu {
                // A mod's widget leads to the mod, switches it and offers its quick controls.
                if case .mod(let mod, _, let appearance) = widget.info.content {
                    Button(String(localized: "Open “\(appearance.name)”"), systemImage: "arrow.right.circle") { panel.push(.mod(mod.id)) }
                    if mod.hasSwitch {
                        let isOn = mods.isSwitchedOn(mod)
                        Button(isOn ? String(localized: "Turn Off") : String(localized: "Turn On"), systemImage: "power") {
                            mods.setEnabled(mod, !isOn)
                        }
                        .disabled(!mods.canSwitch(mod))
                    }
                    ModQuickMenuItems(mod: mod)
                    Divider()
                }
                Button(String(localized: "Customise"), systemImage: "square.grid.2x2") {
                    withAnimation(motion) { store.isEditing = true }
                }
            }
            .debugAnchor("widget:\(widget.id.rawValue)")
        }
    }

    @ViewBuilder
    private func accessory(_ widget: ShownWidget) -> some View {
        if store.isEditing {
            WidgetOptions(widget: widget) { remove(widget) }
        } else {
            switch widget.info.content {
            case .metric(let metric): MetricDetail(metric: metric, chartStyle: widget.chartStyle, rateUnit: widget.rateUnit)
            case .mod(let mod, let modWidget, _): ModWidgetDetail(mod: mod, widget: modWidget)
            }
        }
    }

    // MARK: Actions

    private func activate(_ widget: ShownWidget) {
        guard widget.hasDetail else {
            if case .mod(let mod, _, _) = widget.info.content { panel.push(.mod(mod.id)) }
            return
        }
        withAnimation(motion) {
            expanded = expanded == widget.id ? nil : widget.id
        }
    }

    private func remove(_ widget: ShownWidget) {
        withAnimation(motion) {
            if selected == widget.id { selected = nil }
            store.remove(widget.id)
        }
    }
}

/// The face of any widget's tile.
struct WidgetFaceView: View {
    let widget: ShownWidget

    var body: some View {
        switch widget.info.content {
        case .metric(let metric):
            MetricFace(metric: metric, size: widget.size, chartStyle: widget.chartStyle, rateUnit: widget.rateUnit)
        case .mod(let mod, let modWidget, let appearance):
            ModWidgetFace(mod: mod, widget: modWidget, appearance: appearance, size: widget.size, chartStyle: widget.chartStyle)
        }
    }
}

/// The badge in the corner of a tile in edit mode that takes it off the dashboard.
private struct RemoveBadge: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .red)
                .font(.system(size: 15, weight: .semibold))
                .padding(6)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(String(localized: "Remove"))
        .accessibilityLabel(String(localized: "Remove “\(name)”"))
    }
}
