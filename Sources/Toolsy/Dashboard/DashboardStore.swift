import Foundation
import Observation
import os
import ToolsyShared

private let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "dashboard")

/// The user's dashboard layout, saved in `Dashboard.json` in the data root after every change. One
/// instance lives for the life of the app and is in the SwiftUI environment of every page.
///
/// Loading never fails: without a file, or with one that cannot be read or comes from a newer Toolsy,
/// the dashboard shows the standard layout and the file is left alone until the user changes something.
@Observable
final class DashboardStore {
    static let version = 1

    private(set) var layout: DashboardLayout
    private(set) var saveError: String?
    /// The page on screen, which new widgets go to. Not saved: every opening of the panel starts on the first.
    private(set) var page = DashboardPage.home
    private(set) var advancing = true
    /// The root page shows the editing tools instead of the mods. Not saved: every opening of the
    /// panel starts out of it.
    var isEditing = false {
        didSet {
            if !isEditing {
                editedPart = .arrangement
                catalogueQuery = ""
                catalogueFeedback = nil
                choosingTool = nil
                selection = nil
            }
        }
    }
    /// What the editing tools change. Not saved either.
    var editedPart = EditedPart.arrangement
    var isArranging: Bool { isEditing && editedPart == .arrangement }
    var catalogueQuery = ""
    var catalogueFeedback: String?
    var choosingTool: ToolKind?
    var selection: WidgetID? {
        didSet {
            if oldValue != selection { changingArgument = false }
            if selection != nil { choosingTool = nil }
        }
    }
    var changingArgument = false
    /// A city, an app or a page is being chosen for a tile. Leaving now would drop the choice.
    var isChoosing: Bool { choosingTool != nil || changingArgument }

    enum EditedPart {
        /// Where the tiles are.
        case arrangement
        /// How they look.
        case look
    }
    /// The widget whose details are open. Kept here so that they still are on the way back from a page they led to; not saved:
    /// every opening of the panel starts with all of them closed.
    var expanded: WidgetID?

    @ObservationIgnored let file: URL
    @ObservationIgnored private let standard: DashboardLayout

    init(file: URL, hasBattery: Bool) {
        self.file = file
        standard = .standard(hasBattery: hasBattery)
        layout = Self.load(file) ?? standard
    }

    // MARK: Pages

    /// The window builds its preview during navigation. It needs the editing state and selection on the first frame.
    func customise(in panel: PanelState, selecting id: WidgetID? = nil) {
        isEditing = true
        selection = id
        if panel.isExpanded { panel.push(.widgets) }
    }

    /// The widgets of the page on screen.
    var widgets: [PlacedWidget] { layout[page: page] }
    var isHome: Bool { page == DashboardPage.home }
    var canAddPage: Bool { layout.pages.count + 1 < DashboardPage.limit }
    var current: DashboardPage {
        layout.allPages.first { $0.id == page } ?? layout.allPages[0]
    }

    func neighbour(_ offset: Int) -> String? {
        let pages = layout.allPages
        guard let index = pages.firstIndex(where: { $0.id == page }), pages.indices.contains(index + offset) else { return nil }
        return pages[index + offset].id
    }

    /// Shows a page; the first when there is no such page (any more).
    func show(page id: String) {
        let pages = layout.allPages
        let index = pages.firstIndex { $0.id == id } ?? 0
        guard page != pages[index].id else { return }
        advancing = index > (pages.firstIndex { $0.id == page } ?? 0)
        page = pages[index].id
        catalogueFeedback = nil
        expanded = nil
        selection = nil
        choosingTool = nil
    }

    /// Adds an empty page after the others and shows it.
    @discardableResult
    func addPage() -> String {
        guard canAddPage else { return page }
        let id = UUID().uuidString
        change { $0.pages.append(DashboardPage(id: id, widgets: [])) }
        show(page: id)
        return id
    }

    /// Removes a page with the tiles on it. The first one stays.
    func removePage(_ id: String) {
        if page == id { show(page: DashboardPage.home) }
        change { $0.pages.removeAll { $0.id == id } }
    }

    /// An empty name is none.
    func setName(_ name: String, ofPage id: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if id == DashboardPage.home { return change { $0.homeName = name.isEmpty ? nil : name } }
        updatePage(id) { $0.name = name.isEmpty ? nil : name }
    }

    func setSymbol(_ symbol: String?, ofPage id: String) {
        if id == DashboardPage.home { return change { $0.homeSymbol = symbol } }
        updatePage(id) { $0.symbol = symbol }
    }

    /// Moves a page so that it ends up at `index` of the pages after the first (clamped to the list).
    func movePage(_ id: String, to index: Int) {
        change { layout in
            guard let from = layout.pages.firstIndex(where: { $0.id == id }) else { return }
            let page = layout.pages.remove(at: from)
            layout.pages.insert(page, at: min(max(index, 0), layout.pages.count))
        }
    }

    /// Moves a widget to the end of another page. A mod's tile can come straight from a list on Overview.
    func move(_ id: WidgetID, toPage page: String) {
        guard page == DashboardPage.home || layout.pages.contains(where: { $0.id == page }),
              !layout[page: page].contains(where: { $0.id == id }) else { return }
        let placed = layout.allWidgets.first { $0.id == id }
        guard placed != nil || id.modTile != nil else { return }
        change { layout in
            layout.changeEveryPage { $0.removeAll { $0.id == id } }
            layout[page: page].append(placed ?? PlacedWidget(id: id))
        }
    }

    private func updatePage(_ id: String, _ body: (inout DashboardPage) -> Void) {
        change { layout in
            guard let index = layout.pages.firstIndex(where: { $0.id == id }) else { return }
            body(&layout.pages[index])
        }
    }

    // MARK: Changing the layout

    /// Whether the widget is on any page.
    func contains(_ id: WidgetID) -> Bool {
        layout.allWidgets.contains { $0.id == id }
    }

    /// Puts the widget at the end of the page on screen, unless it is on one already.
    func add(_ id: WidgetID) {
        guard !contains(id) else { return }
        change { [page] in $0[page: page].append(PlacedWidget(id: id)) }
    }

    /// Apply a complete set in one write. A tile moved with permission keeps its chart and units.
    func apply(_ set: DashboardSet, movingExisting: Bool) {
        let existing = layout.allWidgets
        let ids = Set(set.tiles.map(\.id))
        guard movingExisting || !existing.contains(where: { ids.contains($0.id) }) else { return }
        change { [page] layout in
            layout.changeEveryPage { $0.removeAll { ids.contains($0.id) } }
            layout[page: page] += set.tiles.map { tile in
                var placed = existing.first { $0.id == tile.id } ?? tile
                placed.size = tile.size
                return placed
            }
        }
    }

    /// A different city, file or shortcut is still the same tile in the same place, with the same size.
    @discardableResult
    func changeArgument(of id: WidgetID, to argument: String) -> Bool {
        guard let tool = id.tool, tool.kind.needsArgument, !argument.isEmpty, contains(id) else { return false }
        let newID = WidgetID.tool(tool.kind, argument)
        guard newID != id else { return true }
        guard !contains(newID) else { return false }
        if selection == id { selection = newID }
        update(id) { $0.id = newID }
        return true
    }

    func remove(_ id: WidgetID) {
        change { $0.changeEveryPage { $0.removeAll { $0.id == id } } }
    }

    /// Takes every widget of a mod and its tile off the dashboard, for when the mod is uninstalled.
    func removeWidgets(ofMod modID: String) {
        change { $0.changeEveryPage { $0.removeAll { $0.id.modWidget?.modID == modID || $0.id.modTile == modID } } }
    }

    /// Moves a widget so that it ends up at `index` of `widgets` (clamped to the list).
    func move(_ id: WidgetID, to index: Int) {
        change { [page] layout in
            guard let from = layout[page: page].firstIndex(where: { $0.id == id }) else { return }
            let widget = layout[page: page].remove(at: from)
            layout[page: page].insert(widget, at: min(max(index, 0), layout[page: page].count))
        }
    }

    /// Moves a widget to `position` among `shown`: the widgets the dashboard displays, in their saved
    /// order. Saved entries it does not display (a mod that is not installed) keep their places. A widget that is not on the
    /// dashboard yet is put there.
    func move(_ id: WidgetID, toPosition position: Int, among shown: [WidgetID]) {
        let others = shown.filter { $0 != id }
        let saved = widgets.map(\.id).filter { $0 != id }
        let index: Int
        if position < others.count, let before = saved.firstIndex(of: others[max(position, 0)]) {
            index = before
        } else {
            index = others.last.flatMap { saved.firstIndex(of: $0) }.map { $0 + 1 } ?? saved.count
        }
        change { [page] layout in
            let widget = layout.allWidgets.first { $0.id == id } ?? PlacedWidget(id: id)
            layout.changeEveryPage { $0.removeAll { $0.id == id } }
            layout[page: page].insert(widget, at: min(max(index, 0), layout[page: page].count))
        }
    }

    func setSize(_ size: WidgetSize, of id: WidgetID) {
        update(id) { $0.size = size }
    }

    /// The chart chosen before stays beside a gauge, for a Toolsy that knows no gauges.
    func setStyle(_ style: WidgetStyle, of id: WidgetID) {
        update(id) { widget in
            switch style {
            case .chart(let style): (widget.chartStyle, widget.gaugeStyle) = (style, nil)
            case .gauge(let style): widget.gaugeStyle = style
            }
        }
    }

    func setRateUnit(_ unit: RateUnit, of id: WidgetID) {
        update(id) { $0.rateUnit = unit }
    }

    func setShowsDeviceLine(_ shows: Bool) {
        change { $0.showsDeviceLine = shows }
    }

    func setShowsCondition(_ shows: Bool) {
        change { $0.showsCondition = shows }
    }

    func setFigures(_ style: FigureStyle) {
        change { $0.figures = style }
    }

    /// Every gauge follows, those that had a style of their own too: a choice for all that left some out would look broken.
    func setGauges(_ style: GaugeStyle) {
        change { layout in
            layout.gauges = style
            layout.changeEveryPage { widgets in
                for index in widgets.indices { widgets[index].gaugeStyle = nil }
            }
        }
    }

    /// Back to the standard layout. Saved even when nothing changed on screen, so it also replaces a
    /// file that could not be read.
    func reset() {
        layout = standard
        selection = nil
        expanded = nil
        choosingTool = nil
        catalogueQuery = ""
        catalogueFeedback = nil
        show(page: page)
        save()
    }

    private func update(_ id: WidgetID, _ body: (inout PlacedWidget) -> Void) {
        change { layout in
            layout.changeEveryPage { widgets in
                if let index = widgets.firstIndex(where: { $0.id == id }) { body(&widgets[index]) }
            }
        }
    }

    private func change(_ body: (inout DashboardLayout) -> Void) {
        var changed = layout
        body(&changed)
        guard changed != layout else { return }
        layout = changed
        if let expanded, !widgets.contains(where: { $0.id == expanded }) { self.expanded = nil }
        if let selection, !widgets.contains(where: { $0.id == selection }) { self.selection = nil }
        save()
    }

    // MARK: File

    /// `Dashboard.json`: the layout's fields next to the version of the format. `figures`, `gauges`, `showsCondition`,
    /// `look` and `pages` came later and may be missing; a style this version does not know reads as the standard one.
    private struct SavedLayout: Codable {
        var version: Int
        var showsDeviceLine: Bool
        var widgets: [PlacedWidget]
        var figures: FigureStyle?
        var gauges: GaugeStyle?
        var showsCondition: Bool?
        /// The pages after the first, whose widgets are `widgets`. A Toolsy before them wrote none.
        var pages: [DashboardPage]?
        var homeName: String?
        var homeSymbol: String?
        /// Which standard look the file was written with. A Toolsy before the second one always wrote its styles, chosen or
        /// not, so its standard ones are read as no choice and follow the standard of today.
        var look: Int?

        static let currentLook = 2

        init(_ layout: DashboardLayout) {
            version = DashboardStore.version
            showsDeviceLine = layout.showsDeviceLine
            widgets = layout.widgets
            figures = layout.figures
            gauges = layout.gauges
            showsCondition = layout.showsCondition
            pages = layout.pages
            homeName = layout.homeName
            homeSymbol = layout.homeSymbol
            look = Self.currentLook
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            showsDeviceLine = try container.decode(Bool.self, forKey: .showsDeviceLine)
            widgets = try container.decode([PlacedWidget].self, forKey: .widgets)
            figures = try? container.decodeIfPresent(FigureStyle.self, forKey: .figures)
            gauges = try? container.decodeIfPresent(GaugeStyle.self, forKey: .gauges)
            showsCondition = try? container.decodeIfPresent(Bool.self, forKey: .showsCondition)
            // A single damaged page must not hide the other pages or turn them into the standard Tools page.
            if var list = try? container.nestedUnkeyedContainer(forKey: .pages) {
                var recovered: [DashboardPage] = []
                while !list.isAtEnd {
                    let entry = try list.superDecoder()
                    if let page = try? DashboardPage(from: entry) { recovered.append(page) }
                }
                pages = recovered
            }
            homeName = try? container.decodeIfPresent(String.self, forKey: .homeName)
            homeSymbol = try? container.decodeIfPresent(String.self, forKey: .homeSymbol)
            look = try? container.decodeIfPresent(Int.self, forKey: .look)
            if look == nil {
                if figures == .wide { figures = nil }
                if gauges == .edge { gauges = nil }
            }
        }
    }

    private struct SavedVersion: Decodable {
        var version: Int
    }

    func save() {
        let saved = SavedLayout(layout)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            // Tile arguments can include private file names and URLs.
            try ToolFile.write(encoder.encode(saved), to: file, replacing: true)
            saveError = nil
        } catch {
            // The layout on screen stays as the user made it; it is lost only if Toolsy quits before
            // the next change saves it.
            saveError = String(localized: "Couldn’t save the dashboard. \(error.localizedDescription)")
            logger.error("Dashboard layout could not be saved to \(self.file.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The saved layout, or nil when the standard one applies. Duplicates are dropped; ids nothing can
    /// show (yet) are kept for the dashboard to skip.
    private static func load(_ file: URL) -> DashboardLayout? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil  // never customised
        } catch {
            logger.error("Dashboard layout \(file.path(percentEncoded: false), privacy: .public) cannot be read: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let decoder = JSONDecoder()
        do {
            let version = try decoder.decode(SavedVersion.self, from: data).version
            guard version <= Self.version else {
                logger.notice("Dashboard layout is of a newer version (\(version)); showing the standard layout")
                return nil
            }
            let saved = try decoder.decode(SavedLayout.self, from: data)
            var seen: Set<WidgetID> = [], seenPages: Set<String> = [DashboardPage.home]
            var layout = DashboardLayout(showsDeviceLine: saved.showsDeviceLine, showsCondition: saved.showsCondition ?? true,
                                         widgets: saved.widgets, homeName: saved.homeName, homeSymbol: saved.homeSymbol,
                                         pages: [],
                                         figures: saved.figures ?? .plain, gauges: saved.gauges ?? .capsule)
            // Recover tiles even from a malformed duplicate or excess page without making it unreachable.
            for page in saved.pages ?? DashboardLayout.standardPages {
                if seenPages.contains(page.id) {
                    layout[page: page.id] += page.widgets
                } else if layout.pages.count < DashboardPage.limit - 1 {
                    seenPages.insert(page.id)
                    layout.pages.append(page)
                } else {
                    layout.pages[DashboardPage.limit - 2].widgets += page.widgets
                }
            }
            layout.changeEveryPage { $0.removeAll { !seen.insert($0.id).inserted } }
            return layout
        } catch {
            logger.error("Dashboard layout \(file.path(percentEncoded: false), privacy: .public) is damaged: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
