import Darwin
import Foundation

/// What a look into an item has found.
nonisolated struct CleanUpFinding: Sendable {
    let identity: FileIdentity
    /// Where it is, as the kernel spells it.
    let path: String
    /// What deleting it gives back.
    let bytes: Int64
    /// Parts could not be read, so there may be more.
    let isAtLeast: Bool
    /// The newest change in it.
    let changed: Date?
}

/// Looks into an item to find out how much it holds. Reads names and attributes only, never the contents of a file.
nonisolated struct CleanUpSurvey {
    /// Each level keeps a folder open, and an app may have no more than 256 files open at a time. Paths are at most 1024
    /// bytes long, so hardly anything is deeper.
    static let deepest = 128

    private let reader = FolderReader()
    private let contents: CleanUpContents
    /// Before this, in seconds since 1970, a file has to have been changed to count; for logs.
    private let limit: Int?
    private let now: Int
    private var freed = FreedSpace()
    private var newest: Int?
    private var unreadable = 0
    private var countsSparseFixtures = false

    private struct Level {
        let folder: OpenFolder
        /// The folders in it that have not been looked into yet.
        var remaining: [String]
    }

    private init(_ contents: CleanUpContents, now: Date) {
        self.contents = contents
        self.now = Int(now.timeIntervalSince1970)
        limit = contents.unchangedSince.map { Int($0.timeIntervalSince1970) }
    }

    /// Nil when nobody waits for the answer any more.
    static func look(at candidate: CleanUpCandidate, in home: CleanUpHome, now: Date,
                     isCancelled: CleanUpWorker.CancellationCheck) throws(CleanUpRefusal) -> CleanUpFinding? {
        var survey = CleanUpSurvey(candidate.contents, now: now)
        if candidate.isFile { return try survey.lookAtFile(candidate.path, in: home) }
        let folder = try home.open(candidate.path)
        guard let path = folder.currentPath else { throw .missing }
        guard survey.lookThrough(folder, isCancelled: isCancelled) else { return nil }
        return survey.finding(folder.identity, at: path)
    }

    /// Whole apps can be owned by root. Measuring them grants no permission to the cache remover.
    static func size(of item: CleanUpDisk.Item, simulated: Bool, isCancelled: CleanUpWorker.CancellationCheck) throws -> Int64 {
        if !item.isFolder {
            let info = try item.checkedParent().info(of: item.name)
            guard FileIdentity(info) == item.identity else { throw CleanUpRefusal.changed }
            return simulated ? info.st_size : info.st_blocks * 512
        }
        let folder = try OpenFolder(item.path, in: AT_FDCWD)
        var survey = CleanUpSurvey(.everything, now: .now)
        survey.countsSparseFixtures = simulated
        guard folder.identity == item.identity, survey.lookThrough(folder, isCancelled: isCancelled),
              survey.unreadable == 0 else { throw CleanUpRefusal.changed }
        return survey.freed.bytes
    }

    private func finding(_ identity: FileIdentity, at path: String) -> CleanUpFinding {
        CleanUpFinding(identity: identity, path: path, bytes: freed.bytes, isAtLeast: unreadable > 0,
                       changed: newest.map { Date(timeIntervalSince1970: Double($0)) })
    }

    private mutating func lookAtFile(_ file: CleanUpPath, in home: CleanUpHome) throws(CleanUpRefusal) -> CleanUpFinding {
        let (folder, info) = try home.openParent(ofFile: file)
        guard let path = folder.currentPath else { throw .missing }
        guard info.st_mtimespec.tv_sec < limit ?? .max else { throw .changed }
        let blocks = FolderReader.blocks(of: file.name, in: folder) ?? FileBlocks(allocated: info.st_blocks * 512)
        count(blocks, inode: info.st_ino, modified: info.st_mtimespec.tv_sec)
        return finding(FileIdentity(info), at: path + "/" + file.name)
    }

    /// Depth first, so that only the folders on the way to the current one are open. False when it was stopped.
    private mutating func lookThrough(_ root: OpenFolder, isCancelled: CleanUpWorker.CancellationCheck) -> Bool {
        var levels = [Level(folder: root, remaining: list(root, isRoot: true))]
        while let last = levels.indices.last {
            guard !isCancelled() else { return false }
            guard let name = levels[last].remaining.popLast() else {
                levels.removeLast()
                continue
            }
            guard levels.count < Self.deepest, let folder = try? levels[last].folder.open(name),
                  folder.identity.device == root.identity.device else {
                unreadable += 1
                continue
            }
            levels.append(Level(folder: folder, remaining: list(folder, isRoot: false)))
        }
        return true
    }

    /// Counts the files of a folder and returns the names of the folders in it.
    private mutating func list(_ folder: OpenFolder, isRoot: Bool) -> [String] {
        var folders: [String] = []
        let error = reader.read(folder) { name, entry in
            guard !isRoot || contents.includes(String(cString: name)) else { return }
            if entry.isUnreadable {
                unreadable += 1
            } else if entry.kind == .folder {
                // The size of another volume mounted here is not this item's.
                if !entry.isMountPoint { folders.append(String(cString: name)) }
                // Adding or removing a file changes the folder.
                if limit == nil { note(entry.modified) }
            } else if countsSparseFixtures, entry.kind == .file, let info = try? folder.info(of: name) {
                count(FileBlocks(allocated: info.st_size), inode: entry.inode, modified: entry.modified)
            } else if limit == nil || entry.kind == .file && entry.modified < limit ?? 0 {
                let shared = entry.blocks.mayShare ? FolderReader.blocks(of: name, in: folder) : nil
                count(shared ?? entry.blocks, inode: entry.inode, modified: entry.modified)
            }
        }
        if error != nil { unreadable += 1 }
        return folders
    }

    private mutating func count(_ file: FileBlocks, inode: UInt64, modified: Int) {
        freed.add(file, inode: inode)
        note(modified)
    }

    /// Unpacked files bring their dates along, from the future too.
    private mutating func note(_ modified: Int) {
        if modified <= now { newest = max(newest ?? modified, modified) }
    }
}
