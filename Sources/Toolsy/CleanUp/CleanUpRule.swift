import Foundation

/// A well-known place, or a kind of place, whose contents some program makes again by itself: where it is, what removing
/// it costs, and what has to be looked out for. The catalogue is a list of these.
nonisolated struct CleanUpRule: Sendable {
    /// Unique in the catalogue; never shown.
    let id: String
    let section: CleanUpSection.Kind
    let title: String
    /// What the user pays for the space, in a sentence.
    let cost: String
    let preselection: CleanUpPreselection
    /// Programs that work in the place without keeping a file open all the time, by the names of their executables. While
    /// one of them runs, the place is in use.
    var programs: Set<String> = []
    /// Files that the programs lock while they use the place (`flock`). They are locked during the removal, so that a
    /// program started meanwhile waits instead of finding half of its cache.
    var locks: [CleanUpPath] = []
    /// The folders were made read-only on purpose, by the program that fills them, and may be made writable to empty them.
    var isReadOnlyOnPurpose = false
    /// The things in the place that can be removed one by one. Whether they exist is found out when they are measured.
    let find: @Sendable (CleanUpContext) -> [CleanUpCandidate]
}

/// Whether an item is chosen before the user has chosen anything: only what comes back by itself in ordinary work, at the
/// price of one wait.
nonisolated enum CleanUpPreselection: Equatable, Sendable {
    case always
    case never
    /// When nothing in it has been used or changed for so many days. Building again what is used every day costs more than
    /// its space is worth.
    case whenUnused(days: Int)

    func applies(lastActive: Date?, now: Date) -> Bool {
        switch self {
        case .always: true
        case .never: false
        case .whenUnused(let days): lastActive.map { now.timeIntervalSince($0) >= Double(days) * 86_400 } ?? false
        }
    }
}

/// One thing of a place that might be removed, before anybody has looked into it.
nonisolated struct CleanUpCandidate: Sendable {
    /// The folder to be emptied; with `isFile`, the file.
    let path: CleanUpPath
    var title: String
    /// What tells it from others of the same title: where a project is, the folder's name.
    var detail: String?
    /// Which part of the folder goes.
    var contents = CleanUpContents.everything
    /// Whether the folder goes as well. It stays where the program that uses it expects it.
    var removesFolder = false
    /// A single file instead of a folder.
    var isFile = false
    /// Where these differ from the place's.
    var cost: String?
    var preselection: CleanUpPreselection?
    /// When it was last used, if something says so; otherwise the newest change in it tells.
    var lastUsed: Date?
    /// The app whose cache this is: while it runs, the item is in use.
    var app: CleanUpApp?
}

/// The app that made a cache.
nonisolated struct CleanUpApp: Hashable, Sendable {
    let bundleID: String
    /// Where it is installed; nil when it is not, or no longer.
    var path: String?
}

/// Which part of a folder goes when it is cleaned up.
nonisolated struct CleanUpContents: Sendable {
    /// Decides about an entry of the folder itself, by its name; what lies deeper goes with it.
    private let includesEntry: (@Sendable (String) -> Bool)?
    /// Set for logs: only files that have not been changed since, at any depth, and no folders.
    let unchangedSince: Date?

    private init(unchangedSince: Date? = nil, _ includesEntry: (@Sendable (String) -> Bool)? = nil) {
        self.includesEntry = includesEntry
        self.unchangedSince = unchangedSince
    }

    static let everything = CleanUpContents()

    /// `names` in small letters: to most disks, letter case does not matter.
    static func all(except names: Set<String>) -> CleanUpContents {
        CleanUpContents { !names.contains($0.lowercased()) }
    }

    static func only(_ names: Set<String>) -> CleanUpContents {
        CleanUpContents { names.contains($0) }
    }

    static func only(where includes: @escaping @Sendable (String) -> Bool) -> CleanUpContents {
        CleanUpContents(includes)
    }

    static func files(unchangedSince date: Date) -> CleanUpContents {
        CleanUpContents(unchangedSince: date)
    }

    var isEverything: Bool { includesEntry == nil && unchangedSince == nil }

    /// What an interrupted removal left behind belongs to every item, whatever else it consists of.
    func includes(_ name: String) -> Bool {
        name.hasPrefix(CleanUpRemover.workFolderPrefix) || includesEntry?(name) ?? true
    }
}

/// What the rules of the catalogue may look at to find their items.
nonisolated struct CleanUpContext: Sendable {
    let home: CleanUpHome
    let now: Date
    /// Where the app with a bundle id is installed.
    let appPath: @Sendable (_ bundleID: String) -> String?
    var simulated = false

    /// The names of the folders in a place, or of the files. Empty when the place is missing or may not be cleaned up.
    func names(in place: CleanUpPath, of kind: FolderEntry.Kind = .folder) -> [String] {
        guard let folder = try? home.open(place) else { return [] }
        var names: [String] = []
        // A listing that breaks off leaves the rest unoffered, which is the safe side.
        _ = FolderReader().read(folder) { name, entry in
            if entry.kind == kind, !entry.isMountPoint, let name = String(validatingCString: name) { names.append(name) }
        }
        return names.sorted()
    }

    /// The contents of a small file in a folder that may be cleaned up; a symbolic link in its place is not followed.
    func contents(of name: String, in place: CleanUpPath) -> Data? {
        guard let folder = try? home.open(place) else { return nil }
        let file = openat(folder.descriptor, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 1 << 20 else { return nil }
        return try? FileHandle(fileDescriptor: file, closeOnDealloc: false).readToEnd()
    }
}
