import Foundation
import os
import ToolsyShared

/// What Toolsy has slowed down, kept in a file while anything is and for some seconds after. The state is the kernel's and
/// lasts as long as the process, so a Toolsy that is killed would leave programs slow for good: the next one reads here what
/// to undo.
nonisolated struct SlowRecord: Codable, Equatable, Sendable {
    struct Program: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var reason: SlowReason
        var since: Date
        /// When it was first slowed down, by the clock processes tell their start by: what started earlier has inherited nothing.
        var sinceTime: UInt64
        /// The processes Toolsy slowed down, not those that started from them later.
        var processes: [ProcessKey]
    }

    var version = Self.currentVersion
    /// macOS's name for the time since the Mac started. After a restart no process is left, and pids and start times mean others.
    var bootSession: String
    /// When Toolsy slowed down the first of them (mach absolute time). What started before that and is in the background
    /// state without being listed was put there by somebody else.
    var began: UInt64
    /// The longest slowed down first.
    var programs: [Program]

    static let currentVersion = 1
}

/// `Slowed.json` in Toolsy's data folder. Not among the records of `Run`, which the mods' engine clears at launch.
nonisolated struct SlowRecordFile: Sendable {
    let url: URL

    private static let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "processes")

    init(dataRoot: URL) {
        url = dataRoot.appending(path: "Slowed.json")
    }

    /// Whether the record is now on disk. Without it nothing may be slowed down.
    func save(_ record: SlowRecord) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(record).write(to: url, options: .atomic)
            return true
        } catch {
            Self.logger.error("cannot write the record of slowed programs: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    /// What an earlier Toolsy left behind in this boot session. A record of another one, or a damaged one, names no
    /// process that runs now and is removed.
    func load(bootSession: String) -> SlowRecord? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            Self.logger.error("cannot read the record of slowed programs: \(error.localizedDescription, privacy: .private)")
            return nil
        }
        do {
            let record = try JSONDecoder().decode(SlowRecord.self, from: data)
            if record.version == SlowRecord.currentVersion, record.bootSession == bootSession { return record }
        } catch {
            Self.logger.error("the record of slowed programs is damaged")
        }
        remove()
        return nil
    }

    func remove() {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing was slowed down.
        } catch {
            // Undoing the same again does no harm.
            Self.logger.error("cannot remove the record of slowed programs: \(error.localizedDescription, privacy: .private)")
        }
    }
}
