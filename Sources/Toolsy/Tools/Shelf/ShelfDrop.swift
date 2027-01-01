import SwiftUI
import UniformTypeIdentifiers

/// A promise receiver is available only during the native drag. Asking for a file URL later loses promises
/// from Mail and the original picture of a link dragged from a browser.
struct ShelfDrop: NSViewRepresentable {
    let shelf: ShelfModel
    var filesOnly = false
    var enabled = true
    var targeted: (Bool) -> Void
    var files: ([URL]) -> Bool
    var showShelf: () -> Void = {}

    static func menuBar(_ shelf: ShelfModel, view: StatusItemDropView, show: @escaping () -> Void) -> Self {
        Self(shelf: shelf, targeted: view.onTargetChange, files: { [weak view] urls in
            view?.onDrop(urls)
            return true
        }, showShelf: show)
    }

    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .png, .tiff] + [UTType.jpeg, .heic, .gif, .webP].map {
        NSPasteboard.PasteboardType($0.identifier)
    } + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    func accepts(_ sender: any NSDraggingInfo) -> Bool {
        guard enabled, !shelf.isSimulated, shelf.drag == nil, !(sender.draggingSource is ShelfDrag) else { return false }
        return sender.draggingPasteboard.availableType(from: filesOnly ? [.fileURL] : Self.types) != nil
    }

    func receive(_ sender: any NSDraggingInfo) -> Bool {
        guard accepts(sender) else { return false }
        let board = sender.draggingPasteboard
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty { return files(urls) }
        guard !filesOnly else { return false }
        if let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !promises.isEmpty {
            shelf.receive(promises)
            showShelf()
            return true
        }
        var accepted = false
        for part in board.pasteboardItems ?? [] {
            if let type = part.types.first(where: { UTType($0.rawValue)?.conforms(to: .image) == true }),
               let data = part.data(forType: type), let ext = UTType(type.rawValue)?.preferredFilenameExtension {
                shelf.add(data, named: String(localized: "Picture") + "." + ext)
            } else if let link = part.string(forType: .URL), let url = URL(string: link),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                do {
                    let data = try PropertyListSerialization.data(fromPropertyList: ["URL": link], format: .xml, options: 0)
                    shelf.add(data, named: (url.host() ?? String(localized: "Link")) + ".webloc")
                } catch { shelf.error = error.localizedDescription }
            } else if let text = part.string(forType: .string) ?? part.string(forType: .URL) {
                shelf.add(Data(text.utf8), named: String(localized: "Text") + ".txt")
            } else { continue }
            accepted = true
        }
        if accepted { showShelf() }
        return accepted
    }

    func makeNSView(context: Context) -> Receiver { Receiver() }
    func updateNSView(_ view: Receiver, context: Context) {
        view.drop = self
        let types: [NSPasteboard.PasteboardType] = shelf.isSimulated ? [] : (filesOnly ? [.fileURL] : Self.types)
        if view.registeredDraggedTypes != types { view.registerForDraggedTypes(types) }
    }

    final class Receiver: NSView {
        var drop: ShelfDrop?
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            let accepts = drop?.accepts(sender) == true
            drop?.targeted(accepts)
            return accepts ? .copy : []
        }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) { drop?.targeted(false) }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            drop?.targeted(false)
            return drop?.receive(sender) == true
        }
    }
}

extension ShelfModel {
    func receive(_ promises: [NSFilePromiseReceiver]) {
        guard !isSimulated else { return }
        do {
            try files.prepareFolder()
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            // Every receiver of one drag must name the same folder.
            let destination = files.folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try ToolFile.directory(destination)
            for promise in promises {
                let id = UUID()
                promised.insert(id)
                promise.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: queue) { [weak self] url, error in
                    do {
                        if let error { throw error }
                        guard url.standardizedFileURL.deletingLastPathComponent().path == destination.standardizedFileURL.path,
                              try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                            throw CocoaError(.fileWriteNoPermission)
                        }
                        let directory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                        try FileManager.default.setAttributes([.posixPermissions: directory ? 0o700 : 0o600], ofItemAtPath: url.path)
                        Task { @MainActor in
                            self?.add([url])
                            self?.promised.remove(id)
                        }
                    } catch {
                        let message = error.localizedDescription
                        Task { @MainActor in
                            self?.error = message
                            self?.promised.remove(id)
                        }
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}
