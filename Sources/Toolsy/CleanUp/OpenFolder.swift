import Darwin
import System

/// What a file or folder is, whatever it is called at the moment.
nonisolated struct FileIdentity: Hashable, Sendable {
    let device: dev_t
    let inode: UInt64

    init(device: dev_t, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    init(_ info: stat) {
        self.init(device: info.st_dev, inode: info.st_ino)
    }
}

/// An open folder, closed when nobody needs it any more. The engine works with these instead of paths: a path may lead
/// somewhere else a moment later, while a descriptor stays with the folder that was checked, even when that is renamed
/// or another one takes its name.
///
/// Its methods act on one entry of the folder, given by its bare name, and never on what a symbolic link points to.
nonisolated final class OpenFolder: Sendable {
    let descriptor: Int32
    let identity: FileIdentity
    let owner: uid_t
    let mode: mode_t

    /// Refuses a symbolic link anywhere in `path` (`ELOOP`) and whatever is not a folder (`ENOTDIR`).
    init(_ path: UnsafePointer<CChar>, in parent: Int32) throws(Errno) {
        let opened = openat(parent, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard opened >= 0 else { throw .last }
        var info = stat()
        guard fstat(opened, &info) == 0 else {
            let error = Errno.last
            close(opened)
            throw error
        }
        descriptor = opened
        identity = FileIdentity(info)
        owner = info.st_uid
        mode = info.st_mode
    }

    deinit {
        close(descriptor)
    }

    /// Where the folder is now, in the kernel's own spelling, in which it also names the files that programs have open.
    var currentPath: String? { Self.path(of: descriptor) }

    static func path(of descriptor: Int32, _ spelling: Int32 = F_GETPATH) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(MAXPATHLEN)) { buffer in
            fcntl(descriptor, spelling, buffer.baseAddress!) == 0 ? String(cString: buffer.baseAddress!) : nil
        }
    }

    func open(_ name: UnsafePointer<CChar>) throws(Errno) -> OpenFolder {
        Self.checkName(name)
        return try OpenFolder(name, in: descriptor)
    }

    /// What has this name now; a symbolic link is itself.
    func info(of name: UnsafePointer<CChar>) throws(Errno) -> stat {
        Self.checkName(name)
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw .last }
        return info
    }

    /// Makes a folder that only the user can look into, and opens it.
    func makeFolder(_ name: UnsafePointer<CChar>) throws(Errno) -> OpenFolder {
        Self.checkName(name)
        guard mkdirat(descriptor, name, S_IRWXU) == 0 else { throw .last }
        do {
            return try open(name)
        } catch {
            unlinkat(descriptor, name, AT_REMOVEDIR)
            throw error
        }
    }

    /// Moves an entry into another folder of the same volume, under the same name, in one step. Never replaces what has
    /// that name there.
    func move(_ name: UnsafePointer<CChar>, to folder: OpenFolder) throws(Errno) {
        Self.checkName(name)
        guard renameatx_np(descriptor, name, folder.descriptor, name, UInt32(RENAME_EXCL)) == 0 else { throw .last }
    }

    /// Deletes a file, or a symbolic link and not what it points to. One that a program has open is refused with `EBUSY`
    /// where the kernel can tell (macOS 26).
    func deleteFile(_ name: UnsafePointer<CChar>) throws(Errno) {
        Self.checkName(name)
        guard unlinkat(descriptor, name, Self.refuseBusy) == 0 else { throw .last }
    }

    /// Deletes a folder that is empty.
    func deleteFolder(_ name: UnsafePointer<CChar>) throws(Errno) {
        Self.checkName(name)
        guard unlinkat(descriptor, name, AT_REMOVEDIR) == 0 else { throw .last }
    }

    /// Lets the user write to the folder, which its maker had made read-only. Only for folders of the user's own that are
    /// known to be read-only on purpose.
    func makeWritable() throws(Errno) {
        guard owner == geteuid() else { throw .notPermitted }
        guard mode & S_IWUSR == 0 else { return }
        guard fchmod(descriptor, mode & ~S_IFMT | S_IWUSR) == 0 else { throw .last }
    }

    /// `AT_NODELETEBUSY` of `sys/fcntl.h`. Written out because SDKs older than macOS 26 do not know it; a kernel that does
    /// not answers `EINVAL`.
    private static let refuseBusy: Int32 = if #available(macOS 26, *) { 0x4000 } else { 0 }

    /// A name is one entry of this folder and not a path, which would lead out of it.
    private static func checkName(_ name: UnsafePointer<CChar>) {
        let isPath = strchr(name, Int32(UInt8(ascii: "/"))) != nil || strcmp(name, "..") == 0 || strcmp(name, ".") == 0
        precondition(name.pointee != 0 && !isPath, "not the name of an entry")
    }
}

nonisolated extension Errno {
    /// The error of the system call that just failed.
    static var last: Errno { Errno(rawValue: errno) }
}
