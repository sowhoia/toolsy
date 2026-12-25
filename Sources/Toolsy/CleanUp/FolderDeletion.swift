import Darwin

/// Deletes what is in a folder, file by file and by descriptors: it never follows a symbolic link, never leaves the volume
/// and never forces anything. What cannot be deleted stays and is counted.
///
/// `removefile(3)` and `FileManager.removeItem` are no alternative: they look up the whole path again for every file, so a
/// folder that is swapped for a link meanwhile sends them somewhere else, and `removeItem` gives up at the first file it
/// cannot delete.
nonisolated struct FolderDeletion {
    /// What the deleted files have given back to the disk.
    private(set) var bytes: Int64 = 0
    /// Files and folders that were to go and are still there. A folder is not counted when only its contents hold it.
    private(set) var left = 0

    /// Whether folders their owner may not write to are made writable; for folders that are read-only on purpose.
    let makesWritable: Bool
    /// Deletes only files that have not been changed since, in seconds since 1970, and no folders.
    let unchangedSince: Int?
    /// Told now and then how many bytes have been given back.
    let progress: (Int64) -> Void

    private let reader = FolderReader()
    private var handled = 0

    init(makesWritable: Bool = false, unchangedSince: Int? = nil, progress: @escaping (Int64) -> Void = { _ in }) {
        self.makesWritable = makesWritable
        self.unchangedSince = unchangedSince
        self.progress = progress
    }

    private struct Level {
        let folder: OpenFolder
        let entries: Listing
        /// `left` when the folder was entered.
        let leftBefore: Int
    }

    /// Empties `root`, which itself stays, but for those of its entries that `includes` says are to stay.
    mutating func run(in root: OpenFolder, including includes: (String) -> Bool = { _ in true }) {
        var levels = [level(root, including: includes)]
        while let current = levels.last {
            guard let entry = current.entries.next() else {
                levels.removeLast()
                if let parent = levels.last, unchangedSince == nil { deleteFolder(current, in: parent) }
                continue
            }
            current.entries.withLastName { name in
                guard entry.kind == .folder else { return delete(entry, name, in: current.folder) }
                // Deeper than any path a program can use, on another volume, or closed to the user.
                guard !entry.isMountPoint, levels.count < CleanUpSurvey.deepest, let inner = try? current.folder.open(name),
                      inner.identity.device == root.identity.device else {
                    if unchangedSince == nil { left += 1 }
                    return
                }
                levels.append(level(inner))
            }
        }
        progress(bytes)
    }

    /// Deletes a folder that has been emptied; it is still the one whose name `parent` handed over last.
    private mutating func deleteFolder(_ emptied: Level, in parent: Level) {
        parent.entries.withLastName { name in
            do {
                try parent.folder.deleteFolder(name)
            } catch {
                // Something in it is left and was counted, or a program has just put something there.
                if left == emptied.leftBefore { left += 1 }
            }
        }
    }

    private mutating func delete(_ entry: Listing.Entry, _ name: UnsafePointer<CChar>, in folder: OpenFolder) {
        if let unchangedSince, entry.kind != .file || entry.modified >= unchangedSince { return }
        let space = space(of: entry, name, in: folder)
        do {
            try folder.deleteFile(name)
            bytes += space
        } catch .noSuchFileOrDirectory {
            // Somebody else was faster.
        } catch {
            left += 1
        }
        handled += 1
        if handled.isMultiple(of: 64) { progress(bytes) }
    }

    private func space(of entry: Listing.Entry, _ name: UnsafePointer<CChar>, in folder: OpenFolder) -> Int64 {
        guard entry.isShared else { return entry.allocated }
        // The files it shares with may have been deleted a moment ago. With another name left, nothing is freed.
        guard let blocks = FolderReader.blocks(of: name, in: folder), blocks.links <= 1 else { return 0 }
        return FreedSpace.own(blocks)
    }

    private mutating func level(_ folder: OpenFolder, including includes: (String) -> Bool = { _ in true }) -> Level {
        // Where it does not help, the files in it are counted as left.
        if makesWritable { try? folder.makeWritable() }
        let leftBefore = left
        let entries = Listing()
        let error = reader.read(folder) { name, entry in
            if includes(String(cString: name)) { entries.append(name, entry) }
        }
        if error != nil { left += 1 }
        return Level(folder: folder, entries: entries, leftBefore: leftBefore)
    }
}

/// The entries of a folder, all read before the first is deleted: what a listing shows while entries vanish from under it
/// is up to the file system. Kept small, because some caches have a hundred thousand files in one folder.
private nonisolated final class Listing {
    struct Entry {
        /// Where the name begins.
        let name: Int
        let kind: FolderEntry.Kind
        let isMountPoint: Bool
        let modified: Int
        let allocated: Int64
        /// Other files may share its space.
        let isShared: Bool
    }

    private var names: [CChar] = []
    private var entries: [Entry] = []
    private var last: Entry?

    func append(_ name: UnsafePointer<CChar>, _ entry: FolderEntry) {
        entries.append(Entry(name: names.count, kind: entry.kind, isMountPoint: entry.isMountPoint, modified: entry.modified,
                             allocated: entry.blocks.allocated, isShared: entry.blocks.links > 1 || entry.blocks.mayShare))
        names.append(contentsOf: UnsafeBufferPointer(start: name, count: strlen(name) + 1))
    }

    /// The entries one after the other, in no particular order.
    func next() -> Entry? {
        last = entries.popLast()
        return last
    }

    /// Hands over the name of the entry that `next` returned last.
    func withLastName(_ body: (UnsafePointer<CChar>) -> Void) {
        guard let last else { return }
        names.withUnsafeBufferPointer { body($0.baseAddress! + last.name) }
    }
}
