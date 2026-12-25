import Foundation
import Observation
import os
import ToolsyShared

private let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "mods")

/// How a list of mods on the root page is drawn.
enum ModListStyle: String, Codable, CaseIterable, Sendable {
    /// A tile per mod in a grid of three columns, each tile as wide as the user chose or the mod's quick controls need.
    /// It replaced the cards of Toolsy 1.1.1, a full-width card per mod, whose `cards` reads as the grid.
    case grid
    /// The mods as the rows of one group, the status beside the name.
    case compact
    /// Four round badges to a row with the names under them.
    case icons
}

/// Where a list of mods is on the root page.
enum ModPlace: String, Codable, CaseIterable, Sendable {
    case aboveDashboard, belowDashboard
}

/// A part of a mod's tile the user can leave out.
enum ModTilePart: String, Codable, CaseIterable, Sendable {
    /// The status under the name, or what the mod is while it has none.
    case status
    case controls
    /// The value and chart of the mod's first widget, on a tile of two rows.
    case reading
}

/// What the menu bar shows of a mod beside Toolsy's icon.
enum MenuBarStyle: String, Codable, CaseIterable, Sendable {
    case icon
    /// Its icon and the value its tile shows.
    case value
}

/// What a mod's tile shows of what the mod measures. A field left nil follows the mod.
struct ModReading: Codable, Equatable, Sendable {
    /// The id of the widget whose value it is; nil for the first one there is.
    var widget: String?
    var chartStyle: ChartStyle?
    var gaugeStyle: GaugeStyle?

    init(widget: String? = nil, chartStyle: ChartStyle? = nil, gaugeStyle: GaugeStyle? = nil) {
        self.widget = widget
        self.chartStyle = chartStyle
        self.gaugeStyle = gaugeStyle
    }

    /// A style this version does not know is no choice, and costs nothing else.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        widget = try? container.decodeIfPresent(String.self, forKey: .widget)
        chartStyle = try? container.decodeIfPresent(ChartStyle.self, forKey: .chartStyle)
        gaugeStyle = try? container.decodeIfPresent(GaugeStyle.self, forKey: .gaugeStyle)
    }
}

/// A list of mods the user made, under a name of their own.
struct ModGroup: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var style = ModListStyle.grid
    var place = ModPlace.belowDashboard

    init(id: String = UUID().uuidString, name: String, style: ModListStyle = .grid, place: ModPlace = .belowDashboard) {
        self.id = id
        self.name = name
        self.style = style
        self.place = place
    }

    /// A style or a place this version does not know reads as the standard one.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        style = (try? container.decode(ModListStyle.self, forKey: .style)) ?? .grid
        place = (try? container.decode(ModPlace.self, forKey: .place)) ?? .belowDashboard
    }
}

/// A list of mods as the root page shows it: one of the user's groups, or the list of the mods that are in none.
struct ModList: Equatable, Identifiable {
    /// The group's id; nil for the mods in no group.
    let id: String?
    /// Nil for the mods in no group: that list is called "Mods".
    let name: String?
    let style: ModListStyle
    let place: ModPlace
}

/// What the user changed about how a mod looks. A field left nil follows the manifest, so an update of the mod can
/// still change it.
struct ModLook: Codable, Equatable, Sendable {
    var name: String?
    /// An SF Symbol name.
    var icon: String?
    /// A colour as `Tint` reads it: a colour name or `#RRGGBB`.
    var tint: String?
    /// The finish of the mod's tile; nil follows the one chosen for all tiles.
    var finish: TileFinish?

    var isEmpty: Bool { self == ModLook() }

    init(name: String? = nil, icon: String? = nil, tint: String? = nil, finish: TileFinish? = nil) {
        self.name = name
        self.icon = icon
        self.tint = tint
        self.finish = finish
    }

    /// A finish this version does not know is no choice, and costs nothing else.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        tint = try container.decodeIfPresent(String.self, forKey: .tint)
        finish = try? container.decodeIfPresent(TileFinish.self, forKey: .finish)
    }

    /// The look as it is kept: a name on one line, trimmed and as long as a manifest's name may be; empty text is no
    /// choice at all.
    var tidied: ModLook {
        var look = self
        look.name = name.map { name in
            String(name.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces).prefix(Self.maxNameLength))
        }
        if look.name?.isEmpty == true { look.name = nil }
        if look.icon?.isEmpty == true { look.icon = nil }
        if look.tint?.isEmpty == true { look.tint = nil }
        return look
    }

    /// The colours offered for a mod: the colour names `Tint` knows, in the order of the spectrum.
    static let palette = ["red", "orange", "yellow", "green", "mint", "teal", "cyan", "blue", "indigo", "purple", "pink",
                          "brown", "gray"]

    /// The icons offered for a mod, roughly by what a mod does: power and time, access, network and hardware,
    /// sound and pictures, tools, files, and a few marks.
    static let symbols = [
        "power", "bolt.fill", "moon.fill", "sun.max.fill", "cup.and.saucer.fill", "timer", "alarm.fill",
        "hourglass", "calendar", "bell.fill", "eye.fill", "lock.fill", "key.fill", "shield.lefthalf.filled",
        "network", "wifi", "globe", "antenna.radiowaves.left.and.right", "cpu", "memorychip", "internaldrive.fill",
        "display", "keyboard.fill", "headphones", "speaker.wave.2.fill", "mic.fill", "camera.fill",
        "wrench.and.screwdriver.fill", "hammer.fill", "gearshape.fill", "terminal.fill", "paintbrush.fill", "wand.and.stars",
        "slider.horizontal.3", "chart.bar.fill", "folder.fill", "doc.text.fill", "tray.full.fill", "trash.fill",
        "clipboard.fill", "bookmark.fill", "star.fill", "heart.fill", "flag.fill", "flame.fill", "leaf.fill", "drop.fill",
        "cloud.fill",
    ]

    /// The longest name kept, as long as a manifest's name may be.
    static let maxNameLength = 80
}

/// The user's arrangement of the installed mods (their order, the ones hidden from the list, the groups they are in, each
/// list's style and place, the size and parts of each mod's tile) and the looks they gave mods. Saved in
/// `ModPreferences.json` in the data root after every change. One instance lives for the life of the app, owned by
/// `ModsModel`.
///
/// Loading never fails: without a file, or with one that cannot be read or comes from a newer Toolsy, the mods are
/// listed by name in a grid and the file is left alone until the user changes something.
@Observable
final class ModPreferences {
    static let version = 1

    /// Mod ids in the order the user put them in. Mods missing from it follow, by name.
    private(set) var order: [String]
    private(set) var hidden: Set<String>
    private(set) var looks: [String: ModLook]
    /// The sizes the user chose for tiles; a mod missing from it has the size its quick controls need.
    private(set) var tileSizes: [String: WidgetSize]
    /// The parts the user left out of a mod's tile.
    private(set) var leftOutParts: [String: Set<ModTilePart>]
    /// Which value a mod's tile shows and how it is drawn.
    private(set) var readings: [String: ModReading]
    /// The mods that are in the menu bar.
    private(set) var menuBar: [String: MenuBarStyle]
    /// The user's groups in the order they are listed; the mods in no group follow.
    private(set) var groups: [ModGroup]
    /// The id of the group a mod is in; a mod missing from it, or in a group that is gone, is in none.
    private(set) var groupIDs: [String: String]
    /// The style and place of the list of the mods that are in no group.
    var listStyle: ModListStyle {
        didSet { if listStyle != oldValue { save() } }
    }
    var listPlace: ModPlace {
        didSet { if listPlace != oldValue { save() } }
    }
    /// The finish of every tile that has none of its own.
    var tileFinish: TileFinish {
        didSet { if tileFinish != oldValue { save() } }
    }

    @ObservationIgnored let file: URL

    init(file: URL) {
        self.file = file
        let saved = Self.load(file)
        order = saved?.order ?? []
        hidden = saved?.hidden ?? []
        looks = saved?.looks ?? [:]
        tileSizes = saved?.tileSizes ?? [:]
        leftOutParts = saved?.leftOutParts ?? [:]
        readings = saved?.readings ?? [:]
        menuBar = saved?.menuBar ?? [:]
        groups = saved?.groups ?? []
        groupIDs = saved?.groupIDs ?? [:]
        listStyle = saved?.listStyle ?? .grid
        listPlace = saved?.listPlace ?? .belowDashboard
        tileFinish = saved?.tileFinish ?? .quiet
    }

    // MARK: Order

    /// `items` in the user's order: those the user placed first, then the others by name and id.
    func arranged<Item>(_ items: [Item], id: (Item) -> String, name: (Item) -> String) -> [Item] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let placed = items.compactMap { item in position[id(item)].map { ($0, item) } }.sorted { $0.0 < $1.0 }.map(\.1)
        let others = items.filter { position[id($0)] == nil }.sorted {
            let (left, right) = (name($0), name($1))
            let comparison = left.localizedStandardCompare(right)
            return comparison == .orderedSame ? id($0) < id($1) : comparison == .orderedAscending
        }
        return placed + others
    }

    /// Moves a mod to `position` among `shown`: the mods as they are listed now, in this order. Mods the user never
    /// placed are placed where they are listed; ids of mods not listed (hidden, or not installed) keep their places. A
    /// mod listed alone has nothing to move past and stays.
    func move(_ id: String, toPosition position: Int, among shown: [String]) {
        guard shown.contains(id), shown.count > 1 else { return }
        var saved = order.filter { $0 != id }
        saved += shown.filter { $0 != id && !saved.contains($0) }
        let others = shown.filter { $0 != id }
        let position = min(max(position, 0), others.count)
        let index: Int
        if position < others.count, let before = saved.firstIndex(of: others[position]) {
            index = before
        } else {
            index = others.last.flatMap { saved.firstIndex(of: $0) }.map { $0 + 1 } ?? saved.count
        }
        saved.insert(id, at: index)
        change { $0.order = saved }
    }

    // MARK: Hiding

    func isHidden(_ id: String) -> Bool {
        hidden.contains(id)
    }

    func setHidden(_ isHidden: Bool, _ id: String) {
        change { preferences in
            if isHidden { preferences.hidden.insert(id) } else { preferences.hidden.remove(id) }
        }
    }

    // MARK: Tiles

    func tileSize(of id: String) -> WidgetSize? {
        tileSizes[id]
    }

    /// Nil gives the tile the size its quick controls need again.
    func setTileSize(_ size: WidgetSize?, of id: String) {
        change { $0.tileSizes[id] = size }
    }

    func shows(_ part: ModTilePart, of id: String) -> Bool {
        leftOutParts[id]?.contains(part) != true
    }

    func setShows(_ shows: Bool, _ part: ModTilePart, of id: String) {
        change { preferences in
            var parts = preferences.leftOutParts[id] ?? []
            if shows { parts.remove(part) } else { parts.insert(part) }
            preferences.leftOutParts[id] = parts.isEmpty ? nil : parts
        }
    }

    func reading(of id: String) -> ModReading {
        readings[id] ?? ModReading()
    }

    func setReading(_ reading: ModReading, of id: String) {
        change { $0.readings[id] = reading == ModReading() ? nil : reading }
    }

    /// Nil takes the mod out of the menu bar.
    func setMenuBar(_ style: MenuBarStyle?, of id: String) {
        change { $0.menuBar[id] = style }
    }

    // MARK: Lists

    /// The lists of the root page in their order: the user's groups, then the mods in none.
    var lists: [ModList] {
        groups.map { ModList(id: $0.id, name: $0.name, style: $0.style, place: $0.place) }
            + [ModList(id: nil, name: nil, style: listStyle, place: listPlace)]
    }

    /// The id of the group the mod is in, or nil for the list of the mods in none.
    func groupID(of id: String) -> String? {
        groupIDs[id].flatMap { group in groups.contains { $0.id == group } ? group : nil }
    }

    /// The list the mod is in.
    func list(of id: String) -> ModList {
        let group = groupID(of: id)
        return lists.first { $0.id == group } ?? ModList(id: nil, name: nil, style: listStyle, place: listPlace)
    }

    /// Puts the mod into a group, or with nil back among those in none. It goes where its place in the order puts it.
    func setGroup(_ groupID: String?, of id: String) {
        change { $0.groupIDs[id] = groupID }
    }

    /// Adds a group under the others and returns its id.
    @discardableResult
    func addGroup(named name: String) -> String {
        let group = ModGroup(name: name)
        change { $0.groups.append(group) }
        return group.id
    }

    /// An empty name is no name: the group keeps the one it has.
    func renameGroup(_ id: String, to name: String) {
        guard let name = ModLook(name: name).tidied.name else { return }
        changeGroup(id) { $0.name = name }
    }

    /// Takes the group away; its mods are in none then.
    func removeGroup(_ id: String) {
        change { preferences in
            preferences.groups.removeAll { $0.id == id }
            preferences.groupIDs = preferences.groupIDs.filter { $0.value != id }
        }
    }

    /// Moves a group past `offset` others, clamped to the ends.
    func moveGroup(_ id: String, by offset: Int) {
        change { preferences in
            guard let index = preferences.groups.firstIndex(where: { $0.id == id }) else { return }
            let group = preferences.groups.remove(at: index)
            preferences.groups.insert(group, at: min(max(index + offset, 0), preferences.groups.count))
        }
    }

    func setStyle(_ style: ModListStyle, ofList id: String?) {
        if let id { changeGroup(id) { $0.style = style } } else { listStyle = style }
    }

    func setPlace(_ place: ModPlace, ofList id: String?) {
        if let id { changeGroup(id) { $0.place = place } } else { listPlace = place }
    }

    private func changeGroup(_ id: String, _ body: (inout ModGroup) -> Void) {
        change { preferences in
            guard let index = preferences.groups.firstIndex(where: { $0.id == id }) else { return }
            body(&preferences.groups[index])
        }
    }

    // MARK: Looks

    func look(of id: String) -> ModLook {
        looks[id] ?? ModLook()
    }

    /// Gives a mod its look, tidied (`ModLook.tidied`). The name the mod already has (`original`) is no name of the
    /// user's.
    func setLook(_ look: ModLook, of id: String, originalName original: String) {
        var look = look.tidied
        if look.name == original { look.name = nil }
        change { $0.looks[id] = look.isEmpty ? nil : look }
    }

    // MARK: Removing a mod

    /// Drops what the user chose for a mod, for when the mod is removed: installed again, it starts afresh.
    func forget(modID: String) {
        change { preferences in
            preferences.order.removeAll { $0 == modID }
            preferences.hidden.remove(modID)
            preferences.looks[modID] = nil
            preferences.tileSizes[modID] = nil
            preferences.leftOutParts[modID] = nil
            preferences.readings[modID] = nil
            preferences.menuBar[modID] = nil
            preferences.groupIDs[modID] = nil
        }
    }

    // MARK: File

    /// `ModPreferences.json`. Every field but the version may be missing; a list style this version does not know (the
    /// `cards` of 1.1.1 too) reads as the grid, and a tile size, a part or a group it cannot read as none chosen.
    private struct Saved: Codable, Equatable {
        var version: Int
        var listStyle: ModListStyle
        var order: [String]
        var hidden: Set<String>
        var looks: [String: ModLook]
        var tileSizes: [String: WidgetSize]
        var leftOutParts: [String: Set<ModTilePart>]
        var readings: [String: ModReading]
        var menuBar: [String: MenuBarStyle]
        var groups: [ModGroup]
        var groupIDs: [String: String]
        var listPlace: ModPlace
        var tileFinish: TileFinish

        private enum CodingKeys: String, CodingKey {
            case version, listStyle, order, hidden, looks, tileSizes, leftOutParts, readings, menuBar, groups, groupIDs, listPlace, tileFinish
        }

        init(_ preferences: ModPreferences) {
            version = ModPreferences.version
            listStyle = preferences.listStyle
            order = preferences.order
            hidden = preferences.hidden
            looks = preferences.looks
            tileSizes = preferences.tileSizes
            leftOutParts = preferences.leftOutParts
            readings = preferences.readings
            menuBar = preferences.menuBar
            groups = preferences.groups
            groupIDs = preferences.groupIDs
            listPlace = preferences.listPlace
            tileFinish = preferences.tileFinish
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            listStyle = try container.decodeIfPresent(String.self, forKey: .listStyle).flatMap(ModListStyle.init(rawValue:)) ?? .grid
            var seen: Set<String> = []
            order = (try container.decodeIfPresent([String].self, forKey: .order) ?? []).filter { seen.insert($0).inserted }
            hidden = Set(try container.decodeIfPresent([String].self, forKey: .hidden) ?? [])
            // Tidied as `setLook` keeps them, so a hand-edited file cannot give a mod a blank name.
            looks = (try container.decodeIfPresent([String: ModLook].self, forKey: .looks) ?? [:])
                .mapValues(\.tidied).filter { !$0.value.isEmpty }
            // Read entry by entry, so that a size written by hand or by a newer Toolsy costs only itself.
            tileSizes = ((try? container.decodeIfPresent([String: Lenient<String>].self, forKey: .tileSizes)) ?? [:])
                .compactMapValues { $0.value.flatMap(WidgetSize.init(rawValue:)) }
            leftOutParts = ((try? container.decodeIfPresent([String: Lenient<[String]>].self, forKey: .leftOutParts)) ?? [:])
                .mapValues { Set(($0.value ?? []).compactMap(ModTilePart.init(rawValue:))) }.filter { !$0.value.isEmpty }
            readings = ((try? container.decodeIfPresent([String: Lenient<ModReading>].self, forKey: .readings)) ?? [:])
                .compactMapValues(\.value).filter { $0.value != ModReading() }
            menuBar = ((try? container.decodeIfPresent([String: Lenient<String>].self, forKey: .menuBar)) ?? [:])
                .compactMapValues { $0.value.flatMap(MenuBarStyle.init(rawValue:)) }
            var seenGroups: Set<String> = []
            groups = ((try? container.decodeIfPresent([Lenient<ModGroup>].self, forKey: .groups)) ?? [])
                .compactMap(\.value).filter { seenGroups.insert($0.id).inserted }
            groupIDs = ((try? container.decodeIfPresent([String: Lenient<String>].self, forKey: .groupIDs)) ?? [:])
                .compactMapValues(\.value)
            listPlace = (try? container.decode(ModPlace.self, forKey: .listPlace)) ?? .belowDashboard
            tileFinish = (try? container.decode(TileFinish.self, forKey: .tileFinish)) ?? .quiet
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(version, forKey: .version)
            try container.encode(listStyle, forKey: .listStyle)
            try container.encode(order, forKey: .order)
            try container.encode(hidden.sorted(), forKey: .hidden)
            try container.encode(looks, forKey: .looks)
            try container.encode(tileSizes, forKey: .tileSizes)
            try container.encode(leftOutParts.mapValues { $0.map(\.rawValue).sorted() }, forKey: .leftOutParts)
            try container.encode(readings, forKey: .readings)
            try container.encode(menuBar, forKey: .menuBar)
            try container.encode(groups, forKey: .groups)
            try container.encode(groupIDs, forKey: .groupIDs)
            try container.encode(listPlace, forKey: .listPlace)
            try container.encode(tileFinish, forKey: .tileFinish)
        }
    }

    private struct SavedVersion: Decodable {
        var version: Int
    }

    /// A value that may be of another type than expected; then it is nil.
    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: any Decoder) throws {
            value = try? decoder.singleValueContainer().decode(Value.self)
        }
    }

    private var saved: Saved {
        get { Saved(self) }
        set {
            order = newValue.order
            hidden = newValue.hidden
            looks = newValue.looks
            tileSizes = newValue.tileSizes
            leftOutParts = newValue.leftOutParts
            readings = newValue.readings
            menuBar = newValue.menuBar
            groups = newValue.groups
            groupIDs = newValue.groupIDs
        }
    }

    private func change(_ body: (inout Saved) -> Void) {
        var changed = saved
        body(&changed)
        guard changed != saved else { return }
        saved = changed
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(saved).write(to: file, options: .atomic)
        } catch {
            // The choice holds for this run; only the next launch would not know it.
            logger.error("mod preferences could not be saved to \(self.file.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The saved preferences, or nil when the defaults apply.
    private static func load(_ file: URL) -> Saved? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil  // never changed
        } catch {
            logger.error("mod preferences \(file.path(percentEncoded: false), privacy: .public) cannot be read: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let decoder = JSONDecoder()
        do {
            let version = try decoder.decode(SavedVersion.self, from: data).version
            guard version <= Self.version else {
                logger.notice("mod preferences are of a newer version (\(version)); using the defaults")
                return nil
            }
            return try decoder.decode(Saved.self, from: data)
        } catch {
            logger.error("mod preferences \(file.path(percentEncoded: false), privacy: .public) are damaged: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
