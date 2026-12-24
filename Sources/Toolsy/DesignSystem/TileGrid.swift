import SwiftUI

// MARK: Packing

/// A tile's place in the three-column grid.
nonisolated struct GridSlot: Equatable, Sendable {
    var row: Int
    var column: Int
    var span: Int
}

nonisolated enum GridPacking {
    static let columns = 3

    /// Places tiles that want `spans` columns, in order: a row takes tiles until the next one does not
    /// fit, and the last tile of a row that is not full stretches to its end, so the grid has no holes.
    static func pack(_ spans: [Int]) -> [GridSlot] {
        var slots: [GridSlot] = []
        var row = 0, column = 0
        func closeRow() {
            slots[slots.count - 1].span += columns - column
            row += 1
            column = 0
        }
        for wanted in spans {
            let span = min(max(wanted, 1), columns)
            if column + span > columns { closeRow() }
            slots.append(GridSlot(row: row, column: column, span: span))
            column += span
            if column == columns {
                row += 1
                column = 0
            }
        }
        if column > 0 { closeRow() }
        return slots
    }

    static func rowCount(_ slots: [GridSlot]) -> Int {
        slots.map(\.row).max().map { $0 + 1 } ?? 0
    }

    /// Where a dragged tile goes: the position in the order whose slot for it is under the pointer, or
    /// closest to it. It depends only on the pointer, so the tiles never flip back and forth while it rests.
    static func dropIndex(of dragged: Int, spans: [Int], at point: CGPoint, in geometry: GridGeometry) -> Int {
        var others = spans
        let span = others.remove(at: dragged)
        var best = (index: dragged, distance: CGFloat.infinity, centre: CGFloat.infinity)
        for index in 0...others.count {
            var order = others
            order.insert(span, at: index)
            let frame = geometry.frame(of: pack(order)[index])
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
    var spacing: CGFloat

    var columnWidth: CGFloat {
        max(0, (width - spacing * CGFloat(GridPacking.columns - 1)) / CGFloat(GridPacking.columns))
    }

    func width(ofSpan span: Int) -> CGFloat {
        columnWidth * CGFloat(span) + spacing * CGFloat(span - 1)
    }

    func frame(of slot: GridSlot) -> CGRect {
        CGRect(x: (columnWidth + spacing) * CGFloat(slot.column), y: (tileHeight + spacing) * CGFloat(slot.row),
               width: width(ofSpan: slot.span), height: tileHeight)
    }

    func height(rows: Int) -> CGFloat {
        rows > 0 ? tileHeight * CGFloat(rows) + spacing * CGFloat(rows - 1) : 0
    }
}

// MARK: The grid

/// The coordinate space of a grid's tiles. Not a static of the generic grid, whose type a geometry closure, which may run
/// on any thread, should not capture.
private nonisolated let tileGridSpace = "tile-grid"

/// Tiles in rows of three columns, packed by `GridPacking` with every row as tall as the tallest tile, and the
/// accessory of one tile (its details, or in edit mode its options) the full width of the grid under that tile's row:
/// the dashboard and the grid of mods.
///
/// In edit mode a tile that is pressed and moved floats above the grid at the pointer while the other tiles flow around
/// the place it would drop into, and `onMove` gets its id, its new position and the order it moved among; a click opens
/// or closes its accessory. Out of edit mode the tiles are shown as `tile` makes them, which opens an accessory itself.
struct TileGrid<Item: Identifiable, Tile: View, Accessory: View, Lifted: View, EditActions: View>: View {
    private let items: [Item]
    private let span: (Item) -> Int
    private let isEditing: Bool
    @Binding private var accessoryID: Item.ID?
    private let editHint: String
    private let onMove: (Item.ID, Int, [Item.ID]) -> Void
    private let tile: (Item, Int) -> Tile
    private let accessory: (Item) -> Accessory
    private let lifted: (Item, Int) -> Lifted
    private let editActions: (Item) -> EditActions

    /// `span` is the columns an item asks for; `tile` and `lifted` get the columns it has, which are more for the last
    /// tile of a row that is not full. `lifted` is what floats under the pointer, on glass, while a tile is dragged. In
    /// edit mode each tile is one accessibility element with `editHint`, the moves and `editActions`.
    init(_ items: [Item], span: @escaping (Item) -> Int, isEditing: Bool, accessoryID: Binding<Item.ID?>, editHint: String,
         onMove: @escaping (_ id: Item.ID, _ position: Int, _ among: [Item.ID]) -> Void,
         @ViewBuilder tile: @escaping (Item, _ columns: Int) -> Tile,
         @ViewBuilder accessory: @escaping (Item) -> Accessory,
         @ViewBuilder lifted: @escaping (Item, _ columns: Int) -> Lifted,
         @ViewBuilder editActions: @escaping (Item) -> EditActions) {
        self.items = items
        self.span = span
        self.isEditing = isEditing
        _accessoryID = accessoryID
        self.editHint = editHint
        self.onMove = onMove
        self.tile = tile
        self.accessory = accessory
        self.lifted = lifted
        self.editActions = editActions
    }

    /// A tile being dragged.
    private struct Drag {
        let id: Item.ID
        /// The items when the drag began, the columns each wants, and the columns the dragged one had.
        let order: [Item.ID]
        let spans: [Int]
        let token = UUID()
        let startIndex: Int
        let startColumns: Int
        /// Where in the tile it was grabbed.
        let grab: CGSize
        let geometry: GridGeometry
        /// The grid keeps the height of its tallest arrangement while the drag lasts, so the panel does not
        /// change size under the pointer.
        let reservedHeight: CGFloat
        var index: Int
        var isInside = true
        var isSettling = false

        /// The items in the order the drag would leave them.
        var currentOrder: [Item.ID] {
            var ids = order
            ids.insert(ids.remove(at: startIndex), at: index)
            return ids
        }

        /// Where the tile lands at `index`, in the grid's coordinates.
        func slotFrame(at index: Int) -> CGRect {
            var spans = spans
            spans.insert(spans.remove(at: startIndex), at: index)
            return geometry.frame(of: GridPacking.pack(spans)[index])
        }
    }

    @State private var drag: Drag?
    /// The floating tile's frame; changed without animation while it follows the pointer.
    @State private var floatingFrame: CGRect = .zero
    /// Frames of the tiles in edit mode, where a drag starts from.
    @State private var frames: [Item.ID: CGRect] = [:]
    @State private var width: CGFloat = 0
    @GestureState private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion


    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        let ordered = drag.map { drag in drag.currentOrder.compactMap { id in items.first { $0.id == id } } } ?? items
        let slots = GridPacking.pack(ordered.map(span))
        let accessoryRow = accessoryID.flatMap { id in ordered.firstIndex { $0.id == id } }.map { slots[$0].row }
        TileGridLayout(spacing: Metrics.tileSpacing) {
            ForEach(Array(zip(ordered, slots)), id: \.0.id) { item, slot in
                cell(item, columns: slot.span)
                    .layoutValue(key: GridPlacementKey.self, value: .tile(slot))
            }
            if let accessoryID, let accessoryRow, let item = ordered.first(where: { $0.id == accessoryID }) {
                accessory(item)
                    .id(accessoryID)
                    .layoutValue(key: GridPlacementKey.self, value: .accessory(belowRow: accessoryRow))
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.9, anchor: .top).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
        .frame(minHeight: drag?.reservedHeight ?? 0, alignment: .top)
        .coordinateSpace(.named(tileGridSpace))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .overlay(alignment: .topLeading) { floatingTile }
        .onChange(of: isDragging) { _, active in
            if !active { cancelDrag() }  // a drag that ended without onEnded, e.g. its tile went away
        }
        .onChange(of: isEditing) { drag = nil }
        .preference(key: TileGridDragKey.self, value: drag != nil)
    }

    // MARK: Tiles

    @ViewBuilder
    private func cell(_ item: Item, columns: Int) -> some View {
        if isEditing {
            let isDragged = drag?.id == item.id
            let shape = RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
            tile(item, columns)
                // While it is dragged, its place shows where it will land.
                .opacity(isDragged ? 0 : 1)
                .overlay {
                    if isDragged {
                        shape.strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    }
                }
                .contentShape(shape)
                // A press that moves drags the tile; one that does not opens or closes its accessory.
                .gesture(dragGesture(item).exclusively(before: TapGesture().onEnded { toggleAccessory(of: item) }))
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(tileGridSpace)) }) { frames[item.id] = $0 }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(accessoryID == item.id ? [.isButton, .isSelected] : .isButton)
                .accessibilityHint(editHint)
                .accessibilityAction { toggleAccessory(of: item) }
                .accessibilityAction(named: String(localized: "Move Earlier")) { move(item, by: -1) }
                .accessibilityAction(named: String(localized: "Move Later")) { move(item, by: 1) }
                .accessibilityActions { editActions(item) }
        } else {
            tile(item, columns)
        }
    }

    @ViewBuilder
    private var floatingTile: some View {
        if let drag, let item = items.first(where: { $0.id == drag.id }) {
            let shape = RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
            lifted(item, drag.startColumns)
                .frame(width: floatingFrame.width, height: floatingFrame.height, alignment: .topLeading)
                .panelGlass(radius: Metrics.tileRadius)
                .groupSurface(tint: nil)
                .clipShape(shape)
                .shadow(color: .black.opacity(drag.isSettling ? 0 : 0.25), radius: 14, y: 8)
                .scaleEffect(drag.isSettling || reduceMotion ? 1 : 1.04)
                .opacity(drag.isInside ? 1 : 0.55)
                .offset(x: floatingFrame.minX, y: floatingFrame.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Actions

    private func toggleAccessory(of item: Item) {
        withAnimation(motion) {
            accessoryID = accessoryID == item.id ? nil : item.id
        }
    }

    /// One place earlier or later among the items, for assistive technologies.
    private func move(_ item: Item, by offset: Int) {
        let ids = items.map(\.id)
        guard let index = ids.firstIndex(of: item.id) else { return }
        withAnimation(motion) {
            onMove(item.id, min(max(index + offset, 0), ids.count - 1), ids)
        }
    }

    // MARK: Dragging

    private func dragGesture(_ item: Item) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(tileGridSpace))
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in dragChanged(item, value) }
            .onEnded { _ in dragEnded() }
    }

    private func dragChanged(_ item: Item, _ value: DragGesture.Value) {
        if drag == nil {
            guard let frame = frames[item.id], let start = items.firstIndex(where: { $0.id == item.id }) else { return }
            let spans = items.map(span)
            let geometry = GridGeometry(width: width, tileHeight: frame.height, spacing: Metrics.tileSpacing)
            // The most rows any drop position would need.
            let rows = spans.indices.map { index in
                var order = spans
                order.insert(order.remove(at: start), at: index)
                return GridPacking.rowCount(GridPacking.pack(order))
            }.max() ?? 0
            drag = Drag(id: item.id, order: items.map(\.id), spans: spans, startIndex: start,
                        startColumns: GridPacking.pack(spans)[start].span,
                        grab: CGSize(width: value.startLocation.x - frame.minX, height: value.startLocation.y - frame.minY),
                        geometry: geometry, reservedHeight: max(geometry.height(rows: rows), frame.maxY), index: start)
            floatingFrame = frame
            withAnimation(motion) { accessoryID = nil }
        }
        guard var current = drag, !current.isSettling else { return }
        floatingFrame.origin = CGPoint(x: value.location.x - current.grab.width, y: value.location.y - current.grab.height)
        // Leaving the grid, the tile goes back to its place; dropped outside, nothing moves.
        let area = CGRect(x: 0, y: 0, width: width, height: current.reservedHeight).insetBy(dx: -16, dy: -16)
        current.isInside = area.contains(value.location)
        current.index = current.isInside
            ? GridPacking.dropIndex(of: current.startIndex, spans: current.spans, at: value.location, in: current.geometry)
            : current.startIndex
        if current.index != drag?.index || current.isInside != drag?.isInside {
            withAnimation(Motion.resolve(Motion.travel, reduceMotion: reduceMotion)) { drag = current }
        }
    }

    private func dragEnded() {
        guard var current = drag, !current.isSettling else { return }
        if !current.isInside { current.index = current.startIndex }
        current.isSettling = true
        if current.index != current.startIndex {
            onMove(current.id, current.index, current.order)
        }
        settle(current)
    }

    private func cancelDrag() {
        guard var current = drag, !current.isSettling else { return }
        current.index = current.startIndex
        current.isSettling = true
        settle(current)
    }

    /// The floating tile glides into its slot, then the tile in the grid takes over.
    private func settle(_ current: Drag) {
        let token = current.token
        let animation = Motion.resolve(Motion.travel, reduceMotion: reduceMotion)
        withAnimation(animation) { drag = current }
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            floatingFrame = current.slotFrame(at: current.index)
        } completion: {
            if drag?.token == token, drag?.isSettling == true { drag = nil }
        }
    }
}

/// Whether a tile of a `TileGrid` is being dragged. A page with two grids raises the one being dragged in above the
/// other, so the floating tile passes over the other grid rather than under it.
nonisolated struct TileGridDragKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

// MARK: Layout

private nonisolated enum GridPlacement: Equatable {
    case tile(GridSlot)
    /// A detail or the options of a tile, the full width of the grid under its row.
    case accessory(belowRow: Int)
}

private nonisolated struct GridPlacementKey: LayoutValueKey {
    static let defaultValue = GridPlacement.accessory(belowRow: 0)
}

/// Places tiles in the slots `GridPacking` gave them, all rows as tall as the tallest tile, and pushes
/// the rows under an accessory down to make room for it.
private nonisolated struct TileGridLayout: Layout {
    /// The frames of the last arrangement, so `placeSubviews` does not measure every tile again after `sizeThatFits`.
    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    let spacing: CGFloat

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
        var geometry = GridGeometry(width: width, tileHeight: 0, spacing: spacing)
        var rows = 0
        var accessory: (index: Int, row: Int, height: CGFloat)?
        for (index, placement) in placements.enumerated() {
            switch placement {
            case .tile(let slot):
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: geometry.width(ofSpan: slot.span), height: nil))
                geometry.tileHeight = max(geometry.tileHeight, size.height)
                rows = max(rows, slot.row + 1)
            case .accessory(let row):
                accessory = (index, row, subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            }
        }
        let extra = accessory.map { $0.height + spacing } ?? 0
        let frames = placements.map { placement -> CGRect in
            switch placement {
            case .tile(let slot):
                let frame = geometry.frame(of: slot)
                return accessory.map { slot.row > $0.row } == true ? frame.offsetBy(dx: 0, dy: extra) : frame
            case .accessory(let row):
                return CGRect(x: 0, y: geometry.height(rows: row + 1) + spacing, width: width, height: accessory?.height ?? 0)
            }
        }
        return (frames, geometry.height(rows: rows) + extra)
    }
}
