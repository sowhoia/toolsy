import Foundation
import Testing
import ToolsyEngine
import ToolsyShared
@testable import Toolsy

// MARK: - Widget ids

struct WidgetIDTests {
    @Test func builtInIdsAreTheMetricNames() {
        for metric in SystemMetric.allCases {
            #expect(WidgetID.builtIn(metric).rawValue == metric.rawValue)
            #expect(WidgetID(rawValue: metric.rawValue).metric == metric)
            #expect(WidgetID.builtIn(metric).modWidget == nil)
        }
    }

    @Test func modWidgetIdsRoundTrip() throws {
        let id = WidgetID.mod("net.ping-2", widget: "latency_ms")
        #expect(id.rawValue == "mod:net.ping-2/latency_ms")
        let parts = try #require(id.modWidget)
        #expect(parts.modID == "net.ping-2")
        #expect(parts.widgetID == "latency_ms")
        #expect(id.metric == nil)
    }

    @Test func otherTextNamesNothing() {
        for raw in ["", "mod:", "mod:ping", "mod:/latency", "mod:ping/", "ping/latency", "warp-drive", "CPU"] {
            let id = WidgetID(rawValue: raw)
            #expect(id.modWidget == nil, "\(raw)")
            #expect(id.metric == nil, "\(raw)")
        }
    }

    @Test func theTileOfAModHasAnIdOfItsOwn() {
        #expect(WidgetID.tile(ofMod: "net.ping-2").rawValue == "mod:net.ping-2")
        #expect(WidgetID.tile(ofMod: "ping").modTile == "ping")
        #expect(WidgetID.mod("ping", widget: "a").modTile == nil)
        for raw in ["", "mod:", "cpu", "mod:ping/", "warp-drive"] {
            #expect(WidgetID(rawValue: raw).modTile == nil, "\(raw)")
        }
    }

    @Test func manifestSizesMapOntoColumns() {
        for size in ModWidget.Size.allCases {
            #expect(WidgetSize(size).span == TileSpan(columns: size.columns))
        }
    }

    @Test func aPulledCornerTakesTheNearestSize() {
        func pull(_ size: WidgetSize, _ x: CGFloat, _ y: CGFloat) -> WidgetSize {
            .nearest(to: size, pulledBy: CGSize(width: x, height: y))
        }
        #expect(WidgetSize.allCases.allSatisfy { pull($0, 0, 0) == $0 && pull($0, 20, -20) == $0 })
        #expect(pull(.small, 120, 0) == .medium && pull(.small, 250, 0) == .wide)
        #expect(pull(.small, 0, 100) == .tall && pull(.small, 120, 100) == .large)
        #expect(pull(.large, 0, -100) == .medium && pull(.large, -900, -900) == .small)
    }
}

// MARK: - Packing

struct GridPackingTests {
    /// Tiles of one row.
    private func low(_ spans: [Int]) -> [TileSpan] {
        spans.map { TileSpan(columns: $0) }
    }

    private func rows(_ spans: [Int]) -> [[Int]] {
        let slots = GridPacking.pack(low(spans))
        return (0..<GridPacking.rowCount(slots)).map { row in slots.filter { $0.row == row }.map(\.span) }
    }

    @Test func emptyLayoutHasNoRows() {
        #expect(GridPacking.pack([]).isEmpty)
        #expect(GridPacking.rowCount([]) == 0)
    }

    @Test func theStandardLayoutsFillThreeRows() {
        for hasBattery in [true, false] {
            let slots = GridPacking.pack(DashboardLayout.standard(hasBattery: hasBattery).widgets.map { ($0.size ?? .small).span })
            // The CPU with the memory beside it, over a row of the others.
            #expect(slots.prefix(2) == [GridSlot(row: 0, column: 0, span: 2, rows: 2), GridSlot(row: 0, column: 2, span: 1, rows: 2)])
            #expect(slots.dropFirst(2).allSatisfy { $0.row == 2 && $0.rows == 1 })
            #expect(slots.dropFirst(2).map(\.span) == (hasBattery ? [1, 1, 1] : [2, 1]))
        }
    }

    @Test func lastTileOfAnUnfilledRowStretches() {
        #expect(rows([1]) == [[3]])
        #expect(rows([1, 1]) == [[1, 2]])
        #expect(rows([2]) == [[3]])
        #expect(rows([2, 2]) == [[3], [3]])
        #expect(rows([1, 3, 1]) == [[3], [3], [3]])
        #expect(rows([1, 1, 2, 1]) == [[1, 2], [2, 1]])
        #expect(rows([2, 1, 2, 1, 1]) == [[2, 1], [2, 1], [3]])
    }

    @Test func outOfRangeSpansAreClamped() {
        #expect(rows([0, 7]) == [[3], [3]])
        #expect(rows([-1, 1, 1]) == [[1, 1, 1]])
    }

    /// Every sequence of up to six tiles: rows are full, nothing overlaps, order is kept, a tile only
    /// grows when it ends its row, and a row closes only when the next tile does not fit.
    @Test func everyCombinationFillsItsRows() {
        func sequences(_ length: Int) -> [[Int]] {
            length == 0 ? [[]] : sequences(length - 1).flatMap { prefix in (1...3).map { prefix + [$0] } }
        }
        for length in 0...6 {
            for spans in sequences(length) {
                let slots = GridPacking.pack(low(spans))
                #expect(slots.count == spans.count)
                var expected = (row: 0, column: 0)
                for (index, slot) in slots.enumerated() {
                    if slot.row != expected.row {
                        #expect(slot.row == expected.row + 1, "\(spans)")
                        #expect(expected.column == 0 || expected.column == GridShape.tiles.columns, "\(spans)")
                        expected = (slot.row, 0)
                    }
                    #expect(slot.column == expected.column, "\(spans)")
                    #expect(slot.span >= spans[index], "\(spans)")
                    expected.column += slot.span
                    let endsRow = index == slots.count - 1 || slots[index + 1].row != slot.row
                    if endsRow {
                        #expect(expected.column == GridShape.tiles.columns, "\(spans)")
                        if index < slots.count - 1 {
                            // The next tile did not fit next to what the row wanted.
                            let wanted = slots.indices.filter { slots[$0].row == slot.row }.map { spans[$0] }.reduce(0, +)
                            #expect(wanted + spans[index + 1] > GridShape.tiles.columns, "\(spans)")
                        }
                    } else {
                        #expect(slot.span == spans[index], "\(spans)")
                    }
                }
            }
        }
    }

    @Test func slotsHaveFramesInTheGrid() {
        let geometry = GridGeometry(width: 336, tileHeight: 70)
        #expect(geometry.columnWidth == 320.0 / 3)
        let frame = geometry.frame(of: GridSlot(row: 1, column: 1, span: 2))
        #expect(frame.minX == 320.0 / 3 + 8)
        #expect(frame.minY == 78)
        #expect(frame.maxX == 336)
        #expect(frame.height == 70)
        #expect(geometry.height(rows: 0) == 0)
        #expect(geometry.height(rows: 2) == 148)
    }

    @Test func aDraggedTileLandsUnderThePointer() {
        let geometry = GridGeometry(width: 336, tileHeight: 70)
        let spans = low([1, 1, 1, 2, 1])  // CPU, memory, battery / network, storage
        func index(of dragged: Int, at point: CGPoint) -> Int {
            var others = spans
            let span = others.remove(at: dragged)
            return GridPacking.insertionIndex(of: span, among: others, at: point, in: geometry)
        }
        // CPU onto storage: it takes storage's slot and storage moves on to a row of its own.
        #expect(index(of: 0, at: CGPoint(x: 300, y: 110)) == 3)
        // Resting where it was: stays.
        #expect(index(of: 0, at: CGPoint(x: 40, y: 30)) == 0)
        // Storage onto the battery slot.
        #expect(index(of: 4, at: CGPoint(x: 300, y: 30)) == 2)
        // Far below the grid: the nearest slot, the end.
        #expect(index(of: 1, at: CGPoint(x: 300, y: 900)) == 4)
        // Into a grid with nothing in it.
        #expect(GridPacking.insertionIndex(of: TileSpan(columns: 2), among: [], at: CGPoint(x: 90, y: 50), in: geometry) == 0)
    }

    @Test func tallTilesKeepTheOrderAndTheirNeighboursFillUp() {
        func pack(_ sizes: [WidgetSize]) -> [GridSlot] { GridPacking.pack(sizes.map(\.span)) }
        // A large tile with a tall one beside it, then a full row.
        #expect(pack([.large, .tall, .wide]) == [GridSlot(row: 0, column: 0, span: 2, rows: 2),
                                                 GridSlot(row: 0, column: 2, span: 1, rows: 2), GridSlot(row: 2, column: 0, span: 3)])
        // The small tiles after a tall one go beside it, the third under the second.
        #expect(pack([.tall, .small, .small, .medium]) == [GridSlot(row: 0, column: 0, span: 1, rows: 2), GridSlot(row: 0, column: 1, span: 1),
                                                           GridSlot(row: 0, column: 2, span: 1), GridSlot(row: 1, column: 1, span: 2)])
        // What nothing fits into is taken by the tile above.
        #expect(pack([.small, .tall, .small, .wide]).prefix(3).allSatisfy { $0.rows == 2 })
    }

    /// Every sequence of up to five tiles of every size: they cover the grid without a hole or an overlap, in order, none
    /// smaller than it asked to be.
    @Test func everyCombinationOfSizesCoversTheGrid() {
        func sequences(_ length: Int) -> [[WidgetSize]] {
            length == 0 ? [[]] : sequences(length - 1).flatMap { prefix in WidgetSize.allCases.map { prefix + [$0] } }
        }
        for sizes in (1...5).flatMap(sequences) {
            let slots = GridPacking.pack(sizes.map(\.span))
            var cells: [Int] = []
            for (size, slot) in zip(sizes, slots) {
                #expect(slot.span >= size.span.columns && slot.rows >= size.span.rows, "\(sizes)")
                #expect(slot.column + slot.span <= 3, "\(sizes)")
                for row in slot.row...slot.lastRow { cells += (slot.column..<slot.column + slot.span).map { row * 3 + $0 } }
            }
            #expect(cells.sorted() == Array(0..<GridPacking.rowCount(slots) * 3), "\(sizes)")
            #expect(zip(slots, slots.dropFirst()).allSatisfy { ($0.row, $0.column) < ($1.row, $1.column) }, "\(sizes)")
        }
    }

    @Test func iconsAreFourToARowAndDoNotStretch() {
        let slots = GridPacking.pack(low([1, 1, 1, 1, 1]), in: .icons)
        #expect(slots.map(\.row) == [0, 0, 0, 0, 1])
        #expect(slots.allSatisfy { $0.span == 1 })
    }

    @Test func anAccessoryNeverCutsThroughATallTile() {
        // Beside a tall tile the accessory of the small one opens under both.
        let slots = GridPacking.pack([WidgetSize.small, .tall, .small, .medium].map(\.span))
        #expect(slots.map { GridPacking.accessoryRow(of: $0, in: slots) } == [1, 1, 1, 2])
        let staggered = GridPacking.pack([WidgetSize.tall, .medium, .tall, .small].map(\.span))
        for slot in staggered {
            let row = GridPacking.accessoryRow(of: slot, in: staggered)
            #expect(row >= slot.lastRow)
            #expect(!staggered.contains { $0.row <= row && $0.lastRow > row })
        }
    }

    @Test func aTallTileIsAsTallAsItsRowsAndTheSpaceBetween() {
        let geometry = GridGeometry(width: 336, tileHeight: 88)
        #expect(geometry.frame(of: GridSlot(row: 1, column: 0, span: 1, rows: 2)).height == 184)
        #expect(geometry.rowHeight(ofTile: 184, rows: 2) == 88)
    }
}

// MARK: - Readings

struct ReadingTests {
    private func runs(_ text: String) -> [String] {
        Reading.runs(of: text).map { $0.isFigure ? "[\($0.text)]" : $0.text }
    }

    @Test func figuresAreToldFromUnits() {
        #expect(runs("11,3 ГБ") == ["[11,3]", "ГБ"])
        #expect(runs("82\u{a0}%") == ["[82]", "%"])
        #expect(runs("28:14") == ["[28:14]"])
        #expect(runs("192.168.1.20") == ["[192.168.1.20]"])
        #expect(runs("1 ч 5 мин") == ["[1]", "ч", "[5]", "мин"])
        #expect(runs("1\u{a0}024 KB/s") == ["[1\u{a0}024]", "KB/s"])
        #expect(runs("-4.5°") == ["[-4.5]", "°"])
    }

    @Test func aShortWordCanLeadToAFigureWithAUnit() throws {
        #expect(try #require(Reading("36 min left")).lead == nil)
        #expect(try #require(Reading("Ещё 43 мин")).lead == "Ещё")
        let place = try #require(Reading("DE · 42 ms"))
        #expect(place.lead == "DE", "without the mark between them")
        #expect(place.runs.map(\.text) == ["42", "ms"])
    }

    @Test func aTextThatMeasuresNothingIsPlain() {
        for text in ["Connected", "Wi-Fi 6", "—", "  ", "", "A place with a long name 42 ms"] {
            #expect(Reading(text) == nil, "\(text)")
        }
    }

    @Test func onlyAnAddressIsLong() throws {
        #expect(try #require(Reading("192.168.1.20")).isLong)
        for text in ["28:14", "1 024 KB/s", "100%", "13.6 GB"] {
            #expect(try !#require(Reading(text)).isLong, "\(text)")
        }
    }

    @Test func aTileHasThreeDigitsAndAChangingOneKeepsThem() {
        let gigabyte: UInt64 = 1 << 30
        #expect(Reading.runs(of: Format.briefMemory(16 * gigabyte)).first?.text == "16")
        #expect(Reading.runs(of: Format.briefMemory(13 * gigabyte, isChanging: true)).first?.text.filter(\.isNumber) == "130")
        #expect(Reading.runs(of: Format.briefStorage(245_110_000_000)).first?.text == "245")
    }
}

// MARK: - Store

@MainActor
private final class DashboardFolder {
    let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyDashboard-\(UUID().uuidString)", directoryHint: .isDirectory)
    var file: URL { root.appending(path: "Dashboard.json") }

    func store(hasBattery: Bool = true) -> DashboardStore {
        DashboardStore(file: file, hasBattery: hasBattery)
    }

    func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func contents() throws -> String {
        try String(contentsOf: file, encoding: .utf8)
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)  // best effort: a temporary folder
    }
}

@MainActor
struct DashboardStoreTests {
    private func ids(_ store: DashboardStore) -> [String] {
        store.layout.widgets.map(\.id.rawValue)
    }

    @Test func standardLayoutDependsOnTheBattery() {
        let folder = DashboardFolder()
        #expect(ids(folder.store(hasBattery: true)) == ["cpu", "memory", "network", "battery", "storage"])
        #expect(ids(folder.store(hasBattery: false)) == ["cpu", "memory", "network", "storage"])
        #expect(folder.store().layout.widgets.first { $0.id == .builtIn(.cpu) }?.size == .large)
        #expect(folder.store().layout.showsDeviceLine)
        #expect(!folder.exists, "nothing is written before the user changes something")
    }

    @Test func changesAreSavedAndLoadedAgain() throws {
        let folder = DashboardFolder()
        let store = folder.store()
        store.add(.builtIn(.gpu))
        store.add(.mod("ping", widget: "latency"))
        store.setSize(.wide, of: .builtIn(.gpu))
        store.setStyle(.chart(.bar), of: .builtIn(.cpu))
        store.setStyle(.gauge(.level), of: .builtIn(.gpu))
        store.setFigures(.serif)
        store.setRateUnit(.bits, of: .builtIn(.network))
        store.move(.builtIn(.storage), to: 0)
        store.setShowsDeviceLine(false)
        let reloaded = folder.store()
        #expect(reloaded.layout == store.layout)
        #expect(ids(reloaded) == ["storage", "cpu", "memory", "network", "battery", "gpu", "mod:ping/latency"])
        #expect(!reloaded.layout.showsDeviceLine)
        #expect(reloaded.layout.figures == .serif)
        #expect(reloaded.layout.widgets.first { $0.id == .builtIn(.gpu) }?.gaugeStyle == .level)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.file)) as? [String: Any]
        #expect(saved?["version"] as? Int == DashboardStore.version)
    }

    @Test func addIsANoOpForAPlacedWidget() {
        let folder = DashboardFolder()
        let store = folder.store()
        store.setSize(.wide, of: .builtIn(.cpu))
        store.add(.builtIn(.cpu))
        #expect(ids(store) == ["cpu", "memory", "network", "battery", "storage"])
        #expect(store.layout.widgets[0].size == .wide)
        #expect(store.contains(.builtIn(.cpu)))
        #expect(!store.contains(.builtIn(.gpu)))
    }

    @Test func removingWidgets() {
        let folder = DashboardFolder()
        let store = folder.store()
        store.add(.mod("ping", widget: "a"))
        store.add(.mod("ping", widget: "b"))
        store.add(.mod("ping-pong", widget: "a"))
        store.add(.tile(ofMod: "ping"))
        store.remove(.builtIn(.memory))
        store.removeWidgets(ofMod: "ping")
        #expect(ids(store) == ["cpu", "network", "battery", "storage", "mod:ping-pong/a"])
        store.remove(.builtIn(.gpu))  // not placed: nothing happens
        #expect(ids(store).count == 5)
    }

    @Test func movingClampsAndKeepsHiddenEntriesInPlace() throws {
        let folder = DashboardFolder()
        try folder.write(#"{"version": 1, "showsDeviceLine": true, "widgets": [{"id": "cpu"}, {"id": "memory"}, {"id": "battery"}, {"id": "network"}, {"id": "storage"}]}"#)
        let store = folder.store()
        store.move(.builtIn(.cpu), to: 99)
        #expect(ids(store) == ["memory", "battery", "network", "storage", "cpu"])
        store.move(.builtIn(.cpu), to: -3)
        #expect(ids(store) == ["cpu", "memory", "battery", "network", "storage"])
        store.move(.builtIn(.gpu), to: 0)  // not placed
        #expect(ids(store).count == 5)

        // A widget of a mod that is not installed sits between memory and battery; the dashboard
        // shows the others and moves among them.
        store.add(.mod("gone", widget: "w"))
        store.move(.mod("gone", widget: "w"), to: 2)
        let shown: [WidgetID] = [.builtIn(.cpu), .builtIn(.memory), .builtIn(.battery), .builtIn(.network), .builtIn(.storage)]
        store.move(.builtIn(.cpu), toPosition: 2, among: shown)
        #expect(ids(store) == ["memory", "mod:gone/w", "battery", "cpu", "network", "storage"])
        store.move(.builtIn(.storage), toPosition: 0, among: [.builtIn(.memory), .builtIn(.battery), .builtIn(.cpu), .builtIn(.network), .builtIn(.storage)])
        #expect(ids(store) == ["storage", "memory", "mod:gone/w", "battery", "cpu", "network"])
        store.move(.builtIn(.storage), toPosition: 4, among: [.builtIn(.storage), .builtIn(.memory), .builtIn(.battery), .builtIn(.cpu), .builtIn(.network)])
        #expect(ids(store) == ["memory", "mod:gone/w", "battery", "cpu", "network", "storage"])
    }

    @Test func aTileFromElsewhereIsPutWhereItWasDropped() {
        let folder = DashboardFolder()
        let store = folder.store()
        let shown = store.layout.widgets.map(\.id)
        store.move(.tile(ofMod: "ping"), toPosition: 2, among: shown)
        #expect(ids(store) == ["cpu", "memory", "mod:ping", "network", "battery", "storage"])
        store.move(.tile(ofMod: "ping"), toPosition: 99, among: shown)
        #expect(ids(folder.store()) == ["cpu", "memory", "network", "battery", "storage", "mod:ping"])
    }

    @Test func aStyleForAllGaugesTakesTheirOwn() {
        let folder = DashboardFolder()
        let store = folder.store()
        store.setStyle(.gauge(.dial), of: .builtIn(.memory))
        store.setStyle(.chart(.line), of: .builtIn(.cpu))
        store.setGauges(.scale)
        #expect(store.layout.widgets.allSatisfy { $0.gaugeStyle == nil })
        #expect(store.layout.widgets[0].chartStyle == .line, "a chart is no gauge")
        func style(_ metric: SystemMetric) -> WidgetStyle? {
            let placed = store.layout.widgets.first { $0.id == .builtIn(metric) }!
            return WidgetInfo(id: placed.id, content: .metric(metric)).style(of: placed, gauges: store.layout.gauges)
        }
        #expect(style(.memory) == .gauge(.scale))
        #expect(style(.cpu) == .chart(.line))
        // The CPU's load is both: as a gauge it stays one until a chart is chosen again.
        store.setStyle(.gauge(.edge), of: .builtIn(.cpu))
        #expect(style(.cpu) == .gauge(.edge))
        store.setStyle(.chart(.bar), of: .builtIn(.cpu))
        #expect(style(.cpu) == .chart(.bar))
        // A style the widget has not is no choice.
        store.setStyle(.chart(.bar), of: .builtIn(.memory))
        #expect(style(.memory) == .gauge(.scale))
    }

    @Test func aFileOfTheLastVersionHasTheStandardLooks() throws {
        let folder = DashboardFolder()
        try folder.write(#"{"version": 1, "showsDeviceLine": true, "widgets": [{"id": "cpu", "chartStyle": "line"}, {"id": "memory"}]}"#)
        #expect(folder.store().layout == DashboardLayout(widgets: [PlacedWidget(id: .builtIn(.cpu), chartStyle: .line), PlacedWidget(id: .builtIn(.memory))]))
        // What a newer version added costs only itself.
        try folder.write(#"{"version": 1, "showsDeviceLine": true, "widgets": [{"id": "memory", "gaugeStyle": "hologram"}], "figures": "runes", "gauges": 7}"#)
        #expect(folder.store().layout == DashboardLayout(widgets: [PlacedWidget(id: .builtIn(.memory))]))
    }

    /// A Toolsy before the second standard look wrote its styles whether they were chosen or not.
    @Test func theFormerStandardLooksFollowTheNewOnes() throws {
        let folder = DashboardFolder()
        let file = { (styles: String) in #"{"version": 1, "showsDeviceLine": true, "widgets": [{"id": "cpu"}], \#(styles)}"# }
        let cpu = [PlacedWidget(id: .builtIn(.cpu))]
        try folder.write(file(#""figures": "wide", "gauges": "edge""#))
        #expect(folder.store().layout == DashboardLayout(widgets: cpu))
        // Any other was chosen.
        try folder.write(file(#""figures": "serif", "gauges": "scale""#))
        #expect(folder.store().layout == DashboardLayout(widgets: cpu, figures: .serif, gauges: .scale))
        // And so is one of them, once it is chosen among the new ones.
        let store = folder.store()
        store.setFigures(.wide)
        store.setGauges(.edge)
        #expect(folder.store().layout == DashboardLayout(widgets: cpu, figures: .wide, gauges: .edge))
    }

    // MARK: Pages and tools

    @Test func homeCanBeNamedButNotMovedOrRemoved() throws {
        let folder = DashboardFolder()
        let store = folder.store()
        store.setName("  Status  ", ofPage: DashboardPage.home)
        store.setSymbol("cpu", ofPage: DashboardPage.home)
        store.movePage(DashboardPage.home, to: 1)
        store.removePage(DashboardPage.home)
        #expect(store.current.name == "Status" && store.current.symbol == "cpu")
        #expect(store.layout.allPages.map(\.id) == [DashboardPage.home, DashboardPage.tools])
        #expect(folder.store().layout == store.layout)
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.file.path(percentEncoded: false))
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test func pagesStopAtSixAndNavigationFollowsTheirOrder() {
        let folder = DashboardFolder()
        let store = folder.store()
        for _ in 0..<8 { store.addPage() }
        #expect(store.layout.allPages.count == 6 && !store.canAddPage)
        #expect(store.neighbour(1) == nil)
        let last = store.page
        store.movePage(last, to: 0)
        #expect(store.neighbour(-1) == DashboardPage.home)
        #expect(store.neighbour(1) == DashboardPage.tools)
        store.show(page: DashboardPage.home)
        #expect(!store.advancing && store.neighbour(-1) == nil)
        store.show(page: last)
        #expect(store.advancing)
        store.reset()
        #expect(store.isHome && store.neighbour(1) == DashboardPage.tools)
    }

    @Test func returningFromAnotherTabKeepsThePageUntilOverviewIsReselected() {
        let folder = DashboardFolder()
        let store = folder.store()
        let panel = PanelState(announce: { _ in })
        store.show(page: DashboardPage.tools)
        panel.select(.mac)
        PanelTab.home.select(in: panel, dashboard: store, reduceMotion: true)
        #expect(panel.currentPage == .root && !store.isHome)
        PanelTab.home.select(in: panel, dashboard: store, reduceMotion: true)
        #expect(store.isHome)
        #expect(!folder.exists)
    }

    @Test func aFailedSaveLeavesTheEditVisibleAndCanBeRetried() throws {
        let folder = DashboardFolder()
        try FileManager.default.createDirectory(at: folder.file, withIntermediateDirectories: true)
        let store = folder.store()
        store.setName("Studio", ofPage: DashboardPage.tools)
        #expect(store.saveError != nil && store.layout.pages.first?.name == "Studio")
        try FileManager.default.removeItem(at: folder.file)
        store.save()
        #expect(store.saveError == nil)
        #expect(folder.store().layout == store.layout)
    }

    @Test func aDamagedPageListStillKeepsUnknownTiles() throws {
        let folder = DashboardFolder()
        try folder.write("""
        {"version":1,"showsDeviceLine":false,"widgets":[{"id":"cpu"}],"pages":[
            {"id":"home","widgets":[{"id":"future","size":"eight","chartStyle":"bubble","rateUnit":"new"}]},
            {"id":"a","widgets":[{"id":"cpu"}]},
            {"id":"a","widgets":[{"id":"tool:new:arg"}]}, {"id":"bad","widgets":false}, {"id":"b","widgets":[]}, {"id":"c","widgets":[]},
            {"id":"d","widgets":[]}, {"id":"e","widgets":[]}, {"id":"f","widgets":[{"id":"mod:later/widget"}]}
        ]}
        """)
        let store = folder.store()
        #expect(store.layout.allPages.count == 6)
        store.setShowsCondition(false)
        #expect(folder.store().layout.allWidgets.map(\.id.rawValue) == ["cpu", "future", "tool:new:arg", "mod:later/widget"])
    }

    @Test func droppingOnAnotherPagePreservesTheTileAndObeysTheChosenSlot() {
        let folder = DashboardFolder()
        let store = folder.store()
        let tile = WidgetID.tool(.sound)
        let widgets = store.widgets.map(\.id)
        let source = store.layout.page(containing: tile)
        #expect(source?.id == DashboardPage.tools)
        store.move(tile, toPosition: 1, among: widgets)
        #expect(store.widgets[1] == PlacedWidget(id: tile, size: .tall))
        #expect(store.layout[page: DashboardPage.tools].contains(where: { $0.id == tile }) == false)
        #expect(folder.store().layout == store.layout)
    }

    @Test func aModCanMoveDirectlyFromItsListIntoTheWindowsSelectedPage() {
        let folder = DashboardFolder()
        let store = folder.store()
        let panel = PanelState(announce: { _ in })
        panel.setExpanded(true)
        let tile = WidgetID.tile(ofMod: "timer")
        store.move(tile, toPage: "missing")
        #expect(!store.contains(tile))
        store.move(tile, toPage: DashboardPage.tools)
        store.show(page: DashboardPage.tools)
        store.customise(in: panel, selecting: tile)
        #expect(panel.currentPage == .widgets && store.isArranging && store.selection == tile)
        #expect(store.widgets.last?.id == tile)
        store.isEditing = false
        #expect(store.selection == nil)
        #expect(folder.store().layout == store.layout)
    }

    @Test func setsOnlyTakePlacedTilesWithConsent() {
        let folder = DashboardFolder()
        for set in DashboardSet.allCases {
            let store = folder.store()
            store.reset()
            store.setStyle(.chart(.bar), of: .builtIn(.cpu))
            let page = store.addPage()
            let before = store.layout
            store.apply(set, movingExisting: false)
            #expect(store.layout == before)
            store.apply(set, movingExisting: true)
            #expect(store.widgets.map(\.id) == set.tiles.map(\.id))
            #expect(store.widgets.map(\.size) == set.tiles.map(\.size))
            #expect(store.widgets.allSatisfy { store.layout.page(containing: $0.id)?.id == page })
            #expect(store.layout.allWidgets.count == Set(store.layout.allWidgets.map(\.id)).count)
            #expect(store.layout.allWidgets.first { $0.id == .builtIn(.cpu) }?.chartStyle == .bar)
            #expect(folder.store().layout == store.layout)
        }
    }

    @Test func changingAnArgumentKeepsTheSlotAndRefusesDuplicatesOnAnyPage() {
        let folder = DashboardFolder()
        let store = folder.store()
        let first = WidgetID.tool(.launch, "https://example.com/a:b")
        let second = WidgetID.tool(.launch, "https://example.com/new")
        store.add(first)
        store.setSize(.tall, of: first)
        store.add(.tool(.clock, "UTC"))
        store.show(page: DashboardPage.tools)
        store.add(second)
        store.show(page: DashboardPage.home)
        store.selection = first
        let before = store.layout
        #expect(!store.changeArgument(of: first, to: "https://example.com/new"))
        #expect(!store.changeArgument(of: first, to: ""))
        #expect(!store.changeArgument(of: .tool(.notes), to: "bad"))
        #expect(store.layout == before)
        #expect(store.changeArgument(of: first, to: "https://example.com/test"))
        let new = WidgetID.tool(.launch, "https://example.com/test")
        #expect(store.selection == new)
        #expect(store.widgets.dropLast().last == PlacedWidget(id: new, size: .tall))
        #expect(folder.store().layout == store.layout)
        store.move(new, toPage: DashboardPage.tools)
        #expect(store.selection == nil)
    }

    @Test func pageSwipeTurnsOnlyOnceAndIgnoresVerticalScrolling() {
        var swipe = PageSwipe()
        #expect(swipe.step(dx: -18, dy: 4, began: true) == nil)
        #expect(swipe.step(dx: -30, dy: 3, began: false) == 1)
        #expect(swipe.step(dx: -80, dy: 6, began: false) == nil)
        #expect(swipe.step(dx: 4, dy: 28, began: true) == nil)
        #expect(swipe.step(dx: 84, dy: 0, began: false) == nil)
        #expect(swipe.step(dx: 54, dy: -2, began: true) == -1)
    }

    @Test func catalogueMatchesNamesAndCategoriesIncludingChoices() {
        let cpu = WidgetInfo(id: .builtIn(.cpu), content: .metric(.cpu))
        #expect(TileCategory.mac.includes(cpu, query: "cPu"))
        #expect(!TileCategory.mods.includes(cpu, query: ""))
        let tool = WidgetInfo(id: .tool(.launch), content: .tool(Tool(kind: .launch)))
        #expect(TileCategory.actions.includes(tool, query: "launch"))
        #expect(!TileCategory.tools.includes(tool, query: ""))
        let toggle = WidgetInfo(id: .tool(.darkMode), content: .tool(Tool(kind: .darkMode)))
        #expect(TileCategory.switches.includes(toggle, query: "dark mode"))
        #expect(!TileCategory.all.includes(toggle, query: "mode speed"))
    }

    @Test func aDashboardWithoutPagesGetsThoseOfTheStandardOne() throws {
        let folder = DashboardFolder()
        try folder.write(#"{"version":1,"showsDeviceLine":true,"widgets":[{"id":"cpu"},{"id":"tool:lock"}]}"#)
        let store = folder.store()
        #expect(store.layout.pages.map(\.id) == [DashboardPage.tools])
        #expect(store.layout[page: DashboardPage.home].map(\.id) == [.builtIn(.cpu), .tool(.lock)])
        #expect(!store.layout.pages[0].widgets.contains { $0.id == .tool(.lock) }, "a tile is on one page only")
        store.removePage(DashboardPage.tools)
        #expect(folder.store().layout.pages.isEmpty, "the user wants none")
    }

    @Test func newWidgetsGoToThePageOnScreen() {
        let folder = DashboardFolder()
        let store = folder.store()
        let page = store.addPage()
        #expect(store.page == page && store.widgets.isEmpty)
        store.add(.builtIn(.gpu))
        store.move(.tool(.lock), toPosition: 0, among: [.builtIn(.gpu)])
        #expect(store.widgets.map(\.id) == [.tool(.lock), .builtIn(.gpu)])
        #expect(!store.layout[page: DashboardPage.tools].contains { $0.id == .tool(.lock) })
        store.add(.builtIn(.cpu))
        #expect(store.widgets.count == 2, "it is on the first page")
        store.setSize(.wide, of: .builtIn(.cpu))
        store.move(.builtIn(.cpu), toPage: page)
        #expect(store.widgets.last == PlacedWidget(id: .builtIn(.cpu), size: .wide))
        store.move(.builtIn(.cpu), toPage: "nowhere")
        #expect(store.contains(.builtIn(.cpu)))
        #expect(folder.store().layout == store.layout && folder.store().page == DashboardPage.home)
    }

    @Test func pagesAreNamedMovedAndRemoved() {
        let store = DashboardFolder().store()
        let page = store.addPage()
        store.setName("  Work ", ofPage: page)
        store.setSymbol("briefcase", ofPage: page)
        store.movePage(page, to: 0)
        #expect(store.layout.pages.map(\.id) == [page, DashboardPage.tools])
        #expect(store.layout.pages[0].name == "Work" && store.layout.pages[0].symbol == "briefcase")
        store.setName(" ", ofPage: page)
        #expect(store.layout.pages[0].name == nil)
        store.removePage(page)
        #expect(store.page == DashboardPage.home && store.layout.pages.map(\.id) == [DashboardPage.tools])
        store.show(page: page)
        #expect(store.page == DashboardPage.home, "it is gone")
    }

    @Test func aToolIsNamedByItsKindAndWhatWasChosenForIt() {
        for kind in ToolKind.allCases {
            let id = WidgetID.tool(kind, kind.needsArgument ? "https://example.com/a:b" : nil)
            #expect(id.tool == Tool(kind: kind, argument: kind.needsArgument ? "https://example.com/a:b" : nil))
            #expect(id.metric == nil && id.modTile == nil && id.modWidget == nil)
        }
        for id in ["tool", "tool:", "tool:unknown", "tool:clock", "tool:clock:", "tool:lock:now", "cpu", "mod:tool"] {
            #expect(WidgetID(rawValue: id).tool == nil, "\(id)")
        }
    }

    @Test func theLineOnTheConditionCanBeHidden() throws {
        let folder = DashboardFolder()
        let store = folder.store()
        #expect(store.layout.showsCondition)
        store.setShowsCondition(false)
        #expect(!folder.store().layout.showsCondition)
    }

    @Test func resetRestoresTheStandardLayout() {
        let folder = DashboardFolder()
        let store = folder.store(hasBattery: false)
        store.remove(.builtIn(.cpu))
        store.setShowsDeviceLine(false)
        store.reset()
        #expect(store.layout == .standard(hasBattery: false))
        #expect(folder.store(hasBattery: false).layout == .standard(hasBattery: false))
    }

    @Test func damagedFileFallsBackUntilTheUserChangesSomething() throws {
        let folder = DashboardFolder()
        for damaged in ["{not json", #"{"version": 1, "widgets": "cpu"}"#, #"{"version": 1, "showsDeviceLine": true, "widgets": [{"id": "cpu", "size": "huge"}]}"#, "[]"] {
            try folder.write(damaged)
            let store = folder.store()
            #expect(store.layout == .standard(hasBattery: true), "\(damaged)")
            #expect(try folder.contents() == damaged, "the file is left alone")
            store.add(.builtIn(.gpu))
            #expect(ids(folder.store()) == ["cpu", "memory", "network", "battery", "storage", "gpu"])
        }
    }

    @Test func newerFileIsNotOverwrittenUntilAChange() throws {
        let folder = DashboardFolder()
        let newer = #"{"version": 2, "showsDeviceLine": false, "widgets": [{"id": "cpu"}], "pages": 3}"#
        try folder.write(newer)
        let store = folder.store()
        #expect(store.layout == .standard(hasBattery: true))
        #expect(try folder.contents() == newer)
        store.setShowsDeviceLine(false)
        #expect(!folder.store().layout.showsDeviceLine)
    }

    @Test func unknownIdsAreKeptAndDuplicatesDropped() throws {
        let folder = DashboardFolder()
        try folder.write("""
        {"version": 1, "showsDeviceLine": true, "widgets": [
          {"id": "gpu", "size": "medium", "chartStyle": "bar"}, {"id": "mod:gone/w"}, {"id": "warp-drive"},
          {"id": "gpu", "size": "small"}, {"id": "cpu"}, {"id": "mod:gone/w"}
        ]}
        """)
        let store = folder.store()
        #expect(ids(store) == ["gpu", "mod:gone/w", "warp-drive", "cpu"])
        #expect(store.layout.widgets[0] == PlacedWidget(id: .builtIn(.gpu), size: .medium, chartStyle: .bar))
        store.remove(.builtIn(.cpu))
        #expect(ids(folder.store()) == ["gpu", "mod:gone/w", "warp-drive"])
    }
}

// MARK: - Availability

@MainActor
struct WidgetAvailabilityTests {
    @Test func metricsTheMacLacksAreNotOffered() {
        let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyWidgets-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }  // best effort: a temporary folder
        let directories = ToolsyDirectories(root: root)
        // Not started: no mods.
        let noMods = ModsModel(store: ModStore(directories: directories, privileged: SimulatedHelper(store: root.appending(path: "helper"))),
                               directories: directories, panel: PanelState(),
                               dashboard: DashboardStore(file: root.appending(path: "Dashboard.json"), hasBattery: false))
        let withoutBattery = Set(SystemMetric.allCases).subtracting([.battery])
        let offered = WidgetInfo.available(metrics: withoutBattery, mods: noMods).map(\.id)
        #expect(offered.filter { $0.tool == nil }
            == [.builtIn(.cpu), .builtIn(.memory), .builtIn(.network), .builtIn(.storage), .builtIn(.gpu), .builtIn(.disk)])
        #expect(offered.compactMap(\.tool?.kind) == ToolKind.allCases.filter { !$0.needsArgument }, "the others need a choice first")
        #expect(!DashboardLayout.standard(hasBattery: false).widgets.contains { $0.id == .builtIn(.battery) })
    }

    @Test func modWidgetsAreOfferedAndResolved() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyWidgets-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }  // best effort: a temporary folder
        let directories = ToolsyDirectories(root: root)
        let folder = directories.mods.appending(path: "ping", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
        {"schema": 1, "id": "ping", "name": "Ping", "version": "1", "icon": "bolt", "tint": "teal",
         "widgets": [
           {"id": "latency", "title": "Latency", "value": "{{ms}}", "size": "medium",
            "chart": {"series": [{"bind": "ms"}], "style": "bar"}},
           {"id": "loss", "value": "{{loss}}", "gauge": {"bind": "loss"}}
         ]}
        """.utf8).write(to: folder.appending(path: "mod.json"))
        let model = ModsModel(store: ModStore(directories: directories, privileged: SimulatedHelper(store: root.appending(path: "helper"))),
                              directories: directories, panel: PanelState(),
                              dashboard: DashboardStore(file: root.appending(path: "Dashboard.json"), hasBattery: false))
        model.start()
        await model.waitUntilStarted()
        #expect(model.store.loadProblems.isEmpty)

        let offered = WidgetInfo.available(metrics: [.cpu], mods: model)
        let expected: [WidgetID] = [.builtIn(.cpu), .mod("ping", widget: "latency"), .mod("ping", widget: "loss")]
        #expect(offered.map(\.id).filter { $0.tool == nil } == expected)

        let latency = try #require(WidgetInfo.resolve(.mod("ping", widget: "latency"), metrics: [], mods: model))
        #expect(latency.name == "Latency")
        #expect(latency.symbol == "bolt")
        #expect(latency.source == "Ping")
        #expect(latency.defaultSize == .medium)
        #expect(latency.styles.first == .chart(.bar))
        let loss = try #require(WidgetInfo.resolve(.mod("ping", widget: "loss"), metrics: [], mods: model))
        #expect(loss.name == "Ping", "without a title, the mod's name")
        #expect(loss.defaultSize == .small)
        #expect(loss.styles == WidgetStyle.gauges)

        #expect(WidgetInfo.resolve(.mod("ping", widget: "jitter"), metrics: [], mods: model) == nil)
        #expect(WidgetInfo.resolve(.mod("gone", widget: "latency"), metrics: [], mods: model) == nil)
        #expect(WidgetInfo.resolve(.builtIn(.battery), metrics: [.cpu], mods: model) == nil)
        #expect(WidgetInfo.resolve(WidgetID(rawValue: "warp-drive"), metrics: Set(SystemMetric.allCases), mods: model) == nil)
        await model.shutdown(within: .seconds(5))
    }
}

// MARK: - GPU and disk readings on this Mac

struct GPUAndDiskReadingTests {
    /// A virtual machine has no graphics hardware that would report anything.
    @Test(.disabled(if: isVirtualMachine)) func gpuUtilisationIsReported() throws {
        let reader = try #require(GPUReader(), "IOAccelerator publishes PerformanceStatistics on Apple silicon")
        let reading = try #require(reader.read())
        #expect((0...1).contains(reading.utilization))
        #expect(reading.renderer.map { (0...1).contains($0) } ?? true)
        #expect((reading.memoryInUse ?? 0) >= 0)
        #expect(reader.model?.isEmpty == false)
    }

    @Test func diskRatesNeedABaselineAndAreSane() async throws {
        let counters = DiskActivitySampler.readCounters()
        #expect(!counters.isEmpty, "the internal disk reports its statistics")
        #expect(counters.values.contains { $0.read > 0 }, "the system has read from its disk since startup")
        let sampler = DiskActivitySampler()
        #expect(sampler.sample() == nil)
        try await Task.sleep(for: .milliseconds(200))
        let activity = try #require(sampler.sample())
        #expect(activity.readRate >= 0 && activity.readRate < 20e9)
        #expect(activity.writeRate >= 0 && activity.writeRate < 20e9)
        #expect(activity.totalRead >= counters.values.map(\.read).reduce(0, +))
    }

    @Test func bitRatesUseDecimalBits() {
        #expect(Format.bitRate(150_000).contains(1.2.formatted(.number.precision(.fractionLength(1)))))
        #expect(Format.bitRate(0) != Format.rate(0))
    }

    /// The network widget's tile and its detail (which VoiceOver reads) both follow the user's choice.
    @Test func networkRatesFollowTheChosenUnit() {
        #expect(Format.rate(150_000, in: .bits) == Format.bitRate(150_000))
        #expect(Format.rate(150_000, in: .bytes) == Format.rate(150_000))
    }

    @Test func zeroIsWrittenAsADigit() {
        // ByteCountFormatter spells zero out in English ("Zero KB") unless told not to.
        let zero = 0.formatted()
        for text in [Format.memory(0), Format.storage(0), Format.rate(0), Format.bitRate(0)] {
            #expect(text.hasPrefix(zero), "\(text)")
        }
    }

    @Test func ratesAreNeverCountedInSingleBytes() {
        #expect(Format.rate(0) == Format.rate(300), "below half a kilobyte a second a rate reads as nothing")
        #expect(Format.rate(700) == Format.rate(1_000))
        #expect(Format.rate(1_000) != Format.rate(2_000))
    }

    @Test func nonFiniteNegativeAndExtremeRatesNeverTrap() {
        for value in [Double.nan, .infinity, -.infinity] {
            #expect(Format.rate(value) == "—")
            #expect(Format.bitRate(value) == "—")
            #expect(Format.rate(value, in: .bytes) == "—")
            #expect(Format.rate(value, in: .bits) == "—")
        }
        #expect(Format.rate(-500) == Format.rate(0))
        #expect(Format.bitRate(-500) == Format.bitRate(0))

        let cap = Double(Int64.max / 2)
        for extreme in [Double(Int64.max) * 10, Double.greatestFiniteMagnitude] {
            #expect(Format.rate(extreme) == Format.rate(cap))
            #expect(Format.bitRate(extreme) == Format.bitRate(cap))
        }
    }
}
