import AppKit
import SwiftUI

/// The grids of a page between which tiles are dragged, and the tile that is being dragged now.
///
/// A tile is known by its key, which is the same in every grid. The grids tell the board where they are and which tiles
/// they take; while one is dragged each reads from the board where it would land and makes room for it. The tile itself
/// floats above all of them, drawn as the grid it is over would show it.
@Observable
final class TileBoard {
    /// The coordinate space of the board (`tileBoard(_:)`), which scrolls with the page.
    nonisolated static let space = "tile-board"

    /// What the board knows of a grid.
    struct Grid {
        var geometry: GridGeometry
        var frame: CGRect
        /// The tiles in order, and what each asks for.
        var tiles: [(key: String, span: TileSpan)]
        /// What a tile would take in this grid; nil for one it does not take.
        var span: (String) -> TileSpan?
        /// The tile as this grid shows it.
        var face: (String, TileSpan) -> AnyView
        /// Puts the tile at a position among the others of the grid.
        var receive: (_ key: String, _ position: Int, _ among: [String]) -> Void
        /// A fixed target above the scrolling board, in window coordinates.
        var pinnedFrame: CGRect?
    }

    struct Target: Equatable {
        var grid: String
        var index: Int
    }

    struct Drag {
        let key: String
        let source: Target
        /// Where in the tile it was grabbed, in parts of its width and height.
        let grab: UnitPoint
        let token = UUID()
        var target: Target
        /// Over a grid that takes it; outside, it goes back where it came from.
        var isInside = true
        /// Let go, and on its way into its place.
        var isSettling = false
    }

    private(set) var drag: Drag?
    /// The floating tile's frame. It follows the pointer without animation.
    private(set) var floating: CGRect = .zero
    /// A grid keeps the greatest height it has had since the drag began, and so nothing moves away under the pointer.
    private(set) var reservedHeights: [String: CGFloat] = [:]
    /// How fast the page should scroll for a tile held at its edge, in points a second; down is positive.
    private(set) var scrollSpeed: CGFloat = 0

    @ObservationIgnored private var grids: [String: Grid] = [:]
    /// The view each grid is drawn by: one that goes away while another already shows the same grid takes nothing along.
    @ObservationIgnored private var owners: [String: UUID] = [:]
    /// The pointer and the board itself in the window's coordinates: a page that scrolls under a pointer at rest moves the
    /// board, not the pointer.
    @ObservationIgnored private var pointer: CGPoint = .zero
    @ObservationIgnored private var origin: CGPoint = .zero
    /// The visible part of the page, in the window's coordinates.
    @ObservationIgnored var viewport: CGRect = .zero
    @ObservationIgnored var reduceMotion = false

    // MARK: Grids

    func update(_ id: String, _ grid: Grid, by owner: UUID) {
        grids[id] = grid
        owners[id] = owner
    }

    func remove(_ id: String, by owner: UUID) {
        guard owners[id] == owner else { return }
        grids[id] = nil
        owners[id] = nil
    }

    func move(_ id: String, to frame: CGRect, by owner: UUID) {
        guard owners[id] == owner else { return }
        grids[id]?.frame = frame
    }

    func face(of key: String) -> AnyView? {
        guard let drag, let grid = grids[drag.target.grid] else { return nil }
        return grid.span(key).map { grid.face(key, $0) }
    }

    /// How the corners of the floating tile are rounded.
    var floatingCorner: CGFloat {
        drag.flatMap { grids[$0.target.grid]?.geometry.shape.corner } ?? Metrics.tileRadius
    }

    // MARK: Dragging

    /// Takes the tile at `index` of a grid up. `frame` is where it is and `location` where it was grabbed, both on the board.
    func lift(_ key: String, from id: String, at index: Int, frame: CGRect, location: CGPoint) {
        guard drag == nil, grids[id] != nil, frame.width > 0, frame.height > 0 else { return }
        let place = Target(grid: id, index: index)
        reservedHeights = grids.mapValues(\.frame.height)
        floating = frame
        drag = Drag(key: key, source: place,
                    grab: UnitPoint(x: (location.x - frame.minX) / frame.width, y: (location.y - frame.minY) / frame.height), target: place)
    }

    /// Follows the pointer to `location` on the board.
    func drag(to location: CGPoint) {
        pointer = CGPoint(x: location.x + origin.x, y: location.y + origin.y)
        follow()
    }

    /// The board moved in its window, as when the page scrolls.
    func boardMoved(to origin: CGPoint) {
        guard origin != self.origin else { return }
        self.origin = origin
        follow()
    }

    private func follow() {
        guard var current = drag, !current.isSettling else { return }
        let location = CGPoint(x: pointer.x - origin.x, y: pointer.y - origin.y)
        let pinned = grids.first { $0.value.pinnedFrame?.contains(pointer) == true }
        let place = pinned.map { Target(grid: $0.key, index: 0) } ?? Self.target(for: current.key, at: location, in: grids)
        current.isInside = place != nil
        current.target = place ?? current.source
        let hasMoved = current.target != drag?.target || current.isInside != drag?.isInside
        if hasMoved {
            if current.isInside { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            reserve(for: current)
            withAnimation(Motion.resolve(Motion.travel, reduceMotion: reduceMotion)) {
                drag = current
                floating.size = size(of: current)
            }
        }
        floating.origin = CGPoint(x: location.x - current.grab.x * floating.width, y: location.y - current.grab.y * floating.height)
        scrollSpeed = pinned == nil ? Self.scrollSpeed(at: pointer.y, in: viewport) : 0
    }

    /// Lets the tile go: it glides into its place, and the grid that has it now shows it there.
    func drop() {
        guard var current = drag, !current.isSettling else { return }
        if !current.isInside { current.target = current.source }
        if current.target != current.source, let grid = grids[current.target.grid] {
            grid.receive(current.key, current.target.index, grid.tiles.map(\.key).filter { $0 != current.key })
        }
        settle(current)
    }

    /// The tile goes back where it came from.
    func cancel() {
        guard var current = drag, !current.isSettling else { return }
        current.target = current.source
        settle(current)
    }

    private func settle(_ dropped: Drag) {
        var dropped = dropped
        dropped.isSettling = true
        scrollSpeed = 0
        let landing = landingFrame(of: dropped)
        let animation = Motion.resolve(Motion.travel, reduceMotion: reduceMotion)
        withAnimation(animation) { drag = dropped }
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            floating = landing
        } completion: { [weak self] in
            guard let self, self.drag?.token == dropped.token else { return }
            self.drag = nil
            withAnimation(Motion.resolve(Motion.gentle, reduceMotion: self.reduceMotion)) { self.reservedHeights = [:] }
        }
    }

    // MARK: Places

    /// How large the floating tile is over the grid it is over.
    private func size(of drag: Drag) -> CGSize {
        guard let grid = grids[drag.target.grid], let span = grid.span(drag.key) else { return floating.size }
        let columns = min(span.columns, grid.geometry.shape.columns)
        return CGSize(width: grid.geometry.width(ofSpan: columns), height: grid.geometry.height(rows: span.rows))
    }

    private func reserve(for drag: Drag) {
        guard let grid = grids[drag.target.grid] else { return }
        let slots = Self.slots(of: drag.key, at: drag.target.index, in: grid)
        let height = grid.geometry.height(rows: GridPacking.rowCount(slots.all))
        reservedHeights[drag.target.grid] = max(reservedHeights[drag.target.grid] ?? 0, height)
    }

    private func landingFrame(of drag: Drag) -> CGRect {
        guard let grid = grids[drag.target.grid] else { return floating }
        if let frame = grid.pinnedFrame { return frame.offsetBy(dx: -origin.x, dy: -origin.y) }
        let slot = Self.slots(of: drag.key, at: drag.target.index, in: grid).own
        return grid.geometry.frame(of: slot).offsetBy(dx: grid.frame.minX, dy: grid.frame.minY)
    }

    /// The slots of a grid with the tile at `index` among the others, and the tile's own.
    private static func slots(of key: String, at index: Int, in grid: Grid) -> (all: [GridSlot], own: GridSlot) {
        var spans = grid.tiles.filter { $0.key != key }.map(\.span)
        let index = min(max(index, 0), spans.count)
        spans.insert(grid.span(key) ?? TileSpan(columns: 1), at: index)
        let slots = GridPacking.pack(spans, in: grid.geometry.shape)
        return (slots, slots[index])
    }

    /// How far beside a grid the pointer may be for the tile still to go into it: about the title of the next list.
    nonisolated static let slack: CGFloat = 30

    /// The place in the closest grid that takes the tile; nil far from all of them.
    static func target(for key: String, at location: CGPoint, in grids: [String: Grid]) -> Target? {
        func distance(_ frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - location.x, 0, location.x - frame.maxX), max(frame.minY - location.y, 0, location.y - frame.maxY))
        }
        let near = grids.filter { $0.value.pinnedFrame == nil && $0.value.span(key) != nil && distance($0.value.frame) <= slack }
        guard let (id, grid) = near.min(by: { distance($0.value.frame) < distance($1.value.frame) }), let span = grid.span(key) else { return nil }
        let point = CGPoint(x: location.x - grid.frame.minX, y: location.y - grid.frame.minY)
        let others = grid.tiles.filter { $0.key != key }.map(\.span)
        return Target(grid: id, index: GridPacking.insertionIndex(of: span, among: others, at: point, in: grid.geometry))
    }

    /// Within a finger's width of the top or bottom of the page it scrolls, faster the closer the pointer is to the edge.
    nonisolated static func scrollSpeed(at y: CGFloat, in viewport: CGRect) -> CGFloat {
        let zone: CGFloat = 44, fastest: CGFloat = 640
        guard viewport.height > zone * 3 else { return 0 }
        if y < viewport.minY + zone { return -fastest * min((viewport.minY + zone - y) / zone, 1) }
        if y > viewport.maxY - zone { return fastest * min((y - viewport.maxY + zone) / zone, 1) }
        return 0
    }
}

extension View {
    /// Makes the view, the content of a scrolling page, the ground tiles are dragged over.
    func tileBoard(_ board: TileBoard) -> some View {
        modifier(TileBoardGround(board: board))
    }
}

private struct TileBoardGround: ViewModifier {
    let board: TileBoard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) { FloatingTile(board: board) }
            .coordinateSpace(.named(TileBoard.space))
            .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .global).origin }) { board.boardMoved(to: $0) }
            .onChange(of: reduceMotion, initial: true) { board.reduceMotion = reduceMotion }
            .environment(board)
    }
}

/// The tile under the pointer, lifted onto glass.
private struct FloatingTile: View {
    let board: TileBoard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let drag = board.drag, let face = board.face(of: drag.key) {
            let frame = board.floating, corner = board.floatingCorner
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            face
                .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                .panelGlass(radius: corner)
                .groupSurface(radius: corner)
                .clipShape(shape)
                .shadow(color: .black.opacity(drag.isSettling ? 0 : 0.28), radius: 16, y: 9)
                .scaleEffect(drag.isSettling || reduceMotion ? 1 : 1.04)
                .opacity(drag.isInside ? 1 : 0.55)
                .offset(x: frame.minX, y: frame.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.identity)
        }
    }
}
