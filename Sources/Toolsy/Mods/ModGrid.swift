import AppKit
import SwiftUI
import ToolsyEngine
import ToolsyShared

extension ModsModel {
    /// The size of a mod's tile: the one the user chose, or the one its quick controls need.
    func tileSize(of mod: Mod) -> WidgetSize {
        preferences.tileSize(of: mod.id) ?? automaticTileSize(of: mod)
    }

    /// Gives a mod's tile a size. The size its quick controls need is no choice of the user's, so that the tile still
    /// follows them when an update of the mod changes them.
    func setTileSize(_ size: WidgetSize, of mod: Mod) {
        preferences.setTileSize(size == automaticTileSize(of: mod) ? nil : size, of: mod.id)
    }

    private func automaticTileSize(of mod: Mod) -> WidgetSize {
        Self.automaticTileSize(quick: preferences.shows(.controls, of: mod.id) ? mod.manifest.quick : [])
    }

    /// A small tile for a mod without quick controls, or with only a button with an icon, which sits in the tile's
    /// corner; a medium one, which has room for a row of two, for any other. Read from the manifest rather than from
    /// what `when` shows now, so that a tile never changes size by itself.
    static func automaticTileSize(quick: [ModControl]) -> WidgetSize {
        switch quick.count {
        case 0: .small
        case 1: ModTileControls.fitsCorner(quick[0]) ? .small : .medium
        default: .medium
        }
    }
}

/// The mods of a list in the user's order: tiles of a grid, icons, or, in Customise only, the rows of a list. A tile opens
/// its mod's page, its switch changes the mod's state and its quick controls work in place. In Customise (`isEditing`) the
/// grid holds every mod of the list, hidden ones dimmed: a tile is dragged into another place, in this list, in another
/// one or among the widgets, hidden or shown with its badge, and clicked for its options.
struct ModGrid: View {
    let list: ModList
    let mods: [Mod]
    let isEditing: Bool
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: String?

    private var shape: GridShape {
        switch list.style {
        case .grid: .tiles
        case .icons: .icons
        case .compact: .rows
        }
    }

    var body: some View {
        let preferences = model.preferences
        TileGrid(mods, shape: shape, span: span, isEditing: isEditing, accessoryID: $selected,
                 editHint: String(localized: "Shows its options"), dragging: dragging) { mod, span in
            if isEditing {
                if list.style == .compact {
                    ArrangedMod(mod: mod, isFirst: mod.id == mods.first?.id, isSelected: selected == mod.id)
                } else {
                    EditableModTile(mod: mod, span: list.style == .icons ? nil : span, isSelected: selected == mod.id)
                }
            } else if list.style == .icons {
                ModIcon(mod: mod)
            } else {
                ModTile(mod: mod, span: span)
            }
        } accessory: { mod in
            ModTileOptions(mod: mod)
        } editActions: { mod in
            let isHidden = preferences.isHidden(mod.id)
            Button(isHidden ? String(localized: "Show in the List") : String(localized: "Hide from the List")) {
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { preferences.setHidden(!isHidden, mod.id) }
            }
        }
    }

    private func span(of mod: Mod) -> TileSpan {
        list.style == .grid ? model.tileSize(of: mod).span : TileSpan(columns: 1)
    }

    /// A list takes the tile of any mod, from another list or from among the widgets.
    private var dragging: TileDragging<Mod> {
        TileDragging(grid: "mods:\(list.id ?? "")", emptyHint: String(localized: "Drag mods here."),
                     key: { WidgetID.tile(ofMod: $0.id).rawValue }) { key in
            mod(of: key).map(span(of:))
        } face: { key, span in
            AnyView(Group {
                if let mod = mod(of: key) { LiftedMod(mod: mod, style: list.style, span: span) }
            })
        } receive: { key, position, among in
            guard let mod = mod(of: key) else { return }
            model.place(mod, inList: list.id, at: position, among: among.compactMap { WidgetID(rawValue: $0).modTile })
        }
    }

    private func mod(of key: String) -> Mod? {
        WidgetID(rawValue: key).modTile.flatMap(model.mod(id:))
    }
}

/// A mod under the pointer, as the list it is over shows it.
private struct LiftedMod: View {
    let mod: Mod
    let style: ModListStyle
    let span: TileSpan
    @Environment(ModsModel.self) private var model

    var body: some View {
        let surface = model.surface(of: mod).keySurface
        Group {
            switch style {
            case .grid: ModTileFace(mod: mod, span: span).onTile(surface).groupSurface(surface)
            case .icons: ModIconFace(mod: mod)
            case .compact: ArrangedMod(mod: mod, isFirst: true, isSelected: false)
            }
        }
        .environment(\.modTint, model.appearance(of: mod).tint)
    }
}

extension ModsModel {
    /// Puts the tile of a mod into a list (nil for the mods in no group) at a position among the others shown there,
    /// from another list or from among the widgets.
    func place(_ mod: Mod, inList list: String?, at position: Int, among others: [String]) {
        dashboard.remove(.tile(ofMod: mod.id))
        preferences.setGroup(list, of: mod.id)
        preferences.move(mod.id, toPosition: position, among: others.filter { $0 != mod.id } + [mod.id])
    }

    /// Whether the mod's tile is among the widgets rather than in a list.
    func isOnDashboard(_ mod: Mod) -> Bool {
        dashboard.contains(.tile(ofMod: mod.id))
    }

    /// How the mod is drawn where it is.
    func tileStyle(of mod: Mod) -> ModListStyle {
        isOnDashboard(mod) ? .grid : preferences.list(of: mod.id).style
    }
}

/// Where a tile shows the quick controls of its mod that are shown now: in a row along its bottom, two on a tile of two
/// columns and four on a wide one, where one alone stands at the end of the tile's only line; one under another on a tall
/// tile, whose column is as wide as one; or on a small tile the first one in its top corner when that is a button with an
/// icon. The mod's context menu has them all.
struct ModTileControls {
    var corner: (index: Int, control: ModControl)?
    var row: [(index: Int, control: ModControl)] = []
    var isStacked = false

    /// With `hasReading` a tall tile shows a value too, and has room for one control.
    init(span: TileSpan, shown: [(index: Int, control: ModControl)], hasReading: Bool = false) {
        switch (span.columns, span.rows) {
        case (1, 1): corner = shown.first.flatMap { Self.fitsCorner($0.control) ? $0 : nil }
        case (1, _):
            row = Array(shown.prefix(hasReading ? 1 : 2))
            isStacked = true
        case (2, _): row = Array(shown.prefix(2))
        default: row = Array(shown.prefix(4))
        }
    }

    /// Only a button with an icon fits the corner of a small tile, as a round icon button.
    static func fitsCorner(_ control: ModControl) -> Bool {
        if case .button(let button) = control.kind { button.icon != nil } else { false }
    }
}

/// The value a mod's tile shows, and how it is drawn.
struct ModTileReading {
    let widget: ModWidget
    /// Nil for a widget that only shows a text.
    let style: WidgetStyle?
}

extension ModsModel {
    /// The widget whose value stands for the mod, the one the user chose or the first one shown now.
    func tileWidget(of mod: Mod) -> ModWidget? {
        let shown = mod.manifest.widgets.filter { !mod.hiddenWidgets.contains($0.id) }, chosen = preferences.reading(of: mod.id).widget
        return shown.first { $0.id == chosen } ?? shown.first
    }

    /// The value on the mod's tile when it has room for one.
    func tileReading(of mod: Mod) -> ModTileReading? {
        guard preferences.shows(.reading, of: mod.id), let widget = tileWidget(of: mod) else { return nil }
        let chosen = preferences.reading(of: mod.id)
        return ModTileReading(widget: widget, style: WidgetInfo.style(chart: chosen.chartStyle, gauge: chosen.gaugeStyle,
                                                                      among: WidgetInfo.styles(of: widget), gauges: dashboard.layout.gauges))
    }

    /// What a tile of `span` shows of the mod beside its name.
    fileprivate func tileContent(of mod: Mod, span: TileSpan) -> (controls: ModTileControls, reading: ModTileReading?) {
        let reading = span.rows > 1 ? tileReading(of: mod) : nil
        let shown = preferences.shows(.controls, of: mod.id) ? shownQuickControls(of: mod) : []
        return (ModTileControls(span: span, shown: shown, hasReading: reading != nil), reading)
    }
}

extension TileSurface {
    /// The switch carries the light. Keep just a trace of it on a quiet key, and the permanent wash on a tinted one.
    var keySurface: TileSurface {
        guard hasLamp else { return self }
        switch finish {
        case .quiet: return TileSurface(tint: isLit ? tint?.opacity(0.55) : nil)
        case .tinted: return TileSurface(finish: .tinted, tint: tint)
        case .solid, .outline: return self
        }
    }
}

/// A mod's tile in the list: a click opens the mod's page, and its switch and quick controls work in place.
struct ModTile: View {
    let mod: Mod
    let span: TileSpan
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let appearance = model.appearance(of: mod)
        let surface = model.surface(of: mod).keySurface
        ModTileFace(mod: mod, span: span, isLive: true)
            .onTile(surface)
            .tileButton(surface, label: appearance.name, value: mod.status ?? mod.manifest.summary ?? "", hint: String(localized: "Opens the mod")) {
                panel.push(.mod(mod.id))
            }
            .environment(\.modTint, appearance.tint)
            .contextMenu { ModMenu(mod: mod) }
            .debugAnchor("tile:\(mod.id)")
    }
}

/// A mod as an icon of the list: its badge switches the mod, or opens it when it has no switch, and its name opens it.
private struct ModIcon: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        Button { panel.push(.mod(mod.id)) } label: {
            ModIconFace(mod: mod, leavesRoomForSwitch: true)
                .contentShape(.rect(cornerRadius: Metrics.tileRadius))
        }
        .buttonStyle(IconPlateStyle())
        .accessibilityHint(String(localized: "Opens the mod"))
        .overlay(alignment: .top) {
            if mod.hasSwitch {
                ModPowerButton(mod: mod, size: ModIconFace.badgeSize)
                    .padding(.top, ModIconFace.padding)
                    .debugAnchor("tile-switch:\(mod.id)")
            }
        }
        .environment(\.modTint, model.appearance(of: mod).tint)
        .contextMenu { ModMenu(mod: mod) }
        .debugAnchor("tile:\(mod.id)")
    }
}

/// An icon without a surface of its own: a plate appears under the pointer.
private struct IconPlateStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : isHovered ? 0.06 : 0))
            }
            .contentShape(.focusEffect, .rect(cornerRadius: Metrics.tileRadius))
            .animation(Motion.fade, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// A mod's tile or icon in Customise: what it shows in the list, inert, greyed while the mod is hidden from the list (as
/// hidden files are in Finder), with a badge that hides or shows it.
private struct EditableModTile: View {
    let mod: Mod
    /// Nil for an icon.
    let span: TileSpan?
    let isSelected: Bool
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let appearance = model.appearance(of: mod)
        let isHidden = model.preferences.isHidden(mod.id)
        let surface = isSelected ? TileSurface.choice(true) : span == nil ? TileSurface() : model.surface(of: mod).keySurface
        Group {
            if let span { ModTileFace(mod: mod, span: span) } else { ModIconFace(mod: mod) }
        }
        .onTile(surface)
        .groupSurface(surface)
        .opacity(isHidden ? 0.4 : 1)
        .overlay(alignment: .topTrailing) {
            CornerBadge(symbol: isHidden ? "eye.slash.fill" : "eye.fill",
                        label: isHidden ? String(localized: "Show “\(appearance.name)” in the List")
                                        : String(localized: "Hide “\(appearance.name)” from the List")) {
                withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) {
                    model.preferences.setHidden(!isHidden, mod.id)
                }
            }
            .debugAnchor("tile-listed:\(mod.id)")
        }
        .environment(\.modTint, appearance.tint)
        .accessibilityValue(isHidden ? String(localized: "Hidden") : "")
        .debugAnchor("tile:\(mod.id)")
    }
}

/// What a mod's tile shows: its badge, name and status, its quick controls and, on a tile of two rows, a value the mod
/// measures. It fills the tile, which is as tall as its row.
struct ModTileFace: View {
    let mod: Mod
    let span: TileSpan
    /// In the list the switch and the quick controls work; in Customise and on a tile being dragged they are only drawn.
    var isLive = false
    @Environment(ModsModel.self) private var model
    @Environment(\.tileIsFilled) private var tileIsFilled
    @Environment(\.modTint) private var tint

    static let badgeSize = Metrics.controlHeight

    private enum Arrangement {
        /// The badge at the top and the name at the bottom, as in Control Center.
        case stacked
        /// The name beside the badge, over a value or a row of controls.
        case headed
        /// Everything in one line.
        case line
    }

    var body: some View {
        let appearance = model.appearance(of: mod)
        let (controls, reading) = model.tileContent(of: mod, span: span)
        let visual: TileVisual = reading.map { self.visual(of: $0, appearance: appearance) } ?? .none
        let gauge: GaugeStyle? = if case .gauge(_, _, let style) = visual { style } else { nil }
        // A gauge along the edge takes the outermost strip of the tile.
        let inset = gauge == .edge ? EdgeGauge.room + 2 : Metrics.gridTilePadding
        Group {
            switch arrangement(controls) {
            case .stacked: stacked(appearance, controls: controls, reading: reading, visual: visual)
            case .headed: headed(appearance, controls: controls, reading: reading, visual: visual)
            case .line: line(appearance, control: controls.row.first)
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
        .background { backdrop(visual, hasControls: !controls.row.isEmpty).allowsHitTesting(false) }
        .allowsHitTesting(isLive)
    }

    private func arrangement(_ controls: ModTileControls) -> Arrangement {
        if span.columns == 1 { return .stacked }
        if span.rows > 1 { return .headed }
        if span.columns == 2 { return controls.row.isEmpty ? .stacked : .headed }
        return controls.row.count > 1 ? .headed : .line
    }

    // MARK: Arrangements

    private func stacked(_ appearance: ModAppearance, controls: ModTileControls, reading: ModTileReading?, visual: TileVisual) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 4) {
                badge(appearance)
                Spacer(minLength: 0)
                if let corner = controls.corner {
                    ModQuickControl(mod: mod, control: corner.control, place: .end)
                        .debugAnchor("quick:\(mod.id)/\(corner.index)")
                }
            }
            if span.rows > 1 {
                names(appearance, reading: reading).padding(.top, 8)
            }
            Spacer(minLength: 2)
            if let reading {
                value(reading, visual: visual, size: 25)
                if !controls.row.isEmpty { Spacer(minLength: 2) }
            }
            if span.rows == 1 {
                title(appearance).padding(.bottom, 1)
                status(reading)
            }
            if !controls.row.isEmpty {
                VStack(spacing: FittedRow().spacing) {
                    ForEach(controls.row, id: \.index) { item in
                        ModQuickControl(mod: mod, control: item.control, place: .column)
                            .debugAnchor("quick:\(mod.id)/\(item.index)")
                    }
                }
                .padding(.top, 9)
            }
        }
    }

    private func headed(_ appearance: ModAppearance, controls: ModTileControls, reading: ModTileReading?, visual: TileVisual) -> some View {
        // A line that reaches the bottom of the tile leaves the value the place under the name.
        let isOverChart = if case .chart(_, let style, _, _, _) = visual { controls.row.isEmpty && style != .bar } else { false }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                names(appearance, reading: reading)
                Spacer(minLength: 0)
                badge(appearance)
            }
            if !isOverChart { Spacer(minLength: 8) }
            if let reading {
                value(reading, visual: visual, size: 46)
                    .padding(.top, isOverChart ? 6 : 0)
                drawing(visual, hasControls: !controls.row.isEmpty)
                if case .none = visual, !controls.row.isEmpty { Spacer(minLength: 0) }
            } else if span.rows > 1, let summary = mod.manifest.summary, mod.status?.isEmpty == false {
                // A large tile of a mod with nothing to measure says what the mod does.
                Text(summary)
                    .font(.system(size: 13))
                    .tileSecondary()
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            }
            if isOverChart { Spacer(minLength: 0) }
            if !controls.row.isEmpty {
                ModQuickRow(mod: mod, controls: controls.row)
                    .padding(.top, span.rows > 1 ? 10 : 0)
            }
        }
    }

    private func line(_ appearance: ModAppearance, control: (index: Int, control: ModControl)?) -> some View {
        HStack(spacing: 12) {
            names(appearance, reading: nil)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if let control {
                ModQuickControl(mod: mod, control: control.control, place: .tile)
                    .fixedSize()
                    .debugAnchor("quick:\(mod.id)/\(control.index)")
            }
            badge(appearance)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Parts

    /// The switch doubles as the mod's symbol.
    @ViewBuilder
    private func badge(_ appearance: ModAppearance) -> some View {
        if mod.hasSwitch, isLive {
            ModPowerButton(mod: mod, size: Self.badgeSize)
                .debugAnchor("tile-switch:\(mod.id)")
        } else {
            ModBadge(mod: mod, appearance: appearance, size: Self.badgeSize)
                .allowsHitTesting(false)
        }
    }

    private func names(_ appearance: ModAppearance, reading: ModTileReading?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title(appearance)
            status(reading)
        }
    }

    private func title(_ appearance: ModAppearance) -> some View {
        HStack(spacing: 5) {
            Text(appearance.name)
                .font(.system(size: span.columns == 1 ? 12.5 : 15, weight: .bold))
                .tracking(-0.2)
                .lineLimit(1)
                .minimumScaleFactor(0.86)
                .allowsHitTesting(false)
                // On a tile that works, its button says the name and the status.
                .accessibilityHidden(isLive)
            ModAttention(mod: mod)
        }
    }

    /// The mod's status, or what it is while it has none.
    @ViewBuilder
    private func status(_ reading: ModTileReading?) -> some View {
        if model.preferences.shows(.status, of: mod.id) {
            Group {
                if let status = mod.status, !status.isEmpty {
                    if let rest = Self.status(status, beyond: reading.map { mod.render($0.widget.value) }) {
                        ModStatus(mod: mod, status: rest)
                    }
                } else if reading == nil, let summary = mod.manifest.summary, !summary.isEmpty {
                    StatusText(summary)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(isLive)
        }
    }

    /// What `status` says beyond the value the tile shows already ("Wi-Fi" of "Wi-Fi · 192.168.1.20"); nil when that is
    /// nothing.
    nonisolated static func status(_ status: String, beyond value: String?) -> String? {
        guard let value, !value.isEmpty else { return status }
        for mark in [" · ", " — ", " – ", ", "] {
            if status.hasSuffix(mark + value) { return String(status.dropLast((mark + value).count)) }
            if status.hasPrefix(value + mark) { return String(status.dropFirst((value + mark).count)) }
        }
        return status == value ? nil : status
    }

    // MARK: What the mod measures

    private func visual(of reading: ModTileReading, appearance: ModAppearance) -> TileVisual {
        // On the mod's own tile it is drawn in the mod's colour, whatever colour the widget has among others.
        let visual = ModWidgetFace.visual(of: reading.widget, mod: mod, tint: appearance.tint, columns: span.columns, style: reading.style)
        return switch visual {
        // On a tile filled with its colour everything is drawn in the colour of its labels.
        case .chart(let series, let style, let min, let max, let capacity) where tileIsFilled:
            .chart(series.map { ChartSeries($0.label, tint: tint, values: $0.values) }, style: style, min: min, max: max, capacity: capacity)
        case .gauge(let fraction, _, let style) where tileIsFilled:
            .gauge(fraction, tint: tint, style: style)
        // A round dial has no place beside the badge.
        case .gauge(let fraction, let tint, .dial):
            .gauge(fraction, tint: tint, style: .edge)
        default: visual
        }
    }

    private func value(_ reading: ModTileReading, visual: TileVisual, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let text = mod.render(reading.widget.value)
            if case .none = visual, Reading(text) == nil {
                Text(text)
                    .font(.system(size: span.columns == 1 ? 19 : 32, weight: .bold).monospacedDigit())
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
                    .tickingValue()
            } else {
                Readout(text: text, size: size)
            }
            if case .gauge(let fraction, let tint, .scale) = visual {
                GaugeFill(form: .scale, fraction: fraction, tint: tint).frame(height: span.columns == 1 ? 10 : 16)
            } else if case .gauge(let fraction, let tint, .capsule) = visual {
                LevelBar(fraction: fraction, tint: tint, height: span.columns == 1 ? 6 : 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(mod.hasSwitch && !mod.isEnabled ? 0.74 : 1)
        .allowsHitTesting(false)
    }

    /// A chart that cannot reach the bottom of the tile, where the controls are, or whose bars stand on ticks.
    @ViewBuilder
    private func drawing(_ visual: TileVisual, hasControls: Bool) -> some View {
        if case .chart(let series, let style, let min, let max, let capacity) = visual, hasControls || style == .bar {
            let isLine = style != .bar
            TileChart(series: series, style: style, min: min, max: max, capacity: capacity, columns: span.columns, height: hasControls ? 30 : 44)
                .padding(.horizontal, isLine ? -Metrics.gridTilePadding : 0)
                .padding(.top, isLine ? 0 : 6)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func backdrop(_ visual: TileVisual, hasControls: Bool) -> some View {
        Group {
            switch visual {
            case .gauge(let fraction, let tint, .edge):
                EdgeGauge(fraction: fraction, tint: tint)
            case .gauge(let fraction, let tint, .level):
                GaugeFill(form: .level(isUpright: span.rows > span.columns), fraction: fraction, tint: tint)
                    .clipShape(.rect(cornerRadius: Metrics.tileRadius, style: .continuous))
            case .chart(let series, let style, let min, let max, let capacity) where style != .bar && !hasControls && span.columns > 1:
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    TileChart(series: series, style: style, min: min, max: max, capacity: capacity, columns: span.columns, height: 76,
                              corner: Metrics.tileRadius)
                }
            default: EmptyView()
            }
        }
        .opacity(mod.hasSwitch && !mod.isEnabled ? 0.4 : 1)
    }
}

/// A mod's badge with its name under it: the icon style of the list.
struct ModIconFace: View {
    let mod: Mod
    /// In the live list the switch is a separate button over the name's button.
    var leavesRoomForSwitch = false
    @Environment(ModsModel.self) private var model

    static let badgeSize: CGFloat = 36
    static let padding: CGFloat = 10

    var body: some View {
        let appearance = model.appearance(of: mod)
        VStack(spacing: 7) {
            if mod.hasSwitch, leavesRoomForSwitch {
                Color.clear.frame(height: Self.badgeSize)
            } else {
                ModBadge(mod: mod, appearance: appearance, size: Self.badgeSize)
            }
            HStack(spacing: 3) {
                Text(appearance.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                ModAttention(mod: mod)
            }
        }
        .padding(.top, Self.padding)
        .padding(.bottom, 8)
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// A bare symbol needs contrast with the panel even for a very dark or light custom tint.
struct ModSymbol: View {
    let appearance: ModAppearance
    var size: CGFloat = 17
    @Environment(\.tileIsFilled) private var tileIsFilled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tint = appearance.tint
        let light = colorScheme == .light
        let blendsIn = tint.prefersDarkLabel(in: colorScheme, above: light ? 0.45 : 0.15) == light
        let colour = blendsIn ? tint.mix(with: .ink, by: 0.4) : tint
        SymbolImage(appearance.symbol, renderingMode: .monochrome)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(tileIsFilled ? Color.primary : colour)
            .accessibilityHidden(true)
    }
}

/// A mod's symbol rides on the thumb of its switch. Its position says on or off even without colour.
struct ModBadge: View {
    static func trackWidth(for size: CGFloat) -> CGFloat { size * 1.75 }

    let mod: Mod
    let appearance: ModAppearance
    let size: CGFloat
    var isBusy = false
    @Environment(ModsModel.self) private var model
    @Environment(\.tileIsFilled) private var tileIsFilled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if mod.hasSwitch {
            let on = model.isSwitchedOn(mod)
            let width = Self.trackWidth(for: size)
            let track = tileIsFilled ? Color.ink : appearance.tint
            let light = track.prefersDarkLabel(in: colorScheme, above: 0.3)
            let thumb = on && light ? Color.black : .white
            let symbol = on ? (light ? Color.white : .black) : (light ? track.mix(with: .black, by: 0.35) : track)
            ZStack {
                Capsule().fill(on ? track : Color.primary.opacity(0.13))
                Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.5 : 0.12), lineWidth: 1)
                Image(systemName: "power")
                    .font(.system(size: size * 0.34, weight: .bold))
                    .foregroundStyle(on ? thumb : .secondary)
                    .offset(x: (on ? -1 : 1) * size * 0.43)
                Circle()
                    .fill(thumb)
                    .overlay {
                        if isBusy {
                            ProgressView().controlSize(.mini).colorScheme(thumb == .black ? .dark : .light)
                        } else {
                            SymbolImage(appearance.symbol, renderingMode: .monochrome)
                                .font(.system(size: size * 0.46, weight: .semibold))
                                .foregroundStyle(symbol)
                        }
                    }
                    .padding(2)
                    .offset(x: (on ? 1 : -1) * (width - size) / 2)
            }
            .frame(width: width, height: size)
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: on)
            .accessibilityHidden(true)
        } else {
            ModSymbol(appearance: appearance, size: size * 0.72)
                .frame(height: size)
        }
    }
}

/// While the main switch changes, a spinner takes the place of the symbol.
private struct ModPowerButton: View {
    let mod: Mod
    let size: CGFloat
    @Environment(ModsModel.self) private var model

    var body: some View {
        let appearance = model.appearance(of: mod)
        let isOn = model.isSwitchedOn(mod)
        let isBusy = model.requestedSwitch[mod.id] != nil || mod.isSwitching
        Button {
            guard model.canSwitch(mod) else { return }
            model.setEnabled(mod, !isOn)
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        } label: {
            ModBadge(mod: mod, appearance: appearance, size: size, isBusy: isBusy)
        }
        .buttonStyle(PowerButtonStyle())
        .disabled(model.removing.contains(mod.id))
        .help(isOn ? String(localized: "Turn Off") : String(localized: "Turn On"))
        .accessibilityRepresentation {
            // The toggle says on or off; while it changes, its hint says so.
            Toggle(appearance.name, isOn: Binding(get: { isOn }, set: { model.setEnabled(mod, $0) }))
                .accessibilityHint(isBusy ? String(localized: "In progress") : "")
        }
    }
}

/// The track lifts under the pointer and gives under a press.
private struct PowerButtonStyle: ButtonStyle {
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let hovered = isHovered && isEnabled
        configuration.label
            .brightness(configuration.isPressed ? -0.04 : hovered ? 0.05 : 0)
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.92 : hovered ? 1.06 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.capsule)
            .contentShape(.focusEffect, .capsule)
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: hovered)
            .onHover { isHovered = $0 }
    }
}

/// The options of a mod's tile in Customise, under its row: its size, where it is, whether it is in the list, and its
/// appearance.
struct ModTileOptions: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let appearance = model.appearance(of: mod)
        SectionGroup(appearance.name) {
            if model.tileStyle(of: mod) == .grid {
                ModSizeRow(mod: mod)
            }
            ModPlacementRows(mod: mod)
            WidgetPageRow(id: .tile(ofMod: mod.id))
            ListRow(String(localized: "Appearance"), subtitle: String(localized: "Name, colour, icon and tile"),
                    icon: appearance.symbol, tint: appearance.tint) {
                panel.push(.modAppearance(mod.id))
            }
            .debugAnchor("tile-option-appearance")
        }
    }
}

/// The size of a mod's tile. A size moves tiles to other rows, so it animates.
struct ModSizeRow: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TileSizeRow(selection: Binding(
            get: { model.tileSize(of: mod) },
            set: { size in withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { model.setTileSize(size, of: mod) } }
        ))
        .debugAnchor("tile-option-size")
    }
}

/// Where a mod is: its tile among the widgets, in the list of mods or in one of the user's groups, whether it is in the
/// list at all, and whether it is in the menu bar too.
struct ModPlacementRows: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        let preferences = model.preferences
        PickerRow(String(localized: "Place"), icon: "square.grid.3x1.below.line.grid.1x2", selection: Binding(
            get: { model.home(of: mod) },
            set: { home in withAnimation(motion) { model.move(mod, to: home) } }
        ), options: model.homes, presentation: .menu)
        .debugAnchor("tile-option-place")
        if !model.isOnDashboard(mod) {
            SwitchRow(String(localized: "Show in the List"), icon: "eye", isOn: Binding(
                get: { !preferences.isHidden(mod.id) },
                set: { shown in withAnimation(motion) { preferences.setHidden(!shown, mod.id) } }
            ))
            .debugAnchor("tile-option-listed")
        }
        PickerRow(String(localized: "In the Menu Bar"), icon: "menubar.rectangle", selection: Binding(
            get: { preferences.menuBar[mod.id] },
            set: { model.setMenuBar($0, of: mod) }
        ), options: [PickerOption(value: MenuBarStyle?.none, label: String(localized: "No")),
                     PickerOption(value: .icon, label: String(localized: "Icon"))]
            + (mod.manifest.widgets.isEmpty ? [] : [PickerOption(value: .value, label: String(localized: "Icon and Value"))]),
                  presentation: .menu)
        .debugAnchor("tile-option-menu-bar")
    }
}

/// Where the tile of a mod can be.
enum ModHome: Hashable {
    /// Among the widgets.
    case dashboard
    /// In a group, or with nil among the mods in none.
    case list(String?)
}

extension ModsModel {
    func home(of mod: Mod) -> ModHome {
        isOnDashboard(mod) ? .dashboard : .list(preferences.groupID(of: mod.id))
    }

    /// Moves a mod's tile to the end of its new home.
    func move(_ mod: Mod, to home: ModHome) {
        switch home {
        case .dashboard:
            dashboard.add(.tile(ofMod: mod.id))
        case .list(let group):
            dashboard.remove(.tile(ofMod: mod.id))
            preferences.setGroup(group, of: mod.id)
        }
    }

    /// The homes there are, as a picker offers them.
    var homes: [PickerOption<ModHome>] {
        [PickerOption(value: .dashboard, label: String(localized: "Among the Widgets")),
         PickerOption(value: .list(nil), label: String(localized: "Mods"))]
            + preferences.groups.map { PickerOption(value: .list($0.id), label: $0.name) }
    }
}
