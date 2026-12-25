import SwiftUI

// MARK: Packing

/// How many columns and rows of a grid a tile takes.
nonisolated struct TileSpan: Hashable, Sendable {
    var columns: Int
    var rows = 1
}

/// A tile's place in a grid.
nonisolated struct GridSlot: Equatable, Sendable {
    var row: Int
    var column: Int
    var span: Int
    var rows = 1

    var tileSpan: TileSpan { TileSpan(columns: span, rows: rows) }
    /// The last row the tile reaches.
    var lastRow: Int { row + rows - 1 }
}

/// How a grid is divided.
nonisolated struct GridShape: Equatable, Sendable {
    var columns: Int
    /// Tiles stretch over the places left free beside them, so the grid has no holes; or the grid ends where its items
    /// do.
    var fills: Bool
    /// Between two tiles.
    var spacing = Metrics.tileSpacing
    /// How the corners of a tile are rounded.
    var corner = Metrics.tileRadius
    /// How tall a row is while the grid has none to measure.
    var emptyRowHeight = Metrics.gridTileHeight

    /// The dashboard and the tiles of mods.
    static let tiles = GridShape(columns: 3, fills: true)
    /// The icons of mods.
    static let icons = GridShape(columns: 4, fills: false, emptyRowHeight: 86)
    /// The rows of a list.
    static let rows = GridShape(columns: 1, fills: true, spacing: 0, corner: 10, emptyRowHeight: 40)
}

nonisolated enum GridPacking {

    /// Places tiles in order, each at the first free place after the one before it, row by row: an order always reads
    /// from the top left to the bottom right. What a tile that does not fit leaves free, the tiles beside it stretch
    /// over, to the right as soon as a row is left and then down, if the grid's shape says so. Stretched only at the end,
    /// a tile could find that a later one had taken a part of what it needed, and a hole would stay.
    static func pack(_ spans: [TileSpan], in shape: GridShape = .tiles) -> [GridSlot] {
        let columns = shape.columns
        var taken: [[Bool]] = []
        func isFree(_ rows: Range<Int>, _ cells: Range<Int>) -> Bool {
            cells.upperBound <= columns && rows.allSatisfy { row in
                !taken.indices.contains(row) || cells.allSatisfy { !taken[row][$0] }
            }
        }
        func take(_ rows: Range<Int>, _ cells: Range<Int>) {
            while taken.count < rows.upperBound { taken.append(Array(repeating: false, count: columns)) }
            for row in rows { for cell in cells { taken[row][cell] = true } }
        }

        var slots: [GridSlot] = []
        func stretchToTheRight() {
            guard shape.fills else { return }
            for index in slots.indices {
                while case let slot = slots[index], case let next = slot.column + slot.span,
                      isFree(slot.row..<slot.row + slot.rows, next..<next + 1) {
                    take(slot.row..<slot.row + slot.rows, next..<next + 1)
                    slots[index].span += 1
                }
            }
        }

        var row = 0, column = 0
        for wanted in spans {
            let width = min(max(wanted.columns, 1), columns), height = max(wanted.rows, 1)
            while !isFree(row..<row + height, column..<column + width) {
                column += 1
                if column + width > columns {
                    stretchToTheRight()
                    (row, column) = (row + 1, 0)
                }
            }
            take(row..<row + height, column..<column + width)
            slots.append(GridSlot(row: row, column: column, span: width, rows: height))
            column += width
        }
        stretchToTheRight()
        guard shape.fills else { return slots }
        for index in slots.indices {
            while case let slot = slots[index], case let next = slot.row + slot.rows,
                  next < taken.count, isFree(next..<next + 1, slot.column..<slot.column + slot.span) {
                take(next..<next + 1, slot.column..<slot.column + slot.span)
                slots[index].rows += 1
            }
        }
        return slots
    }

    static func rowCount(_ slots: [GridSlot]) -> Int {
        slots.map(\.lastRow).max().map { $0 + 1 } ?? 0
    }

    /// The row an accessory of `slot` opens under: the tile's last one, or the first below it that no other tile
    /// reaches across, so that the accessory never cuts through a tall tile.
    static func accessoryRow(of slot: GridSlot, in slots: [GridSlot]) -> Int {
        var row = slot.lastRow
        while let across = slots.first(where: { $0.row <= row && $0.lastRow > row }) { row = across.lastRow }
        return row
    }

    /// Where a dragged tile goes among the others of a grid: the position in the order whose slot for it is under the
    /// pointer, or closest to it. It depends only on the pointer, so the tiles never flip back and forth while it rests.
    static func insertionIndex(of span: TileSpan, among others: [TileSpan], at point: CGPoint, in geometry: GridGeometry) -> Int {
        var best = (index: others.count, distance: CGFloat.infinity, centre: CGFloat.infinity)
        for index in 0...others.count {
            var order = others
            order.insert(span, at: index)
            let frame = geometry.frame(of: pack(order, in: geometry.shape)[index])
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            let distance = (dx * dx + dy * dy).squareRoot()
            let centre = hypot(frame.midX - point.x, frame.midY - point.y)
            if (distance, centre) < (best.distance, best.centre) {
                best = (index, distance, centre)
            }
        }
        return best.index
    }
}

/// Frames of grid slots for a grid of a given width whose rows are all `tileHeight` tall.
nonisolated struct GridGeometry: Equatable, Sendable {
    var width: CGFloat
    var tileHeight: CGFloat
    var shape = GridShape.tiles

    var spacing: CGFloat { shape.spacing }

    var columnWidth: CGFloat {
        let columns = shape.columns
        return max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    func width(ofSpan span: Int) -> CGFloat {
        columnWidth * CGFloat(span) + spacing * CGFloat(span - 1)
    }

    func frame(of slot: GridSlot) -> CGRect {
        CGRect(x: (columnWidth + spacing) * CGFloat(slot.column), y: (tileHeight + spacing) * CGFloat(slot.row),
               width: width(ofSpan: slot.span), height: height(rows: slot.rows))
    }

    func height(rows: Int) -> CGFloat {
        rows > 0 ? tileHeight * CGFloat(rows) + spacing * CGFloat(rows - 1) : 0
    }

    /// How tall a row has to be for a tile of `rows` rows to be `height` tall.
    func rowHeight(ofTile height: CGFloat, rows: Int) -> CGFloat {
        (height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
    }
}

// MARK: The grid

/// What a grid does with tiles that are dragged. A tile has one key wherever it is.
struct TileDragging<Item> {
    /// Names the grid on the board.
    let grid: String
    /// What the grid says while it has no tiles.
    let emptyHint: String
    let key: (Item) -> String
    /// What a tile takes in this grid, from here or from another; nil for one that cannot be here.
    let span: (String) -> TileSpan?
    /// The tile as this grid shows it, to float under the pointer.
    let face: (String, TileSpan) -> AnyView
    /// Puts a tile, from here or from another grid, at a position among the others.
    let receive: (_ key: String, _ position: Int, _ among: [String]) -> Void
}

/// Tiles in columns (three, unless told otherwise), packed by `GridPacking` with every row as tall as the tallest tile
/// needs, and the accessory of one tile (its details, or in edit mode its options) the full width of the grid under
/// that tile: the dashboard and the lists of mods.
///
/// In edit mode a tile that is pressed and moved floats above the page (`TileBoard`) while the others flow around the
/// place it would drop into, in this grid or in another one that takes it; a click opens or closes its accessory. Out of
/// edit mode the tiles are shown as `tile` makes them, which opens an accessory itself.
struct TileGrid<Item: Identifiable, Tile: View, Accessory: View, EditActions: View>: View {
    private let items: [Item]
    private let shape: GridShape
    private let span: (Item) -> TileSpan
    private let isEditing: Bool
    @Binding private var accessoryID: Item.ID?
    private let editHint: String
    private let dragging: TileDragging<Item>
    private let tile: (Item, TileSpan) -> Tile
    private let accessory: (Item) -> Accessory
    private let editActions: (Item) -> EditActions

    /// `span` is what an item asks for; `tile` gets what it has, which is more for a tile that stretches over a place left
    /// free. In edit mode each tile is one accessibility element with `editHint`, the moves and `editActions`.
    init(_ items: [Item], shape: GridShape = .tiles, span: @escaping (Item) -> TileSpan, isEditing: Bool,
         accessoryID: Binding<Item.ID?>, editHint: String, dragging: TileDragging<Item>,
         @ViewBuilder tile: @escaping (Item, _ span: TileSpan) -> Tile,
         @ViewBuilder accessory: @escaping (Item) -> Accessory,
         @ViewBuilder editActions: @escaping (Item) -> EditActions) {
        self.items = items
        self.shape = shape
        self.span = span
        self.isEditing = isEditing
        _accessoryID = accessoryID
        self.editHint = editHint
        self.dragging = dragging
        self.tile = tile
        self.accessory = accessory
        self.editActions = editActions
    }

    /// What stands in the grid while a tile is dragged.
    private enum Entry: Identifiable {
        case item(Item, key: String, Presence)
        /// The place a tile of another grid would take.
        case guest(key: String, span: TileSpan)

        var id: String {
            switch self {
            case .item(_, let key, _), .guest(let key, _): key
            }
        }
    }

    private enum Presence {
        case resting
        /// Under the pointer; its place in the grid shows where it will land.
        case dragged
        /// Over another grid. It stays the same view, for the drag belongs to it, but has no place on the page.
        case away
    }

    /// Frames of the tiles on the board in edit mode, where a drag starts from.
    @State private var frames: [String: CGRect] = [:]
    @State private var frame: CGRect = .zero
    @State private var owner = UUID()
    @GestureState private var isDragging = false
    @Environment(TileBoard.self) private var board: TileBoard?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    private var entries: [Entry] {
        guard isEditing, let drag = board?.drag else {
            return items.map { .item($0, key: dragging.key($0), .resting) }
        }
        // Let go, the tile is already where it belongs, and hidden until the floating one has arrived there.
        guard !drag.isSettling else {
            return items.map { .item($0, key: dragging.key($0), dragging.key($0) == drag.key ? .dragged : .resting) }
        }
        var entries = items.filter { dragging.key($0) != drag.key }.map { Entry.item($0, key: dragging.key($0), .resting) }
        let own = items.first { dragging.key($0) == drag.key }
        if drag.target.grid == dragging.grid {
            let index = min(max(drag.target.index, 0), entries.count)
            if let own {
                entries.insert(.item(own, key: drag.key, .dragged), at: index)
            } else if let span = dragging.span(drag.key) {
                entries.insert(.guest(key: drag.key, span: span), at: index)
            }
        } else if let own {
            entries.append(.item(own, key: drag.key, .away))
        }
        return entries
    }

    var body: some View {
        let entries = entries
        let placed = entries.filter { if case .item(_, _, .away) = $0 { false } else { true } }
        let slots = GridPacking.pack(placed.map(span(of:)), in: shape)
        let accessoryRow = accessoryID.flatMap { id in placed.firstIndex { item(of: $0)?.id == id } }
            .map { GridPacking.accessoryRow(of: slots[$0], in: slots) }
        let places = Dictionary(zip(placed.map(\.id), slots), uniquingKeysWith: { first, _ in first })
        TileGridLayout(shape: shape) {
            ForEach(entries) { entry in
                let slot = places[entry.id]
                cell(entry, slot: slot)
                    .layoutValue(key: GridPlacementKey.self, value: slot.map(GridPlacement.tile) ?? .away)
            }
            if let accessoryID, let accessoryRow, let item = items.first(where: { $0.id == accessoryID }) {
                accessory(item)
                    .id(accessoryID)
                    .layoutValue(key: GridPlacementKey.self, value: .accessory(belowRow: accessoryRow))
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.9, anchor: .top).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
        .frame(minHeight: isEditing ? max(board?.reservedHeights[dragging.grid] ?? 0, items.isEmpty ? shape.emptyRowHeight : 0) : nil,
               alignment: .top)
        .background { if isEditing, entries.isEmpty { emptyPlace } }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(TileBoard.space)) }) { new in
            frame = new
            board?.move(dragging.grid, to: new, by: owner)
        }
        .onChange(of: boardState, initial: true) { _, state in
            if state.isEditing { board?.update(dragging.grid, boardGrid, by: owner) } else { board?.remove(dragging.grid, by: owner) }
        }
        .onDisappear { board?.remove(dragging.grid, by: owner) }
        .onChange(of: isDragging) { _, active in
            // A drag that ended without onEnded, as when its tile went away.
            if !active, board?.drag?.source.grid == dragging.grid { board?.cancel() }
        }
        .onChange(of: board?.drag == nil) { _, isAtRest in
            if isEditing, !isAtRest, accessoryID != nil { withAnimation(motion) { accessoryID = nil } }
        }
    }

    private func span(of entry: Entry) -> TileSpan {
        switch entry {
        case .item(let item, _, _): span(item)
        case .guest(_, let span): span
        }
    }

    private func item(of entry: Entry) -> Item? {
        switch entry {
        case .item(let item, _, _): item
        case .guest: nil
        }
    }

    // MARK: The board

    /// What the board has to be told when it changes.
    private struct BoardState: Equatable {
        var isEditing: Bool
        var keys: [String]
        var spans: [TileSpan]
        var shape: GridShape
        var rowHeight: CGFloat
        var width: CGFloat
    }

    private var boardState: BoardState {
        BoardState(isEditing: isEditing, keys: items.map(dragging.key), spans: items.map(span), shape: shape, rowHeight: rowHeight,
                   width: frame.width)
    }

    /// How tall the rows are now, read off any tile.
    private var rowHeight: CGFloat {
        let slots = GridPacking.pack(items.map(span), in: shape)
        let geometry = GridGeometry(width: frame.width, tileHeight: 0, shape: shape)
        return zip(items, slots).lazy.compactMap { item, slot in
            frames[dragging.key(item)].map { geometry.rowHeight(ofTile: $0.height, rows: slot.rows).rounded() }
        }.first { $0 > 0 } ?? shape.emptyRowHeight
    }

    private var boardGrid: TileBoard.Grid {
        TileBoard.Grid(geometry: GridGeometry(width: frame.width, tileHeight: rowHeight, shape: shape), frame: frame,
                       tiles: items.map { (dragging.key($0), span($0)) }, span: dragging.span, face: dragging.face, receive: dragging.receive)
    }

    // MARK: Tiles

    @ViewBuilder
    private func cell(_ entry: Entry, slot: GridSlot?) -> some View {
        switch entry {
        case .item(let item, let key, let presence):
            if isEditing {
                editable(item, key: key, span: slot?.tileSpan ?? span(item), presence: presence)
            } else {
                tile(item, slot?.tileSpan ?? span(item))
            }
        case .guest(_, let span):
            landing
                .frame(minHeight: GridGeometry(width: frame.width, tileHeight: rowHeight, shape: shape).height(rows: span.rows))
        }
    }

    /// Where tiles go while there are none.
    private var emptyPlace: some View {
        Text(dragging.emptyHint)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
    }

    /// Where the tile that is dragged will land.
    private var landing: some View {
        RoundedRectangle(cornerRadius: shape.corner, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            .background(Color.accentColor.opacity(0.07), in: .rect(cornerRadius: shape.corner, style: .continuous))
    }

    private func editable(_ item: Item, key: String, span: TileSpan, presence: Presence) -> some View {
        tile(item, span)
            .opacity(presence == .resting ? 1 : 0)
            .overlay { if presence == .dragged { landing } }
            .contentShape(RoundedRectangle(cornerRadius: shape.corner, style: .continuous))
            // A press that moves drags the tile; one that does not opens or closes its accessory.
            .gesture(dragGesture(item, key: key).exclusively(before: TapGesture().onEnded { toggleAccessory(of: item) }))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(TileBoard.space)) }) { frames[key] = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(accessoryID == item.id ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(editHint)
            .accessibilityAction { toggleAccessory(of: item) }
            .accessibilityAction(named: String(localized: "Move Earlier")) { move(item, by: -1) }
            .accessibilityAction(named: String(localized: "Move Later")) { move(item, by: 1) }
            .accessibilityActions { editActions(item) }
    }

    // MARK: Actions

    private func toggleAccessory(of item: Item) {
        withAnimation(motion) {
            accessoryID = accessoryID == item.id ? nil : item.id
        }
    }

    /// One place earlier or later among the items, for assistive technologies.
    private func move(_ item: Item, by offset: Int) {
        let keys = items.map(dragging.key), key = dragging.key(item)
        guard let index = keys.firstIndex(of: key) else { return }
        withAnimation(motion) {
            dragging.receive(key, min(max(index + offset, 0), keys.count - 1), keys.filter { $0 != key })
        }
    }

    private func dragGesture(_ item: Item, key: String) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(TileBoard.space))
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in
                guard let board else { return }
                if board.drag == nil {
                    guard let frame = frames[key], let index = items.firstIndex(where: { dragging.key($0) == key }) else { return }
                    board.lift(key, from: dragging.grid, at: index, frame: frame, location: value.startLocation)
                }
                board.drag(to: value.location)
            }
            .onEnded { _ in board?.drop() }
    }
}

// MARK: Layout

private nonisolated enum GridPlacement: Equatable {
    case tile(GridSlot)
    /// A detail or the options of a tile, the full width of the grid under its row.
    case accessory(belowRow: Int)
    /// Nowhere: a tile that is dragged over another grid.
    case away
}

private nonisolated struct GridPlacementKey: LayoutValueKey {
    static let defaultValue = GridPlacement.accessory(belowRow: 0)
}

/// Places tiles in the slots `GridPacking` gave them, all rows as tall as the tallest tile needs, and pushes
/// the rows under an accessory down to make room for it.
private nonisolated struct TileGridLayout: Layout {
    /// The frames of the last arrangement, so `placeSubviews` does not measure every tile again after `sizeThatFits`.
    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    let shape: GridShape

    private var spacing: CGFloat { shape.spacing }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.width = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 0  // the page always offers the grid its width
        return CGSize(width: width, height: arranged(width: width, subviews: subviews, cache: &cache).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (subview, frame) in zip(subviews, arranged(width: bounds.width, subviews: subviews, cache: &cache).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arranged(width: CGFloat, subviews: Subviews, cache: inout Cache) -> (frames: [CGRect], height: CGFloat) {
        if cache.width == width, cache.frames.count == subviews.count {
            return (cache.frames, cache.height)
        }
        let result = arrange(width: width, subviews: subviews)
        cache = Cache(width: width, frames: result.frames, height: result.height)
        return result
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let placements = subviews.map { $0[GridPlacementKey.self] }
        var geometry = GridGeometry(width: width, tileHeight: 0, shape: shape)
        var rows = 0
        var accessory: (index: Int, row: Int, height: CGFloat)?
        for (index, placement) in placements.enumerated() {
            switch placement {
            case .tile(let slot):
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: geometry.width(ofSpan: slot.span), height: nil))
                geometry.tileHeight = max(geometry.tileHeight, geometry.rowHeight(ofTile: size.height, rows: slot.rows))
                rows = max(rows, slot.lastRow + 1)
            case .accessory(let row):
                accessory = (index, row, subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            case .away: break
            }
        }
        if rows > 0, geometry.tileHeight == 0 { geometry.tileHeight = shape.emptyRowHeight }
        let extra = accessory.map { $0.height + spacing } ?? 0
        let frames = placements.map { placement -> CGRect in
            switch placement {
            case .tile(let slot):
                let frame = geometry.frame(of: slot)
                return accessory.map { slot.row > $0.row } == true ? frame.offsetBy(dx: 0, dy: extra) : frame
            case .accessory(let row):
                return CGRect(x: 0, y: geometry.height(rows: row + 1) + spacing, width: width, height: accessory?.height ?? 0)
            case .away:
                return CGRect(x: 0, y: 0, width: geometry.columnWidth, height: max(geometry.tileHeight, shape.emptyRowHeight))
            }
        }
        return (frames, geometry.height(rows: rows) + extra)
    }
}
