import Darwin
import Foundation
import System

/// Removes one item. This is the only code of Toolsy that deletes in the user's folders. Its steps, in this order:
///
/// 1. *Check.* The item is still what the scan found, a real folder at its place, and nobody uses it.
/// 2. *Put aside.* Everything that goes is moved into a hidden folder inside the item, in one step per entry. No program
///    ever finds half a cache, which would confuse it; it finds none, and makes a new one.
/// 3. *Check again.* By their old names nobody can open the files any more, so now the answer holds. If a program was
///    faster, everything goes back.
/// 4. *Delete*, file by file (`FolderDeletion`). What cannot be deleted goes back to where it was.
///
/// If the Mac crashes or Toolsy quits in the middle, the hidden folder stays. The next scan counts it to the item.
nonisolated struct CleanUpRemover {
    static let workFolderPrefix = ".toolsy-removing-"

    let home: CleanUpHome
    /// The names of the running apps by bundle id.
    let runningApps: [String: String]
    let fileUse: FileUseMemory
    /// Told now and then how many bytes this item has given back.
    let progress: (Int64) -> Void

    struct Outcome: Equatable, Sendable {
        /// What has been given back to the disk.
        var bytes: Int64 = 0
        /// Why the item, or a part of it, is still there.
        var reason: CleanUpResult.Skipped.Reason?
    }

    private struct Stop: Error {
        let reason: CleanUpResult.Skipped.Reason

        init(_ reason: CleanUpResult.Skipped.Reason) {
            self.reason = reason
        }

        init(refusal: CleanUpRefusal) {
            reason = if case .unreadable = refusal { .refused } else { .changed }
        }
    }

    func remove(_ target: CleanUpTarget) -> Outcome {
        do {
            return try target.candidate.isFile ? removeFile(target) : removeFolder(target)
        } catch {
            return Outcome(reason: error.reason)
        }
    }

    // MARK: Folders

    private func removeFolder(_ target: CleanUpTarget) throws(Stop) -> Outcome {
        let candidate = target.candidate
        let folder: OpenFolder
        do { folder = try home.open(candidate.path) } catch { throw Stop(refusal: error) }
        guard folder.identity == target.identity, let path = folder.currentPath else { throw Stop(.changed) }
        guard let locks = ProgramLocks(target.rule.locks, in: home) else {
            let users = users(of: target, in: path, notOlderThan: .zero)
            throw Stop(.inUse(users.isEmpty ? [target.rule.title] : users))
        }
        defer { withExtendedLifetime(locks) {} }
        // The second check decides; this one keeps from disturbing a program, and may know what the last item's found.
        try checkUse(of: target, in: path, notOlderThan: candidate.contents.unchangedSince == nil ? .seconds(2) : .zero)

        if let limit = candidate.contents.unchangedSince {
            var deletion = FolderDeletion(unchangedSince: Int(limit.timeIntervalSince1970), progress: progress)
            deletion.run(in: folder)
            return Outcome(deletion)
        }

        var deletion = FolderDeletion(makesWritable: target.rule.isReadOnlyOnPurpose, progress: progress)
        let name = Self.workFolderPrefix + UUID().uuidString
        // Without a complete list, a part would stay and nobody would say so.
        guard let entries = Self.names(in: folder)?.filter(candidate.contents.includes) else { throw Stop(.refused) }
        let aside: OpenFolder
        do {
            aside = try folder.makeFolder(name)
        } catch {
            guard error == .noSpace || error == .diskQuotaExceeded else { throw Stop(.refused) }
            // Not even room for a folder: then it is done in place, or a full disk could never be cleaned up.
            // Nothing is out of a program's way there, so all the more nobody may be using it.
            try checkUse(of: target, in: path, notOlderThan: .zero)
            deletion.run(in: folder, including: candidate.contents.includes)
            return finish(target, folder, Outcome(deletion))
        }

        // What cannot be moved can hardly be deleted either, but a part of it may.
        let stuck = Set(entries.filter { !move($0, from: folder, to: aside, makingWritable: target.rule.isReadOnlyOnPurpose) })
        do throws(Stop) {
            guard let asidePath = aside.currentPath else { throw Stop(.refused) }
            try checkUse(of: target, in: asidePath, notOlderThan: .zero)
            if !stuck.isEmpty { try checkUse(of: target, in: path, .only(stuck), notOlderThan: .seconds(2)) }
        } catch {
            putBack(aside, name, in: folder)
            throw error
        }
        deletion.run(in: aside)
        if !stuck.isEmpty { deletion.run(in: folder, including: stuck.contains) }
        putBack(aside, name, in: folder)
        return finish(target, folder, Outcome(deletion))
    }

    /// Removes the item's own folder when it goes as well. A program may have made a new one, or put something into it:
    /// then it stays, and is not what was to be removed.
    private func finish(_ target: CleanUpTarget, _ folder: OpenFolder, _ outcome: Outcome) -> Outcome {
        let path = target.candidate.path
        if target.candidate.removesFolder, outcome.reason == nil, let parent = path.parent.flatMap({ try? home.open($0) }),
           let info = try? parent.info(of: path.name), FileIdentity(info) == folder.identity {
            try? parent.deleteFolder(path.name)
        }
        return outcome
    }

    /// Returns whether the entry is out of the way.
    private func move(_ name: String, from folder: OpenFolder, to aside: OpenFolder, makingWritable: Bool) -> Bool {
        do {
            try folder.move(name, to: aside)
        } catch .noSuchFileOrDirectory {
            // Somebody else has deleted it.
        } catch .permissionDenied where makingWritable {
            // A folder can only be moved elsewhere by somebody who may write to it.
            guard let inner = try? folder.open(name), (try? inner.makeWritable()) != nil else { return false }
            return (try? folder.move(name, to: aside)) != nil
        } catch {
            return false
        }
        return true
    }

    /// Moves what is in the hidden folder back to where it was, and removes that. Something a program has made anew in the
    /// meantime is not replaced: then the old one stays in the hidden folder until the next clean-up.
    private func putBack(_ aside: OpenFolder, _ name: String, in folder: OpenFolder) {
        for entry in Self.names(in: aside) ?? [] {
            try? aside.move(entry, to: folder)
        }
        try? folder.deleteFolder(name)
    }

    private static func names(in folder: OpenFolder) -> [String]? {
        var names: [String] = []
        return FolderReader().read(folder) { name, _ in names.append(String(cString: name)) } == nil ? names : nil
    }

    // MARK: Files

    private func removeFile(_ target: CleanUpTarget) throws(Stop) -> Outcome {
        let name = target.candidate.path.name
        guard let path = try parent(ofFile: target).currentPath else { throw Stop(.changed) }
        try checkUse(of: target, in: path + "/" + name, notOlderThan: .zero)
        // Looked at once more: asking took a while, in which a program may have begun a new file under this name.
        let folder = try parent(ofFile: target)
        let blocks = FolderReader.blocks(of: name, in: folder)
        do {
            try folder.deleteFile(name)
        } catch {
            return Outcome(reason: .filesLeft(1))
        }
        return Outcome(bytes: blocks.map { $0.links > 1 ? 0 : FreedSpace.own($0) } ?? 0)
    }

    /// The folder with the item's file, which is the one the scan found and has not been written to since.
    private func parent(ofFile target: CleanUpTarget) throws(Stop) -> OpenFolder {
        let folder: OpenFolder, info: stat
        do { (folder, info) = try home.openParent(ofFile: target.candidate.path) } catch { throw Stop(refusal: error) }
        let limit = target.candidate.contents.unchangedSince.map { Int($0.timeIntervalSince1970) }
        guard FileIdentity(info) == target.identity, info.st_mtimespec.tv_sec < limit ?? .max else { throw Stop(.changed) }
        return folder
    }

    // MARK: Who is in the way

    private func checkUse(of target: CleanUpTarget, in folder: String, _ contents: CleanUpContents? = nil,
                          notOlderThan age: Duration) throws(Stop) {
        let users = users(of: target, in: folder, contents, notOlderThan: age)
        guard users.isEmpty else { throw Stop(.inUse(users)) }
    }

    private func users(of target: CleanUpTarget, in folder: String, _ contents: CleanUpContents? = nil,
                       notOlderThan age: Duration) -> [String] {
        let use = fileUse.use(below: home.path, notOlderThan: age)
        return target.users(in: folder, contents, among: use, runningApps: runningApps, home: home)
    }
}

private nonisolated extension CleanUpRemover.Outcome {
    init(_ deletion: FolderDeletion) {
        self.init(bytes: deletion.bytes, reason: deletion.left > 0 ? .filesLeft(deletion.left) : nil)
    }
}

/// The lock files of the programs that share a cache, held for the time of a removal. A program that starts meanwhile
/// waits for them, as it would for another copy of itself. Nil when a program holds one: the cache is in use.
private nonisolated final class ProgramLocks {
    private var files: [Int32] = []

    init?(_ places: [CleanUpPath], in home: CleanUpHome) {
        guard !places.isEmpty else { return }
        guard let folder = try? home.open() else { return nil }
        for place in places {
            let file = openat(folder.descriptor, place.text, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            // The programs make it when they need it: without the file, nobody holds the lock.
            guard file >= 0 else { continue }
            files.append(file)
            guard flock(file, LOCK_EX | LOCK_NB) == 0 else { return nil }
        }
    }

    deinit {
        files.forEach { close($0) }
    }
}
