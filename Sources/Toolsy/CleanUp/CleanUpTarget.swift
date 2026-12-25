import Darwin
import Foundation

/// An item as a scan has found it, with all that is needed to remove it. Only a scan makes these, so nothing can be
/// removed that has not been looked at.
nonisolated struct CleanUpTarget: Sendable {
    let rule: CleanUpRule
    let candidate: CleanUpCandidate
    /// What was at the item's place during the scan. Anything else there later is left alone.
    let identity: FileIdentity

    /// The names of the programs that are in the way of removing the item, in alphabetical order.
    ///
    /// `folder` is where its files are at the moment: its own place, or where a removal has put them aside; `contents` is
    /// the part that matters, unless it is all that the item consists of.
    /// `runningApps` are the names of the running apps by bundle id.
    func users(in folder: String, _ contents: CleanUpContents? = nil, among use: FileUse, runningApps: [String: String],
               home: CleanUpHome) -> [String] {
        var users = use.programs(below: folder, where: Self.isPart(of: contents ?? candidate.contents, in: folder))
            .union(use.programs(named: rule.programs))
        for lock in rule.locks {
            users.formUnion(use.programs(below: home.path + "/" + lock.text))
        }
        var names = Set(users.map(\.title))
        if let app = candidate.app {
            // A helper counts as well: `com.example.app.helper`. Letter case does not matter to macOS.
            let id = app.bundleID.lowercased()
            names.formUnion(runningApps.filter { $0.key.lowercased() == id || $0.key.lowercased().hasPrefix(id + ".") }.values)
            if let path = app.path, use.isRunning(appAt: path) { names.insert(RunningProgram.title(ofAppAt: path)) }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Whether an open file, given by its path as seen from `folder`, is one of those that would go.
    private static func isPart(of contents: CleanUpContents, in folder: String) -> (Substring) -> Bool {
        if let limit = contents.unchangedSince {
            // A log that is written to is open as well, but it stays.
            return { file in
                var info = stat()
                return lstat(file.isEmpty ? folder : folder + "/" + file, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
                    && info.st_mtimespec.tv_sec < Int(limit.timeIntervalSince1970)
            }
        }
        return { file in
            // Somebody stands in the folder itself: it matters when the folder goes, or all that is in it.
            guard let entry = file.split(separator: "/").first else { return contents.isEverything }
            return contents.includes(String(entry))
        }
    }
}

nonisolated extension RunningProgram {
    /// What a person calls it: the app it belongs to, or its own name.
    var title: String { bundle.map(Self.title(ofAppAt:)) ?? name }

    static func title(ofAppAt path: String) -> String {
        let name = ProcessGrouping.executableName(of: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
