import SwiftUI
import ToolsyEngine

/// A widget of the layout that can be shown now, with its options resolved.
struct ShownWidget: Identifiable {
    let placed: PlacedWidget
    let info: WidgetInfo
    /// In edit mode a mod widget whose `when` is false is shown dimmed, so it can still be arranged.
    var isConditionHidden = false
    /// How a gauge without a style of its own is drawn.
    var gauges = GaugeStyle.capsule

    var id: WidgetID { placed.id }
    /// The tile of a mod has the size it has in the list of mods.
    var size: WidgetSize { placed.id.modTile == nil ? placed.size ?? info.defaultSize : info.defaultSize }
    var style: WidgetStyle? { info.style(of: placed, gauges: gauges) }
    var rateUnit: RateUnit { placed.rateUnit ?? .bytes }

    /// A mod widget without `detail` opens the mod's page instead.
    var hasDetail: Bool {
        if case .mod(_, let widget, _) = info.content { !widget.detail.isEmpty } else { true }
    }
}

/// A brief summary of the Mac on the root page: the grid of widgets the user arranged. Clicking a tile opens its details right under its row; clicking it again (or another
/// tile) closes them. Every tile reads only the readings it shows, so a new sample re-renders only what
/// changed, and details that are closed cost nothing. In edit mode the tiles are moved by dragging,
/// selected for their options and removed.
struct DashboardView: View {
    let page: DashboardPage
    var shape: GridShape = .tiles
    @Environment(SystemMonitor.self) private var monitor
    @Environment(DashboardStore.self) private var store
    @Environment(ModsModel.self) private var mods
    @Environment(TileBoard.self) private var board: TileBoard?

    var body: some View {
        @Bindable var store = store
        let widgets = shownWidgets
        Group {
            if widgets.isEmpty, board?.drag == nil {
                EmptyDashboard()
            } else {
                WidgetGrid(page: page.id, shape: shape, widgets: widgets, expanded: $store.expanded, selected: $store.selection)
            }
        }
        .background { GallerySampling(metrics: Set(widgets.compactMap(\.id.metric))) }
        .onChange(of: store.expanded, initial: true) { _, id in
            if store.page == page.id { monitor.wantsInterfaceUpdates = id == .builtIn(.network) }
        }
        .onDisappear {
            if store.page == page.id { monitor.wantsInterfaceUpdates = false }
        }
    }

    /// The widgets the layout shows now, reading `mod.hiddenWidgets` rather than `mod.state` so
    /// 1 Hz live patches never invalidate the grid unless a widget's `when` boolean actually flips.
    private var shownWidgets: [ShownWidget] {
        page.widgets.compactMap { placed in
            guard let info = WidgetInfo.resolve(placed.id, metrics: monitor.availableMetrics, mods: mods) else { return nil }
            var widget = ShownWidget(placed: placed, info: info, gauges: store.layout.gauges)
            if case .mod(let mod, let modWidget, _) = info.content, mod.hiddenWidgets.contains(modWidget.id) {
                guard store.isArranging else { return nil }
                widget.isConditionHidden = true
            }
            return widget
        }
    }
}

/// The widgets in the grid. Out of edit mode a click on a tile opens its details under its row, or the page of a mod
/// whose widget has none; in edit mode tiles are dragged into another place, selected for their options and removed. The
/// tile of a mod can be among them: it is dragged here from the list of mods, and back.
private struct WidgetGrid: View {
    let page: String
    let shape: GridShape
    let widgets: [ShownWidget]
    @Binding var expanded: WidgetID?
    @Binding var selected: WidgetID?

    @Environment(DashboardStore.self) private var store
    @Environment(PanelState.self) private var panel
    @Environment(SystemMonitor.self) private var monitor
    @Environment(ModsModel.self) private var mods
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        TileGrid(widgets, shape: shape, span: \.size.span, isEditing: store.isArranging,
                 accessoryID: store.isArranging ? $selected : $expanded,
                 editHint: String(localized: "Shows its options"), dragging: dragging) { widget, span in
            cell(widget, span: span)
        } accessory: { widget in
            accessory(widget)
        } editActions: { widget in
            Button(String(localized: "Remove")) { remove(widget) }
        }
        .task(id: store.isArranging ? selected : nil) {
            guard store.isArranging, !panel.isExpanded, let selected, widgets.contains(where: { $0.id == selected }) else { return }
            // Whoever selected the tile, its options are still unfolding, and a scroll to them would go nowhere.
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            panel.revealTarget = Self.detailID
        }
    }

    private var dragging: TileDragging<ShownWidget> {
        TileDragging(grid: "dashboard:\(page)", emptyHint: String(localized: "Drop the tile here"),
                     key: \.id.rawValue) { key in
            widget(of: key)?.size.span
        } face: { key, span in
            AnyView(Group {
                if let widget = widget(of: key) { WidgetFaceView(widget: widget, span: span) }
            })
        } receive: { key, position, among in
            store.move(WidgetID(rawValue: key), toPosition: position, among: among.map(WidgetID.init(rawValue:)))
        }
    }

    /// A dragged tile can come from a list of mods or from any other page.
    private func widget(of key: String) -> ShownWidget? {
        if let widget = widgets.first(where: { $0.id.rawValue == key }) { return widget }
        let id = WidgetID(rawValue: key)
        guard let info = WidgetInfo.resolve(id, metrics: monitor.availableMetrics, mods: mods) else { return nil }
        let placed = store.layout.allWidgets.first { $0.id == id } ?? PlacedWidget(id: id)
        return ShownWidget(placed: placed, info: info, gauges: store.layout.gauges)
    }

    // MARK: Tiles

    @ViewBuilder
    private func cell(_ widget: ShownWidget, span: TileSpan) -> some View {
        if store.isArranging {
            let surface = surface(of: widget)
            WidgetFaceView(widget: widget, span: span, surface: surface)
                .allowsHitTesting(false)
                .opacity(widget.isConditionHidden ? 0.5 : 1)
                .overlay(alignment: .bottomTrailing) {
                    ResizeHandle(size: widget.size) { size in resize(widget, to: size) }
                        .onTile(surface)
                        .debugAnchor("widget-resize:\(widget.id.rawValue)")
                }
                .groupSurface(surface)
                .overlay(alignment: .topTrailing) {
                    CornerBadge(symbol: "minus", label: String(localized: "Remove “\(widget.info.name)”"), hoverTint: .red) { remove(widget) }
                        .debugAnchor("widget-remove:\(widget.id.rawValue)")
                }
                .debugAnchor("widget:\(widget.id.rawValue)")
        } else if case .modTile(let mod, _, _) = widget.info.content {
            ModTile(mod: mod, span: span)
        } else if case .tool(let tool) = widget.info.content {
            ToolTile(tool: tool, span: span, isUnfolded: expanded == widget.id) { activate(widget) } customise: {
                customise(widget)
            }
            .debugAnchor("widget:\(widget.id.rawValue)")
        } else {
            let isExpanded = expanded == widget.id
            let surface = TileSurface.choice(isExpanded)
            Tile(surface: surface, padding: 0, action: { activate(widget) }) {
                WidgetFaceView(widget: widget, span: span, surface: surface)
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
                MoveToPageMenu(id: widget.id)
                Button(String(localized: "Customise"), systemImage: "square.grid.2x2") {
                    customise(widget)
                }
            }
            .debugAnchor("widget:\(widget.id.rawValue)")
        }
    }

    private func surface(of widget: ShownWidget) -> TileSurface {
        if selected == widget.id { return .choice(true) }
        if case .modTile(let mod, _, _) = widget.info.content { return mods.surface(of: mod).keySurface }
        return TileSurface()
    }

    private func accessory(_ widget: ShownWidget) -> some View {
        Group {
            if case .modTile(let mod, _, _) = widget.info.content {
                ModTileOptions(mod: mod)
            } else if store.isArranging {
                let slots = GridPacking.pack(widgets.map(\.size.span), in: shape)
                let slot = widgets.firstIndex { $0.id == widget.id }.map { slots[$0] }
                WidgetOptions(widget: widget, span: slot.map { TileSpan(columns: $0.span, rows: $0.rows) } ?? widget.size.span) { remove(widget) }
            } else {
                detail(of: widget)
            }
        }
        .background {
            // As far as the page fades out at its end.
            Color.clear.padding(.bottom, -20).id(Self.detailID)
        }
    }

    private static let detailID = "widget-detail"

    @ViewBuilder
    private func detail(of widget: ShownWidget) -> some View {
        switch widget.info.content {
        case .metric(let metric): MetricDetail(metric: metric, chartStyle: widget.style?.chart ?? .area, rateUnit: widget.rateUnit)
        case .tool(let tool): ToolDetail(tool: tool)
        case .mod(let mod, let modWidget, _): ModWidgetDetail(mod: mod, widget: modWidget)
        case .modTile: EmptyView()
        }
    }

    // MARK: Actions

    private func customise(_ widget: ShownWidget) {
        withAnimation(motion) { store.customise(in: panel, selecting: widget.id) }
    }

    private func activate(_ widget: ShownWidget) {
        guard widget.hasDetail else {
            if case .mod(let mod, _, _) = widget.info.content { panel.push(.mod(mod.id)) }
            return
        }
        withAnimation(motion) {
            expanded = expanded == widget.id ? nil : widget.id
        } completion: {
            // Only now: a scroll to what is still unfolding goes nowhere.
            if expanded == widget.id { panel.revealTarget = Self.detailID }
        }
    }

    private func resize(_ widget: ShownWidget, to size: WidgetSize) {
        guard size != widget.size else { return }
        withAnimation(motion) {
            if case .modTile(let mod, _, _) = widget.info.content { mods.setTileSize(size, of: mod) } else { store.setSize(size, of: widget.id) }
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func remove(_ widget: ShownWidget) {
        withAnimation(motion) {
            if selected == widget.id { selected = nil }
            store.remove(widget.id)
        }
    }
}

/// The face of any widget's tile, only to be looked at.
struct WidgetFaceView: View {
    let widget: ShownWidget
    let span: TileSpan
    var surface: TileSurface?
    @Environment(ModsModel.self) private var mods

    var body: some View {
        switch widget.info.content {
        case .metric(let metric):
            MetricFace(metric: metric, span: span, style: widget.style ?? .gauge(.edge), rateUnit: widget.rateUnit)
                .onTile(surface ?? TileSurface())
        case .tool(let tool):
            ToolFace(tool: tool, span: span)
                .onTile(surface ?? TileSurface())
        case .mod(let mod, let modWidget, let appearance):
            ModWidgetFace(mod: mod, widget: modWidget, appearance: appearance, span: span, style: widget.style)
                .onTile(surface ?? TileSurface())
        case .modTile(let mod, let appearance, _):
            ModTileFace(mod: mod, span: span)
                .onTile(surface ?? mods.surface(of: mod))
                .environment(\.modTint, appearance.tint)
        }
    }
}
