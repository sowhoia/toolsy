import CryptoKit
import Darwin
import Foundation
import ToolsyShared

extension ModStore {
    private enum FolderInspection: Sendable {
        case missing
        case manifestChanged
        case filesChecked(changed: Bool, latest: Date)
        case needsLoad
    }

    func watchModsFolder() {
        do {
            try FileManager.default.createDirectory(at: directories.mods, withIntermediateDirectories: true)
            watchingSince = Date()
            watcher = try FolderWatcher(directories.mods, latency: 0.05) { [weak self] paths in
                self?.modsFolderChanged(paths)
            }
        } catch {
            logger.error("developer mode cannot watch the mods folder: \(error.localizedDescription)")
            developerMode = false
        }
    }

    func stopWatchingModsFolder() {
        watcher?.stop()
        watcher = nil
        folderSettle?.cancel()
        folderSettle = nil
        pendingSince = nil
        pendingFolderChanges = [:]
        rescanPending = false
        filesSeenUntil = [:]
    }

    /// Collects changed paths (relative to the mods folder) until they settle.
    private func modsFolderChanged(_ paths: [String]) {
        for path in paths {
            let components = path.split(separator: "/", maxSplits: 1).map(String.init)
            guard let name = components.first else {
                // The mods folder itself, or changes FSEvents could not itemise: every mod folder is looked at.
                rescanPending = true
                continue
            }
            // Hidden entries are not mods, as at launch.
            guard !name.hasPrefix(".") else { continue }
            var changed = pendingFolderChanges[name, default: []]
            // `mod.json` is compared by digest, and Finder's metadata is not part of a mod.
            if components.count == 2, components[1] != ModManifest.fileName, !components[1].hasSuffix(".DS_Store") {
                changed.insert(components[1])
            }
            pendingFolderChanges[name] = changed
        }
        let now = ContinuousClock.now
        let first = pendingSince ?? now
        pendingSince = first
        // Usually the changes settle; a mod that keeps writing into its folder never lets them.
        let wait = min(timing.folderSettle, max(.zero, timing.folderPatience - first.duration(to: now)))
        folderSettle?.cancel()
        folderSettle = Task { [weak self] in
            do {
                try await Task.sleep(for: wait)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, developerMode else { return }
            actOnFolderChanges()
        }
    }

    private func actOnFolderChanges() {
        pendingSince = nil
        let changes = pendingFolderChanges
        pendingFolderChanges = [:]
        let needsRescan = rescanPending
        rescanPending = false
        let modsDirectory = directories.mods
        // One batch after another: acting on a change awaits closing and loading mods.
        let previous = folderChangeWork
        folderChangeWork = Task {
            await previous?.value
            var batch = changes
            if needsRescan {
                let present = await Self.listModEntries(in: modsDirectory)
                for name in present + mods.map(\.id) + loadProblems.map(\.folder) where batch[name] == nil {
                    batch[name] = []
                }
            }
            for (name, paths) in batch.sorted(by: { $0.key < $1.key }) where developerMode {
                await folderChanged(name, paths: paths)
            }
        }
    }

    /// Acts on changes inside the mod folder `name`; `paths` are the changed files other than `mod.json`.
    private func folderChanged(_ name: String, paths: Set<String>) async {
        // The store's own installation, reloads and removals see to these themselves.
        guard !installing.contains(name), !reloading.contains(name), !removing.contains(name) else { return }
        let loaded = mod(id: name)
        let folder = folder(of: name)
        let seenUntil = max(filesSeenUntil[name] ?? .distantPast, watchingSince)
        let inspection = await Self.inspectFolder(
            folder,
            expectedManifestDigest: loaded?.manifestDigest,
            paths: paths,
            seenUntil: seenUntil
        )
        guard developerMode, !installing.contains(name), !reloading.contains(name), !removing.contains(name) else { return }
        do {
            switch inspection {
            case .missing:
                await drop(name)
            case .manifestChanged, .needsLoad:
                try await reload(name)
            case .filesChecked(let changed, let latest):
                filesSeenUntil[name] = max(filesSeenUntil[name] ?? .distantPast, latest)
                if changed, let current = mod(id: name), current === loaded {
                    current.filesChanged()
                }
            }
        } catch {
            // A folder that does not load is listed in `loadProblems` by `reload`.
            logger.error("developer mode: \(name, privacy: .public) was not reloaded: \(error.localizedDescription)")
        }
    }

    private nonisolated static func listModEntries(in directory: URL) async -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return entries.filter { !$0.hasPrefix(".") }
    }

    /// Performs directory check, manifest SHA-256 comparison, and `lstat` inspection off `@MainActor`.
    private nonisolated static func inspectFolder(
        _ folder: URL,
        expectedManifestDigest: SHA256.Digest?,
        paths: Set<String>,
        seenUntil: Date
    ) async -> FolderInspection {
        guard ModPackage.isDirectory(folder) else {
            return .missing
        }
        guard let expectedManifestDigest else {
            return .needsLoad
        }
        let manifestData = try? Data(contentsOf: folder.appending(path: ModManifest.fileName))
        if manifestData.map({ SHA256.hash(data: $0) }) != expectedManifestDigest {
            return .manifestChanged
        }
        var latest = seenUntil
        var changed = false
        for path in paths {
            var info = stat()
            guard lstat(folder.appending(path: path).path(percentEncoded: false), &info) == 0 else {
                // Removed or renamed away.
                changed = true
                continue
            }
            let time = Date(timeIntervalSince1970: TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1e9)
            if time > seenUntil {
                changed = true
                latest = max(latest, time)
            }
        }
        return .filesChecked(changed: changed, latest: latest)
    }
}
