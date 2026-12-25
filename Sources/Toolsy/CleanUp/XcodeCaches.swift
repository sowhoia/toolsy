import Darwin
import Foundation

/// What Xcode, its compilers and the simulators make again by themselves. Archives, simulated devices, provisioning
/// profiles and `UserData` lie next to it and are nobody's caches.
nonisolated enum XcodeCaches {
    private static let derivedData: CleanUpPath = "Library/Developer/Xcode/DerivedData"

    /// All that read the shared caches while something is built or debugged. They open the files only for moments.
    private static let compilers: Set<String> = [
        "Xcode", "xcodebuild", "SWBBuildService", "clang", "swift-frontend", "lldb-rpc-server",
    ]

    // MARK: Build products

    /// One item per project. Xcode never deletes them, and every copy of a project has its own.
    static var projects: CleanUpRule {
        CleanUpRule(id: "derived-data", section: .xcode, title: String(localized: "Build products of projects"),
                    cost: String(localized: "The next build of the project takes longer."),
                    preselection: .whenUnused(days: 14)) { context in
            let volumes = MountedVolumes.read()
            return context.names(in: derivedData).compactMap { folder in
                guard let path = derivedData.appending(folder) else { return nil }
                let info = context.contents(of: "info.plist", in: path).flatMap(ProjectInfo.init)
                return project(folder, info: info, at: path, in: context, exists: volumes.hasFile)
            }
        }
    }

    /// What Xcode notes in the `info.plist` of a project's build products. Builds from the command line may leave none.
    struct ProjectInfo: Equatable {
        /// The project, the workspace or the package folder.
        var workspace: String
        var lastUsed: Date?

        init?(_ data: Data) {
            guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let workspace = list["WorkspacePath"] as? String, workspace.hasPrefix("/") else { return nil }
            self.workspace = workspace
            lastUsed = list["LastAccessedDate"] as? Date
        }
    }

    /// Nil for a folder that is not a project's: the shared caches, or something Xcode did not make. `exists` tells whether
    /// the project is still there, and nil when that cannot be known.
    static func project(_ folder: String, info: ProjectInfo?, at path: CleanUpPath, in context: CleanUpContext,
                        exists: (_ path: String) -> Bool?) -> CleanUpCandidate? {
        guard let name = projectName(of: folder) ?? (info == nil ? nil : folder) else { return nil }
        // The results of its tests are in there too, and no build makes them again.
        var candidate = CleanUpCandidate(path: path, title: name, contents: .all(except: ["logs"]), removesFolder: true,
                                         lastUsed: info?.lastUsed)
        if let info {
            let home = context.home.path + "/"
            candidate.detail = info.workspace.hasPrefix(home) ? "~/" + info.workspace.dropFirst(home.count) : info.workspace
            if exists(info.workspace) == false {
                candidate.cost = String(localized: "Nobody needs it: the project is no longer there.")
                candidate.preselection = .always
                candidate.contents = .everything
            }
        }
        return candidate
    }

    /// Xcode calls the folder after the project and a hash of where it is: `Toolsy-ciwyhzsbctjdpwfqxnkragumoelv`.
    static func projectName(of folder: String) -> String? {
        folder.wholeMatch(of: /(.+)-[a-z]{28}/).map { String($0.1) }
    }

    // MARK: Caches

    static var shared: CleanUpRule {
        CleanUpRule(id: "xcode-shared", section: .xcode, title: String(localized: "Xcode’s shared caches"),
                    cost: String(localized: "The next build of every project takes longer."),
                    preselection: .whenUnused(days: 14), programs: compilers) { _ in
            [CleanUpCandidate(path: derivedData, title: String(localized: "Modules and symbols"),
                              contents: .only(["ModuleCache", "ModuleCache.noindex", "SymbolCache", "SymbolCache.noindex",
                                               "SDKStatCaches", "SDKStatCaches.noindex", "CompilationCache.noindex"]))]
        }
    }

    /// Only the system libraries prepared for simulators; `Personalization` beside them is not a cache.
    static var simulators: CleanUpRule {
        CleanUpRule(id: "simulators", section: .xcode, title: String(localized: "Simulators"),
                    cost: String(localized: "The next start of a simulator takes minutes."), preselection: .whenUnused(days: 14),
                    programs: ["Simulator", "launchd_sim"]) { _ in
            [CleanUpCandidate(path: "Library/Developer/CoreSimulator/Caches/dyld", title: String(localized: "Prepared system libraries"))]
        }
    }

    /// The build products of XcodeBuildMCP, through which coding agents build.
    static var buildServer: CleanUpRule {
        CleanUpRule(id: "xcodebuildmcp", section: .xcode, title: "XcodeBuildMCP",
                    cost: String(localized: "The next build of every project takes longer."),
                    preselection: .whenUnused(days: 14), programs: compilers) { _ in
            [CleanUpCandidate(path: "Library/Developer/XcodeBuildMCP/DerivedData", title: "XcodeBuildMCP")]
        }
    }

    /// The symbols of the systems on the user's devices, one item per version: `iOS DeviceSupport/iPhone17,1 26.2 (23C55)`.
    static var deviceSupport: CleanUpRule {
        CleanUpRule(id: "device-support", section: .xcode, title: String(localized: "Symbols from devices"),
                    cost: String(localized: "Copied again when a device with this version is connected, which takes minutes. Without such a device, its crash reports stay unreadable."),
                    preselection: .never) { context in
            let xcode: CleanUpPath = "Library/Developer/Xcode"
            return context.names(in: xcode).flatMap { folder -> [CleanUpCandidate] in
                guard folder.hasSuffix(" DeviceSupport"), let versions = xcode.appending(folder) else { return [] }
                let system = folder.replacing(" DeviceSupport", with: "")
                return context.names(in: versions).compactMap { version in
                    versions.appending(version).map { CleanUpCandidate(path: $0, title: system + " " + version, removesFolder: true) }
                }
            }
        }
    }
}

/// The volumes connected at the moment, to tell a project that was deleted from one on a disk that is not there.
nonisolated struct MountedVolumes: Sendable {
    struct Volume: Sendable {
        let path: String
        /// Not on a server, which may keep a question waiting for minutes.
        let isLocal: Bool
    }

    let volumes: [Volume]

    /// Taken from what the kernel remembers, without asking the volumes themselves.
    static func read() -> MountedVolumes {
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&entries, MNT_NOWAIT)
        guard count > 0, let entries else { return MountedVolumes(volumes: []) }
        defer { free(entries) }
        return MountedVolumes(volumes: UnsafeBufferPointer(start: entries, count: Int(count)).map {
            Volume(path: $0.mountPoint, isLocal: $0.f_flags & UInt32(MNT_LOCAL) != 0)
        })
    }

    /// Whether a file is there. Nil when it is on a volume that is not connected or belongs to a server, or when the system
    /// does not say.
    func hasFile(at path: String) -> Bool? {
        guard isReachable(path) else { return nil }
        var info = stat()
        if lstat(path, &info) == 0 { return true }
        return errno == ENOENT || errno == ENOTDIR ? false : nil
    }

    func isReachable(_ path: String) -> Bool {
        let around = volumes.filter { $0.path == "/" || path == $0.path || path.hasPrefix($0.path + "/") }
        guard let holding = around.max(by: { $0.path.count < $1.path.count }), holding.isLocal else { return false }
        return holding.path != "/" || !path.hasPrefix("/Volumes/")
    }
}
