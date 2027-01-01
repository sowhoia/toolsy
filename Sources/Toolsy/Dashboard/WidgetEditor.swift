import SwiftUI

// The editing tools of the dashboard: the options of the selected widget, the widgets that can be
// added, and the way back to how it was at first.

/// The options of the widget selected in edit mode, under its row.
struct WidgetOptions: View {
    let widget: ShownWidget
    let span: TileSpan
    let onRemove: () -> Void
    @Environment(DashboardStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var conflict: String?

    private static let rateUnits = [
        PickerOption(value: RateUnit.bytes, label: String(localized: "Bytes")),
        PickerOption(value: RateUnit.bits, label: String(localized: "Bits")),
    ]

    var body: some View {
        let id = widget.id
        SectionGroup(widget.info.name) {
            TileSizeRow(selection: binding(widget.size) { store.setSize($0, of: id) }, shown: span)
                .debugAnchor("option-size")
            WidgetPageRow(id: id)
            if let tool = id.tool, tool.kind.needsArgument {
                if store.changingArgument {
                    if let conflict { InlineBanner(conflict) }
                    ToolArgumentPicker(kind: tool.kind) { argument in
                        if store.changeArgument(of: id, to: argument) {
                            store.changingArgument = false
                        } else if let page = store.layout.page(containing: .tool(tool.kind, argument)) {
                            conflict = String(localized: "Already on “\(store.layout.title(of: page))”. Choose another.")
                        }
                    } onCancel: {
                        store.changingArgument = false
                    }
                } else {
                    ListRow(String(localized: "Change"), subtitle: tool.title, icon: tool.kind.symbol) {
                        conflict = nil
                        store.changingArgument = true
                    }
                    .debugAnchor("option-change")
                }
            }
            if widget.info.styles.count > 1 {
                StyleRow(styles: widget.info.styles, selection: widget.style, tint: widget.info.tint) { style in
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { store.setStyle(style, of: id) }
                }
                .debugAnchor("option-style")
            }
            if widget.info.offersRateUnit {
                PickerRow(String(localized: "Speed in"), selection: binding(widget.rateUnit) { store.setRateUnit($0, of: id) },
                          options: Self.rateUnits)
                    .debugAnchor("option-unit")
            }
            GlassButton(String(localized: "Remove from Dashboard"), icon: "minus.circle", kind: .destructive, fillsWidth: true,
                        action: onRemove)
            .debugAnchor("option-remove")
        }
    }

    /// A size change moves tiles to other rows, so it animates; the others redraw in place.
    private func binding<Value>(_ value: Value, set: @escaping (Value) -> Void) -> Binding<Value> {
        Binding(get: { value }, set: { new in
            withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { set(new) }
        })
    }
}

/// The corner of a tile in edit mode, by which it is pulled larger or smaller: it takes the nearest size there is, and the
/// others make room at once.
struct ResizeHandle: View {
    let size: WidgetSize
    let onResize: (WidgetSize) -> Void
    /// The size the pull began with, which it is measured against.
    @State private var start: WidgetSize?
    @State private var isHovered = false

    var body: some View {
        Path { path in
            path.addArc(center: CGPoint(x: 5, y: 5), radius: 10, startAngle: .degrees(4), endAngle: .degrees(86), clockwise: false)
        }
        .stroke(Color.primary.opacity(isHovered || start != nil ? 0.95 : 0.45), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        .frame(width: 17, height: 17)
        .padding(5)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(TileBoard.space))
            .onChanged { value in
                if start == nil { start = size }
                guard let start else { return }
                let wanted = WidgetSize.nearest(to: start, pulledBy: value.translation)
                if wanted != size { onResize(wanted) }
            }
            .onEnded { _ in start = nil })
        .help(String(localized: "Drag to change the size"))
        // The size is among the options of the widget too.
        .accessibilityHidden(true)
    }
}

extension WidgetSize {
    /// The size a tile of `size` comes to when its corner is pulled by `offset`.
    static func nearest(to size: WidgetSize, pulledBy offset: CGSize) -> WidgetSize {
        let geometry = GridGeometry(width: Metrics.panelWidth - 2 * Metrics.panelPadding, tileHeight: Metrics.gridTileHeight)
        func corner(_ size: WidgetSize) -> CGPoint {
            CGPoint(x: geometry.width(ofSpan: size.span.columns), y: geometry.height(rows: size.span.rows))
        }
        let pulled = CGPoint(x: corner(size).x + offset.width, y: corner(size).y + offset.height)
        func distance(_ size: WidgetSize) -> CGFloat { hypot(corner(size).x - pulled.x, corner(size).y - pulled.y) }
        return allCases.min { distance($0) < distance($1) } ?? size
    }
}

struct GallerySampling: View {
    let metrics: Set<SystemMetric>
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { monitor.startShowing(metrics) }
            .onChange(of: metrics) { old, new in
                monitor.startShowing(new)
                monitor.stopShowing(old)
            }
            .onDisappear { monitor.stopShowing(metrics) }
    }
}

/// The way back to the standard layout.
struct ResetDashboardButton: View {
    @Environment(DashboardStore.self) private var store
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassButton(String(localized: "Reset the Dashboard…"), icon: "arrow.counterclockwise", fillsWidth: true, action: confirmReset)
            .debugAnchor("reset-dashboard")
    }

    private func confirmReset() {
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Reset the dashboard?"),
            message: String(localized: "All pages and tiles will return to their original layout and settings."),
            icon: "square.grid.2x2",
            confirmTitle: String(localized: "Reset"),
            isDestructive: true,
            onConfirm: { [store, reduceMotion] in
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { store.reset() }
            }
        ))
    }
}
