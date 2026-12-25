/// Adds up what deleting a set of files gives back to the disk, which is less than the sum of their sizes: a file with
/// several names (hard links) is gone only with the last of them, and clones hold their common blocks until none is
/// left. So such a file counts once, and only when all that hold on to it are in the set.
nonisolated struct FreedSpace: Equatable, Sendable {
    private struct Shared: Equatable {
        var seen: UInt32
        var needed: UInt32
        var bytes: Int64
    }

    private(set) var bytes: Int64 = 0
    /// Files with more names than have been seen so far, by inode, and families of clones that are not complete, by id.
    private var linked: [UInt64: Shared] = [:]
    private var families: [UInt64: Shared] = [:]

    mutating func add(_ file: FileBlocks, inode: UInt64) {
        if file.links > 1 {
            Self.count(inode, of: file.links, holding: Self.own(file), in: &linked, bytes: &bytes)
        } else if file.mayShare, let family = file.family, file.familySize > 1 {
            // What a member of an incomplete family has to itself: nothing, as long as all its blocks are shared.
            Self.count(family, of: file.familySize, holding: file.allocated, in: &families, bytes: &bytes)
        } else {
            bytes += Self.own(file)
        }
    }

    /// The blocks that go with this file if it is deleted now. A clone that shares only a part gives back what it changed.
    static func own(_ file: FileBlocks) -> Int64 {
        file.mayShare ? file.unshared ?? file.allocated : file.allocated
    }

    private static func count(_ key: UInt64, of needed: UInt32, holding size: Int64, in table: inout [UInt64: Shared],
                              bytes: inout Int64) {
        var entry = table[key] ?? Shared(seen: 0, needed: needed, bytes: size)
        entry.seen += 1
        guard entry.seen >= entry.needed else {
            table[key] = entry
            return
        }
        table[key] = nil
        bytes += entry.bytes
    }
}
