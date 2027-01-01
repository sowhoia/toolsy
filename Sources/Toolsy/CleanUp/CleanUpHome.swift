import Darwin
import Foundation
import System
import ToolsyShared

/// The folder a clean-up works in, and the only way the engine gets hold of a file: whatever is measured or deleted is
/// named by a `CleanUpPath` below one of these, and no function that deletes takes a path or a URL.
///
/// The user's own home folder can only be had in a release build of the app itself (`user`). Tests and debug builds work
/// in a folder made for them (`init(scratch:)`), which is refused when it has anything to do with the real one: a
/// mistake in a test must not be able to cost somebody their files.
nonisolated struct CleanUpHome: Sendable {
    /// Free of symbolic links, so that everything below it can be opened with links refused altogether, and in the kernel's
    /// own spelling, in which it names the files that programs have open.
    let path: String

    /// A home folder can be moved to another disk.
    var isOnStartupDisk: Bool {
        (try? URL(filePath: path).resourceValues(forKeys: [.volumeIsRootFileSystemKey]))?.volumeIsRootFileSystem == true
    }

    #if !DEBUG
    /// The home folder of whoever runs the installed app; nil in any other program built from these sources, such as
    /// an optimised test run.
    static var user: CleanUpHome? {
        guard Bundle.main.bundleIdentifier == ToolsyPaths.bundleIdentifier, let folder = accountFolder() else { return nil }
        return CleanUpHome(resolving: folder)
    }
    #endif

    /// A folder that stands in for the home folder. Nil when it does not exist, or when it is the real home folder, lies
    /// in it or holds it.
    init?(scratch folder: URL) {
        let path = folder.path(percentEncoded: false)
        guard let home = CleanUpHome(resolving: path), let real = Self.accountFolder() else { return nil }
        let folders = Self.foldersUpwards(from: path), realFolders = Self.foldersUpwards(from: real)
        guard let id = folders.first, let realID = realFolders.first,
              !folders.contains(realID), !realFolders.contains(id) else { return nil }
        self = home
    }

    private init?(resolving folder: String) {
        guard let path = Self.withOpened(folder, { OpenFolder.path(of: $0) }) else { return nil }
        self.path = path
    }

    private static func withOpened<Result>(_ folder: String, _ body: (_ descriptor: Int32) -> Result?) -> Result? {
        let opened = Darwin.open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard opened >= 0 else { return nil }
        defer { close(opened) }
        return body(opened)
    }

    /// Where the system's user database puts the home folder. The environment (`HOME`) can say anything.
    private static func accountFolder() -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 16_384) { buffer in
            var entry = passwd()
            var found: UnsafeMutablePointer<passwd>?
            guard getpwuid_r(getuid(), &entry, buffer.baseAddress, buffer.count, &found) == 0, found != nil,
                  let folder = entry.pw_dir else { return nil }
            return String(cString: folder)
        }
    }

    /// The folder itself and all those it lies in; none when one cannot be looked at. Told apart by what they are and not
    /// by their names, for the same folder goes by several: `/Users/…` is `/System/Volumes/Data/Users/…` as well (the way
    /// taken here, on which all of them lie), and letter case does not matter.
    private static func foldersUpwards(from folder: String) -> [FileIdentity] {
        guard var remaining = withOpened(folder, { OpenFolder.path(of: $0, F_GETPATH_NOFIRMLINK) }) else { return [] }
        var folders: [FileIdentity] = []
        while true {
            var info = stat()
            guard stat(remaining, &info) == 0 else { return [] }
            folders.append(FileIdentity(info))
            guard remaining != "/", let slash = remaining.lastIndex(of: "/") else { return folders }
            remaining = slash == remaining.startIndex ? "/" : String(remaining[..<slash])
        }
    }

    /// Opens the home folder itself.
    func open() throws(Errno) -> OpenFolder {
        try OpenFolder(path, in: AT_FDCWD)
    }

    /// Opens a folder below the home folder, if it may be cleaned up: a real one, reached without any symbolic link, the
    /// user's own, and on the home folder's volume.
    func open(_ place: CleanUpPath) throws(CleanUpRefusal) -> OpenFolder {
        let home: OpenFolder, folder: OpenFolder
        do {
            home = try open()
            folder = try OpenFolder(place.text, in: home.descriptor)
        } catch {
            throw CleanUpRefusal(error)
        }
        guard folder.identity.device == home.identity.device else { throw .otherVolume }
        guard folder.owner == geteuid() else { throw .notOwned }
        return folder
    }

    /// Finds a file below the home folder, under the same conditions. Returns the folder it is in as well.
    func openParent(ofFile place: CleanUpPath) throws(CleanUpRefusal) -> (folder: OpenFolder, info: stat) {
        guard let parent = place.parent else { throw .missing }
        let folder = try open(parent), info: stat
        do {
            info = try folder.info(of: place.name)
        } catch {
            throw CleanUpRefusal(error)
        }
        guard info.st_mode & S_IFMT != S_IFLNK else { throw .link }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .changed }
        guard info.st_uid == geteuid() else { throw .notOwned }
        return (folder, info)
    }
}

/// Why a place is left alone.
nonisolated enum CleanUpRefusal: Error, Equatable {
    case missing
    /// A symbolic link is, or leads to, the place: what is behind it may be anything, a Documents folder included.
    case link
    /// Something else than a folder has its name.
    case notFolder
    case otherVolume
    case notOwned
    /// It is not what the scan had found, or what the rule is about.
    case changed
    case unreadable(Errno)

    init(_ error: Errno) {
        self = switch error {
        case .noSuchFileOrDirectory: .missing
        case .tooManySymbolicLinkLevels: .link
        case .notDirectory: .notFolder
        default: .unreadable(error)
        }
    }
}

/// A place below the home folder, kept as the names on the way to it, so that it cannot lead anywhere else.
nonisolated struct CleanUpPath: Hashable, Sendable, ExpressibleByStringLiteral {
    let names: [String]

    /// Nil when one of the names would not be the name of a file but a way through the file system.
    init?(names: some Collection<String>) {
        guard !names.isEmpty, names.allSatisfy(Self.isName) else { return nil }
        self.names = Array(names)
    }

    /// For the places the catalogue names: `"Library/Caches/pip"`.
    init(stringLiteral text: String) {
        guard let path = CleanUpPath(names: text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)) else {
            preconditionFailure("not a place below the home folder: \(text)")
        }
        self = path
    }

    var text: String { names.joined(separator: "/") }
    var name: String { names[names.count - 1] }
    /// Nil for what is in the home folder itself.
    var parent: CleanUpPath? { CleanUpPath(names: names.dropLast()) }

    func appending(_ name: String) -> CleanUpPath? {
        CleanUpPath(names: names + [name])
    }

    /// Looks at bytes, not characters: a slash followed by a combining accent is another character to Swift, and still
    /// a slash to the kernel.
    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains { $0 == UInt8(ascii: "/") || $0 == 0 }
    }
}

extension LaunchOptions {
    /// Where this run may clean up: the user's home folder in the installed app, the folder `Home` of the scratch data in
    /// a debug run with `--data-root`, and nowhere in any other.
    var cleanUpHome: CleanUpHome? {
        #if DEBUG
        guard let folder = dataRoot?.appending(path: "Home", directoryHint: .isDirectory) else { return nil }
        // Without the folder there is no home, which the first scan reports.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return CleanUpHome(scratch: folder)
        #else
        return .user
        #endif
    }
}
