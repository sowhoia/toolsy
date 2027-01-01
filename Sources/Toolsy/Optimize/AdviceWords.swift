import Foundation

/// The short reason next to an action and the full explanation in help and VoiceOver use the same measurements.
struct AdviceWords: Equatable {
    let reason: String
    let explanation: String

    /// `found` is the result of a scan of Clean Up, if one was made since Toolsy was started.
    static func disk(_ disk: StorageReading, found: CleanUpEstimate?) -> Self {
        let free = Format.storage(disk.available)
        if let found, found.recommended >= worthCleaning {
            let amount = Format.storage(found.recommended)
            return Self(reason: String(localized: "\(free) free, \(amount) to clean up"),
                        explanation: String(localized: "\(free) are free. Clean Up has found \(amount) that can go."))
        }
        return Self(
            reason: String(localized: "\(free) free"),
            explanation: String(localized: "\(free) are free. Clean Up finds files that can be made or downloaded again, such as caches.")
        )
    }

    /// 100 MB: with less nobody makes room on a disk that is nearly full.
    private static let worthCleaning: Int64 = 100_000_000

    static var memory: Self {
        Self(
            reason: String(localized: "Quitting an app frees more memory."),
            explanation: String(localized: "Freeing up memory helps little now, as the apps soon take it back. Quitting one of these gives the most.")
        )
    }

    /// `cpu` is 100 for one core. A Mac without efficiency cores (Intel) can only put the program last.
    static func busy(cpu: Double, cores: Int, hasEfficiencyCores: Bool) -> Self {
        let used = Format.tenths(cpu / 100)
        let explanation = hasEfficiencyCores
            ? String(localized: "In the background it uses \(used) of \(Int64(cores)) cores. Slowed down, it runs only on the efficiency cores and takes longer.")
            : String(localized: "In the background it uses \(used) of \(Int64(cores)) cores. Slowed down, it gives way to everything else and takes longer.")
        return Self(reason: String(localized: "\(used) of \(Int64(cores)) cores. Work will take longer."), explanation: explanation)
    }

    static func leftRunning(_ programs: [Advice.LeftRunning]) -> Self {
        let memory = Format.memory(programs.reduce(0) { $0 + $1.memory }), cores = programs.reduce(0) { $0 + $1.cpu } / 100
        if cores >= worthwhileCores {
            let used = Format.tenths(cores)
            return Self(
                reason: String(localized: "\(memory) and \(used) cores in use"),
                explanation: String(localized: "The app or script that started it has ended, but it still holds \(memory) and uses \(used) cores.")
            )
        }
        return Self(reason: String(localized: "\(memory) in use"),
                    explanation: String(localized: "The app or script that started it has ended, but it still holds \(memory)."))
    }

    /// A tenth of a core, the last digit shown.
    private static let worthwhileCores = 0.1

    static func idle(_ apps: [Advice.IdleApp]) -> Self {
        let memory = Format.memory(apps.reduce(0) { $0 + ($1.group.memory ?? 0) })
        return Self(
            reason: String(localized: "\(memory). Notifications will stop."),
            explanation: String(localized: "Apps that haven’t been in front for a long time hold \(memory). Once quit, a messenger or mail app no longer notifies you.")
        )
    }

    // MARK: Rows

    /// Since when an app has not been used. What was in front before Toolsy began to watch nobody can tell.
    static func unused(_ use: AppActivity.LastUse, now: Date = .now) -> String {
        switch use {
        case .now: String(localized: "In use")
        case .until(let date), .sinceLaunch(let date): String(localized: "Unused since \(Format.moment(date, now: now))")
        case .sinceWatching(let date): String(localized: "Unused since \(Format.moment(date, now: now)) or earlier")
        }
    }

    /// Where a process that was left running works, and since when it runs; what is not known is left out.
    static func whereabouts(folder: String?, started: Date?, now: Date = .now) -> String {
        let since = started.map { String(localized: "since \(Format.moment($0, now: now))") }
        return [folder.flatMap { folderName($0) }, since].compactMap(\.self).joined(separator: " · ")
    }

    /// The last part of a folder's path, by which people know their projects; the home folder as in the shell. What runs in
    /// the root folder, as most helpers do, works in none.
    static func folderName(_ path: String, home: String = NSHomeDirectory()) -> String? {
        switch path {
        case "/": nil
        case home: "~"
        default: (path as NSString).lastPathComponent
        }
    }

    /// Who slowed a program down, and since when.
    static func slowed(_ program: SlowedProgram, now: Date = .now) -> String {
        let since = Format.moment(program.since, now: now)
        return switch program.reason {
        case .user: String(localized: "By you, since \(since)")
        case .overload: String(localized: "By Overload Protection, since \(since)")
        }
    }

    /// The lines of a question about many programs: the first ones, and how many more there are. What would stand there
    /// several times stands there once with its number, as in the lists of processes.
    static func list(_ names: [String]) -> [String] {
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        var listed: Set<String> = []
        let different = names.filter { listed.insert($0).inserted }
        let shown = different.prefix(different.count > mostNames ? mostNames - 1 : mostNames)
        let others = names.count - shown.reduce(0) { $0 + counts[$1, default: 0] }
        return shown.map { name in counts[name].map { $0 > 1 ? "\(name) ×\($0)" : name } ?? name }
            + (others > 0 ? [String(localized: "and others: \(Int64(others))")] : [])
    }

    static let mostNames = 10
}
