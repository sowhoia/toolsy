import CryptoKit
import Foundation
import Observation
import ToolsyShared

/// A mod folder that could not be loaded. The other mods load regardless.
public struct LoadProblem: Sendable, Equatable, Identifiable {
    /// Name of the folder under `Mods/`.
    public let folder: String
    public let message: String

    public var id: String { folder }
}

/// Every installed mod and the operations on the set: loading, installing, removing, administrator access.
@MainActor @Observable
public final class ModStore {
    /// Installed mods by name, then id.
    public internal(set) var mods: [Mod] = [] {
        didSet { modsByID = Dictionary(uniqueKeysWithValues: mods.map { ($0.id, $0) }) }
    }
    public internal(set) var loadProblems: [LoadProblem] = []
    public internal(set) var helperStatus: HelperStatus = .notInstalled
    /// Observed like `mods`: a page that looks its mod up by id follows a reinstall, a reload or a removal.
    var modsByID: [String: Mod] = [:]

    /// The system events at least one loaded mod has a command for; post only these, and observe the
    /// system only for them.
    public var observedEvents: Set<ModSystemEvent> {
        Set(mods.flatMap(\.manifest.lifecycle.events.keys))
    }

    /// Receives the notifications mods ask for in their patches, already rate-limited: at most one per mod
    /// every 5 seconds, and none that repeats one the mod gave within the last minute.
    public var notificationHandler: (@MainActor (ModNotification) -> Void)?

    /// For mod authors: while on, the store watches the mods folder and, once changes have settled,
    /// reloads a mod whose `mod.json` changed, loads a folder that appeared, drops a mod whose folder
    /// disappeared (keeping its saved settings) and restarts the running service of a mod whose other
    /// files changed. Off by default; while off nothing is watched. Nothing is ever approved this way: a
    /// privileged mod edited in place loses its administrator access, as at any other time.
    public var developerMode = false {
        didSet {
            // Before `start()` has loaded the mods there is nothing to keep in step with the folder, and a
            // change acted on meanwhile would load a mod that `start()` is about to load as well.
            guard developerMode != oldValue, hasStarted else { return }
            developerMode ? watchModsFolder() : stopWatchingModsFolder()
        }
    }

    /// Set while the panel is on screen: opening it refreshes every mod, and refresh schedules without
    /// `background` run only while it is true.
    public var isPanelVisible = false {
        didSet {
            guard isPanelVisible != oldValue else { return }
            for mod in mods {
                mod.panelVisibilityChanged(isPanelVisible)
            }
        }
    }

    /// The ids of the mods whose value the user has in sight while the panel is closed (in the menu bar): while such a mod is
    /// on, its refresh schedule runs then too, as with `background`.
    @ObservationIgnored public var watchedMods: Set<String> = [] {
        didSet {
            for mod in mods {
                mod.watchChanged(watchedMods.contains(mod.id))
            }
        }
    }

    @ObservationIgnored let directories: ToolsyDirectories
    @ObservationIgnored let privileged: any PrivilegedExecuting
    @ObservationIgnored let languages: [String]
    @ObservationIgnored let timing: EngineTiming
    /// Mods being installed. Their approval may be ahead of their folder (see `revokeOrphanedApprovals`),
    /// and a second installation of the same mod must not run beside the first.
    @ObservationIgnored var installing: Set<String> = []
    @ObservationIgnored var notificationThrottle = NotificationThrottle()

    // Developer mode.
    @ObservationIgnored var watcher: FolderWatcher?
    /// Mod folders (names under `Mods/`) with changes not acted on yet → the changed paths relative to the
    /// folder; an empty set when only the folder itself or `mod.json` may have changed.
    @ObservationIgnored var pendingFolderChanges: [String: Set<String>] = [:]
    @ObservationIgnored var folderSettle: Task<Void, Never>?
    /// When the first of the changes not acted on yet arrived.
    @ObservationIgnored var pendingSince: ContinuousClock.Instant?
    /// Set once `start()` has loaded the mods; the folder is watched only from then on.
    @ObservationIgnored var hasStarted = false
    /// Acting on folder changes, one batch after another.
    @ObservationIgnored var folderChangeWork: Task<Void, Never>?
    /// Per mod: file changes up to this time are accounted for. Files the store placed and loaded itself
    /// are older, so an installation does not count as an edit.
    @ObservationIgnored var filesSeenUntil: [String: Date] = [:]
    /// When developer mode was switched on; older changes are no edits it has to act on.
    @ObservationIgnored var watchingSince = Date.distantPast
    /// FSEvents reported a change it could not itemise; every mod folder is looked at once things settle.
    @ObservationIgnored var rescanPending = false
    /// Mods being reloaded; a second reload or an installation must not replace the instance meanwhile.
    @ObservationIgnored var reloading: Set<String> = []
    /// Mods or broken folders being removed; mutually exclusive with installing and reloading.
    @ObservationIgnored var removing: Set<String> = []
    /// The commands of instances that were closed without a successor: a reload that failed, a folder that
    /// went away, a removal. They may still be finishing (a privileged command cannot be stopped), and
    /// commands of a mod never overlap, so the next instance with that id waits for them.
    @ObservationIgnored var orphanedWork: [String: Task<Void, Never>] = [:]
    /// Counts calls of `refreshAccess`, so that only the latest one applies what it read.
    @ObservationIgnored var accessRefreshes = 0

    struct LoadedMod: Sendable {
        let manifest: ModManifest
        let manifestDigest: SHA256.Digest
        let folder: URL
        let saved: PersistedState
        let locale: String?
    }

    /// `languages` are the user's languages, most preferred first (BCP 47, as in `Locale.preferredLanguages`):
    /// a mod is shown in the first of them it has text in, and its commands are told that language as
    /// `TOOLSY_LOCALE` (`ModManifest.shownLanguage(for:)`).
    public convenience init(
        directories: ToolsyDirectories = .user, privileged: any PrivilegedExecuting,
        languages: [String] = Locale.preferredLanguages
    ) {
        self.init(directories: directories, privileged: privileged, languages: languages, timing: EngineTiming())
    }

    init(directories: ToolsyDirectories, privileged: any PrivilegedExecuting, languages: [String] = [], timing: EngineTiming) {
        self.directories = directories
        self.privileged = privileged
        self.languages = languages
        self.timing = timing
    }

    /// Loads every mod from disk, then restarts the services of the mods that were on. Call once at launch.
    public func start() async {
        await ServiceRecord.stopSurvivors(in: directories, grace: timing.killGrace)
        var initialProblems: [LoadProblem] = []
        let folders: [URL]
        do {
            folders = try FileManager.default.contentsOfDirectory(
                at: directories.mods, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            folders = []
        } catch {
            initialProblems.append(LoadProblem(folder: directories.mods.lastPathComponent, message: error.localizedDescription))
            folders = []
        }
        let candidates = folders
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            .filter(ModPackage.isDirectory)
        let directories = directories
        let languages = languages
        let outcomes: [(index: Int, folderName: String, result: Result<LoadedMod, any Error>)] = await withTaskGroup(
            of: (Int, String, Result<LoadedMod, any Error>).self
        ) { group in
            for (index, folder) in candidates.enumerated() {
                let folderName = folder.lastPathComponent
                group.addTask {
                    do {
                        return (index, folderName, .success(try Self.loadFromDisk(folder, directories: directories, languages: languages)))
                    } catch {
                        return (index, folderName, .failure(error))
                    }
                }
            }
            var collected: [(Int, String, Result<LoadedMod, any Error>)] = []
            collected.reserveCapacity(candidates.count)
            for await item in group {
                collected.append(item)
            }
            return collected.sorted(by: { $0.0 < $1.0 })
        }
        var loadedMods: [Mod] = []
        loadedMods.reserveCapacity(outcomes.count)
        var problems = initialProblems
        for (_, folderName, result) in outcomes {
            switch result {
            case .success(let loaded):
                loadedMods.append(makeMod(from: loaded))
            case .failure(let error):
                problems.append(LoadProblem(folder: folderName, message: error.localizedDescription))
            }
        }
        Self.sort(&loadedMods)
        mods = loadedMods
        if !problems.isEmpty {
            loadProblems = problems
        }
        await refreshAccess()
        for mod in mods {
            mod.activate(panelVisible: isPanelVisible, watched: watchedMods.contains(mod.id))
        }
        hasStarted = true
        if developerMode {
            watchModsFolder()
        }
        post(.launch)
    }

    /// Stops every service and timer without running `disable`. Call when the app quits.
    public func shutdown() async {
        developerMode = false
        // A batch of folder changes being acted on must not load mods after this.
        await folderChangeWork?.value
        await withTaskGroup { group in
            for mod in mods {
                group.addTask { await mod.close() }
            }
        }
    }

    // MARK: - Mods

    /// The loaded mod with this id.
    public func mod(id: String) -> Mod? {
        access(keyPath: \.mods)
        return modsByID[id]
    }

    /// Tells the mods that something happened to the Mac. Every mod that is on (or has no switch) and
    /// declares a command for `event` queues it with `TOOLSY_EVENT` naming the event, unless a run of that
    /// command is already waiting. A privileged one is skipped while the mod lacks administrator access.
    /// The store posts `launch` itself at the end of `start()`.
    public func post(_ event: ModSystemEvent) {
        for mod in mods {
            mod.handle(event)
        }
    }

    /// Reads a mod from its folder again and replaces the loaded instance, keeping its settings and switch
    /// position, as installing does once the files are in place; also loads a folder that was added by
    /// hand. A folder that does not load is listed in `loadProblems` and its error thrown. A folder that is
    /// gone takes the loaded mod with it; its saved settings stay.
    @discardableResult
    public func reload(_ id: String) async throws -> Mod {
        guard ModPayload.isSafeRelativePath(id), !id.contains("/") else {
            throw EngineError("\"\(id)\" is not the name of a mod folder.")
        }
        let previous = mod(id: id)
        let name = previous?.manifest.name ?? id
        guard !removing.contains(id) else {
            throw EngineError("\(name) is being removed.")
        }
        guard !installing.contains(id), reloading.insert(id).inserted else {
            throw EngineError("\(name) is already being installed or reloaded.")
        }
        defer { reloading.remove(id) }
        if let previous, !previous.isActive {
            throw EngineError("\(name) is being removed.")
        }
        guard ModPackage.isDirectory(folder(of: id)) else {
            await drop(id)
            throw EngineError("The mods folder has no folder \"\(id)\".")
        }
        await previous?.close()
        return try await replace(id, after: previous)
    }

    /// Rate-limits a notification of a mod and hands it to `notificationHandler`.
    func deliver(_ notification: ModNotification) {
        guard let notificationHandler else { return }
        switch notificationThrottle.admit(notification, timing: timing) {
        case .deliver:
            notificationHandler(notification)
        case .tooSoon:
            logger.notice("mod \(notification.modID, privacy: .public): notification dropped, the mod notified moments ago")
        case .repeated:
            logger.notice("mod \(notification.modID, privacy: .public): notification dropped, it repeats a recent one")
        }
    }

    // MARK: - Loading

    func folder(of id: String) -> URL {
        directories.mods.appending(path: id, directoryHint: .isDirectory)
    }

    nonisolated static func loadFromDisk(_ folder: URL, directories: ToolsyDirectories, languages: [String]) throws -> LoadedMod {
        let data = try Data(contentsOf: folder.appending(path: ModManifest.fileName))
        let manifest = try ModManifest.load(from: data)
        try manifest.validateTemplatesAndExpressions()
        guard manifest.id == folder.lastPathComponent else {
            throw EngineError("the folder name does not match the mod's id \"\(manifest.id)\"")
        }
        return LoadedMod(
            manifest: manifest.localized(for: languages),
            manifestDigest: SHA256.hash(data: data),
            folder: folder,
            saved: try PersistedState.load(for: manifest, from: directories),
            // Without the user's languages there is nothing to tell.
            locale: languages.isEmpty ? nil : manifest.shownLanguage(for: languages)
        )
    }

    func makeMod(from loaded: LoadedMod, after predecessorWork: Task<Void, Never>? = nil) -> Mod {
        Mod(
            manifest: loaded.manifest,
            manifestDigest: loaded.manifestDigest,
            folder: loaded.folder,
            saved: loaded.saved,
            directories: directories,
            privileged: privileged,
            locale: loaded.locale,
            timing: timing,
            after: predecessorWork,
            accessMayHaveChanged: { [weak self] in
                Task { await self?.refreshAccess() }
            },
            notify: { [weak self] notification in
                self?.deliver(notification)
            }
        )
    }

    func load(_ folder: URL, after predecessorWork: Task<Void, Never>? = nil) throws -> Mod {
        let loaded = try Self.loadFromDisk(folder, directories: directories, languages: languages)
        return makeMod(from: loaded, after: predecessorWork)
    }

    /// Replaces whatever the store holds for `id` (closed already, if anything) with a fresh load from disk
    /// and starts it. Its first command waits for the commands of `previous` to end.
    func replace(_ id: String, after previous: Mod?) async throws -> Mod {
        let predecessorWork = previous?.unfinishedWork ?? orphanedWork[id]
        let mod: Mod
        do {
            mod = try load(folder(of: id), after: predecessorWork)
        } catch {
            if mods.contains(where: { $0.id == id }) {
                mods.removeAll { $0.id == id }
            }
            orphan(predecessorWork, of: id)
            var problems = loadProblems
            problems.removeAll { $0.folder == id }
            problems.append(LoadProblem(folder: id, message: error.localizedDescription))
            loadProblems = problems
            throw error
        }
        orphanedWork[id] = nil
        if loadProblems.contains(where: { $0.folder == id }) {
            loadProblems.removeAll { $0.folder == id }
        }
        var nextMods = mods
        nextMods.removeAll { $0.id == id }
        nextMods.append(mod)
        Self.sort(&nextMods)
        mods = nextMods
        if developerMode {
            filesSeenUntil[id] = Date()
        }
        await refreshAccess()
        mod.activate(panelVisible: isPanelVisible, watched: watchedMods.contains(id))
        return mod
    }

    /// Forgets a mod whose folder is gone without running any hook; its saved settings stay.
    func drop(_ id: String) async {
        let hadProblem = loadProblems.contains { $0.folder == id }
        if hadProblem {
            loadProblems.removeAll { $0.folder == id }
        }
        guard let mod = mod(id: id), mod.isActive else {
            if hadProblem {
                await refreshAccess()
            }
            return
        }
        await mod.close()
        orphan(mod.unfinishedWork, of: id)
        mods.removeAll { $0 === mod }
        if mod.manifest.requiresPrivileges {
            await refreshAccess()
        }
    }

    /// Remembers work that outlives its instance until an instance with that id takes it over or it ends.
    func orphan(_ work: Task<Void, Never>?, of id: String) {
        guard let work else { return }
        orphanedWork[id] = work
        Task {
            await work.value
            if orphanedWork[id] == work { orphanedWork[id] = nil }
        }
    }

    static func sort(_ mods: inout [Mod]) {
        mods.sort { left, right in
            switch left.manifest.name.localizedStandardCompare(right.manifest.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: left.id < right.id
            }
        }
    }
}
