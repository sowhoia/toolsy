import Darwin
import Foundation
import Observation
import System

/// A debug build has no route to the user's Trash, even when it was started without a data root.
nonisolated struct CleanUpDisk: Sendable {
    let home: CleanUpHome
    let simulated: Bool

    init?(home url: URL, isSimulated: Bool) {
        if isSimulated {
            // LaunchOptions standardizes /private/tmp to /tmp. Keep the kernel spelling for O_NOFOLLOW_ANY, but
            // compare the standardized URL too. A link in the stand (including Home itself) must still be refused.
            guard let scratch = CleanUpHome(scratch: url),
                  scratch.path == url.path || URL(filePath: scratch.path, directoryHint: .isDirectory).standardizedFileURL.path == url.path
            else { return nil }
            home = scratch
        } else {
            #if DEBUG
            return nil
            #else
            guard let user = CleanUpHome.user else { return nil }
            home = user
            #endif
        }
        simulated = isSimulated
    }

    func display(_ path: String) -> String {
        path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }

    /// Comparing only with an immediate parent misses a volume mounted at the root of a search.
    func checkVolume(_ device: dev_t, at path: String) throws {
        let root: OpenFolder
        if path.utf8.starts(with: (home.path + "/").utf8) {
            root = try home.open()
        } else if !simulated && (path == "/Applications" || path.hasPrefix("/Applications/")) {
            // /Applications is a firmlink to the Data volume.
            root = try OpenFolder("/System/Volumes/Data", in: AT_FDCWD)
        } else {
            throw CleanUpRefusal.changed
        }
        guard device == root.identity.device else { throw CleanUpRefusal.otherVolume }
    }

    /// Hold onto both identities across the review and confirmation, including for an undo. Opening the parent rejects
    /// links at every level. Neither moving nor restoring a file should follow one that appeared since the scan.
    struct Item: Hashable, Identifiable, Sendable {
        let path: String
        let identity: FileIdentity
        let parent: FileIdentity
        let isFolder: Bool
        var id: String { path }
        var url: URL { URL(filePath: path, directoryHint: isFolder ? .isDirectory : .notDirectory) }
        var name: String { url.lastPathComponent }

        init(_ path: String) throws {
            guard path.hasPrefix("/"), let slash = path.utf8.lastIndex(of: 47),
                  let relative = CleanUpPath(names: path.dropFirst().components(separatedBy: "/")) else { throw CleanUpRefusal.changed }
            let folder = try OpenFolder(String(decoding: path.utf8[..<slash], as: UTF8.self), in: AT_FDCWD)
            let info = try folder.info(of: relative.name)
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG, info.st_dev == folder.identity.device,
                  info.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED) == 0 else { throw CleanUpRefusal.changed }
            self.path = path
            identity = FileIdentity(info)
            parent = folder.identity
            isFolder = kind == S_IFDIR
        }

        func checkedParent() throws -> OpenFolder {
            let folder = try OpenFolder(url.deletingLastPathComponent().path, in: AT_FDCWD)
            guard folder.identity == parent else { throw CleanUpRefusal.changed }
            return folder
        }

        func isCurrent() -> Bool { (try? Item(path)) == self }
    }

    struct Move: Sendable {
        let original: Item
        let destination: URL

        init(original: Item, destination: URL) throws {
            self.original = original
            self.destination = destination
            let name = destination.lastPathComponent
            guard CleanUpPath(names: [name]) != nil else { throw CleanUpRefusal.changed }
            let trash: OpenFolder, moved: FileIdentity
            do {
                trash = try OpenFolder(destination.deletingLastPathComponent().path, in: AT_FDCWD)
                moved = FileIdentity(try trash.info(of: name))
            } catch {
                guard error == .permissionDenied || error == .notPermitted else { throw error }
                // macOS may allow moving to the Trash but deny reading it. Undo still requires an identity check.
                return
            }
            guard moved != original.identity else { return }
            // A path-based move may have picked up a replacement. Return even a substituted symlink as-is.
            do {
                try CleanUpDisk.rename(moved, named: name, from: trash, into: original.checkedParent(), as: original.name)
            } catch {
                throw MoveError.replacementInTrash
            }
            throw CleanUpRefusal.changed
        }
    }

    enum MoveError: Error { case replacementInTrash }

    func failure(_ path: String, _ error: Error) -> String {
        guard error is MoveError else { return display(path) }
        return display(path) + ": " + String(localized: "The item changed during the move. Check the Trash for its replacement.")
    }

    struct Result: Sendable {
        var moves: [Move] = []
        var failures: [String] = []
        var restored = 0
    }

    /// Only the app and file catalogues can send items here, after checking their respective scopes again.
    func move(_ item: Item) throws -> Move {
        try checkVolume(item.identity.device, at: item.path)
        guard item.path != "/Applications", item.isCurrent() else { throw CleanUpRefusal.changed }
        let destination: URL
        if simulated {
            let root = try home.open()
            let trash: OpenFolder
            do { trash = try root.open(".Trash") } catch {
                guard error == .noSuchFileOrDirectory else { throw error }
                trash = try root.makeFolder(".Trash")
            }
            let name = UUID().uuidString
            guard trash.identity.device == root.identity.device else { throw CleanUpRefusal.otherVolume }
            try Self.rename(item.identity, named: item.name, from: item.checkedParent(), into: trash, as: name)
            destination = URL(filePath: home.path + "/.Trash/" + name, directoryHint: .inferFromPath)
        } else {
            var result: NSURL?
            try FileManager.default.trashItem(at: item.url, resultingItemURL: &result)
            guard let result else { throw CleanUpRefusal.changed }
            destination = result as URL
        }
        return try Move(original: item, destination: destination)
    }

    /// Never overwrite a new file in the old location, even if it appears during the move.
    private static func rename(_ identity: FileIdentity, named sourceName: String, from source: OpenFolder,
                               into folder: OpenFolder, as name: String) throws {
        guard FileIdentity(try source.info(of: sourceName)) == identity else { throw CleanUpRefusal.changed }
        guard renameatx_np(source.descriptor, sourceName, folder.descriptor, name, UInt32(RENAME_EXCL)) == 0 else {
            throw Errno.last
        }
    }

    func undo(_ moves: [Move]) -> Result {
        var result = Result()
        for move in moves {
            do {
                let item = try Item(move.destination.path)
                guard item.identity == move.original.identity else { throw CleanUpRefusal.changed }
                try Self.rename(item.identity, named: item.name, from: item.checkedParent(),
                                into: move.original.checkedParent(), as: move.original.name)
                result.restored += 1
            } catch {
                result.failures.append(display(move.original.path))
                if (try? Item(move.destination.path))?.identity == move.original.identity { result.moves.append(move) }
            }
        }
        return result
    }
}

/// A separate history for each page. The paths live only in memory and undo survives a rescan.
@Observable
final class CleanUpTrash {
    private(set) var busy = false
    private(set) var message: String?
    private(set) var failures: [String] = []
    private var history: [[CleanUpDisk.Move]] = []
    var canUndo: Bool { !history.isEmpty }

    func dismiss() {
        guard !busy, !canUndo else { return }
        message = nil
        failures = []
    }

    func start() {
        busy = true
        failures = []
        message = nil
    }

    func finish(_ result: CleanUpDisk.Result, undoing: Bool = false) {
        if !result.moves.isEmpty { history.append(result.moves) }
        failures = result.failures
        if !failures.isEmpty {
            message = undoing ? String(localized: "Couldn’t restore some items. Check the Trash and the original folders.")
                : String(localized: "Some items couldn’t move to the Trash.")
        } else if undoing {
            message = String(localized: "Restored items: \(Int(result.restored))")
        } else {
            message = String(localized: "Moved to the Trash: \(result.moves.count)")
        }
        busy = false
    }

    func undo(on disk: CleanUpDisk, worker: CleanUpWorker, refresh: @escaping () -> Void) {
        guard !busy, let batch = history.popLast() else { return }
        start()
        Task {
            let result = await worker.run { _ in disk.undo(batch) }
            finish(result, undoing: true)
            refresh()
        }
    }
}
