import Darwin
import System

/// One entry of a folder, with everything cleaning up has to know about it.
nonisolated struct FolderEntry: Sendable {
    enum Kind: Equatable, Sendable {
        case file, folder, link
        /// A socket, a pipe, a device; or something the file system failed to describe.
        case other
    }

    var kind = Kind.other
    /// The file system could say nothing about it but its name.
    var isUnreadable = false
    var inode: UInt64 = 0
    /// Another volume is mounted on this folder: what it shows is not in the folder that is being cleaned up.
    var isMountPoint = false
    /// When the contents were last changed, in seconds since 1970.
    var modified = 0
    var blocks = FileBlocks()
}

/// What the file system says about the disk space of one file.
nonisolated struct FileBlocks: Equatable, Sendable {
    /// How many names the file has on the whole volume (hard links). Its space is free only when the last one is gone.
    var links: UInt32 = 1
    /// The space it takes up, in whole blocks: less than its length when it is sparse or compressed.
    var allocated: Int64 = 0
    /// Whether it may share blocks with other files (APFS clones).
    var mayShare = false
    /// The space that is only this file's. Nil when the file system does not say.
    var unshared: Int64?
    /// Set when it shares all of its blocks: the family of clones it belongs to, and how many they are.
    var family: UInt64?
    var familySize: UInt32 = 0
}

/// Lists folders, many entries with all their attributes per system call: several times cheaper than a `stat` for each.
nonisolated final class FolderReader {
    private static let bufferSize = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)

    deinit {
        buffer.deallocate()
    }

    /// Hands every entry of the folder to `body`; the name is valid only while that runs, and `body` must not read another
    /// folder with the same reader. Returns the error that ended the listing early, if one did.
    func read(_ folder: OpenFolder, _ body: (_ name: UnsafePointer<CChar>, _ entry: FolderEntry) -> Void) -> Errno? {
        // From the start, also when the folder has been listed before.
        guard lseek(folder.descriptor, 0, SEEK_SET) == 0 else { return .last }
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FILEID)
        wanted.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        // Only whether it may share blocks at all. What it shares (`blocks(of:in:)`) doubles the cost of a listing, and
        // few files do.
        wanted.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        while true {
            let count = getattrlistbulk(folder.descriptor, &wanted, buffer, Self.bufferSize, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            guard count != 0 else { return nil }
            guard count > 0 else { return .last }
            var start = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(start.loadUnaligned(as: UInt32.self))
                let (name, entry) = Self.decode(start)
                guard let name else { return .ioError }
                body(name, entry)
                start += length
            }
        }
    }

    /// The disk space of one file as it is at this moment, with what it shares. While files are being deleted, those that
    /// shared blocks or a hard link with them change.
    static func blocks(of name: UnsafePointer<CChar>, in folder: OpenFolder) -> FileBlocks? {
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        wanted.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) | attrgroup_t(ATTR_CMNEXT_CLONEID)
            | attrgroup_t(ATTR_CMNEXT_EXT_FLAGS) | attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT)
        return withUnsafeTemporaryAllocation(byteCount: 128, alignment: 8) { buffer in
            guard getattrlistat(folder.descriptor, name, &wanted, buffer.baseAddress!, buffer.count,
                                UInt(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
            return decode(UnsafeRawPointer(buffer.baseAddress!)).entry.blocks
        }
    }

    /// Reads one packed record: its length, which attributes it has, and those one after the other in the order of their
    /// bits (`man getattrlistbulk`). Whatever the file system did not deliver is missing, not empty.
    private static func decode(_ record: UnsafeRawPointer) -> (name: UnsafePointer<CChar>?, entry: FolderEntry) {
        var next = record + MemoryLayout<UInt32>.size
        func take<Value: BitwiseCopyable>(_ type: Value.Type) -> Value {
            defer { next += MemoryLayout<Value>.size }
            return next.loadUnaligned(as: type)
        }
        let returned = take(attribute_set_t.self)
        func has(_ group: attrgroup_t, _ attribute: some BinaryInteger) -> Bool { group & attrgroup_t(attribute) != 0 }

        var entry = FolderEntry()
        if has(returned.commonattr, ATTR_CMN_ERROR) { entry.isUnreadable = take(UInt32.self) != 0 }
        var name: UnsafePointer<CChar>?
        if has(returned.commonattr, ATTR_CMN_NAME) {
            let reference = next
            name = (reference + Int(take(attrreference_t.self).attr_dataoffset)).assumingMemoryBound(to: CChar.self)
        }
        if has(returned.commonattr, ATTR_CMN_OBJTYPE) {
            entry.kind = switch take(fsobj_type_t.self) {
            case VREG.rawValue: .file
            case VDIR.rawValue: .folder
            case VLNK.rawValue: .link
            default: .other
            }
        }
        if has(returned.commonattr, ATTR_CMN_MODTIME) { entry.modified = take(timespec.self).tv_sec }
        if has(returned.commonattr, ATTR_CMN_FILEID) { entry.inode = take(UInt64.self) }
        if has(returned.dirattr, ATTR_DIR_MOUNTSTATUS) {
            entry.isMountPoint = take(UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0
        }
        if has(returned.fileattr, ATTR_FILE_LINKCOUNT) { entry.blocks.links = take(UInt32.self) }
        if has(returned.fileattr, ATTR_FILE_ALLOCSIZE) { entry.blocks.allocated = take(off_t.self) }
        if has(returned.forkattr, ATTR_CMNEXT_PRIVATESIZE) { entry.blocks.unshared = take(off_t.self) }
        let family = has(returned.forkattr, ATTR_CMNEXT_CLONEID) ? take(UInt64.self) : nil
        if has(returned.forkattr, ATTR_CMNEXT_EXT_FLAGS) {
            let flags = take(UInt64.self)
            entry.blocks.mayShare = flags & UInt64(EF_MAY_SHARE_BLOCKS) != 0
            if flags & UInt64(EF_SHARES_ALL_BLOCKS) != 0 { entry.blocks.family = family }
        }
        if has(returned.forkattr, ATTR_CMNEXT_CLONE_REFCNT) { entry.blocks.familySize = take(UInt32.self) }
        return (name, entry)
    }
}
