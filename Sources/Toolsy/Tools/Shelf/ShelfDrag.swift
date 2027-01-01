import SwiftUI

/// One native session, with a separate file URL for each item. Finder can accept the entire selection at once.
final class ShelfDrag: NSObject, NSDraggingSource {
    private weak var shelf: ShelfModel?
    private let ids: Set<UUID>

    init(shelf: ShelfModel, items: [ShelfItem]) {
        self.shelf = shelf
        ids = Set(items.map(\.id))
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        shelf?.finishedDrag(ids, accepted: !operation.isEmpty)
    }
}

extension View {
    func shelfDrag(_ shelf: ShelfModel, items: @escaping () -> [ShelfItem]) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 5).onChanged { _ in
            guard !shelf.isSimulated, shelf.drag == nil, let event = NSApp.currentEvent,
                  event.type == .leftMouseDragged, let view = event.window?.contentView else { return }
            let selection = items()
            guard !selection.isEmpty, !selection.contains(where: \.missing), let urls = try? shelf.locate(selection) else { return }
            let start = view.convert(event.locationInWindow, from: nil)
            let writers = urls.map { url in
                let writer = NSDraggingItem(pasteboardWriter: url as NSURL)
                let image = NSWorkspace.shared.icon(forFile: url.path)
                writer.setDraggingFrame(NSRect(x: start.x - 18, y: start.y - 18, width: 36, height: 36), contents: image)
                return writer
            }
            let drag = ShelfDrag(shelf: shelf, items: selection)
            shelf.drag = drag
            shelf.panel.isDropTargeted = false
            view.beginDraggingSession(with: writers, event: event, source: drag).draggingFormation = .stack
        })
    }
}
