import CoreServices
import Foundation
import System
import UniformTypeIdentifiers

nonisolated struct LargeFile: Identifiable, Sendable {
    enum Kind: CaseIterable, Sendable {
        case video, archives, installers, documents, other

        init(_ name: String) {
            let ext = (name as NSString).pathExtension.lowercased()
            let type = UTType(filenameExtension: ext)
            // Installer packages can also conform to UTType.archive.
            if ["app", "pkg", "mpkg", "ipa", "xip", "exe"].contains(ext) { self = .installers }
            else if ["dmg", "iso", "img", "zip", "gz", "xz", "bz2", "7z", "rar", "tar"].contains(ext) ||
                type?.conforms(to: .archive) == true || type?.conforms(to: .diskImage) == true { self = .archives }
            else if type?.conforms(to: .movie) == true || ["mkv", "webm", "avi"].contains(ext) { self = .video }
            else if type?.conforms(to: .text) == true ||
                ["pdf", "psd", "pages", "key", "numbers", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "epub"].contains(ext) {
                self = .documents
            } else { self = .other }
        }
    }

    enum Limit: Int64, CaseIterable, Sendable {
        case fifty = 50_000_000, hundred = 100_000_000, fiveHundred = 500_000_000, billion = 1_000_000_000
    }

    let item: CleanUpDisk.Item
    let kind: Kind
    let path: String
    let size: Int64
    let date: Date
    var id: String { item.path }
    var name: String { item.name }
}

nonisolated struct LargeFileScan: Sendable {
    let disk: CleanUpDisk

    enum SearchError: Error { case timedOut }

    struct Results: Sendable {
        var files: [LargeFile] = []
        var inaccessible = false
    }

    /// Ask for the smallest threshold once. Changing the threshold, sort or kind never starts another query.
    func scan(isCancelled: CleanUpWorker.CancellationCheck) throws -> Results {
        var results = Results()
        var seen = Set<String>()
        func consider(_ path: String) {
            guard seen.insert(path).inserted else { return }
            do {
                if let file = try file(path) { results.files.append(file) }
            } catch Errno.noSuchFileOrDirectory {
                // Spotlight can still name a file that has already gone.
            } catch is CleanUpRefusal {
                return
            } catch {
                results.inaccessible = true
            }
        }
        if disk.simulated {
            #if DEBUG
            try disk.seedFiles()
            #endif
            let reader = FolderReader()
            var folders = [try disk.home.open()]
            while let folder = folders.popLast(), let path = folder.currentPath, !isCancelled() {
                let error = reader.read(folder) { raw, entry in
                    let name = String(cString: raw)
                    guard !name.hasPrefix("."), !entry.isMountPoint else { return }
                    let child = path + "/" + name
                    if entry.kind == .folder, !Self.excluded(name), !AppRemoval.isPackage(child),
                       let next = try? folder.open(raw), next.identity.device == folder.identity.device {
                        folders.append(next)
                    } else if entry.kind == .file { consider(child) }
                }
                if error != nil { results.inaccessible = true }
            }
            return results
        }
        let predicate = "kMDItemFSSize > \(LargeFile.Limit.fifty.rawValue)"
        guard let query = MDQueryCreate(nil, predicate as CFString, nil, nil) else { throw CleanUpRefusal.changed }
        MDQuerySetSearchScope(query, [disk.home.path] as CFArray, 0)
        guard MDQueryExecute(query, 0) else { throw CleanUpRefusal.changed }
        defer { MDQueryStop(query) }
        try Self.waitForSpotlight(until: .now + .seconds(30), isCancelled: isCancelled) {
            MDQueryIsGatheringComplete(query)
        }
        for index in 0..<MDQueryGetResultCount(query) {
            if isCancelled() { throw CancellationError() }
            // Spotlight may omit the path from the query's attributes even when the item has one.
            guard let value = MDQueryGetResultAtIndex(query, index) else { results.inaccessible = true; continue }
            let item = Unmanaged<MDItem>.fromOpaque(value).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { results.inaccessible = true; continue }
            consider(path)
        }
        return results
    }

    static func waitForSpotlight(until deadline: ContinuousClock.Instant, isCancelled: CleanUpWorker.CancellationCheck,
                                 isComplete: () -> Bool) throws {
        while !isComplete() {
            if isCancelled() { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw SearchError.timedOut }
            // MDQuery delivers results on the run loop of the thread that started the query.
            CFRunLoopRunInMode(.defaultMode, 0.05, true)
        }
    }

    private static func excluded(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "library" || lower == "toolsy" || lower == "mods" || lower.hasSuffix(".toolsymod") ||
            lower.hasSuffix(".app") || lower.hasSuffix(".photoslibrary") || lower.hasSuffix(".bundle")
    }

    /// The index is only a source of candidates. Recheck the actual file and every ancestor, including before a move.
    func file(_ path: String) throws -> LargeFile? {
        let prefix = disk.home.path + "/"
        guard path.utf8.starts(with: prefix.utf8),
              let relative = CleanUpPath(names: String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
                .components(separatedBy: "/")),
              !relative.names.contains(where: { $0.hasPrefix(".") || Self.excluded($0) }) else { return nil }
        let item = try CleanUpDisk.Item(path)
        guard !item.isFolder else { return nil }
        let parent = try item.checkedParent()
        let info = try parent.info(of: relative.name)
        guard FileIdentity(info) == item.identity, info.st_nlink == 1, info.st_uid == geteuid(),
              info.st_size > LargeFile.Limit.fifty.rawValue else { return nil }
        var folder = try disk.home.open()
        guard item.identity.device == folder.identity.device else { return nil }
        var ancestor = disk.home.path
        for name in relative.names.dropLast() {
            folder = try folder.open(name)
            guard folder.identity.device == item.identity.device else { return nil }
            ancestor += "/" + name
            guard !AppRemoval.isPackage(ancestor) else { return nil }
            do {
                _ = try folder.info(of: "mod.json")
                return nil
            } catch {
                guard error == .noSuchFileOrDirectory else { throw error }
            }
        }
        guard folder.identity == item.parent else { return nil }
        let blocks = FolderReader.blocks(of: relative.name, in: parent)
        let bytes = disk.simulated ? info.st_size : blocks.map(FreedSpace.own) ?? info.st_blocks * 512
        guard bytes > LargeFile.Limit.fifty.rawValue else { return nil }
        return LargeFile(item: item, kind: .init(relative.name), path: "~/" + relative.text, size: bytes,
                         date: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)))
    }

    func remove(_ files: [LargeFile]) -> CleanUpDisk.Result {
        var result = CleanUpDisk.Result()
        for file in files {
            do {
                guard let now = try self.file(file.id), now.item == file.item, now.size == file.size, now.date == file.date else {
                    throw CleanUpRefusal.changed
                }
                result.moves.append(try disk.move(file.item))
            } catch {
                result.failures.append(disk.failure(file.id, error))
            }
        }
        return result
    }
}
