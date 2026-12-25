import Darwin

/// How much room the disk with the home folder has, read before and after a clean-up: what was deleted is one thing, what
/// the disk gives back another.
nonisolated struct VolumeSpace: Equatable, Sendable {
    /// Free this very moment, without the space macOS could make by deleting snapshots and the like (`df` shows the same).
    var free: Int64
    /// The volume's local snapshots, which hold on to every block that was in use when they were made. Nil when the
    /// system does not tell.
    var snapshots: Int?

    static func read(_ home: CleanUpHome) -> VolumeSpace? {
        guard let folder = try? home.open() else { return nil }
        var volume = statfs()
        guard fstatfs(folder.descriptor, &volume) == 0 else { return nil }
        return VolumeSpace(free: Int64(volume.f_bavail) * Int64(volume.f_bsize),
                           snapshots: countSnapshots(ofVolumeAt: volume.mountPoint))
    }

    /// Time Machine makes a local snapshot every hour and deletes it a day later; backup programs and system updates make
    /// their own. `man fs_snapshot_list` says that listing takes root, but the kernel lets everybody do it. It takes no
    /// other folder than the volume's topmost.
    private static func countSnapshots(ofVolumeAt mountPoint: String) -> Int? {
        guard let list = listSnapshots else { return nil }
        let volume = open(mountPoint, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard volume >= 0 else { return nil }
        defer { close(volume) }
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
        return withUnsafeTemporaryAllocation(byteCount: 16_384, alignment: 8) { buffer in
            var count = 0
            while true {
                let more = list(volume, &wanted, buffer.baseAddress!, buffer.count, 0)
                guard more > 0 else { return more == 0 ? count : nil }
                count += Int(more)
            }
        }
    }

    private typealias ListSnapshots =
        @convention(c) (Int32, UnsafeMutablePointer<attrlist>, UnsafeMutableRawPointer, Int, UInt32) -> Int32

    /// `fs_snapshot_list` of `sys/snapshot.h`, public since macOS 10.13 but not in Swift's module for the C library.
    private static let listSnapshots: ListSnapshots? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "fs_snapshot_list")
        .map { unsafeBitCast($0, to: ListSnapshots.self) }
}

nonisolated extension statfs {
    /// The volume's topmost folder.
    var mountPoint: String {
        withUnsafeBytes(of: f_mntonname) { String(cString: $0.assumingMemoryBound(to: CChar.self).baseAddress!) }
    }
}
