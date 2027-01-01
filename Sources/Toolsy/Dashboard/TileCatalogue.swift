import SwiftUI

extension TileCategory {
    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .mac: "Mac"
        case .tools: String(localized: "Tools")
        case .switches: String(localized: "Switches")
        case .actions: String(localized: "Actions")
        case .mods: String(localized: "Mods")
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .mac: "desktopcomputer"
        case .tools: "wrench.and.screwdriver"
        case .switches: "switch.2"
        case .actions: "bolt"
        case .mods: "puzzlepiece.extension"
        }
    }

    func includes(_ info: WidgetInfo, query: String) -> Bool {
        let category: TileCategory
        switch info.content {
        case .metric: category = .mac
        case .mod, .modTile: category = .mods
        case .tool(let tool): category = tool.kind.category
        }
        guard self == .all || self == category else { return false }
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        var terms = [info.name, info.source, category.title]
        if case .tool(let tool) = info.content { terms += [tool.kind.name, tool.kind.rawValue] }
        if let metric = info.id.metric { terms.append(metric.rawValue) }
        return words.allSatisfy { word in terms.contains { $0.localizedStandardContains(word) } }
    }
}

struct TileCatalogue: View {
    @Environment(SystemMonitor.self) private var monitor
    @Environment(DashboardStore.self) private var store
    @Environment(ModsModel.self) private var mods
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searching: Bool
    @State private var category = TileCategory.all
    @State private var selection: WidgetID?
    @State private var columns = 3

    /// Tools with arguments have both a permanent entry for creating a tile and one per existing choice.
    private var entries: [WidgetInfo] {
        let metrics = monitor.availableMetrics
        var items = WidgetInfo.available(metrics: metrics, mods: mods)
        items += ToolKind.allCases.filter(\.needsArgument).map { WidgetInfo(id: .tool($0), content: .tool(Tool(kind: $0))) }
        items += store.layout.allWidgets.compactMap { placed in
            guard placed.id.tool?.kind.needsArgument == true else { return nil }
            return WidgetInfo.resolve(placed.id, metrics: metrics, mods: mods)
        }
        items += mods.arrangedMods.map { mod in
            WidgetInfo(id: .tile(ofMod: mod.id), content: .modTile(mod, mods.appearance(of: mod), mods.tileSize(of: mod)))
        }
        return items.filter { category.includes($0, query: store.catalogueQuery) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(String(localized: "Tile catalogue"))
            if let kind = store.choosingTool {
                ToolArgumentPicker(kind: kind, adds: true, onChoose: { choose(kind, argument: $0) }, onCancel: { store.choosingTool = nil })
                    .id("catalogue-argument")
                    .debugAnchor("catalogue-argument")
                    .task {
                        // Once it has taken the place of the tiles: a scroll to what is still unfolding goes nowhere.
                        do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                        panel.scrollTarget = "catalogue-argument"
                    }
            } else {
                filters.id("catalogue-search")
                results(entries)
            }
        }
        .debugAnchor("catalogue")
    }

    private var filters: some View {
        @Bindable var store = store
        return HStack(spacing: 8) {
            ProgramSearchField(query: $store.catalogueQuery, prompt: String(localized: "Search tiles"))
                .focused($searching)
                .debugAnchor("catalogue-search")
            MenuPicker(selection: $category, options: TileCategory.allCases.map {
                PickerOption(value: $0, label: $0.title, icon: $0.symbol)
            }, label: String(localized: "Category"))
            .debugAnchor("catalogue-category")
        }
    }

    private func results(_ items: [WidgetInfo]) -> some View {
        let ids = items.map(\.id)
        return Group {
            if items.isEmpty {
                EmptyState(String(localized: "No matching tiles"), symbol: "magnifyingglass",
                           actionTitle: String(localized: "Show all tiles")) {
                    category = .all
                    store.catalogueQuery = ""
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Metrics.tileSpacing), count: columns),
                          spacing: 10) {
                    ForEach(items) { info in
                        CatalogueTile(info: info, selected: searching && (selection ?? ids.first) == info.id) {
                            activate(info)
                        }
                        .id("catalogue:\(info.id.rawValue)")
                        .debugAnchor("gallery:\(info.id.rawValue)")
                    }
                }
                .onGeometryChange(for: Int.self, of: { max(2, Int(($0.size.width + Metrics.tileSpacing) / 124)) }) { columns = $0 }
            }
        }
        .background { GallerySampling(metrics: Set(items.compactMap(\.id.metric))) }
        .background {
            if !store.changingArgument {
                ToolPageKeys(panel: panel, page: panel.isExpanded ? .widgets : .root, escape: escape) { key in
                    press(key, items: items)
                }
            }
        }
        .onChange(of: searching) {
            // To the top, so that what the search finds is above the bar at the bottom.
            if searching { panel.scrollTarget = "catalogue-search" } else { selection = nil }
        }
        .onChange(of: category) { selection = nil }
        .onChange(of: store.catalogueQuery) { selection = nil }
        .onChange(of: ids) { if let selection, !ids.contains(selection) { self.selection = nil } }
    }

    private func escape() -> Bool {
        if !store.catalogueQuery.isEmpty { store.catalogueQuery = ""; return true }
        if searching { searching = false; return true }
        if store.selection != nil { store.selection = nil; return true }
        return false
    }

    private func press(_ key: ToolPageKeys.Key, items: [WidgetInfo]) -> Bool {
        guard key.modifiers.subtracting(.shift).isEmpty, !key.inField || searching else { return false }
        if !key.inField, key.text.first?.isLetter == true || key.text.first?.isNumber == true {
            searching = true
            store.catalogueQuery += key.text
            return true
        }
        guard searching, !items.isEmpty else { return false }
        let index = items.firstIndex { $0.id == selection } ?? 0
        switch key.code {
        case 123, 124, 125, 126:
            // Leave horizontal arrows to the insertion point until the user enters the grid.
            let horizontal = key.code == 123 || key.code == 124
            if horizontal && selection == nil { return false }
            let step = horizontal ? 1 : columns
            let next = index + (key.code == 125 || key.code == 124 ? step : -step)
            let id = items[min(items.count - 1, max(0, next))].id
            selection = id
            panel.revealTarget = "catalogue:\(id.rawValue)"
        case 36, 76: activate(items[index])
        default: return false
        }
        return true
    }

    private func activate(_ info: WidgetInfo) {
        if case .tool(let tool) = info.content, tool.kind.needsArgument, tool.argument == nil {
            store.selection = nil
            store.choosingTool = tool.kind
        } else {
            place(info.id, name: info.name)
        }
    }

    private func choose(_ kind: ToolKind, argument: String) {
        let id = WidgetID.tool(kind, argument)
        guard let tool = id.tool else { return }
        if let source = store.layout.page(containing: id), source.id != store.page {
            panel.confirm(ConfirmationRequest(
                title: String(localized: "Move “\(tool.title)” here?"),
                message: String(localized: "On “\(store.layout.title(of: source))”"),
                confirmTitle: String(localized: "Move here"), onConfirm: { place(id, name: tool.title) }
            ))
        } else {
            place(id, name: tool.title)
        }
        store.choosingTool = nil
    }

    private func place(_ id: WidgetID, name: String) {
        let source = store.layout.page(containing: id)
        withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) {
            if source?.id == store.page {
                store.catalogueFeedback = String(localized: "Already here")
            } else if source != nil {
                store.move(id, toPage: store.page)
                store.catalogueFeedback = String(localized: "Moved \(name)")
            } else {
                store.add(id)
                store.catalogueFeedback = String(localized: "Added \(name)")
            }
        }
    }
}

private struct CatalogueTile: View {
    let info: WidgetInfo
    let selected: Bool
    let action: () -> Void
    @Environment(DashboardStore.self) private var store
    @State private var hovering = false

    var body: some View {
        let source = store.layout.page(containing: info.id)
        let here = source?.id == store.page
        let location = source.map { String(localized: "On “\(store.layout.title(of: $0))”") }
        let label = !here && source != nil && (hovering || selected) ? String(localized: "Move here")
            : location ?? String(localized: "Add")
        let hint = here ? String(localized: "Already here") : source == nil
            ? String(localized: "Add “\(info.name)”") : String(localized: "Move “\(info.name)” here?")
        return Tile(padding: 0, action: action) {
            VStack(spacing: 0) {
                preview
                    .frame(height: Metrics.gridTileHeight)
                    .allowsHitTesting(false)
                Hairline().padding(.horizontal, Metrics.gridTilePadding)
                HStack(spacing: 4) {
                    Image(systemName: here ? "checkmark" : source == nil ? "plus" : "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .bold))
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundStyle(here ? .secondary : .primary)
                .frame(height: 28)
                .padding(.horizontal, 5)
            }
        }
        .onHover { hovering = $0 }
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: Metrics.tileRadius).strokeBorder(Color.ink, lineWidth: 1.5)
            }
        }
        .help([info.source, location, hint].compactMap(\.self).joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(info.name)
        .accessibilityValue(location ?? info.source)
        .accessibilityHint(hint)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, action)
    }

    @ViewBuilder private var preview: some View {
        let placed = store.layout.allWidgets.first { $0.id == info.id } ?? PlacedWidget(id: info.id)
        WidgetFaceView(widget: ShownWidget(placed: placed, info: info, gauges: store.layout.gauges), span: WidgetSize.small.span)
    }
}
